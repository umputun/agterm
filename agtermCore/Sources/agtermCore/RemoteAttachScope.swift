import Foundation

/// RemoteAttachScope is which of a host's attachable sessions the Attach Remote picker offers, with the copy
/// that names that choice.
public enum RemoteAttachScope: Sendable {
    case all
    /// attention offers the sessions reporting a status, in the attention palette's rank order.
    case attention

    /// action names the menu item in a failure panel or notification.
    public var action: String {
        switch self {
        case .all: return "Attach Remote"
        case .attention: return "Attach Remote Attention"
        }
    }

    public func sessionPrompt(host: String) -> String {
        switch self {
        case .all: return "Attach from \(host)"
        case .attention: return "Attention on \(host)"
        }
    }

    public func emptyMessage(host: String) -> String {
        switch self {
        case .all: return "nothing to attach on \(host)"
        case .attention: return "no attachable session on \(host) reports a status"
        }
    }

    /// candidates narrows `sessions` to this scope. The listing carries no status timestamps, so sessions of one
    /// status keep the origin's order rather than the local palette's newest-first.
    public func candidates(from sessions: [ControlRemoteSession]) -> [ControlRemoteSession] {
        guard self == .attention else { return sessions }
        return sessions.enumerated()
            .compactMap { index, session -> (rank: Int, index: Int, session: ControlRemoteSession)? in
                guard let status = session.status.flatMap(AgentStatus.init(rawValue:)), status != .idle else { return nil }
                return (status.attentionRank, index, session)
            }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
            .map(\.session)
    }
}
