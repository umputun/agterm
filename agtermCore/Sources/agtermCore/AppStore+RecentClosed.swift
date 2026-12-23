import Foundation

extension AppStore {
    @discardableResult
    public func restoreRecentClosed(_ item: RecentClosedItem, recordsHistory: Bool = true) -> Bool {
        restoreRecentClosed(item, occupiedElsewhere: [], recordsHistory: recordsHistory).restored
    }

    /// Restore `item` into this store, treating `occupiedElsewhere` as session ids another open window
    /// already holds: they are never rebuilt here, because a second object under one id makes every
    /// id-keyed lookup answer with whichever window sorts first.
    @discardableResult
    func restoreRecentClosed(_ item: RecentClosedItem, occupiedElsewhere: Set<UUID>,
                             recordsHistory: Bool = true) -> RecentClosedRestore {
        recordingVisit(recordsHistory) { restoreRecentClosedUnrecorded(item, occupiedElsewhere: occupiedElsewhere) }
    }

    private func restoreRecentClosedUnrecorded(_ item: RecentClosedItem, occupiedElsewhere: Set<UUID>) -> RecentClosedRestore {
        switch item.kind {
        case .session:
            guard let recent = item.session else { return .failed }
            if restoreOrSelectExistingRecentSession(recent) {
                return RecentClosedRestore(restored: true, complete: true)
            }
            // the routing sends the entry to the window already holding this session, so reaching here with
            // the id occupied means that lookup missed. Refuse rather than build the second object.
            guard !occupiedElsewhere.contains(recent.snapshot.id) else { return .failed }
            let index: Int
            let parentID = recent.snapshot.parentID.map(groupRoot(of:))
            if let parentID {
                // a lone companion goes under its parent wherever the parent lives now, never on its own
                guard let parent = location(ofSession: parentID) else { return .failed }
                index = parent.workspaceIndex
            } else if recent.root == true {
                // the destination's own top-level sessions, whatever window the entry came from
                guard let root = workspaces.firstIndex(where: \.isRoot) else { return .failed }
                index = root
            } else if let existing = workspaces.firstIndex(where: { $0.id == recent.workspaceID }) {
                index = existing
            } else {
                let insertAt = max(0, min(recent.workspaceIndex, namedEndIndex))
                workspaces.insert(rebuiltWorkspaceShell(id: recent.workspaceID, name: recent.workspaceName), at: insertAt)
                index = insertAt
            }
            let session = reopenedSession(from: recent.snapshot)
            session.parentID = parentID
            let insertAt = insertionIndex(for: session, near: recent.sessionIndex, in: workspaces[index].sessions)
            workspaces[index].sessions.insert(session, at: insertAt)
            emitSessionCreated(session, workspace: workspaces[index].id)
            var companions: [Session] = []
            for snapshot in recent.companions ?? [] where self.session(withID: snapshot.id) == nil && !occupiedElsewhere.contains(snapshot.id) {
                let companion = reopenedSession(from: snapshot)
                let sessions = workspaces[index].sessions
                guard let parent = sessions.firstIndex(where: { $0.id == session.id }) else { break }
                workspaces[index].sessions.insert(companion, at: Self.groupEnd(from: parent, in: sessions))
                companions.append(companion)
            }
            placeReopenedCompanions(inWorkspace: index)
            emitReopenedSessionsCreated(companions)
            openRestoredPages([recent.snapshot] + (recent.companions ?? []))
            appendFlaggedArrivals()
            wakeForOpen(session.id)
            selectedSessionID = session.id
            replaceSidebarSelection(with: selectedSessionID)
            disableFocusIfSelectionOutsideSet(selectedSessionID)
            recordRecency()
            save()
            return RecentClosedRestore(restored: true, complete: true)
        case .workspace:
            guard let recent = item.workspace else { return .failed }
            if restoreOrSelectExistingRecentWorkspace(recent, occupiedElsewhere: occupiedElsewhere) {
                return workspaceRestoreOutcome(recent, occupiedElsewhere: occupiedElsewhere)
            }
            var workspace = reopenedWorkspace(from: recent.snapshot)
            // a session of this snapshot may have been moved into another workspace that is itself pending
            // a close, or into another WINDOW. its original object is alive there, so rebuild everything
            // except it.
            let taken = Set(workspaces.flatMap(\.sessions).map(\.id))
                .union(pendingHeldSessionIDs())
                .union(occupiedElsewhere)
            workspace.sessions.removeAll { taken.contains($0.id) }
            // persistent Open Recent appends, like most editors' recent-project flow: a reopen brings the
            // workspace back without reshuffling current workspaces.
            let index = namedEndIndex
            workspaces.insert(workspace, at: index)
            placeReopenedCompanions(inWorkspace: index)
            emitReopenedSessionsCreated(workspace.sessions)
            openRestoredPages(recent.snapshot.sessions)
            appendFlaggedArrivals()
            if workspace.sessions.isEmpty { scheduleTreeChanged() }
            // re-mark BEFORE the reselect below, so a restored member is inside the set when
            // `disableFocusIfSelectionOutsideSet` runs; the workspace is already in the tree, so the unguarded
            // insert can't leave a phantom member. entries predating the field carry nil and restore unmarked.
            if recent.focusMember == true { markFocusMember(workspace.id) }
            // an empty restored workspace has nothing to select, and deselecting would strand the live
            // session AND hand `currentWorkspaceID` to the appended shell through the last-workspace
            // fallback. the undo path keeps the selection for the same reason.
            let restoredSelection = recent.selectedSessionID.flatMap { sessionID in
                workspace.sessions.contains { $0.id == sessionID } ? sessionID : nil
            } ?? workspaces[index].sessions.first?.id
            if let restoredSelection {
                selectedSessionID = restoredSelection
                replaceSidebarSelection(with: restoredSelection)
                disableFocusIfSelectionOutsideSet(restoredSelection)
                recordRecency()
            }
            save()
            return workspaceRestoreOutcome(recent, occupiedElsewhere: occupiedElsewhere)
        }
    }

    // a reopen inside the undo grace returns the entry's members unsnoozed, as a rebuild from the snapshot does; plain
    // Undo keeps every snooze but its target's
    private func clearReopenedSnoozes(_ ids: Set<UUID>) {
        let reopened = workspaces.flatMap(\.sessions).filter { ids.contains($0.id) && $0.snooze != nil }
        guard !reopened.isEmpty else { return }
        let held = snoozeHeldIDs()
        reopened.forEach { $0.snooze = nil }
        snoozeChanged(since: held)
    }

    // a reopen returns a session unsnoozed; `session(from:)` keeps the snooze because restore shares it. The pins are
    // armed as at launch, since the rebuilt session gets new surfaces; one still in its undo grace is never rebuilt.
    func reopenedSession(from snapshot: SessionSnapshot) -> Session {
        let session = session(from: snapshot)
        session.snooze = nil
        session.armRestorePins()
        return session
    }

    // links resolve against the live tree before the regroup, which would otherwise drop one naming a parent
    // outside this workspace; a lone reopened companion joins its parent the same way
    private func placeReopenedCompanions(inWorkspace index: Int) {
        for session in workspaces[index].sessions {
            guard let recorded = session.parentID else { continue }
            let root = groupRoot(of: recorded)
            guard let parent = location(ofSession: root),
                  workspaces[parent.workspaceIndex].sessions[parent.sessionIndex].parentID == nil else {
                session.parentID = nil
                continue
            }
            session.parentID = root
            guard parent.workspaceIndex != index else { continue }
            workspaces[index].sessions.removeAll { $0 === session }
            let sessions = workspaces[parent.workspaceIndex].sessions
            workspaces[parent.workspaceIndex].sessions.insert(session, at: Self.groupEnd(from: parent.sessionIndex, in: sessions))
        }
        workspaces[index].sessions = Self.regroupedCompanions(workspaces[index].sessions)
    }

    private func emitReopenedSessionsCreated(_ sessions: [Session]) {
        for session in sessions {
            guard let location = location(ofSession: session.id) else { continue }
            emitSessionCreated(session, workspace: workspaces[location.workspaceIndex].id)
        }
    }

    /// Whether every session of `recent`'s snapshot now exists somewhere: in this store, parked in one of
    /// its pending closes, or in another window that already held it.
    private func workspaceRestoreOutcome(_ recent: RecentClosedWorkspace,
                                         occupiedElsewhere: Set<UUID>) -> RecentClosedRestore {
        let placed = Set(workspaces.flatMap(\.sessions).map(\.id))
            .union(pendingHeldSessionIDs())
            .union(occupiedElsewhere)
        let complete = recent.snapshot.sessions.allSatisfy { placed.contains($0.id) }
        return RecentClosedRestore(restored: true, complete: complete)
    }

    private func restoreOrSelectExistingRecentSession(_ recent: RecentClosedSession) -> Bool {
        if let pendingID = pendingCloseID(containingSessionID: recent.snapshot.id) {
            let members = pendingHeldSessionIDs().intersection([recent.snapshot.id] + (recent.companions ?? []).map(\.id))
            let restored = undoPendingClose(pendingID, selecting: recent.snapshot.id, recordsHistory: false)
            clearReopenedSnoozes(members)
            return restored
        }
        guard session(withID: recent.snapshot.id) != nil else { return false }
        openSession(recent.snapshot.id, recordsHistory: false)
        return true
    }

    private func restoreOrSelectExistingRecentWorkspace(_ recent: RecentClosedWorkspace,
                                                        occupiedElsewhere: Set<UUID>) -> Bool {
        let sessionIDs = Set(recent.snapshot.sessions.map(\.id))
        // pending closes may hold this workspace, or any number of its sessions closed one at a time. undo
        // every match, not just the newest: an undo returns live sessions to the tree and the merge below only
        // skips what it sees there, so a session left pending would be rebuilt from the snapshot beside its
        // live original — two objects under one id, the original's surfaces torn down at grace expiry. each
        // undo drops its own record, so the loop drains them; and falling through matters, since returning an
        // undo's result would report success while the caller deletes the entry holding the unrestored sessions.
        let members = pendingHeldSessionIDs().intersection(sessionIDs)
        while let pendingID = pendingCloseID(forWorkspaceID: recent.snapshot.id, sessionIDs: sessionIDs) {
            undoPendingClose(pendingID, recordsHistory: false)
        }
        clearReopenedSnoozes(members)
        if let index = workspaces.firstIndex(where: { $0.id == recent.snapshot.id }) {
            // reopening a session first rebuilds this workspace as a shell holding only that session, so
            // selecting without merging would drop the snapshot's other sessions — their only copy — while the
            // caller deletes the recent entry on success. rebuild only the ones absent from the tree AND from
            // a pending close whose undo would reinsert the original.
            let taken = Set(workspaces.flatMap(\.sessions).map(\.id))
                .union(pendingHeldSessionIDs())
                .union(occupiedElsewhere)
            let missing = recent.snapshot.sessions.filter { !taken.contains($0.id) }.map { reopenedSession(from: $0) }
            workspaces[index].sessions.append(contentsOf: missing)
            placeReopenedCompanions(inWorkspace: index)
            emitReopenedSessionsCreated(missing)
            openRestoredPages(recent.snapshot.sessions)
            appendFlaggedArrivals()
            if recent.focusMember == true { markFocusMember(workspaces[index].id) } // before the reselect, as above
            let target = recent.selectedSessionID.flatMap { id in
                (workspaces[index].sessions + missing).contains { $0.id == id } ? id : nil
            } ?? workspaces[index].sessions.first?.id
            if let target { openSession(target, recordsHistory: false) }
            save()
            return true
        }
        let placed = Set(workspaces.flatMap(\.sessions).map(\.id))
            .union(pendingHeldSessionIDs())
            .union(occupiedElsewhere)
        // selecting one overlapping session used to answer success, which let the caller delete the recent
        // entry while a member present only in the snapshot was never rebuilt anywhere. Decline instead, so
        // the rebuild path runs and restores the remainder.
        guard sessionIDs.allSatisfy({ placed.contains($0) }) else { return false }
        if let existingSession = workspaces.flatMap(\.sessions).first(where: { sessionIDs.contains($0.id) }) {
            openSession(existingSession.id, recordsHistory: false)
            return true
        }
        return false
    }

    private func pendingCloseID(containingSessionID sessionID: UUID) -> UUID? {
        for id in pendingCloseOrder.reversed() {
            guard let record = pendingCloseRecords[id] else { continue }
            switch record {
            // a grace-period reopen restores the grouped batch close as one undo record, matching workspace
            // close behavior while the record is still pending.
            case .sessions(let close) where close.sessions.contains(where: { $0.session.id == sessionID }):
                return id
            case .workspace(let close) where close.workspace.sessions.contains(where: { $0.id == sessionID }):
                return id
            default:
                continue
            }
        }
        return nil
    }

    /// A pending close this workspace's restore should consume — records of the workspace itself only: a
    /// foreign workspace merely holding one of the snapshot's sessions (moved there before it closed) is a
    /// close the user meant, and undoing it would resurrect a deliberately dismissed workspace. The merge
    /// treats such a session as occupied instead, so it is never rebuilt beside the original.
    private func pendingCloseID(forWorkspaceID workspaceID: UUID, sessionIDs: Set<UUID>) -> UUID? {
        for id in pendingCloseOrder.reversed() {
            guard let record = pendingCloseRecords[id] else { continue }
            switch record {
            case .workspace(let close) where close.workspace.id == workspaceID:
                return id
            // a grouped member qualifies only when it was closed FROM this workspace — the same
            // workspace-scoping as the singular record; undoing it restores its whole group.
            case .sessions(let close) where close.sessions.contains(where: {
                $0.workspaceID == workspaceID && sessionIDs.contains($0.session.id)
            }):
                return id
            default:
                continue
            }
        }
        return nil
    }

    /// recordClosedSession writes what a hard close of `session` leaves in Recent Closed: its remote entry when it was
    /// attached from another host, and its local entry when `local`; answers the local entry's id.
    func recordClosedSession(_ session: Session, workspace: Workspace, at location: (workspaceIndex: Int, sessionIndex: Int),
                             local: Bool, companions: [SessionSnapshot]) -> UUID? {
        recordRemoteClosed(session, placement: RemoteRecentClosedItem.Placement(
            workspaceID: workspace.id, workspaceName: workspace.name, workspaceIndex: location.workspaceIndex,
            sessionIndex: location.sessionIndex, parentID: session.parentID))
        guard local else { return nil }
        return recordRecentClosedSession(session, workspaceID: workspace.id, workspaceName: workspace.name,
                                         workspaceIndex: location.workspaceIndex, sessionIndex: location.sessionIndex,
                                         companions: companions)
    }

    /// recordRemoteClosed writes the remote entry of `session` when it was attached from another host. `closeID` is the
    /// workspace close it left with, whose undo removes the entry.
    func recordRemoteClosed(_ session: Session, placement: RemoteRecentClosedItem.Placement, id: UUID = UUID(),
                            closeID: UUID? = nil) {
        // a session its origin removed for good has nothing left to reattach to
        guard let recentClosedStore, let origin = session.attachedOrigin, session.remotePresentation?.originEnded != true
        else { return }
        let placement = placement.marking(root: rootWorkspace?.id == placement.workspaceID)
        recentClosedStore.recordRemote(RemoteRecentClosedItem(id: id, host: origin.host, originSessionID: origin.sessionID,
                                                              name: session.displayName, placement: placement, closeID: closeID))
        recentClosedDidChange?()
    }

    @discardableResult
    func recordRecentClosedSession(_ session: Session,
                                   workspaceID: UUID,
                                   workspaceName: String,
                                   workspaceIndex: Int,
                                   sessionIndex: Int,
                                   id: UUID = UUID(),
                                   companions companionSnapshots: [SessionSnapshot] = []) -> UUID? {
        guard let recentClosedStore, session.isPersistable else { return nil }
        let root = rootWorkspace?.id == workspaceID
        // a reopened entry never replays a captured command, so the record does not keep one
        var snapshot = sessionSnapshot(session)
        snapshot.dropCapturedCommands()
        var companionSnapshots = companionSnapshots
        for index in companionSnapshots.indices { companionSnapshots[index].dropCapturedCommands() }
        recentClosedStore.record(RecentClosedItem(
            id: id,
            kind: .session,
            title: session.displayName,
            subtitle: root ? nil : workspaceName,
            session: RecentClosedSession(workspaceID: workspaceID,
                                         workspaceName: workspaceName,
                                         workspaceIndex: workspaceIndex,
                                         sessionIndex: sessionIndex,
                                         snapshot: snapshot,
                                         companions: companionSnapshots.isEmpty ? nil : companionSnapshots,
                                         root: root ? true : nil),
            window: recentClosedWindow
        ))
        recentClosedDidChange?()
        return id
    }

    @discardableResult
    func recordRecentClosedWorkspace(_ workspace: Workspace,
                                     selectedSessionID: UUID?,
                                     focusMember: Bool,
                                     workspaceIndex: Int,
                                     id: UUID = UUID()) -> UUID? {
        guard let recentClosedStore else { return nil }
        for (index, row) in workspace.sessions.enumerated() {
            recordRemoteClosed(row, placement: RemoteRecentClosedItem.Placement(
                workspaceID: workspace.id, workspaceName: workspace.name, workspaceIndex: workspaceIndex,
                sessionIndex: index, parentID: row.parentID), closeID: id)
        }
        // count and selection describe what Reopen will restore, so both follow the filtered snapshot:
        // remote sessions are not in it, and a selection pointing at one would restore nothing
        var snapshot = workspaceSnapshot(workspace)
        for index in snapshot.sessions.indices { snapshot.sessions[index].dropCapturedCommands() }
        let sessionCount = snapshot.sessions.count
        let restorable = selectedSessionID.flatMap { id in snapshot.sessions.contains { $0.id == id } ? id : nil }
        recentClosedStore.record(RecentClosedItem(
            id: id,
            kind: .workspace,
            title: workspace.name,
            subtitle: "\(sessionCount) session\(sessionCount == 1 ? "" : "s")",
            workspace: RecentClosedWorkspace(snapshot: snapshot,
                                             selectedSessionID: restorable,
                                             focusMember: focusMember),
            window: recentClosedWindow
        ))
        recentClosedDidChange?()
        return id
    }

    func removeRecentClosedItem(_ id: UUID) {
        guard let recentClosedStore else { return }
        recentClosedStore.remove(id)
        recentClosedDidChange?()
    }

    func removeRecentClosedClose(_ id: UUID) {
        guard let recentClosedStore else { return }
        recentClosedStore.removeClose(id)
        recentClosedDidChange?()
    }
}
