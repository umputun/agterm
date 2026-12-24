import Foundation

/// ProjectionError is a refused sidebar projection request.
public enum ProjectionError: Error, Equatable, Sendable {
    case invalidName
    case unknownSessions([UUID])
    case unknownProjection(String)

    /// nameLimit is the longest name accepted, in characters.
    static let nameLimit = 64

    /// response runs `body` and answers ok, or the refusal it threw.
    @MainActor public static func response(_ body: () throws(ProjectionError) -> Void) -> ControlResponse {
        do {
            try body()
            return ControlResponse(ok: true)
        } catch {
            return ControlResponse(ok: false, error: error.message)
        }
    }

    /// message is the control reply's error text.
    public var message: String {
        switch self {
        case .invalidName: "projection name must be 1 to \(Self.nameLimit) characters"
        case .unknownSessions(let ids): "unknown session: \(ids.map(\.uuidString).joined(separator: ", "))"
        case .unknownProjection(let name): "unknown projection: \(name)"
        }
    }
}

// members a store no longer holds are kept and skipped at display time, so a session a remote catalog reload or an
// undoable close takes away comes back into its projection
extension AppStore {
    /// showsOrdinaryTree is whether the sidebar renders the full workspace tree.
    public var showsOrdinaryTree: Bool { sidebarMode == .tree && activeProjection == nil }

    /// projectedSessions are the shown projection's rows in tree order, nil while none is shown: its live members a snooze
    /// leaves shown, plus the parent of each such companion, so the projection keeps the tree's shape. Focus does not apply.
    var projectedSessions: [Session]? {
        guard let members = activeProjection.flatMap({ sidebarProjections[$0] }) else { return nil }
        let hidden = snoozeHiddenIDs()
        let sessions = displayWorkspaces.flatMap(\.sessions)
        let listed = sessions.filter { members.contains($0.id) && !hidden.contains($0.id) }
        let shown = Set(listed.map(\.id)).union(listed.compactMap(\.parentID))
        return sessions.filter { shown.contains($0.id) }
    }

    /// projectedSessionIDs are `projectedSessions` as a set, built once per filter pass.
    public var projectedSessionIDs: Set<UUID>? { projectedSessions.map { Set($0.map(\.id)) } }

    /// liveMembers lists a projection's members this store holds, in tree order; nil for an unknown name.
    func liveMembers(ofProjection name: String) -> [UUID]? {
        guard let members = sidebarProjections[name] else { return nil }
        return displayWorkspaces.flatMap(\.sessions).map(\.id).filter(members.contains)
    }

    /// setProjection stores `sessions`, all of this store, under `name` without showing it; returns whether it changed.
    /// replacing the shown one never moves the selection, so a script republishing on events cannot redirect typing.
    @discardableResult
    func setProjection(_ name: String, sessions: [UUID]) throws(ProjectionError) -> Bool {
        guard !name.isEmpty, name.count <= ProjectionError.nameLimit else { throw .invalidName }
        let live = Set(workspaces.flatMap(\.sessions).map(\.id))
        let unknown = sessions.filter { !live.contains($0) }
        guard unknown.isEmpty else { throw .unknownSessions(unknown) }
        let members = Set(sessions)
        guard sidebarProjections[name] != members else { return false }
        sidebarProjections[name] = members
        if activeProjection == name { pruneSidebarSelection() }
        scheduleTreeChanged()
        return true
    }

    /// showProjection makes the sidebar show `name`; showing the one already shown changes nothing.
    public func showProjection(_ name: String) throws(ProjectionError) {
        guard sidebarProjections[name] != nil else { throw .unknownProjection(name) }
        guard activeProjection != name else { return }
        if sidebarMode != .tree {
            sidebarMode = .tree
            save()
        }
        activeProjection = name
        pruneSidebarSelection()
        reselectIfSelectionHidden()
        scheduleTreeChanged()
    }

    /// deleteProjection forgets `name`; deleting the shown one returns the sidebar to the workspace tree.
    public func deleteProjection(_ name: String) throws(ProjectionError) {
        guard sidebarProjections.removeValue(forKey: name) != nil else { throw .unknownProjection(name) }
        if activeProjection == name {
            activeProjection = nil
            expandSoleFocusedWorkspace()
            pruneSidebarSelection()
            reselectIfSelectionHidden()
        }
        scheduleTreeChanged()
    }

    /// applySidebarViewMode applies one `sidebar.mode`; its toggle leaves a projection for the workspace tree.
    public func applySidebarViewMode(_ mode: ControlSidebarViewMode) {
        switch mode {
        case .tree: setSidebarMode(.tree)
        case .flagged: setSidebarMode(.flagged)
        case .toggle: setSidebarMode(showsOrdinaryTree ? .flagged : .tree)
        }
    }

    /// setProjection(_:targets:) resolves each target as a session command does, then stores the set.
    public func setProjection(_ name: String, targets: [String]) -> ControlResponse {
        let ids = workspaces.flatMap(\.sessions).map(\.id)
        var members: [UUID] = []
        for target in targets {
            let resolution = ControlResolve.resolve(target, candidates: ids, active: selectedSessionID)
            guard case .resolved(let id) = resolution else {
                return ControlResponse(ok: false, error: ControlResolve.errorMessage(noun: "session", target: target, resolution: resolution))
            }
            members.append(id)
        }
        return ProjectionError.response { () throws(ProjectionError) in try setProjection(name, sessions: members) }
    }
}
