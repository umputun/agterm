import Foundation

/// CompanionMoveRefusal is why a session did not move under another parent; `message` is the text every caller shows.
public enum CompanionMoveRefusal: Error, Equatable, Sendable {
    case noSuchSession
    case ownParent
    case parentIsCompanion
    case otherHost

    public var message: String {
        switch self {
        case .noSuchSession: "no such session"
        case .ownParent: "a session cannot move under itself"
        case .parentIsCompanion: "the new parent must be a top-level session"
        case .otherHost: "a companion moves only under a session from the same host"
        }
    }
}

extension AppStore {
    /// canMoveCompanion answers whether `moveCompanion` accepts this parent, without moving; the sidebar asks it so a
    /// drop indicator or a Move Under entry never offers a parent the move refuses.
    public func canMoveCompanion(_ id: UUID, under parentID: UUID) -> Result<Void, CompanionMoveRefusal> {
        guard let row = session(withID: id), let parent = session(withID: parentID) else { return .failure(.noSuchSession) }
        guard parent.parentID == nil else { return .failure(.parentIsCompanion) }
        guard id != parentID else { return .failure(.ownParent) }
        guard isRemoteWindow || sharesHost(row, parent) else { return .failure(.otherHost) }
        return .success(())
    }

    /// moveCompanion moves a session under another top-level session of this store, any workspace, keeping the same
    /// `Session` objects so their surfaces survive. A top-level session brings its companions, as Convert to Companion
    /// does. `index` is the slot among the new parent's companions counted without the moved rows; nil or past the
    /// end appends. Moving a companion under its own parent reorders it.
    @discardableResult
    public func moveCompanion(_ id: UUID, under parentID: UUID, at index: Int? = nil) -> Result<Void, CompanionMoveRefusal> {
        if case .failure(let refusal) = canMoveCompanion(id, under: parentID) { return .failure(refusal) }
        guard let source = location(ofSession: id) else { return .failure(.noSuchSession) }
        let before = workspaces.map { $0.sessions.map(\.id) }
        let held = snoozeHeldIDs()
        let sourceRows = workspaces[source.workspaceIndex].sessions
        let previousParent = sourceRows[source.sessionIndex].parentID
        let blockEnd = previousParent == nil ? Self.groupEnd(from: source.sessionIndex, in: sourceRows) : source.sessionIndex + 1
        let block = Array(sourceRows[source.sessionIndex..<blockEnd])
        workspaces[source.workspaceIndex].sessions.removeSubrange(source.sessionIndex..<blockEnd)
        guard let target = location(ofSession: parentID) else {
            workspaces[source.workspaceIndex].sessions.insert(contentsOf: block, at: source.sessionIndex)
            return .failure(.noSuchSession)
        }
        let sessions = workspaces[target.workspaceIndex].sessions
        let end = Self.groupEnd(from: target.sessionIndex, in: sessions)
        let companions = end - target.sessionIndex - 1
        let destination = target.sessionIndex + 1 + min(max(0, index ?? companions), companions)
        for member in block where member.parentID != parentID {
            // a hold kept it visible where it was; under its new parent it is judged afresh
            if snoozeHeldSessionID == member.id { snoozeHeldSessionID = nil }
            // a companion with no snooze of its own leaves its old parent's episode behind
            if activeSnooze(member) == nil { member.snoozeShowing = false }
            member.parentID = parentID
        }
        workspaces[target.workspaceIndex].sessions.insert(contentsOf: block, at: destination)
        if let selected = selectedSessionID, block.contains(where: { $0.id == selected }) { disableFocusIfSelectionOutsideSet(selected) }
        pruneSidebarSelection()
        if let selected = selectedSessionID, block.contains(where: { $0.id == selected }) {
            repairSnoozeHiddenSelection()
        } else {
            holdSnoozeHiddenSelection()
        }
        applyNewSnoozeHolds(since: held)
        guard previousParent != parentID || before != workspaces.map({ $0.sessions.map(\.id) }) else { return .success(()) }
        scheduleTreeChanged()
        save()
        return .success(())
    }

    /// nestSlots answers each session's companion slot for moving `ids` under a parent one at a time, landing them in
    /// `ids` order ahead of its other companions: each slot skips the groups moved before it, a companion counting one.
    public func nestSlots(_ ids: [UUID]) -> [Int] {
        var slot = 0
        return ids.map { id in
            defer { slot += 1 + companions(of: id).count }
            return slot
        }
    }

    /// moveCompanions makes `ids`, each top-level one with its companions, the first companions of `parentID` in `ids`
    /// order. It moves nothing unless `canMoveCompanion` accepts every one.
    @discardableResult
    public func moveCompanions(_ ids: [UUID], under parentID: UUID) -> Result<Void, CompanionMoveRefusal> {
        for id in ids {
            if case .failure(let refusal) = canMoveCompanion(id, under: parentID) { return .failure(refusal) }
        }
        for (id, slot) in zip(ids, nestSlots(ids)) {
            if case .failure(let refusal) = moveCompanion(id, under: parentID, at: slot) { return .failure(refusal) }
        }
        return .success(())
    }

    // a row attached from another host shares a group only with rows from the same origin, a local row only with local ones
    private func sharesHost(_ row: Session, _ parent: Session) -> Bool {
        switch (AttachedOrigin(row), AttachedOrigin(parent)) {
        case (nil, nil): row.remoteHost == nil && parent.remoteHost == nil
        case let (lhs?, rhs?): lhs.shares(rhs)
        default: false
        }
    }

    /// moveSession moves a session, keeping the same `Session` so its surfaces survive. A parent carries its
    /// companions; a companion moves only among its siblings and any other destination returns false unchanged.
    /// `index` counts the target with the moved session alone removed, the slot callers compute for one row;
    /// a parent's block lands where that single row would. nil appends.
    @discardableResult
    public func moveSession(_ sessionID: UUID, toWorkspace targetID: UUID, at index: Int? = nil) -> Bool {
        guard let source = location(ofSession: sessionID),
              let targetIndex = workspaces.firstIndex(where: { $0.id == targetID }) else { return false }
        let session = workspaces[source.workspaceIndex].sessions[source.sessionIndex]
        if session.parentID != nil {
            guard targetIndex == source.workspaceIndex else { return false }
            return moveCompanions([sessionID], to: index)
        }
        let block = groupIDs(at: source)
        let anchor = insertionAnchor(movingIDs: [sessionID], blockIDs: Set(block), workspace: targetIndex, index: index)
        relocate(block, toWorkspace: targetIndex, before: anchor)
        return true
    }

    /// moveSessions moves the selection in tree order and returns how many sessions moved. A selected parent
    /// carries its companions. Siblings selected without their parent reorder among themselves; any other
    /// companion in a batch stays put. With nil `index`, groups already in the target stay; an explicit
    /// `index` counts the target with every selected session removed.
    @discardableResult
    public func moveSessions(_ sessionIDs: [UUID], toWorkspace targetID: UUID, at index: Int? = nil) -> Int {
        guard let targetIndex = workspaces.firstIndex(where: { $0.id == targetID }) else { return 0 }
        let selected = orderedSessionIDs(matching: Set(sessionIDs))
        if selected.count == 1, let id = selected.first {
            return moveSession(id, toWorkspace: targetID, at: index) ? 1 + companions(of: id).count : 0
        }
        var parents = selected.filter { session(withID: $0)?.parentID == nil }
        if parents.isEmpty, workspace(forSession: selected.first ?? UUID())?.id == targetID {
            return moveCompanions(selected, to: index) ? selected.count : 0
        }
        if index == nil {
            parents = parents.filter { workspace(forSession: $0)?.id != targetID }
        }
        guard !parents.isEmpty else { return 0 }
        let block = parents.flatMap { id in location(ofSession: id).map(groupIDs(at:)) ?? [] }
        let anchor = insertionAnchor(movingIDs: Set(selected), blockIDs: Set(block), workspace: targetIndex, index: index)
        relocate(block, toWorkspace: targetIndex, before: anchor)
        return block.count
    }

    /// reorderSession steps a session `up`/`down`/`top`/`bottom`: a companion among its siblings, any other
    /// session among its workspace's top-level groups, stepping over a whole group. No write at an end.
    public func reorderSession(_ id: UUID, _ direction: ReorderDirection) {
        guard let location = location(ofSession: id) else { return }
        let sessions = workspaces[location.workspaceIndex].sessions
        let workspaceID = workspaces[location.workspaceIndex].id
        if let parentID = sessions[location.sessionIndex].parentID,
           let parent = sessions.firstIndex(where: { $0.id == parentID }) {
            let siblings = Self.groupEnd(from: parent, in: sessions) - parent - 1
            guard let dest = direction.destinationIndex(from: location.sessionIndex - parent - 1, count: siblings) else { return }
            moveSession(id, toWorkspace: workspaceID, at: parent + 1 + dest)
            return
        }
        let units = sessions.indices.filter { sessions[$0].parentID == nil }
        guard let unit = units.firstIndex(of: location.sessionIndex),
              let dest = direction.destinationIndex(from: unit, count: units.count) else { return }
        let remaining = units.filter { $0 != location.sessionIndex }
        let flat = dest < remaining.count ? remaining[dest] - (remaining[dest] > location.sessionIndex ? 1 : 0) : sessions.count - 1
        moveSession(id, toWorkspace: workspaceID, at: flat)
    }

    private func groupIDs(at location: (workspaceIndex: Int, sessionIndex: Int)) -> [UUID] {
        let sessions = workspaces[location.workspaceIndex].sessions
        return sessions[location.sessionIndex..<Self.groupEnd(from: location.sessionIndex, in: sessions)].map(\.id)
    }

    // the first remaining top-level session from `index` on that is not in the moving block, nil for the end
    private func insertionAnchor(movingIDs: Set<UUID>, blockIDs: Set<UUID>, workspace targetIndex: Int, index: Int?) -> UUID? {
        guard let index else { return nil }
        let remaining = workspaces[targetIndex].sessions.filter { !movingIDs.contains($0.id) }
        let start = max(0, min(index, remaining.count))
        return remaining[start...].first { !blockIDs.contains($0.id) && $0.parentID == nil }?.id
    }

    func relocate(_ block: [UUID], toWorkspace targetIndex: Int, before anchor: UUID?, parentChanged: Bool = false) {
        let before = workspaces.map { $0.sessions.map(\.id) }
        var moving: [Session] = []
        for id in block {
            guard let location = location(ofSession: id) else { continue }
            moving.append(workspaces[location.workspaceIndex].sessions.remove(at: location.sessionIndex))
        }
        let sessions = workspaces[targetIndex].sessions
        let destination = anchor.flatMap { id in sessions.firstIndex { $0.id == id } } ?? sessions.count
        workspaces[targetIndex].sessions.insert(contentsOf: moving, at: destination)
        if let selectedSessionID, block.contains(selectedSessionID) { disableFocusIfSelectionOutsideSet(selectedSessionID) }
        pruneSidebarSelection()
        if parentChanged || before != workspaces.map({ $0.sessions.map(\.id) }) { scheduleTreeChanged() }
        save()
    }

    /// canMoveSessions answers whether `moveSessions` accepts this destination, without moving; the sidebar
    /// asks it so a drop indicator or a Move to entry never offers a destination the move refuses.
    public func canMoveSessions(_ sessionIDs: [UUID], toWorkspace targetID: UUID, at index: Int? = nil) -> Bool {
        guard workspaces.contains(where: { $0.id == targetID }) else { return false }
        let selected = orderedSessionIDs(matching: Set(sessionIDs))
        if selected.count == 1, let id = selected.first, session(withID: id)?.parentID == nil { return true }
        var parents = selected.filter { session(withID: $0)?.parentID == nil }
        if parents.isEmpty {
            guard workspace(forSession: selected.first ?? UUID())?.id == targetID else { return false }
            return companionDestination(selected, index: index) != nil
        }
        if index == nil {
            parents = parents.filter { workspace(forSession: $0)?.id != targetID }
        }
        return !parents.isEmpty
    }

    // `index` counts the workspace with the moving siblings removed and must fall inside their group: from
    // right after the parent to its end. nil appends to the group. false, with nothing changed, otherwise.
    private func moveCompanions(_ ids: [UUID], to index: Int?) -> Bool {
        guard let (workspaceIndex, remaining, destination) = companionDestination(ids, index: index) else { return false }
        let moving = Set(ids)
        let sessions = workspaces[workspaceIndex].sessions
        let block = sessions.filter { moving.contains($0.id) }
        workspaces[workspaceIndex].sessions = Array(remaining[..<destination]) + block + Array(remaining[destination...])
        pruneSidebarSelection()
        if sessions.map(\.id) != workspaces[workspaceIndex].sessions.map(\.id) { scheduleTreeChanged() }
        save()
        return true
    }

    private func companionDestination(_ ids: [UUID], index: Int?) -> (workspace: Int, remaining: [Session], destination: Int)? {
        guard let first = ids.first.flatMap(location(ofSession:)),
              let parentID = workspaces[first.workspaceIndex].sessions[first.sessionIndex].parentID else { return nil }
        let sessions = workspaces[first.workspaceIndex].sessions
        guard ids.allSatisfy({ id in sessions.contains { $0.id == id && $0.parentID == parentID } }) else { return nil }
        let moving = Set(ids)
        let remaining = sessions.filter { !moving.contains($0.id) }
        guard let parent = remaining.firstIndex(where: { $0.id == parentID }) else { return nil }
        let end = Self.groupEnd(from: parent, in: remaining)
        let destination = index ?? end
        guard destination > parent, destination <= end else { return nil }
        return (first.workspaceIndex, remaining, destination)
    }
}
