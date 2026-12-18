import agtermCore
import Foundation

/// SessionList is what screen 2 lists for one catalog: the sessions that need the user, then each workspace's tree.
struct SessionList: Equatable {
    struct Row: Identifiable, Equatable {
        let id: UUID
        let name: String
        let context: String?
        let status: CatalogStatus?
        let tint: SidebarTint?
        let flagged: Bool
        let page: Bool
        /// split is the divider direction of a session that has a split, hidden or shown.
        let split: SplitAxis?
        /// depth is 1 for a companion listed under its parent.
        var depth: Int
        let ended: Bool
        /// question is the agent question the host holds for the list, answered from the row without opening the pane.
        var question: CatalogQuestion?
        /// window is the Mac window whose catalog lists the session, nil for agterm-server.
        var window: UUID?
        /// parentName is shown before the name on a row listed apart from its parent: needs-you and the flagged list.
        var parentName: String?
        /// companionOf is the parent's name for a companion, wherever the parent sits.
        var companionOf: String?
        /// windowName names that window on a needs-you row of a Mac with more than one window.
        var windowName: String?
        /// workspaceName names the session's workspace on a needs-you row, nil for a top-level session.
        var workspaceName: String?
        /// stale is a row from a catalog being reached again: shown, but not acted on.
        var stale = false
        /// statusSince is when the host says the status took its value; nil is unknown or unchanged since it started.
        var statusSince: Date?

        /// changed is whether the status took its value at or after `cutoff`; an unknown time is not recent.
        func changed(since cutoff: Date) -> Bool { statusSince.map { $0 >= cutoff } ?? false }

        func isBusyOrChanged(since cutoff: Date) -> Bool { (status.map { $0.state != .idle } ?? false) || changed(since: cutoff) }

        /// matches is whether the name or context line holds `query`, ignoring case and diacritics.
        func matches(_ query: String) -> Bool {
            name.localizedStandardContains(query) || context?.localizedStandardContains(query) == true
        }
    }

    struct Workspace: Identifiable, Equatable {
        let id: UUID
        let name: String
        let tint: SidebarTint?
        /// root is the origin's root container, listed without a header.
        let root: Bool
        let rows: [Row]
    }

    struct Narrowing {
        let cutoff: Date?
        var flagged = false
        let query: String

        func keeps(_ row: Row) -> Bool {
            if flagged, !row.flagged { return false }
            if let cutoff, !row.isBusyOrChanged(since: cutoff) { return false }
            return query.isEmpty || row.matches(query)
        }
    }

    let needsYou: [Row]
    let workspaces: [Workspace]

    /// build lists `snapshot`: needs-you holds the blocked sessions and those holding a question, in sidebar order; a
    /// completed session waits for nothing, so it shows only in its workspace. The tree puts every companion right under
    /// its parent, and a companion whose parent is not in its workspace at the top.
    static func build(_ snapshot: CatalogSnapshot, window: UUID? = nil) -> SessionList {
        let ordered = sidebarOrder(snapshot)
        let sessions = ordered.flatMap(\.sessions)
        let names = Dictionary(sessions.map { ($0.id, $0.fields.name) }, uniquingKeysWith: { first, _ in first })
        let workspaces = ordered.map { workspace in
            Workspace(id: workspace.id, name: workspace.name, tint: CatalogTint.sidebarTint(workspace.tint, on: workspace.tintOn), root: workspace.root == true,
                      rows: tree(workspace.sessions, names: names, window: window))
        }
        let needsYou = ordered.flatMap { workspace in
            workspace.sessions.filter(waits).map { session in
                var listed = row(session, depth: 0, window: window)
                listed.parentName = session.fields.parent.flatMap { names[$0] }
                listed.workspaceName = workspace.root == true || workspace.name.isEmpty ? nil : workspace.name
                return listed
            }
        }
        return SessionList(needsYou: needsYou, workspaces: workspaces)
    }

    /// narrowed keeps the rows `narrowing` accepts and drops emptied workspaces; needs-you stays whole. Search and the
    /// time filter keep a kept companion's parent for context, while flagged rows stand alone as `parent › child`, as on the Mac.
    func narrowed(by narrowing: Narrowing) -> SessionList {
        let kept = workspaces.compactMap { workspace -> Workspace? in
            var rows: [Row] = []
            var parent: Row?
            for var row in workspace.rows {
                if narrowing.flagged {
                    row.depth = 0
                    row.parentName = row.companionOf
                }
                if row.depth == 0 {
                    parent = row
                    if narrowing.keeps(row) { rows.append(row) }
                    continue
                }
                guard narrowing.keeps(row) else { continue }
                if let shown = parent, rows.last?.id != shown.id, !rows.contains(where: { $0.id == shown.id }) { rows.append(shown) }
                rows.append(row)
            }
            guard !rows.isEmpty else { return nil }
            return Workspace(id: workspace.id, name: workspace.name, tint: workspace.tint, root: workspace.root, rows: rows)
        }
        return SessionList(needsYou: needsYou, workspaces: kept)
    }

    /// worst is the most urgent status in `snapshot`, the first in sidebar order among equals, nil when no session shows one.
    static func worst(_ snapshot: CatalogSnapshot) -> CatalogStatus? {
        sidebarOrder(snapshot).flatMap(\.sessions).compactMap(\.fields.status).filter { $0.state != .idle }
            .min { $0.state.attentionRank < $1.state.attentionRank }
    }

    private static func sidebarOrder(_ snapshot: CatalogSnapshot) -> [CatalogWorkspace] {
        snapshot.workspaces.filter { $0.root == true } + snapshot.workspaces.filter { $0.root != true }
    }

    /// waits is whether a live session waits on the user, blocked or holding a question; an ended one keeps its last
    /// status but can no longer be answered.
    private static func waits(_ session: CatalogSession) -> Bool {
        guard session.fields.lifecycle == .live else { return false }
        return session.fields.question != nil || session.fields.status?.state == .blocked
    }

    private static func tree(_ sessions: [CatalogSession], names: [UUID: String], window: UUID?) -> [Row] {
        let ids = Set(sessions.map(\.id))
        let children = Dictionary(grouping: sessions.filter { $0.fields.parent.map(ids.contains) == true }) { $0.fields.parent }
        var rows: [Row] = []
        var listed: Set<UUID> = []
        func add(_ session: CatalogSession, depth: Int) {
            guard listed.insert(session.id).inserted else { return }
            var listed = row(session, depth: min(depth, 1), window: window)
            listed.companionOf = session.fields.parent.flatMap { names[$0] }
            rows.append(listed)
            for child in children[session.id] ?? [] { add(child, depth: depth + 1) }
        }
        for session in sessions where session.fields.parent.map(ids.contains) != true { add(session, depth: 0) }
        // a parent cycle leaves sessions no top-level row reaches
        for session in sessions { add(session, depth: 0) }
        return rows
    }

    /// row is `session` as a top-level row of the catalog of `window`.
    static func row(_ session: CatalogSession, window: UUID?) -> Row {
        row(session, depth: 0, window: window)
    }

    private static func row(_ session: CatalogSession, depth: Int, window: UUID?) -> Row {
        let fields = session.fields
        return Row(id: fields.id, name: fields.name, context: nonEmpty(fields.context), status: fields.status,
                   tint: CatalogTint.sidebarTint(fields.tint, on: fields.tintOn), flagged: fields.flagged == true, page: fields.page != nil,
                   split: fields.axis.flatMap(SplitAxis.init(rawValue:)), depth: depth,
                   ended: fields.lifecycle == .ended,
                   question: fields.lifecycle == .live ? fields.question : nil, window: window,
                   statusSince: fields.statusSince.map(Date.init(timeIntervalSince1970:)))
    }

    private static func nonEmpty(_ text: String?) -> String? {
        guard let text, !text.isEmpty else { return nil }
        return text
    }
}
