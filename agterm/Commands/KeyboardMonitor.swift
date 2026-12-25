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

    fileprivate enum HeldKey {
        case swallow
        case step(Action, Chord)
        case tail(Chord)
    }

    let presses = Presses()
    private var activeTail: UInt16?
    private var timer: Timer?
    private static let tabKey: UInt16 = 48
    private static let escapeKey: UInt16 = 53
    private static let leaderTimeout: TimeInterval = 1.5
    private static let repeatTimeout: TimeInterval = 0.5
    private static let steps: Set<Action> = [
        .previousSession, .nextSession, .previousVisibleSession, .nextVisibleSession,
        .previousAttentionSession, .nextAttentionSession,
        .previousWorkspace, .nextWorkspace, .previousWindow, .nextWindow,
        .sessionBack, .sessionForward, .increaseFontSize, .decreaseFontSize
    ]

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
        // Menu tracking or losing activation can steal the release of a held tail.
        observe(NSMenu.didBeginTrackingNotification) { $0.endRepeat() }
        // Control may be released elsewhere, leaving the previous window's switcher open.
        observe(NSApplication.didResignActiveNotification) {
            $0.switcher.cancel()
            $0.endRepeat()
        }
        observe(NSWindow.didResignKeyNotification) {
            $0.switcher.cancel()
            // The quick terminal can lose focus while inactive. Switching between
            // active windows must keep a repeating next_window sequence alive.
            if !NSApp.isActive { $0.endRepeat() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            self?.handle(event, in: NSApp.keyWindow) == true ? nil : event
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
        switcher.cancel()
    }

    private func rebuild() {
        resetSequence()
        // A held press still owns its release, but cannot repeat a new binding.
        presses.held = presses.held.mapValues { _ in .swallow }
        engine = KeybindEngine(keymap: settings.keymap)
    }

    func handle(_ event: NSEvent, in window: NSWindow?) -> Bool {
        let code = event.keyCode
        switch event.type {
        case .keyUp:
            if code == activeTail {
                activeTail = nil
                scheduleReset(after: Self.repeatTimeout)
            }
            return presses.held.removeValue(forKey: code) != nil
        case .keyDown, .flagsChanged:
            break
        default:
            return false
        }

        // A release can be lost when focus moves outside the app.
        if event.type == .keyDown && !event.isARepeat {
            presses.held[code] = nil
            if code == activeTail { resetSequence() }
        }

        // Auxiliary windows keep native input, except for already claimed presses.
        guard let window, Self.acceptsBindings(in: window) else {
            resetSequence()
            if switcher.isActive { switcher.cancel() }
            return event.type == .keyDown && presses.held[code] != nil
        }
        if event.type == .flagsChanged {
            if switcher.isActive && !event.modifierFlags.contains(.control) { switcher.commit() }
            return false
        }

        // Ctrl-Tab can begin cycling on a repeat of a Tab already sent to the
        // terminal. In that case the terminal must still receive its release.
        let cycle = code == Self.tabKey && event.modifierFlags.contains(.control)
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
        if Self.editsText(window.firstResponder) {
            resetSequence()
            // Give the editor first chance at menu steps, even midway through a hold.
            if case .step(let action, let chord) = presses.held[code],
               event.menuChord == chord, primaryStep(for: chord, event: event) == action { return false }
            return presses.held[code] != nil
        }
        if event.isARepeat {
            guard let press = presses.held[code] else { return false }
            repeatPress(press, event: event, in: window)
            return true
        }

        if let action = Self.reservedAction(event) {
            resetSequence()
            presses.held[code] = .swallow
            runner.run(action, in: window)
            return true
        }
        if code == Self.escapeKey {
            let armed = engine.isArmed
            resetSequence()
            if armed { presses.held[code] = .swallow }
            return armed
        }
        guard let chord = event.menuChord else { return false }
        return dispatch(chord, event: event, in: window)
    }

    // Keep pane focus on the same physical keys even when the number row types symbols.
    private static func reservedAction(_ event: NSEvent) -> Action? {
        guard event.modifierFlags.intersection([.command, .option, .control, .shift]) == .control else { return nil }
        switch event.keyCode {
        case 18: return .focusLeftPane
        case 19: return .focusRightPane
        default: return nil
        }
    }

    private func repeatPress(_ press: HeldKey, event: NSEvent, in window: NSWindow) {
        switch press {
        case .swallow: break
        case .step(let action, let chord):
            guard event.menuChord == chord else { return }
            _ = runner.run(action, in: window)
        case .tail(let chord):
            guard activeTail == event.keyCode, event.menuChord == chord, engine.isRepeatTail(chord) else { return }
            _ = dispatch(chord, event: event, in: window)
        }
    }

    private func primaryStep(for chord: Chord, event: NSEvent) -> Action? {
        let keymap = settings.keymap
        if let action = keymap.builtinOverrides.first(where: { $0.value == chord })?.key {
            return Self.steps.contains(action) ? action : nil
        }
        if isShiftedPlus(chord, event: event) { return .increaseFontSize }
        return Self.steps.first { keymap.equivalent(for: $0) == chord }
    }

    private func isShiftedPlus(_ chord: Chord, event: NSEvent) -> Bool {
        chord == Chord(mods: [.command, .shift], key: "=")
            && [event.characters, event.charactersIgnoringModifiers].contains("+")
            && settings.keymap.equivalent(for: .increaseFontSize) == Chord(mods: .command, key: "+")
    }

    private func dispatch(_ chord: Chord, event: NSEvent, in window: NSWindow) -> Bool {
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
            return false
        case .armed:
            presses.held[code] = .swallow
            scheduleReset(after: Self.leaderTimeout)
        case .fired(let command):
            claim(code, chord: chord)
            runner.runFromKeybind(command, focusedSurface: window.firstResponder as? GhosttySurfaceView)
        case .firedBuiltin(let action, let viaLeader):
            let primary = !viaLeader && settings.keymap.equivalent(for: action) == matchedChord
            if !viaLeader && action == .undoClose && Self.yieldsUndo(to: window.firstResponder) { return false }
            // Claim before dispatch. An action can reload the keymap or move focus synchronously.
            let step = !viaLeader && Self.steps.contains(action) && !bindableFunctionKeys.contains(chord.key)
            claim(code, chord: chord, step: step ? action : nil)
            switch runner.run(action, in: window) {
            case .executed: break
            case .disabled:
                // Keep explicit alternatives and leader tails out of the shell.
                // Disabled primary Control/Option shortcuts remain terminal input.
                if primary && (action == .undoClose || !chord.mods.contains(.command)) {
                    presses.held[code] = nil
                    return false
                }
                presses.held[code] = .swallow
            case .declined:
                // Only the primary shortcut can yield back to the terminal.
                if !primary { return true }
                presses.held[code] = nil
                return false
            }
        }
        return true
    }

    private func claim(_ code: UInt16, chord: Chord, step: Action? = nil) {
        if engine.isRepeating {
            activeTail = code
            presses.held[code] = .tail(chord)
        } else if let step {
            presses.held[code] = .step(step, chord)
        } else {
            presses.held[code] = .swallow
        }
    }

    private static func acceptsBindings(in window: NSWindow) -> Bool {
        window.attachedSheet == nil && (window is QuickTerminalPanel || WindowRegistry.shared.contains(window))
    }

    /// Native text pages use a read-only NSText and follow page shortcut rules.
    static func editsText(_ responder: NSResponder?) -> Bool {
        responder is NSText && !(responder is NativeTextBody)
    }

    static func yieldsUndo(to responder: NSResponder?) -> Bool {
        responder is NSText || AppActions.htmlPageOwnsKeys(responder: responder, session: nil)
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

            let pane = UUID(uuidString: view.paneToken)
            let waiting = RemoteReconnectBook.shared.waiting(pane: pane)
            if event.modifierFlags.contains(.command) { return !waiting && view.leadCovered }
            guard event.type == .keyDown, !event.isARepeat else { return waiting || view.leadCovered }

            if waiting {
                PaneLead.retryReconnect(view)
            } else if view.leadCovered {
                PaneLead.take(view)
            } else {
                guard let pane, HeldQuestionKey.handBack?(view.session, pane) == true else { return false }
            }
            held[code] = .swallow
            return true
        }
    }
}
