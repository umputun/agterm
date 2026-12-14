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

    /// candidates narrows `sessions` to this scope, each window's top-level sessions before its workspace sessions.
    /// The listing carries no status timestamps, so sessions of one status keep that order rather than the local
    /// palette's newest-first.
    public func candidates(from sessions: [ControlRemoteSession]) -> [ControlRemoteSession] {
        let ordered = Self.sidebarOrder(sessions)
        guard self == .attention else { return ordered }
        return ordered.enumerated()
            .compactMap { index, session -> (rank: Int, index: Int, session: ControlRemoteSession)? in
                guard let status = session.status.flatMap(AgentStatus.init(rawValue:)), status != .idle else { return nil }
                return (status.attentionRank, index, session)
            }
            .sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }
            .map(\.session)
    }

    // pages are listed after every terminal, so a window's sessions are not contiguous
    private static func sidebarOrder(_ sessions: [ControlRemoteSession]) -> [ControlRemoteSession] {
        var topLevel = Dictionary(grouping: sessions.filter { $0.workspaceRoot == true }, by: \.windowID)
        return sessions.flatMap { session in
            (topLevel.removeValue(forKey: session.windowID) ?? []) + (session.workspaceRoot == true ? [] : [session])
        }
    }
}
