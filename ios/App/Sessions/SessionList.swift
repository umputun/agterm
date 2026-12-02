import agtermCore
import Foundation

/// SessionList is what screen 2 lists for one catalog: the sessions that need the user, then each workspace's tree.
struct SessionList: Equatable {
    struct Row: Identifiable, Equatable {
        let id: UUID
        let name: String
        let context: String?
        let status: CatalogStatus?
        let tint: String?
        /// depth is 1 for a companion listed under its parent.
        let depth: Int
        let ended: Bool
    }

    struct Workspace: Identifiable, Equatable {
        let id: UUID
        let name: String
        let tint: String?
        /// root is the origin's root container, listed without a header.
        let root: Bool
        let rows: [Row]
    }

    let needsYou: [Row]
    let workspaces: [Workspace]

    /// build lists `snapshot`: needs-you holds blocked sessions before completed ones, each in catalog order; the tree
    /// puts every companion right under its parent, and a companion whose parent is not in its workspace at the top.
    static func build(_ snapshot: CatalogSnapshot) -> SessionList {
        let workspaces = snapshot.workspaces.map { workspace in
            Workspace(id: workspace.id, name: workspace.name, tint: nonEmpty(workspace.tint), root: workspace.root == true,
                      rows: tree(workspace.sessions))
        }
        let waiting = snapshot.workspaces.flatMap(\.sessions).filter { $0.fields.status?.state.needsAttention == true }
        let needsYou = waiting.enumerated()
            .sorted { ($0.element.fields.status?.state.attentionRank ?? 0, $0.offset) < ($1.element.fields.status?.state.attentionRank ?? 0, $1.offset) }
            .map { row($0.element, depth: 0) }
        return SessionList(needsYou: needsYou, workspaces: workspaces)
    }

    /// worst is the most urgent status in `snapshot`, nil when no session shows one.
    static func worst(_ snapshot: CatalogSnapshot) -> AgentStatus? {
        snapshot.workspaces.flatMap(\.sessions).compactMap { $0.fields.status?.state }.filter { $0 != .idle }
            .min { $0.attentionRank < $1.attentionRank }
    }

    private static func tree(_ sessions: [CatalogSession]) -> [Row] {
        let ids = Set(sessions.map(\.id))
        let children = Dictionary(grouping: sessions.filter { $0.fields.parent.map(ids.contains) == true }) { $0.fields.parent }
        var rows: [Row] = []
        var listed: Set<UUID> = []
        func add(_ session: CatalogSession, depth: Int) {
            guard listed.insert(session.id).inserted else { return }
            rows.append(row(session, depth: min(depth, 1)))
            for child in children[session.id] ?? [] { add(child, depth: depth + 1) }
        }
        for session in sessions where session.fields.parent.map(ids.contains) != true { add(session, depth: 0) }
        // a parent cycle leaves sessions no top-level row reaches
        for session in sessions { add(session, depth: 0) }
        return rows
    }

    private static func row(_ session: CatalogSession, depth: Int) -> Row {
        let fields = session.fields
        return Row(id: fields.id, name: fields.name, context: nonEmpty(fields.context), status: fields.status,
                   tint: nonEmpty(fields.tint), depth: depth, ended: fields.lifecycle == .ended)
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
