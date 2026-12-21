import AppKit
import agtermCore

extension WorkspaceSidebar.Coordinator {
    /// flaggedLayout is the flagged view's layout while the sidebar shows it, `.tree` for a projection, nil in the ordinary
    /// tree. a change to this value, not to the global setting, re-shapes the outline: the setting is dormant elsewhere.
    var flaggedLayout: FlaggedViewLayout? {
        if store.activeProjection != nil { return .tree }
        return store.sidebarMode == .flagged ? GhosttyApp.shared.flaggedViewLayout : nil
    }

    /// ViewKey is what the outline shows; a change to it is a switch, which rebuilds and reveals the selection again.
    struct ViewKey: Equatable {
        var mode: SidebarMode = .tree
        var layout: FlaggedViewLayout?
        var projection: String?
    }

    var viewKey: ViewKey { ViewKey(mode: store.sidebarMode, layout: flaggedLayout, projection: store.activeProjection) }

    /// rowFilter answers which sessions have a row: not snoozed, and the shown projection's rows, else the flagged
    /// sessions in Flagged, else all. Build it once per pass: a projection's rows are derived.
    func rowFilter() -> (Session) -> Bool {
        let hidden = store.snoozeHiddenIDs()
        let projected = store.projectedSessionIDs
        let flaggedOnly = store.sidebarMode == .flagged
        return { session in
            guard !hidden.contains(session.id) else { return false }
            if let projected { return projected.contains(session.id) }
            return !flaggedOnly || session.flagged
        }
    }

    var rendersWorkspaceRows: Bool {
        store.rendersWorkspaceRows(flaggedLayout: GhosttyApp.shared.flaggedViewLayout)
    }

    /// The workspace rows and their session rows, in display order, the root first. The flagged tree reads ALL
    /// workspaces, not `visibleWorkspaces`: it ignores the focus filter, and a group none of whose sessions shows has no row.
    var workspaceProjection: [(workspace: Workspace, sessions: [Session])] {
        let shows = rowFilter()
        guard !store.showsOrdinaryTree else {
            return store.visibleWorkspaces.map { workspace in (workspace, workspace.sessions.filter(shows)) }
        }
        return store.displayWorkspaces.compactMap { workspace in
            let rows = workspace.sessions.filter(shows)
            return rows.isEmpty ? nil : (workspace, rows)
        }
    }

    /// flatFlaggedSessions are the flat and plain flagged lists' rows; `orderedFlaggedSessions` stays whole because it is
    /// what gets saved.
    var flatFlaggedSessions: [Session] {
        let hidden = store.snoozeHiddenIDs()
        return store.orderedFlaggedSessions.filter { !hidden.contains($0.id) }
    }

    /// displayedUnseen is the unseen count a workspace row shows: its RENDERED children's, less those a snooze holds. A flagged-tree
    /// header would otherwise report notifications from rows the view leaves out.
    func displayedUnseen(for workspace: Workspace, shows: (Session) -> Bool) -> Int {
        guard flaggedLayout == .tree else { return store.countedUnseen(workspace.sessions) }
        return store.countedUnseen(workspace.sessions.filter(shows))
    }
}
