import AppKit

/// HeldQuestionKey turns the first key pressed in a pane whose agent question waits on the phone list into the
/// handback of that question. Forwarded, an Esc would reach the agent's waiting hook and decline the question before
/// its own menu is drawn.
@MainActor
enum HeldQuestionKey {
    /// handBack returns a held question on `pane` to its agent, false when none is held there. Installed by the app.
    static var handBack: ((_ pane: UUID) -> Bool)?

    /// The handback key, swallowed until it is released so neither its repeats nor its release reach the program.
    private static var swallowedKeyCode: UInt16?

    static func consumes(_ event: NSEvent, in view: GhosttySurfaceView) -> Bool {
        // a fresh press of the same key proves its release went elsewhere
        if event.type == .keyDown, !event.isARepeat, event.keyCode == swallowedKeyCode { swallowedKeyCode = nil }
        if event.type == .keyUp, event.keyCode == swallowedKeyCode {
            swallowedKeyCode = nil
            return true
        }
        if event.type == .keyDown, event.isARepeat, event.keyCode == swallowedKeyCode { return true }
        // app shortcuts stay the app's
        guard event.type == .keyDown, !event.isARepeat, !event.modifierFlags.contains(.command),
              let pane = UUID(uuidString: view.paneToken), handBack?(pane) == true else { return false }
        swallowedKeyCode = event.keyCode
        return true
    }
}
