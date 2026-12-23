import agtermCore
import AppKit

/// Menu mutations are frequent during navigation. Invalidate once and inspect the
/// effective equivalents only on the next candidate shortcut, never on typing.
@MainActor
final class MenuOwnership {
    private weak var root: NSMenu?
    private var dirty = true
    private var native = Set<String>()
    private var overridden = Set<String>()
    private var observers: [NSObjectProtocol] = []

    func start() {
        let changes = [NSMenu.didAddItemNotification, NSMenu.didChangeItemNotification,
                       NSMenu.didRemoveItemNotification, NSTextInputContext.keyboardSelectionDidChangeNotification,
                       NSApplication.didBecomeActiveNotification]
        observers = changes.map { name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.invalidate() }
            }
        }
    }

    func stop() {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
        invalidate()
    }

    func invalidate() { dirty = true }

    func isNative(_ chord: Chord, action: Action, in menu: NSMenu? = NSApp.mainMenu) -> Bool {
        if dirty || root !== menu {
            dirty = false
            root = menu
            native.removeAll(keepingCapacity: true)
            overridden.removeAll(keepingCapacity: true)
            if let menu { collect(menu) }
        }
        return native.contains(chord.displayString) || (!overridden.isEmpty && hasOverride(action))
    }

    // App Shortcuts identify an item by its displayed title. Some labels are
    // dynamic or differ from the action palette's title.
    private func hasOverride(_ action: Action) -> Bool {
        if overridden.contains(action.title) { return true }
        if let preset = action.snoozePreset { return overridden.contains(SessionSnooze.presetTitle(preset)) }
        switch action {
        case .toggleSidebar: return !overridden.isDisjoint(with: ["Show Sidebar", "Hide Sidebar"])
        case .toggleScratch: return !overridden.isDisjoint(with: ["Show Scratch", "Hide Scratch"])
        case .toggleOverlay: return !overridden.isDisjoint(with: ["Show Overlays", "Hide Overlays"])
        case .toggleFlaggedView: return overridden.contains("Show All Sessions")
        case .toggleFlag: return overridden.contains("Unflag Session")
        case .toggleWorkspaceCollapse: return overridden.contains("Expand Workspace")
        case .focusWorkspace:
            let root = ControlWorkspaceNode.rootLabel
            return !overridden.isDisjoint(with: ["Focus \(root)", "Unfocus \(root)", "Unfocus Workspace"])
        case .focusLeftPane: return overridden.contains("Focus Top Pane")
        case .focusRightPane: return overridden.contains("Focus Bottom Pane")
        case .resetFontSize: return overridden.contains("Actual Size")
        case .renameWindow: return overridden.contains("Rename Window…")
        case .sessionPalette: return overridden.contains("Go to Session")
        case .commandPalette: return overridden.contains("Command Palette")
        case .customCommandPalette: return overridden.contains("Custom Commands")
        case .showAttention: return overridden.contains("Go to Attention…")
        default: return false
        }
    }

    private func collect(_ menu: NSMenu) {
        for item in menu.items {
            if item.isHidden && !item.allowsKeyEquivalentWhenHidden { continue }
            if let submenu = item.submenu { collect(submenu) }
            guard !item.keyEquivalent.isEmpty else { continue }
            let own = item.action == nil || item.action == NSSelectorFromString("menuAction:")
            if own && item.userKeyEquivalent.isEmpty { continue }
            if own { overridden.insert(item.title) }
            native.insert(ControlServer.chordSyntax(for: item))
        }
    }
}
