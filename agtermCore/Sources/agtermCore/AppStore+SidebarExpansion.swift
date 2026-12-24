import Foundation

/// Per-window outline state survives sidebar remounts. Only explicit toggles change the saved folds.
struct SidebarExpansion {
    var workspaces = Set<UUID>()
    var parents = Set<UUID>()
    var needsUpdate = true
    var lastFocus: UUID?
}

extension AppStore {
    /// Reconcile lazily so bulk tree edits pay for one pass, even with no sidebar mounted.
    private func updateExpansion(rebuilding: Bool = false) {
        let focus = showsOrdinaryTree ? soleFocusedWorkspaceID : nil
        if expansion.needsUpdate {
            expansion.needsUpdate = false
            let named = namedWorkspaces
            expansion.workspaces.formIntersection(named.map(\.id))
            expansion.workspaces.formUnion(named.filter(\.isExpanded).map(\.id))
            let sessions = workspaces.flatMap(\.sessions)
            expansion.parents.formIntersection(sessions.map(\.id))
            expansion.parents.formUnion(sessions.filter(\.isExpanded).map(\.id))
        }
        // Zoom on entering single-workspace focus and on outline rebuilds. A manual fold
        // between rebuilds must survive a menu query or a navigation step.
        if rebuilding || focus != expansion.lastFocus {
            expansion.lastFocus = focus
            if let focus { expansion.workspaces.insert(focus) }
        }
    }

    public func workspaceIDsForSidebarRebuild() -> Set<UUID> {
        updateExpansion(rebuilding: true)
        return expansion.workspaces
    }

    public var sidebarExpandedWorkspaceIDs: Set<UUID> {
        updateExpansion()
        return expansion.workspaces
    }

    public var sidebarExpandedParentIDs: Set<UUID> {
        updateExpansion()
        return expansion.parents
    }

    public var isCurrentWorkspaceCollapsed: Bool {
        guard let id = currentWorkspaceID, !isCurrentWorkspaceRoot else { return false }
        return !sidebarExpandedWorkspaceIDs.contains(id)
    }

    public func setWorkspaceExpanded(_ id: UUID, expanded: Bool, persist: Bool = true) {
        let index = persist ? namedWorkspaceIndex(of: id) : nil
        guard !persist || index != nil else { return }
        if expanded { expansion.workspaces.insert(id) } else { expansion.workspaces.remove(id) }
        guard let index, workspaces[index].isExpanded != expanded else { return }
        workspaces[index].isExpanded = expanded
        save()
    }

    public func setWorkspacesExpanded(_ expandedIDs: Set<UUID>) {
        expansion.workspaces = expandedIDs
        var changed = false
        for index in workspaces.indices where !workspaces[index].isRoot {
            let expanded = expandedIDs.contains(workspaces[index].id)
            if workspaces[index].isExpanded != expanded {
                workspaces[index].isExpanded = expanded
                changed = true
            }
        }
        if changed { save() }
    }

    /// Flat and plain Flagged have no folds. The flagged tree groups by workspace only.
    func foldedSessionIDs() -> Set<UUID> {
        guard rendersWorkspaceRows(flaggedLayout: flaggedLayout) else { return [] }
        updateExpansion()
        var folded = Set<UUID>()
        for workspace in workspaces {
            if !workspace.isRoot && !expansion.workspaces.contains(workspace.id) {
                folded.formUnion(workspace.sessions.map(\.id))
            } else if sidebarMode == .tree {
                for session in workspace.sessions {
                    if let parent = session.parentID, !expansion.parents.contains(parent) { folded.insert(session.id) }
                }
            }
        }
        return folded
    }
}
