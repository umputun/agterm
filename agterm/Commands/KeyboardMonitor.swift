import AppKit

/// One local monitor makes shortcut precedence independent of AppKit's monitor ordering.
@MainActor
final class KeyboardMonitor {
    let switcher: SessionSwitcher
    let runner: CustomCommandRunner
    private let panes: PaneShortcuts
    private let undoClose: UndoCloseShortcut
    private var monitor: Any?
    private var focusLossObservers: [NSObjectProtocol] = []

    init(actions: AppActions, runner: CustomCommandRunner) {
        switcher = SessionSwitcher(actions: actions)
        panes = PaneShortcuts(actions: actions)
        undoClose = UndoCloseShortcut(actions: actions)
        self.runner = runner
    }

    func start() {
        guard monitor == nil else { return }
        runner.start()
        // a Control release elsewhere never gets here, and the candidates belong to the window just left.
        // deactivation counts too: a window can keep reporting key after agterm deactivates.
        focusLossObservers = [NSWindow.didResignKeyNotification, NSApplication.didResignActiveNotification].map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.switcher.cancel() }
            }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] event in
            self?.handle(event, in: NSApp.keyWindow) == true ? nil : event
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        focusLossObservers.forEach { NotificationCenter.default.removeObserver($0) }
        focusLossObservers = []
        runner.stop()
    }

    func handle(_ event: NSEvent, in keyWindow: NSWindow?) -> Bool {
        switch event.type {
        case .flagsChanged:
            switcher.handleFlagsChanged(event)
            return false
        case .keyUp:
            return runner.handleKeyEvent(event, in: keyWindow)
        case .keyDown:
            // Reserved shortcuts go first. A leader tail can itself be the undo-close chord.
            if switcher.handleKeyDown(event) || panes.handleKeyDown(event) {
                runner.recordReservedKey(event)
                return true
            }
            if runner.handleKeyEvent(event, in: keyWindow) { return true }
            guard undoClose.handleKeyDown(event, in: keyWindow) else { return false }
            runner.recordHandledFunctionKey(event)
            return true
        default:
            return false
        }
    }
}
