import AppKit
import agtermCore

/// HeldQuestionKey turns the first key pressed in a pane whose agent question waits on the phone list, held here or by
/// the pane's origin Mac or server, into the handback of that question. Forwarded, an Esc would reach the agent's
/// waiting hook and decline the question before its own menu is drawn.
@MainActor
enum HeldQuestionKey {
    /// handBack returns a held question on `pane` of `session` to its agent, false when none is held there. Installed
    /// by the app.
    static var handBack: ((_ session: Session?, _ pane: UUID) -> Bool)?
}
