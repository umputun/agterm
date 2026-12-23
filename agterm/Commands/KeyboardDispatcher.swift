import agtermCore
import AppKit

@MainActor
final class KeyboardDispatcher {
    private let settings: SettingsModel
    private let actions: AppActions
    private let runner: CustomCommandRunner
    private let panes: PaneShortcuts
    private let switcher: SessionSwitcher
    private var primary: [Chord: Action] = [:]
    private let menu = MenuOwnership()

    init(settings: SettingsModel, actions: AppActions, runner: CustomCommandRunner, switcher: SessionSwitcher) {
        self.settings = settings
        self.actions = actions
        self.runner = runner
        self.switcher = switcher
        panes = PaneShortcuts(actions: actions)
    }

    private var commandEngine = CustomCommandEngine(commands: [])

    private var keyMonitor: Any?
    private(set) var leaderTimer: Timer?
    private var keymapObserver: NSObjectProtocol?
    private var menuActionObserver: NSObjectProtocol?
    private var resignActiveObserver: NSObjectProtocol?
    private var menuTrackingObserver: NSObjectProtocol?
    private var resignKeyObserver: NSObjectProtocol?
    private var held: [UInt16: Hold] = [:]
    /// The fired `--repeat` tail still held down. Its window does not time out until release: macOS sends the
    /// first autorepeat only after "Delay until repeat" (0.5 s by default, often longer).
    private var heldRepeatKeyCode: UInt16?

    /// How long a half-typed leader sequence waits for its next chord before abandoning (kitty-style).
    private static let leaderTimeout: TimeInterval = 1.5
    /// How long a `--repeat` sequence's prefix stays live after its tail is released; tmux's `repeat-time`.
    private static let repeatTimeout: TimeInterval = 0.5

    /// Install the local key monitor (idempotent), build the keybind map, observe `.agtermKeymapChanged`.
    func start() {
        guard keyMonitor == nil else { return }
        menu.start()
        rebuild()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            guard let self else { return event }
            // returning nil consumes the event (it never reaches the terminal); event passes it through.
            return self.handleKeyEvent(event, in: NSApp.keyWindow) ? nil : event
        }
        DisabledMenuChord.isDisabledMenuChord = { [weak self] chord in
            guard let self else { return false }
            return DisabledMenuChord.swallows(chord, keymap: settings.keymap, mainMenu: NSApp.mainMenu)
        }
        keymapObserver = NotificationCenter.default.addObserver(
            forName: .agtermKeymapChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuild() }
        }
        menuActionObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.willSendActionNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.recordMenuKeyPress(NSApp.currentEvent) }
        }
        // a keyUp outside the app never arrives, so a held tail must not keep its window open past deactivation.
        resignActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeRepeatWindow() }
        }
        // a local monitor never sees a keyUp consumed by menu tracking.
        menuTrackingObserver = NotificationCenter.default.addObserver(
            forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.closeRepeatWindow() }
        }
        resignKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowDidResignKey(appIsActive: NSApp.isActive) }
        }
    }

    /// Close an open repeat window and forget the held tail; a half-typed leader keeps its own timeout.
    func closeRepeatWindow() {
        cancelHolds()
        switcher.cancel()
        heldRepeatKeyCode = nil
        if commandEngine.isRepeating { resetMatcher() }
    }

    /// The quick terminal is key while agterm is inactive, so its focus loss posts no deactivation. A resign
    /// inside the active app must not close the window, or `--repeat next_window` stops after one step.
    func windowDidResignKey(appIsActive: Bool) {
        if !appIsActive { closeRepeatWindow() }
        if !navigating {
            for (key, hold) in held {
                if case .repeating = hold { held[key] = .once }
            }
        }
    }

    /// Remove the key monitor, observers, and pending leader timer.
    func stop() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        menu.stop()
        DisabledMenuChord.reset()
        if let keymapObserver { NotificationCenter.default.removeObserver(keymapObserver) }
        keymapObserver = nil
        if let menuActionObserver { NotificationCenter.default.removeObserver(menuActionObserver) }
        menuActionObserver = nil
        if let resignActiveObserver { NotificationCenter.default.removeObserver(resignActiveObserver) }
        resignActiveObserver = nil
        if let menuTrackingObserver { NotificationCenter.default.removeObserver(menuTrackingObserver) }
        menuTrackingObserver = nil
        if let resignKeyObserver { NotificationCenter.default.removeObserver(resignKeyObserver) }
        resignKeyObserver = nil
        resetMatcher()
        held.removeAll()
    }

    /// Rebuild the matcher from the current keymap — custom commands plus the built-in monitor binds — skipping
    /// empty shortcuts (palette-only commands have none). `parseKeymap`'s cross-section validation already
    /// empties the shortcut of a command colliding with a built-in or another custom one, so it drops out of
    /// the matcher.
    private func rebuild() {
        cancelHolds()
        menu.invalidate()
        let keymap = settings.keymap
        primary = keymap.primaryBindings
        commandEngine = CustomCommandEngine(commands: keymap.commands, builtinSequences: keymap.builtinSequences,
                                            builtinRepeating: keymap.builtinRepeating)
        resetMatcher()
    }

    private static func webView(holding view: NSView) -> HtmlOverlayWebView? {
        sequence(first: view, next: \.superview).first { $0 is HtmlOverlayWebView } as? HtmlOverlayWebView
    }

    private static func ownsFocus(_ view: NSView) -> Bool {
        sequence(first: view, next: \.superview).contains { $0 is OverlayPageView || $0 is SidebarOutlineView }
    }

    static func acceptsMenuEvent(_ event: NSEvent?, for action: Action) -> Bool {
        guard let event, event.type == .keyDown else { return true }
        if event.isARepeat && !action.allowsRepeat { return false }
        let responder = NSApp.keyWindow?.firstResponder
        if let surface = responder as? GhosttySurfaceView, surface.hasMarkedText() { return false }
        if let view = responder as? NSView, let chord = event.menuChord,
           let web = webView(holding: view) {
            return !web.protectsInput(chord)
        }
        return true
    }

    func recordMenuKeyPress(_ event: NSEvent?) {
        guard let event, event.type == .keyDown, !event.isARepeat,
              let key = namedKey(forKeyCode: event.keyCode), bindableFunctionKeys.contains(key) else { return }
        held[event.keyCode] = .once
    }

    private func startLeaderTimer(_ interval: TimeInterval = KeyboardDispatcher.leaderTimeout) {
        cancelLeaderTimer()
        leaderTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.commandEngine.reset()
                self.leaderTimer = nil
            }
        }
    }

    private func cancelLeaderTimer() {
        leaderTimer?.invalidate()
        leaderTimer = nil
    }

    private func resetMatcher() {
        commandEngine.reset()
        cancelLeaderTimer()
        heldRepeatKeyCode = nil
    }

    /// After a fire, an open repeat window waits for the tail's release instead of timing out.
    private func holdRepeatWindowOrCancel(for keyCode: UInt16) {
        cancelLeaderTimer()
        heldRepeatKeyCode = commandEngine.isRepeating ? keyCode : nil
    }

    /// Releasing the held tail starts the repeat timeout, unless a key pressed meanwhile already closed the
    /// window (a new leader keeps its own, longer timeout).
    private func releaseRepeatTail(_ keyCode: UInt16) {
        guard keyCode == heldRepeatKeyCode else { return }
        heldRepeatKeyCode = nil
        if commandEngine.isRepeating { startLeaderTimer(Self.repeatTimeout) }
    }

    private struct Target: Equatable {
        let window: ObjectIdentifier
        let session: UUID?
        let surface: ObjectIdentifier?

        @MainActor init(_ window: NSWindow, actions: AppActions) {
            self.window = ObjectIdentifier(window)
            session = window is QuickTerminalPanel ? nil : actions.store?.selectedSessionID
            surface = window is QuickTerminalPanel ? window.firstResponder.map(ObjectIdentifier.init) : nil
        }
    }

    private enum Hold {
        case once, tail, tab
        case repeating(Chord, Target)
    }

    private var navigating = false

    private func cancelHolds() {
        for code in held.keys { held[code] = .once }
    }

    func handleKeyEvent(_ event: NSEvent, in window: NSWindow?) -> Bool {
        let code = event.keyCode
        if event.type == .flagsChanged {
            let mods = event.modifierFlags.intersection([.command, .option, .shift, .control])
            for (key, hold) in held {
                if case .repeating(let chord, _) = hold, chord.eventModifiers != mods { held[key] = .once }
                if case .tab = hold, !mods.contains(.control) { held[key] = .once }
            }
            switcher.handleFlagsChanged(event)
            return false
        }
        if event.type == .keyUp {
            releaseRepeatTail(code)
            return held.removeValue(forKey: code) != nil
        }
        guard event.type == .keyDown else { return false }
        if event.isARepeat, let hold = held[code] {
            held[code] = .once
            guard let window, window.attachedSheet == nil else { return true }
            switch hold {
            case .once: break
            case .tab:
                if switcher.isActive, switcher.handleKeyDown(event), switcher.isActive { held[code] = .tab }
            case .tail:
                if heldRepeatKeyCode == code, commandEngine.isRepeating,
                   let chord = event.menuChord, commandEngine.isRepeatTail(chord) {
                    _ = route(event, in: window, matcher: true)
                }
            case .repeating(let chord, let target):
                if event.menuChord == chord, target == Target(window, actions: actions) {
                    _ = route(event, in: window, matcher: false)
                    if held[code] == nil { held[code] = .once }
                }
            }
            return true
        }
        if !event.isARepeat {
            held[code] = nil
            DisabledMenuChord.forget(code)
            releaseRepeatTail(code)
        }
        guard let window, window.attachedSheet == nil, !window.isSheet else { return false }
        if !event.isARepeat {
            if switcher.handleKeyDown(event) {
                held[code] = switcher.isActive ? .tab : .once
                return true
            }
            if panes.handleKeyDown(event) {
                held[code] = .once
                return true
            }
        }
        return route(event, in: window, matcher: !event.isARepeat)
    }

    private func route(_ event: NSEvent, in window: NSWindow, matcher: Bool) -> Bool {
        let responder = window.firstResponder
        let surface = responder as? GhosttySurfaceView
        let code = event.keyCode
        guard !GhosttySurfaceView.editsText(responder), surface?.hasMarkedText() != true,
              surface?.askBlocksFocus != true else {
            resetMatcher()
            return false
        }
        let registered = WindowRegistry.shared.contains(window)
        let local = surface != nil || registered
        if !local { resetMatcher() }
        if code == 53 {
            let armed = commandEngine.isArmed
            resetMatcher()
            if armed { held[code] = .once }
            return armed
        }
        guard let chord = event.menuChord else { return false }
        let view = responder as? NSView
        if surface == nil, let view, let web = Self.webView(holding: view), web.protectsInput(chord) {
            resetMatcher()
            return false
        }
        if local, matcher, match(chord, code: code, window: window, surface: surface) { return true }
        guard let action = primary[chord] else { return false }
        switch action {
        case .undoClose:
            guard !UndoCloseShortcut.yieldsChord(to: responder) else { return false }
        case .toggleFullscreen:
            guard local else { return false }
        default:
            guard local, surface != nil || responder === window || responder == nil ||
                view.map(Self.ownsFocus) == true else { return false }
            guard !menu.isNative(chord, action: action) else { return false }
        }
        held[code] = .once
        if event.isARepeat && !action.allowsRepeat { return true }
        let before = actions.library.activeWindowID
        navigating = action.allowsRepeat
        defer { navigating = false }
        switch actions.perform(action, in: window, source: .primary(chord)) {
        case .yielded:
            held[code] = nil
            return false
        case .consumed:
            return true
        case .dispatched:
            if action.allowsRepeat, held[code] != nil {
                let destination = actions.library.activeWindowID != before ? NSApp.keyWindow ?? window : window
                held[code] = .repeating(chord, Target(destination, actions: actions))
            }
            return true
        }
    }

    private func match(_ chord: Chord, code: UInt16, window: NSWindow, surface: GhosttySurfaceView?) -> Bool {
        switch commandEngine.advance(chord) {
        case .fired(let command):
            holdRepeatWindowOrCancel(for: code)
            held[code] = heldRepeatKeyCode == code ? .tail : .once
            if let surface {
                runner.runFromKeybind(command, focusedSurface: surface)
            } else {
                runner.runNoSurface(command)
            }
        case .firedBuiltin(let action):
            holdRepeatWindowOrCancel(for: code)
            held[code] = heldRepeatKeyCode == code ? .tail : .once
            actions.perform(action, in: window)
        case .armed:
            held[code] = .once
            startLeaderTimer()
        case .unmatched:
            cancelLeaderTimer()
            return false
        }
        return true
    }
}

private extension Chord {
    var eventModifiers: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if mods.contains(.command) { flags.insert(.command) }
        if mods.contains(.control) { flags.insert(.control) }
        if mods.contains(.option) { flags.insert(.option) }
        if mods.contains(.shift) { flags.insert(.shift) }
        return flags
    }
}
