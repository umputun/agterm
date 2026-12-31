import agtermCore
import AppKit

/// Owns shortcut dispatch and the entire lifetime of every claimed physical press.
@MainActor
final class KeyboardMonitor {
    let switcher: SessionSwitcher
    let runner: ActionRunner
    private let settings: SettingsModel
    private var engine: KeybindEngine
    private var monitor: Any?
    private var observers: [NSObjectProtocol] = []

    enum Focus { case terminal, textEditor, page }

    /// The actions no page ever gets, `--page-keys-first` included.
    private static let reserved: Set<Action> = [.closeSession, .toggleOverlay, .reloadPage, .toggleFullscreen]

    fileprivate enum HeldKey {
        case swallow
        case step(Action, Chord, primary: Bool)
        /// A press offered to a page whose action does not repeat: the page still gets the repeats.
        case offered(Action, Chord)
        case tail(Chord)
    }

    let presses = Presses()
    private var loan: Loan?
    private var tabOwner: ObjectIdentifier?
    private var offers: [Offer] = []
    private static var offeredKey: UInt8 = 0
    private var runningOffer = false
    /// The time of the latest fresh press. WebKit sends a key its page left unused back through NSApp, older than this.
    private var newestPress: TimeInterval = 0
    /// The page each offered key went to, which also gets the release while it keeps the keyboard.
    private var offeredPages: [UInt16: ObjectIdentifier] = [:]
    private var activeTail: UInt16?
    private var timer: Timer?
    /// A stalled page holds this many presses; agterm swallows the rest, or they would all run once it recovers.
    static let maxOffers = 8
    /// The steps whose waiting presses go on in the session an earlier one reached.
    private static let sessionSteps: Set<Action> = [
        .previousSession, .nextSession, .previousVisibleSession, .nextVisibleSession, .previousAttentionSession,
        .nextAttentionSession, .previousWorkspace, .nextWorkspace, .sessionBack, .sessionForward,
    ]
    private static let tabKey: UInt16 = 48
    private static let escapeKey: UInt16 = 53
    private static let leaderTimeout: TimeInterval = 1.5
    private static let repeatTimeout: TimeInterval = 0.5

    init(actions: AppActions, settings: SettingsModel, runner: ActionRunner) {
        switcher = SessionSwitcher(actions: actions)
        self.settings = settings
        self.runner = runner
        engine = KeybindEngine(keymap: settings.keymap)
    }

    func start() {
        guard monitor == nil else { return }
        rebuild()
        observe(.agtermKeymapChanged) { $0.rebuild() }
        // menu tracking or losing activation can steal the release of a held tail or of Control
        observe(NSMenu.didBeginTrackingNotification) {
            $0.loan = nil
            $0.offers.removeAll()
            $0.endRepeat()
        }
        // Control may be released elsewhere, leaving the previous window's switcher open.
        observe(NSApplication.didResignActiveNotification) {
            $0.switcher.cancel()
            $0.loan = nil
            $0.offers.removeAll()
            $0.endRepeat()
        }
        observe(NSWindow.didResignKeyNotification) {
            $0.switcher.cancel()
            $0.loan = nil
            $0.offers.removeAll()
            // The quick terminal can lose focus while inactive. Switching between
            // active windows must keep a repeating next_window sequence alive.
            if !NSApp.isActive { $0.endRepeat() }
        }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitor = NSEvent.addLocalMonitorForEvents(matching: clicks.union([.keyDown, .keyUp, .flagsChanged])) { [weak self] event in
            if clicks.contains(NSEvent.EventTypeMask(type: event.type)) {
                self?.clicked(event)
                return event
            }
            return self?.handle(event, in: NSApp.keyWindow) == true ? nil : event
        }
    }

    private func observe(_ name: Notification.Name, _ body: @escaping @MainActor (KeyboardMonitor) -> Void) {
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        })
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        resetSequence()
        presses.held.removeAll()
        offers.removeAll()
        offeredPages.removeAll()
        switcher.cancel()
    }

    private func rebuild() {
        resetSequence()
        offers.removeAll()
        // A held press still owns its release, but cannot repeat a new binding.
        presses.held = presses.held.mapValues { _ in .swallow }
        engine = KeybindEngine(keymap: settings.keymap)
    }

    private func consumesReturnedKey(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard event.type == .keyDown else { return false }
        // An unused shortcut belongs to its original offer, even if it has since been cancelled.
        // Only another press of the same step can follow a switch to a different session.
        if wasOffered(event) {
            runUnusedShortcut(event, in: window)
            return true
        }
        return HtmlOverlayWebView.returnedToDifferentResponder(event, window?.firstResponder)
    }

    func handle(_ event: NSEvent, in window: NSWindow?) -> Bool {
        if consumesReturnedKey(event, in: window) || swallowsLentTab(event, in: window) { return true }
        let code = event.keyCode
        switch event.type {
        case .keyUp:
            return release(code, in: window)
        case .keyDown, .flagsChanged:
            break
        default:
            return false
        }

        let cycle = event.type == .keyDown && code == Self.tabKey && event.modifierFlags.contains(.control)
        let fresh = event.type == .keyDown && !event.isARepeat && event.timestamp >= newestPress
        // a late answer never acts behind a newer press, unless that press was for the same page
        defer { if fresh && !wasOffered(event) { offers.removeAll() } }
        // A release can be lost when focus moves outside the app.
        if fresh {
            newestPress = event.timestamp
            offeredPages[code] = nil
            if !cycle || loan?.released == true { loan = nil }
            presses.held[code] = nil
            if code == activeTail { resetSequence() }
        }

        // Auxiliary windows keep native input, except for already claimed presses.
        guard let window, Self.acceptsBindings(in: window) else {
            resetSequence()
            if switcher.isActive { switcher.cancel() }
            guard event.type == .keyDown else { return false }
            if window == nil && undoCloseWithoutKeyWindow(event) { return true }
            return presses.held[code] != nil && !repeatsMenuStep(event)
        }
        if event.type == .flagsChanged {
            guard !event.modifierFlags.contains(.control) else { return false }
            if switcher.isActive {
                switcher.commit()
                loan = nil
            }
            loan?.released = true
            return false
        }

        if cycle && lend(event, in: window) { return false }
        // The switcher also works in editors. If Control joins a held key,
        // handle the repeat but leave the release with whoever got the press.
        if cycle || (code == Self.escapeKey && switcher.isActive) {
            resetSequence()
            if !event.isARepeat { presses.held[code] = .swallow }
            if cycle {
                switcher.cycle(reverse: event.modifierFlags.contains(.shift))
            } else {
                switcher.cancel()
            }
            return true
        }
        let focus = Self.focus(of: window.firstResponder)
        if focus == .textEditor { resetSequence() }
        // Yield matching menu repeats without giving up ownership of the release.
        if focus != .terminal && repeatsMenuStep(event, overPage: focus == .page) { return false }
        if focus == .textEditor {
            if event.isARepeat { return presses.held[code] != nil }
            return focusPaneIfUnbound(event, in: window)
        }
        if event.isARepeat {
            guard let press = presses.held[code] else {
                // Focus may have moved from an editor, or Command joined a held key.
                // Suppress only this repeat. The original responder still owns key-up.
                return focus == .page ? keepsFromPage(event, in: window) : isDisabledCommandShortcut(event)
            }
            repeatPress(press, event: event, in: window, focus: focus)
            return true
        }

        if code == Self.escapeKey {
            let armed = engine.isArmed
            resetSequence()
            if armed { presses.held[code] = .swallow }
            return armed
        }
        guard let chord = event.menuChord else { return focusPaneIfUnbound(event, in: window) }
        return dispatch(chord, event: event, in: window, focus: focus)
    }

    private func release(_ code: UInt16, in window: NSWindow?) -> Bool {
        if code == activeTail {
            activeTail = nil
            scheduleReset(after: Self.repeatTimeout)
        }
        offers.removeAll { $0.code == code && $0.repeating }
        let claimed = presses.held.removeValue(forKey: code) != nil
        if let page = offeredPages.removeValue(forKey: code), page == window?.firstResponder.map(ObjectIdentifier.init) { return false }
        return claimed
    }

    private func lend(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .option]),
              !event.isARepeat || presses.held[event.keyCode] == nil,
              let page = keysFirstPage(in: window, ctrlTab: true) else { return false }
        resetSequence()
        loan = Loan(page: page)
        tabOwner = ObjectIdentifier(page)
        return true
    }

    private func keysFirstPage(in window: NSWindow, ctrlTab: Bool = false) -> HtmlOverlayWebView? {
        guard !switcher.isActive, let page = window.firstResponder as? HtmlOverlayWebView,
              ctrlTab || page.pageKeysFirst, page.takesCtrlTab?() == true,
              !GhosttySurfaceView.paletteOwnsFocus(in: window) else { return nil }
        return page
    }

    /// Whether a primary shortcut goes to agterm before a focused page: any the user wrote in `keymap.conf`, the
    /// shipped chord included.
    private func precedesPage(_ action: Action) -> Bool {
        action != .undoClose && (Self.reserved.contains(action) || settings.keymap.builtinOverrides[action] != nil)
    }

    /// A repeat of a key agterm never claimed starts no action, but a mapped shortcut stays off the page all the same.
    private func keepsFromPage(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard let chord = event.menuChord,
              let action = Action.bindable.first(where: { settings.keymap.equivalent(for: $0) == chord }),
              precedesPage(action) else { return false }
        _ = offer(action, event: event, in: window, claimed: false)
        return true
    }

    private func wasOffered(_ event: NSEvent) -> Bool {
        objc_getAssociatedObject(event, &Self.offeredKey) != nil
    }

    /// Asks a `--page-keys-first` page about a primary shortcut; false when agterm runs it without asking.
    private func offer(_ action: Action, event: NSEvent, in window: NSWindow, claimed: Bool = true) -> Bool {
        guard precedesPage(action), !Self.reserved.contains(action),
              let page = keysFirstPage(in: window) else { return false }
        let code = event.keyCode
        // WebKit returns only unused keys. A consumed press leaves the queue when its event goes away.
        offers.removeAll { $0.page !== page || $0.event == nil }
        if event.isARepeat && offers.contains(where: { $0.code == code }) { return true }
        objc_setAssociatedObject(event, &Self.offeredKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        guard offers.count < Self.maxOffers else {
            if claimed { presses.held[code] = .swallow }
            return true
        }
        if !event.isARepeat { offeredPages[code] = ObjectIdentifier(page) }
        offers.append(Offer(event: event, page: page, window: window, action: action, code: code, repeating: event.isARepeat,
                            runs: !event.isARepeat || (claimed && action.isRepeatable)))
        page.onResign = { [weak self, weak page] in
            guard let self, !self.runningOffer else { return }
            self.offers.removeAll { $0.page === page && $0.landed == nil }
        }
        page.keyDown(with: event)
        return true
    }

    private func runUnusedShortcut(_ event: NSEvent, in window: NSWindow?) {
        guard let index = offers.firstIndex(where: { $0.event === event }) else { return }
        let offer = offers.remove(at: index)
        guard offer.runs, let window, window === offer.window, Self.acceptsBindings(in: window),
              isCurrent(offer, in: window) else { return }
        let before = runner.activeSession
        runningOffer = true
        runner.run(offer.action, in: window)
        runningOffer = false
        let after = runner.activeSession
        if after === before {
            if window.firstResponder !== offer.page { offers.removeAll() }
            return
        }
        // presses of the same step go on from here; any other was meant for the session left behind
        guard let after, Self.sessionSteps.contains(offer.action) else { return offers.removeAll() }
        offers.removeAll { $0.action != offer.action }
        for index in offers.indices { offers[index].landed = ObjectIdentifier(after) }
    }

    private func isCurrent(_ offer: Offer, in window: NSWindow) -> Bool {
        guard let landed = offer.landed else { return offer.page != nil && keysFirstPage(in: window) === offer.page }
        return runner.activeSession.map(ObjectIdentifier.init) == landed && !switcher.isActive
            && !GhosttySurfaceView.paletteOwnsFocus(in: window) && !Self.editsText(window.firstResponder)
    }

    /// A click away from the asked page cancels its waiting presses; the keyboard can stay on the page or come back to it.
    func clicked(_ event: NSEvent) {
        guard !offers.isEmpty else { return }
        let hit = event.window?.contentView.flatMap { content in
            content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow)
        }
        offers.removeAll { offer in
            guard offer.landed == nil, let page = offer.page else { return true }
            return hit?.isDescendant(of: page) != true
        }
    }

    // webkit answers late and names no event, so past Control's release only the first answer may switch
    func returnCtrlTab(from page: HtmlOverlayWebView, reverse: Bool) {
        guard let loan, loan.page === page else { return }
        guard page.window?.firstResponder === page, !GhosttySurfaceView.paletteOwnsFocus(in: page.window) else {
            self.loan = nil
            return
        }
        switcher.cycle(reverse: reverse)
        guard loan.released else { return }
        self.loan = nil
        switcher.commit()
    }

    // a lent Tab can still be down after a switch; the rest of that press is for its page or for nobody
    private func swallowsLentTab(_ event: NSEvent, in window: NSWindow?) -> Bool {
        guard event.type != .flagsChanged, event.keyCode == Self.tabKey, let owner = tabOwner else { return false }
        let released = event.type == .keyUp
        if released || !event.isARepeat { tabOwner = nil }
        guard released || event.isARepeat else { return false }
        return window?.firstResponder.map(ObjectIdentifier.init) != owner
    }

    private func repeatsMenuStep(_ event: NSEvent, overPage: Bool = false) -> Bool {
        // Only a primary shortcut has a menu equivalent for AppKit to handle.
        guard case .step(let action, let chord, primary: true) = presses.held[event.keyCode] else { return false }
        if overPage && precedesPage(action) { return false }
        return event.menuChord == chord
    }

    // with every window minimized, no menu shortcut handles Undo Close
    private func undoCloseWithoutKeyWindow(_ event: NSEvent) -> Bool {
        guard !event.isARepeat, let chord = event.menuChord, settings.keymap.equivalent(for: .undoClose) == chord,
              runner.run(.undoClose, in: nil) == .executed else { return false }
        presses.held[event.keyCode] = .swallow
        return true
    }

    // Only the fallback uses physical positions. Configured shortcuts follow the active layout.
    private static let paneKeys: [UInt16: Action] = [18: .focusLeftPane, 19: .focusRightPane]

    private func focusPaneIfUnbound(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard let action = Self.paneKeys[event.keyCode],
              event.modifierFlags.intersection([.command, .option, .control, .shift]) == .control else { return false }
        // Editors skip dispatch, so check the first chord without starting a sequence.
        if let chord = event.menuChord, engine.hasBinding(startingWith: chord) { return false }
        resetSequence()
        presses.held[event.keyCode] = .swallow
        runner.run(action, in: window)
        return true
    }

    /// Resolve the two physical keys on the current layout when listing shortcuts.
    static func paneFallbacks(for keymap: Keymap) -> [Action: Chord] {
        let engine = KeybindEngine(keymap: keymap)
        var fallbacks: [Action: Chord] = [:]
        for (code, action) in paneKeys {
            let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .control, timestamp: 0,
                                         windowNumber: 0, context: nil, characters: "", charactersIgnoringModifiers: "",
                                         isARepeat: false, keyCode: code)
            if let chord = event?.menuChord, !engine.hasBinding(startingWith: chord) {
                fallbacks[action] = chord
            }
        }
        return fallbacks
    }

    private func isDisabledCommandShortcut(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.contains(.command), let chord = event.menuChord else { return false }
        let keymap = settings.keymap
        guard let action = Action.bindable.first(where: { keymap.equivalent(for: $0) == chord }),
              action != .undoClose, action != .reloadPage else { return false }
        return !runner.isEnabled(action)
    }

    private func repeatPress(_ press: HeldKey, event: NSEvent, in window: NSWindow, focus: Focus) {
        switch press {
        case .swallow: break
        case .step(let action, let chord, let primary):
            guard event.menuChord == chord else { return }
            if primary && focus == .page && offer(action, event: event, in: window) { return }
            _ = runner.run(action, in: window)
        case .offered(let action, let chord):
            guard focus == .page, event.menuChord == chord else { return }
            _ = offer(action, event: event, in: window)
        case .tail(let chord):
            guard activeTail == event.keyCode, event.menuChord == chord, engine.isRepeatTail(chord) else { return }
            _ = dispatch(chord, event: event, in: window, focus: focus)
        }
    }

    private func isShiftedPlus(_ chord: Chord, event: NSEvent) -> Bool {
        chord == Chord(mods: [.command, .shift], key: "=")
            && [event.characters, event.charactersIgnoringModifiers].contains("+")
            && settings.keymap.equivalent(for: .increaseFontSize) == Chord(mods: .command, key: "+")
    }

    private func dispatch(_ chord: Chord, event: NSEvent, in window: NSWindow, focus: Focus) -> Bool {
        let code = event.keyCode
        timer?.invalidate()
        timer = nil
        activeTail = nil
        var result = engine.advance(chord)
        var matchedChord = chord
        // AppKit accepts shifted plus as well as keypad plus. An explicit
        // shifted binding or a leader ending in that chord takes precedence.
        if result == .unmatched, isShiftedPlus(chord, event: event) {
            matchedChord = Chord(mods: .command, key: "+")
            result = engine.advance(matchedChord)
        }
        switch result {
        case .unmatched:
            return focusPaneIfUnbound(event, in: window)
        case .armed:
            presses.held[code] = .swallow
            scheduleReset(after: Self.leaderTimeout)
        case .fired(let command):
            claimCommandOrSequence(code, chord: chord)
            runner.runFromKeybind(command, focusedSurface: window.firstResponder as? GhosttySurfaceView)
        case .firedBuiltin(let action, let viaLeader):
            let primary = !viaLeader && settings.keymap.equivalent(for: action) == matchedChord
            if focus == .page {
                if primary && !precedesPage(action) { return false }
                if !viaLeader && action == .undoClose { return false }
                if primary {
                    presses.held[code] = action.isRepeatable ? .step(action, chord, primary: true) : .offered(action, chord)
                    if offer(action, event: event, in: window) { return true }
                }
            }
            // Claim before dispatch. An action can reload the keymap or move focus synchronously.
            if viaLeader {
                claimCommandOrSequence(code, chord: chord)
            } else {
                presses.held[code] = Self.directPress(action, chord: chord, primary: primary)
            }
            switch runner.run(action, in: window) {
            case .executed: break
            case .disabled:
                // Keep explicit alternatives and leader tails out of the shell.
                // Disabled primary Control/Option shortcuts remain terminal input.
                if primary && focus != .page && (action == .undoClose || !chord.mods.contains(.command)) {
                    presses.held[code] = nil
                    return false
                }
                presses.held[code] = .swallow
            case .declined:
                // Only the primary shortcut can yield back to the terminal.
                if !primary || focus == .page { return true }
                presses.held[code] = nil
                return false
            }
        }
        return true
    }

    /// AppKit chose an agterm menu item after the monitor yielded to a responder.
    /// Record the press before the action can change focus or disable itself.
    func recordMenuAction(_ action: Action, event: NSEvent?) {
        guard let event, event.type == .keyDown, !event.isARepeat, presses.held[event.keyCode] == nil else { return }
        presses.held[event.keyCode] = Self.directPress(action, chord: event.menuChord, primary: true)
    }

    private static func directPress(_ action: Action, chord: Chord?, primary: Bool) -> HeldKey {
        guard action.isRepeatable, let chord else { return .swallow }
        return .step(action, chord, primary: primary)
    }

    private func claimCommandOrSequence(_ code: UInt16, chord: Chord) {
        if engine.isRepeating {
            activeTail = code
            presses.held[code] = .tail(chord)
        } else {
            presses.held[code] = .swallow
        }
    }

    private static func acceptsBindings(in window: NSWindow) -> Bool {
        window.attachedSheet == nil && (window is QuickTerminalPanel || WindowRegistry.shared.contains(window))
    }

    /// Native text pages and the cards on them use a read-only NSText and follow page shortcut rules.
    static func editsText(_ responder: NSResponder?) -> Bool {
        responder is NSText && !(responder is NativeTextBody) && !(responder is NativeReviewTextView)
    }

    static func pageFocused(_ responder: NSResponder?) -> Bool {
        guard let view = responder as? NSView, !(view is GhosttySurfaceView) else { return false }
        return sequence(first: view, next: \.superview).contains { $0 is OverlayPageView }
    }

    static func focus(of responder: NSResponder?) -> Focus {
        if editsText(responder) { return .textEditor }
        return pageFocused(responder) ? .page : .terminal
    }

    private func scheduleReset(after interval: TimeInterval) {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.resetSequence() }
        }
    }

    private func endRepeat() {
        if engine.isRepeating { resetSequence() }
    }

    private func resetSequence() {
        timer?.invalidate()
        timer = nil
        activeTail = nil
        engine.reset()
    }
}

extension KeyboardMonitor {
    private struct Loan {
        weak var page: HtmlOverlayWebView?
        var released = false
    }

    private struct Offer {
        weak var event: NSEvent?
        weak var page: HtmlOverlayWebView?
        weak var window: NSWindow?
        let action: Action
        let code: UInt16
        let repeating: Bool
        /// Whether an unused press runs its action.
        let runs: Bool
        /// The session an earlier press of the same step reached, where this one goes on without its page.
        var landed: ObjectIdentifier?
    }

    /// A terminal can claim a press after AppKit has tried native key equivalents.
    /// Its release may arrive on a replacement surface or in a different window.
    @MainActor
    final class Presses {
        fileprivate var held: [UInt16: HeldKey] = [:]

        func consumesTerminalEvent(_ event: NSEvent, in view: GhosttySurfaceView) -> Bool {
            let code = event.keyCode
            if event.type == .keyUp {
                if held.removeValue(forKey: code) != nil { return true }
            } else if event.isARepeat {
                if held[code] != nil { return true }
            } else {
                held[code] = nil
            }

            let waiting = RemoteReconnectBook.shared.waiting(pane: view.leadIdentity)
            if event.modifierFlags.contains(.command) { return !waiting && view.leadCovered }
            guard event.type == .keyDown, !event.isARepeat else { return waiting || view.leadCovered }

            if waiting {
                PaneLead.retryReconnect(view)
            } else if view.leadCovered {
                PaneLead.take(view)
            } else {
                guard let input = view.inputPane, HeldQuestionKey.handBack?(input.session, input.pane) == true else { return false }
            }
            held[code] = .swallow
            return true
        }
    }
}
