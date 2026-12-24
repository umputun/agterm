import agtermCore
import AppKit

/// App-wide Ctrl-1 / Ctrl-2 focus the active session's left (primary) / right (split) pane directly, a
/// faster alias for the ⌘⌥←/→ menu nav. Caught by an `NSEvent` local monitor rather than a SwiftUI shortcut
/// so it isn't a duplicate menu item, like the Ctrl-Tab switcher. Always consumed (reserved app shortcuts),
/// so they never leak to the shell — on a non-split session `focusPane` no-ops instead of printing "1".
@MainActor
final class PaneShortcuts {
    private let actions: AppActions

    private static let oneKey: UInt16 = 18
    private static let twoKey: UInt16 = 19

    init(actions: AppActions) {
        self.actions = actions
    }

    func handleKeyDown(_ event: NSEvent) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard mods == .control else { return false }
        switch event.keyCode {
        case Self.oneKey: actions.focusPane(.main); return true
        case Self.twoKey: actions.focusPane(.split); return true
        default: return false
        }
    }
}
