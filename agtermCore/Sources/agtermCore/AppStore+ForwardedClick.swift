import Foundation

/// ForwardedClickPane is the pane or scratch a click forwarded from the presenting Mac names, by the directory a
/// relative link clicked there is joined to.
public struct ForwardedClickPane: Equatable, Sendable {
    public let pane: CommandContext.Pane
    public let cwd: String
}

extension AppStore {
    /// forwardedClickPane resolves the pane identity a forwarded click carries to one of `sessionID`'s own panes or its
    /// scratch daemon; nil for any other identity.
    public func forwardedClickPane(_ sessionID: UUID, pane identity: UUID) -> ForwardedClickPane? {
        guard let session = session(withID: sessionID) else { return nil }
        let pane: CommandContext.Pane
        switch identity {
        case session.terminalIdentity: pane = .left
        case session.openSplitIdentity: pane = .right
        case session.scratchDaemon?.identity: pane = .scratch
        default: return nil
        }
        return ForwardedClickPane(pane: pane, cwd: session.cwd(for: pane))
    }
}
