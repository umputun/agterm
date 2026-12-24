import Foundation

/// Per-window outline state survives sidebar remounts. Only explicit toggles change the saved folds.
struct SidebarExpansion {
    var workspaces = Set<UUID>()
    var parents = Set<UUID>()
    var needsUpdate = true
}

extension AppStore {
    /// Reconcile tree membership once after a batch of edits. Reading the sets never triggers a reveal.
    private func reconcileExpansion() {
        guard expansion.needsUpdate else { return }
        expansion.needsUpdate = false
        let named = namedWorkspaces
        expansion.workspaces.formIntersection(named.map(\.id))
        expansion.workspaces.formUnion(named.filter(\.isExpanded).map(\.id))
        let sessions = workspaces.flatMap(\.sessions)
        expansion.parents.formIntersection(sessions.map(\.id))
        expansion.parents.formUnion(sessions.filter(\.isExpanded).map(\.id))
    }

    /// Zoom when entering single-workspace focus or rebuilding the outline. A later fold wins.
    func expandSoleFocusedWorkspace() {
        guard showsOrdinaryTree, let id = soleFocusedWorkspaceID else { return }
        expansion.workspaces.insert(id)
    }

    public func workspaceIDsForSidebarRebuild() -> Set<UUID> {
        expandSoleFocusedWorkspace()
        return sidebarExpandedWorkspaceIDs
    }

    public var sidebarExpandedWorkspaceIDs: Set<UUID> {
        reconcileExpansion()
        return expansion.workspaces
    }

    public var sidebarExpandedParentIDs: Set<UUID> {
        reconcileExpansion()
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
        reconcileExpansion()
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
