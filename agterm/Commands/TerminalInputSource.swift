import AppKit
import agtermCore
import Carbon

/// A keyboard input source macOS can select, as the Settings picker lists it.
struct KeyboardInputSource: Equatable {
    let id: String
    let name: String
}

/// TerminalInputSource selects the configured keyboard input source while any agterm window has the keyboard
/// and puts the earlier one back when none does. The only owner of Text Input Source selection in the app;
/// `InputSourceLock` decides, including whether a switch made in agterm is reverted, and this performs.
///
/// Selection is system-wide, so the restore is what keeps other applications on the user's own source.
/// A crash or a force quit runs no restore and leaves the current source selected.
@MainActor
final class TerminalInputSource {
    static let shared = TerminalInputSource()

    private var lock = InputSourceLock()
    private var target: String?
    private var refreshScheduled = false
    private var stopped = false
    private var observers: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    private init() {
        // activation edges too: a window can keep reporting key after agterm deactivates, so leaving the
        // app must not wait for a resign-key notification.
        observe(NotificationCenter.default, [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification,
                                             NSApplication.didBecomeActiveNotification,
                                             NSApplication.didResignActiveNotification])
        observe(DistributedNotificationCenter.default(),
                [NSNotification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String),
                 NSNotification.Name(kTISNotifyEnabledKeyboardInputSourcesChanged as String)])
    }

    /// setTarget takes the configured source id, nil for off, and the lock mode, and applies both to the
    /// current focus at once.
    func setTarget(_ id: String?, mode: InputSourceMode) {
        target = id
        lock.mode = mode
        refresh()
    }

    // re-evaluates on the next main-queue turn, so the resign/become pair of a key-window handoff between
    // two agterm windows is one evaluation and never releases and relocks.
    private func requestRefresh() {
        guard !refreshScheduled, !stopped else { return }
        refreshScheduled = true
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    /// stop restores the earlier source and ends enforcement for good, for application termination.
    func stop() {
        stopped = true
        observers.forEach { $0.center.removeObserver($0.token) }
        observers = []
        guard let current = Self.currentID(), let restore = lock.release(current: current) else { return }
        _ = Self.select(restore)
    }

    /// enabledSources lists the keyboard sources enabled in System Settings that macOS allows selecting.
    static func enabledSources() -> [KeyboardInputSource] {
        let filter = [kTISPropertyInputSourceCategory as String: kTISCategoryKeyboardInputSource as Any] as CFDictionary
        guard let list = TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource] else { return [] }
        return list.compactMap { source in
            guard flag(source, kTISPropertyInputSourceIsSelectCapable), let id = string(source, kTISPropertyInputSourceID) else {
                return nil
            }
            return KeyboardInputSource(id: id, name: string(source, kTISPropertyLocalizedName) ?? id)
        }
    }

    private func refresh() {
        refreshScheduled = false
        guard !stopped, target != nil || lock.baseline != nil, let current = Self.currentID() else { return }
        let enabled = Set(Self.enabledSources().map(\.id))
        // nil at launch: the settings model applies the saved source before the application object exists.
        // isActive also holds while the quick terminal panel is key over another app.
        let app = NSApp as NSApplication?
        let appFocused = (app?.isActive ?? false) && (app?.windows.contains(where: \.isKeyWindow) ?? false)
        guard let wanted = lock.reconcile(terminalFocused: appFocused, target: target,
                                          enabled: enabled, current: current) else { return }
        if !Self.select(wanted) { lock.selectionFailed() }
    }

    private func observe(_ center: NotificationCenter, _ names: [NSNotification.Name]) {
        for name in names {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.requestRefresh() }
            }
            observers.append((center, token))
        }
    }

    private static func currentID() -> String? {
        guard let source = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue() else { return nil }
        return string(source, kTISPropertyInputSourceID)
    }

    private static func select(_ id: String) -> Bool {
        let filter = [kTISPropertyInputSourceID as String: id] as CFDictionary
        guard let source = (TISCreateInputSourceList(filter, false)?.takeRetainedValue() as? [TISInputSource])?.first else {
            return false
        }
        return TISSelectInputSource(source) == noErr
    }

    private static func string(_ source: TISInputSource, _ key: CFString) -> String? {
        guard let value = TISGetInputSourceProperty(source, key) else { return nil }
        return Unmanaged<CFString>.fromOpaque(value).takeUnretainedValue() as String
    }

    private static func flag(_ source: TISInputSource, _ key: CFString) -> Bool {
        guard let value = TISGetInputSourceProperty(source, key) else { return false }
        return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(value).takeUnretainedValue())
    }
}
