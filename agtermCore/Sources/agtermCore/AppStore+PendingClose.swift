import Foundation

/// The kind of close currently available to undo.
public enum PendingCloseKind: String, Sendable {
    case session
    case sessions
    case workspace
}

/// Observable domain summary for the latest undoable close. The app target decides how to present it.
public struct PendingCloseSummary: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let kind: PendingCloseKind
    public let title: String
    public let closedAt: Date

    public init(id: UUID, kind: PendingCloseKind, title: String, closedAt: Date = Date()) {
        self.id = id
        self.kind = kind
        self.title = title
        self.closedAt = closedAt
    }
}

enum PendingCloseRecord {
    case sessions(PendingSessionsClose)
    case workspace(PendingWorkspaceClose)
}

struct PendingSessionClose {
    let session: Session
    let workspaceID: UUID
    let workspaceName: String
    let workspaceIndex: Int
    let sessionIndex: Int
    let recentID: UUID
}

@MainActor
extension PendingSessionClose {
    var remotePlacement: RemoteRecentClosedItem.Placement {
        RemoteRecentClosedItem.Placement(workspaceID: workspaceID, workspaceName: workspaceName, workspaceIndex: workspaceIndex,
                                         sessionIndex: sessionIndex, parentID: session.parentID)
    }
}

struct PendingSessionsClose {
    let sessions: [PendingSessionClose]
    let selectedSessionID: UUID?
    var closedAt = Date()
}

struct PendingWorkspaceClose {
    let workspace: Workspace
    let workspaceIndex: Int
    let selectedSessionID: UUID?
    /// Whether the closed workspace was in the sidebar focus set, captured so the undo can put it back INTO
    /// the set. The filter FLAG deliberately is not: it is current window state, restored by nothing (see
    /// `AppStore.markFocusMember`).
    let focusMember: Bool
    var closedAt = Date()
}

/// One soft-closed session still inside its undo window, paired with the workspace it came from. Its
/// panes are hidden from `workspaces` but still own their daemons, so a runtime inventory that omitted
/// them would report a live claim as an orphan.
public struct PendingCloseMember {
    public let session: Session
    public let workspaceID: UUID
    public let workspaceName: String
}

extension AppStore {
    public static let pendingCloseGraceInterval: TimeInterval = 3
    /// closeNoLongerUndoable is `session.undo`'s refusal once the grace ended or the close was undone.
    public static let closeNoLongerUndoable = "the close is no longer undoable"

    /// Every session hidden by an undoable close, oldest first. Reads the existing records rather than
    /// tracking its own list, so it cannot drift from what an undo would restore.
    public func pendingCloseMembers() -> [PendingCloseMember] {
        pendingCloseOrder.compactMap { pendingCloseRecords[$0] }.flatMap { record -> [PendingCloseMember] in
            switch record {
            case .sessions(let close):
                return close.sessions.map {
                    PendingCloseMember(session: $0.session, workspaceID: $0.workspaceID,
                                       workspaceName: $0.workspaceName)
                }
            case .workspace(let close):
                return close.workspace.sessions.map {
                    PendingCloseMember(session: $0, workspaceID: close.workspace.id,
                                       workspaceName: close.workspace.name)
                }
            }
        }
    }

    /// pendingRecentID is the Recent Closed entry an undoable close wrote for `sessionID`, nil when it wrote none.
    public func pendingRecentID(ofClosedSession sessionID: UUID) -> UUID? {
        for case .sessions(let record) in pendingCloseRecords.values {
            guard let close = record.sessions.first(where: { $0.session.id == sessionID }) else { continue }
            return recentClosedStore != nil && close.session.isPersistable ? close.recentID : nil
        }
        return nil
    }

    /// pendingCloseID is the pending-close record hiding `sessionID`, the id `session.undo` takes.
    public func pendingCloseID(ofSession sessionID: UUID) -> UUID? {
        pendingCloseOrder.first { id in
            switch pendingCloseRecords[id] {
            case .sessions(let close): close.sessions.contains { $0.session.id == sessionID }
            case .workspace(let close): close.workspace.sessions.contains { $0.id == sessionID }
            case nil: false
            }
        }
    }

    /// discardSession closes one row and ends its panes without writing a Recent Closed entry: a creation that
    /// failed to start, or a close a crash interrupted, whose entry written at close time keeps its id and grouping.
    public func discardSession(_ sessionID: UUID, alreadyFinalized: UUID? = nil) {
        _ = closeSession(sessionID, alreadyFinalized: alreadyFinalized, recordsRecent: false, recordsRemote: false)
    }

    /// The live object of a session hidden by an undoable close, nil for a visible or finalized one.
    public func pendingCloseSession(withID sessionID: UUID) -> Session? {
        pendingCloseMembers().first { $0.session.id == sessionID }?.session
    }

    /// Hide a session from the visible tree but keep its surfaces alive for a short undo window.
    /// If the grace expires, `finalizePendingClose` performs the same teardown as `closeSession`.
    @discardableResult
    public func softCloseSession(_ sessionID: UUID, grace: TimeInterval = AppStore.pendingCloseGraceInterval) -> Bool {
        let companions = companions(of: sessionID)
        if !companions.isEmpty { return softCloseSessions([sessionID] + companions.map(\.id), grace: grace) }
        guard let location = location(ofSession: sessionID) else { return false }
        pruneHistory([sessionID]) // an undo brings the id back with a fresh entry only
        let workspace = workspaces[location.workspaceIndex]
        let wasActive = selectedSessionID == sessionID
        let session = workspace.sessions[location.sessionIndex]
        releaseLeavingSession(session)
        closeTimedHud(session)
        closeTimedInfo(session)
        workspaces[location.workspaceIndex].sessions.remove(at: location.sessionIndex)
        emitSessionClosed(session, workspace: workspace.id)
        dropLaunchPanes([session])
        // undo reinserts THIS object, so an override armed by a launch or a reopen and never consumed
        // would survive the round trip and fire when the restored surface is built. drop it; the persisted pin is
        // untouched and still fires on the next launch or reopen.
        session.clearPendingRestoreOverrides()
        let closeID = UUID()
        let close = PendingSessionClose(
            session: session,
            workspaceID: workspace.id,
            workspaceName: workspace.name,
            workspaceIndex: location.workspaceIndex,
            sessionIndex: location.sessionIndex,
            recentID: closeID
        )
        pendingCloseRecords[closeID] = .sessions(PendingSessionsClose(
            sessions: [close],
            selectedSessionID: session.id
        ))
        pendingCloseOrder.append(closeID)
        recordRecentClosedSession(session, workspaceID: workspace.id, workspaceName: workspace.name,
                                  workspaceIndex: location.workspaceIndex, sessionIndex: location.sessionIndex,
                                  id: closeID)
        recordRemoteClosed(session, placement: close.remotePlacement, id: closeID)
        if wasActive {
            selectedSessionID = closeReselectionTarget(after: location, removing: sessionID)
            replaceSidebarSelection(with: selectedSessionID)
            disableFocusIfSelectionOutsideSet(selectedSessionID)
            recordRecency()
        } else {
            pruneSidebarSelection()
            holdSnoozeHiddenSelection()
        }
        showPendingCloseSummary(id: closeID)
        schedulePendingCloseFinalization(id: closeID, grace: grace)
        cancelPendingSave()
        return true
    }

    /// Hide multiple sessions as one undoable operation. The removed sessions keep their surfaces alive
    /// until the one shared grace timer finalizes, and a single undo restores every session in the group.
    @discardableResult
    public func softCloseSessions(_ sessionIDs: [UUID], grace: TimeInterval = AppStore.pendingCloseGraceInterval) -> Bool {
        let targetIDs = Set(sessionIDs + sessionIDs.flatMap { companions(of: $0).map(\.id) })
        guard targetIDs.count > 1 else {
            guard let id = sessionIDs.first else { return false }
            return softCloseSession(id, grace: grace)
        }

        var closes: [PendingSessionClose] = []
        for (workspaceIndex, workspace) in workspaces.enumerated() {
            for (sessionIndex, session) in workspace.sessions.enumerated() where targetIDs.contains(session.id) {
                closes.append(PendingSessionClose(
                    session: session,
                    workspaceID: workspace.id,
                    workspaceName: workspace.name,
                    workspaceIndex: workspaceIndex,
                    sessionIndex: sessionIndex,
                    recentID: UUID()
                ))
            }
        }
        guard !closes.isEmpty else { return false }
        pruneHistory(closes.map(\.session.id))
        for close in closes { close.session.clearPendingRestoreOverrides() } // same undo hazard as the singular close

        let previousSelection = selectedSessionID
        let removingActive = previousSelection.map { targetIDs.contains($0) } ?? false
        // the selection didSet cannot stamp a session already removed, and undo may select a batch mate
        if removingActive, let previousSelection { session(withID: previousSelection)?.lastSelectedAt = Date() }
        for close in closes.sorted(by: pendingSessionRemovalSort) {
            guard workspaces.indices.contains(close.workspaceIndex),
                  workspaces[close.workspaceIndex].sessions.indices.contains(close.sessionIndex),
                  workspaces[close.workspaceIndex].sessions[close.sessionIndex].id == close.session.id else { continue }
            releaseLeavingSession(close.session)
            closeTimedHud(close.session)
            closeTimedInfo(close.session)
            _ = workspaces[close.workspaceIndex].sessions.remove(at: close.sessionIndex)
        }
        dropLaunchPanes(closes.map(\.session))
        let closingIDs = Set(closes.map(\.session.id))
        for close in closes {
            recordRemoteClosed(close.session, placement: close.remotePlacement, id: close.recentID)
            // a companion closing with its parent rides in the parent's entry rather than its own
            if let parentID = close.session.parentID, closingIDs.contains(parentID) {
                emitSessionClosed(close.session, workspace: close.workspaceID)
                continue
            }
            let companions = closes.map(\.session).filter { $0.parentID == close.session.id && $0.isPersistable }.map { sessionSnapshot($0) }
            recordRecentClosedSession(close.session, workspaceID: close.workspaceID, workspaceName: close.workspaceName,
                                      workspaceIndex: close.workspaceIndex, sessionIndex: close.sessionIndex,
                                      id: close.recentID, companions: companions)
            emitSessionClosed(close.session, workspace: close.workspaceID)
        }
        if removingActive {
            let activeClose = previousSelection.flatMap { id in closes.first { $0.session.id == id } }
            selectedSessionID = activeClose.flatMap { close in
                let removedBeforeActive = closes.count {
                    $0.workspaceIndex == close.workspaceIndex && $0.sessionIndex < close.sessionIndex
                }
                return closeReselectionTarget(after: (workspaceIndex: close.workspaceIndex,
                                                      sessionIndex: close.sessionIndex - removedBeforeActive),
                                              removing: close.session.id)
            }
            replaceSidebarSelection(with: selectedSessionID)
            disableFocusIfSelectionOutsideSet(selectedSessionID)
            recordRecency()
        } else {
            pruneSidebarSelection()
            holdSnoozeHiddenSelection()
        }

        let closeID = UUID()
        pendingCloseRecords[closeID] = .sessions(PendingSessionsClose(
            sessions: closes,
            selectedSessionID: removingActive ? previousSelection : closes.first?.session.id
        ))
        pendingCloseOrder.append(closeID)
        showPendingCloseSummary(id: closeID)
        schedulePendingCloseFinalization(id: closeID, grace: grace)
        cancelPendingSave()
        return true
    }

    /// Hide a workspace from the visible tree but keep all of its sessions alive for a short undo window.
    @discardableResult
    public func softRemoveWorkspace(_ workspaceID: UUID, grace: TimeInterval = AppStore.pendingCloseGraceInterval) -> Bool {
        guard let index = namedWorkspaceIndex(of: workspaceID) else { return false }
        pruneHistory(workspaces[index].sessions.map(\.id))
        for session in workspaces[index].sessions {
            releaseLeavingSession(session)
            closeTimedHud(session)
            closeTimedInfo(session)
        }
        let visibleWorkspace = workspaces.remove(at: index)
        dropLaunchPanes(visibleWorkspace.sessions)
        forgetFreshWorkspace(workspaceID)
        for session in visibleWorkspace.sessions { emitSessionClosed(session, workspace: visibleWorkspace.id) }
        if visibleWorkspace.sessions.isEmpty { scheduleTreeChanged() }
        let folded = foldingPendingCloses(of: visibleWorkspace)
        let workspace = folded.workspace
        for session in workspace.sessions { session.clearPendingRestoreOverrides() } // same undo hazard
        let removingActive = selectedSessionID.map { id in workspace.sessions.contains { $0.id == id } } ?? false
        let restoringSelection = removingActive ? selectedSessionID : nil
        // a superseded record's membership is already gone from the live set — its own close dropped it and
        // the session undo that rebuilt this workspace as a shell does not re-mark — so its flag is the only
        // surviving copy and must win here.
        let focusMember = focusedWorkspaceIDs.contains(workspaceID) || folded.focusMember
        dropFocusMember(workspaceID)
        if removingActive {
            selectedSessionID = workspaceRemovalTarget(at: index)
            replaceSidebarSelection(with: selectedSessionID)
            disableFocusIfSelectionOutsideSet(selectedSessionID)
            recordRecency()
        } else {
            pruneSidebarSelection()
        }

        let closeID = UUID()
        pendingCloseRecords[closeID] = .workspace(PendingWorkspaceClose(
            workspace: workspace,
            workspaceIndex: index,
            selectedSessionID: restoringSelection,
            focusMember: focusMember
        ))
        pendingCloseOrder.append(closeID)
        recordRecentClosedWorkspace(workspace, selectedSessionID: restoringSelection,
                                    focusMember: focusMember, workspaceIndex: index, id: closeID)
        showPendingCloseSummary(id: closeID)
        schedulePendingCloseFinalization(id: closeID, grace: grace)
        cancelPendingSave()
        return true
    }

    /// Undo the latest pending close, or a specific pending-close record when `id` is supplied. With `wakes` false, for an
    /// undo a catalog viewer asked for, a snooze holding the target stays and a target it hides is not selected.
    @discardableResult
    public func undoPendingClose(_ id: UUID? = nil, selecting sessionID: UUID? = nil, recordsHistory: Bool = true,
                                 wakes: Bool = true) -> Bool {
        recordingVisit(recordsHistory) { undoPendingCloseUnrecorded(id, selecting: sessionID, wakes: wakes) }
    }

    private func undoPendingCloseUnrecorded(_ id: UUID?, selecting sessionID: UUID?, wakes: Bool) -> Bool {
        let closeID = id ?? pendingCloseSummary?.id
        guard let closeID, let record = pendingCloseRecords.removeValue(forKey: closeID) else { return false }
        pendingCloseTasks.removeValue(forKey: closeID)?.cancel()
        pendingCloseOrder.removeAll { $0 == closeID }
        switch record {
        case .sessions(let close):
            restorePendingSessions(close, selecting: sessionID, wakes: wakes)
            for session in close.sessions { removeRecentClosedItem(session.recentID) }
        case .workspace(let close):
            restorePendingWorkspace(close, wakes: wakes)
            removeRecentClosedClose(closeID)
        }
        appendFlaggedArrivals() // a parked id still in the saved order returns in place; a cleared one appends
        if pendingCloseSummary?.id == closeID { promotePendingCloseSummary() }
        for session in workspaces.flatMap(\.sessions) { showWaitingReviews(of: session) }
        save()
        return true
    }

    func finalizePendingClose(_ id: UUID) {
        guard let record = pendingCloseRecords.removeValue(forKey: id) else { return }
        pendingCloseTasks.removeValue(forKey: id)?.cancel()
        pendingCloseOrder.removeAll { $0 == id }
        switch record {
        case .sessions(let close):
            hardFinalizePendingSessions(close.sessions.map(\.session))
        case .workspace(let close):
            hardFinalizePendingSessions(close.workspace.sessions)
        }
        if pendingCloseSummary?.id == id { promotePendingCloseSummary() }
        save()
    }

    public func finalizeAllPendingCloses() {
        for id in Array(pendingCloseRecords.keys) {
            finalizePendingClose(id)
        }
    }

    /// finalizePendingClose makes ONE soft-closed session's close final, with its own parked companions, and leaves
    /// the rest of its record, and every other record, inside their undo window. False when the session is not pending.
    @discardableResult
    public func finalizePendingClose(ofSession sessionID: UUID) -> Bool {
        guard finalizePendingMember(sessionID) else { return false }
        finalizeParkedCompanions(of: [sessionID])
        return true
    }

    private func finalizePendingMember(_ sessionID: UUID) -> Bool {
        for (id, record) in pendingCloseRecords {
            switch record {
            case .sessions(let close):
                guard let member = close.sessions.first(where: { $0.session.id == sessionID }) else { continue }
                // a survivor after the dropped member in the same workspace was saved one slot too far down
                let rest = close.sessions.filter { $0.session.id != sessionID }.map { other in
                    guard other.workspaceID == member.workspaceID, other.sessionIndex > member.sessionIndex else { return other }
                    return PendingSessionClose(
                        session: other.session, workspaceID: other.workspaceID, workspaceName: other.workspaceName,
                        workspaceIndex: other.workspaceIndex, sessionIndex: other.sessionIndex - 1, recentID: other.recentID)
                }
                guard !rest.isEmpty else {
                    finalizePendingClose(id)
                    return true
                }
                let selected = close.selectedSessionID == sessionID ? nil : close.selectedSessionID
                pendingCloseRecords[id] = .sessions(PendingSessionsClose(sessions: rest, selectedSessionID: selected,
                                                                         closedAt: close.closedAt))
                hardFinalizePendingSessions([member.session])
            case .workspace(let close):
                guard let session = close.workspace.sessions.first(where: { $0.id == sessionID }) else { continue }
                guard close.workspace.sessions.count > 1 else {
                    finalizePendingClose(id)
                    return true
                }
                var workspace = close.workspace
                workspace.sessions.removeAll { $0.id == sessionID }
                let selected = close.selectedSessionID == sessionID ? nil : close.selectedSessionID
                pendingCloseRecords[id] = .workspace(PendingWorkspaceClose(
                    workspace: workspace, workspaceIndex: close.workspaceIndex, selectedSessionID: selected,
                    focusMember: close.focusMember, closedAt: close.closedAt))
                hardFinalizePendingSessions([session])
            }
            if pendingCloseSummary?.id == id { showPendingCloseSummary(id: id) }
            save()
            return true
        }
        return false
    }

    private func showPendingCloseSummary(id: UUID) {
        guard let record = pendingCloseRecords[id] else { return }
        pendingCloseSummary = summary(for: id, record: record)
    }

    private func promotePendingCloseSummary() {
        guard let id = pendingCloseOrder.last, let record = pendingCloseRecords[id] else {
            pendingCloseSummary = nil
            return
        }
        pendingCloseSummary = summary(for: id, record: record)
    }

    private func summary(for id: UUID, record: PendingCloseRecord) -> PendingCloseSummary {
        switch record {
        case .sessions(let close):
            if let session = close.sessions.first, close.sessions.count == 1 {
                return PendingCloseSummary(id: id, kind: .session, title: session.session.displayName, closedAt: close.closedAt)
            }
            return PendingCloseSummary(id: id, kind: .sessions, title: "\(close.sessions.count) sessions", closedAt: close.closedAt)
        case .workspace(let close):
            return PendingCloseSummary(id: id, kind: .workspace, title: close.workspace.name, closedAt: close.closedAt)
        }
    }

    /// Takes down a panel that was counting itself out, before its session leaves the tree. A soft close
    /// keeps the session object alive for the undo window but nothing can resolve it there, so an expiry
    /// would miss it and undo would bring back a panel whose time was already up. A panel with no auto-hide
    /// is left exactly as it was, which is what undo restores.
    private func closeTimedHud(_ session: Session) {
        guard session.hudActive, (session.hudSpec?.effectiveHideAfter ?? 0) > 0 else { return }
        closeHud(session.id)
    }

    /// closeTimedInfo drops a local info line that was counting itself out, for the reason `closeTimedHud` gives; an untimed
    /// line stays for undo to restore.
    private func closeTimedInfo(_ session: Session) {
        guard (session.info?.hideAfter ?? 0) > 0 else { return }
        setInfo(nil, forSession: session.id)
    }

    private func schedulePendingCloseFinalization(id: UUID, grace: TimeInterval) {
        pendingCloseTasks[id]?.cancel()
        let delay = UInt64(max(0, grace) * 1_000_000_000)
        pendingCloseTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            self?.finalizePendingClose(id)
        }
    }

    /// Absorb any pending close of the same workspace into the copy being closed now, dropping the
    /// superseded record. Undoing a session close rebuilds a missing workspace as a shell, so closing that
    /// shell during the earlier record's grace would leave two pending records sharing a workspace id — and
    /// both key one Open Recent entry by it (`RecentClosedStore.record` dedupes on it), so the newer
    /// snapshot would evict the older and its sessions would survive nowhere once both finalize. The copy
    /// closed now is the newer state, so its name, expansion and session order lead and the superseded
    /// record's sessions follow. Focus MEMBERSHIP is reported back ORed across every absorbed record,
    /// because the rebuilt shell carries none; the caller ORs it into its own capture, so the newer record —
    /// and the Open Recent entry it overwrites — still knows the workspace was a set member.
    private func foldingPendingCloses(of workspace: Workspace) -> (workspace: Workspace, focusMember: Bool) {
        var folded = workspace
        var focusMember = false
        for closeID in pendingCloseOrder {
            guard case .workspace(let close)? = pendingCloseRecords[closeID], close.workspace.id == workspace.id else { continue }
            pendingCloseRecords.removeValue(forKey: closeID)
            pendingCloseTasks.removeValue(forKey: closeID)?.cancel()
            let present = Set(folded.sessions.map(\.id))
            folded.sessions.append(contentsOf: close.workspace.sessions.filter { !present.contains($0.id) })
            focusMember = focusMember || close.focusMember
        }
        pendingCloseOrder.removeAll { pendingCloseRecords[$0] == nil }
        return (folded, focusMember)
    }

    /// Whether a pending close is holding workspace `id`: the workspace itself, or a session recorded as
    /// having lived in it, whose undo would put that workspace back.
    func pendingHoldsWorkspace(_ id: UUID) -> Bool {
        pendingCloseRecords.values.contains { record in
            switch record {
            case .sessions(let close): return close.sessions.contains { $0.workspaceID == id }
            case .workspace(let close): return close.workspace.id == id
            }
        }
    }

    /// Session ids a pending close still holds. They are absent from the tree, but their live objects are
    /// intact and an undo reinserts them, so a restore that rebuilt one from a snapshot would put two
    /// objects under a single id. Callers union this with the tree's ids to decide what is already taken.
    func pendingHeldSessionIDs() -> Set<UUID> {
        var held: Set<UUID> = []
        for record in pendingCloseRecords.values {
            switch record {
            case .sessions(let close):
                held.formUnion(close.sessions.map(\.session.id))
            case .workspace(let close):
                held.formUnion(close.workspace.sessions.map(\.id))
            }
        }
        return held
    }

    /// finalizeParkedCompanions makes final the pending close of every companion of `parentIDs`, which are closing
    /// for good: undone, one would come back with no parent to sit under.
    func finalizeParkedCompanions(of parentIDs: [UUID]) {
        for session in parkedCompanions(of: Set(parentIDs)) {
            finalizePendingClose(ofSession: session.id)
        }
    }

    func parkedCompanions(of parents: Set<UUID>) -> [Session] {
        pendingCloseRecords.values.flatMap { record -> [Session] in
            switch record {
            case .sessions(let close): close.sessions.map(\.session)
            case .workspace(let close): close.workspace.sessions
            }
        }.filter { $0.parentID.map(parents.contains) == true }
    }

    /// A workspace to stand in for one a restore needs but the tree no longer holds. Prefer the newest
    /// description: a pending close of that same workspace carries its live name and expansion state, and
    /// once those finalize an Open Recent snapshot still does. `name` is the caller's older copy, a last resort.
    func rebuiltWorkspaceShell(id: UUID, name: String) -> Workspace {
        for closeID in pendingCloseOrder.reversed() {
            guard case .workspace(let close)? = pendingCloseRecords[closeID], close.workspace.id == id else { continue }
            return Workspace(id: id, name: close.workspace.name, isExpanded: close.workspace.isExpanded,
                             tint: close.workspace.tint)
        }
        if let snapshot = recentClosedStore?.load().compactMap(\.workspace).first(where: { $0.snapshot.id == id })?.snapshot {
            return Workspace(id: id, name: snapshot.name, isExpanded: !(snapshot.collapsed ?? false),
                             tint: snapshot.tint)
        }
        return Workspace(id: id, name: name)
    }

    // a companion whose parent moved since the close follows the parent, or regrouping would detach it
    @discardableResult
    private func restorePendingSession(_ close: PendingSessionClose) -> UUID {
        close.session.parentID = close.session.parentID.map(groupRoot(of:))
        let workspaceIndex: Int
        if let parent = close.session.parentID.flatMap(location(ofSession:)) {
            workspaceIndex = parent.workspaceIndex
        } else if let existing = workspaces.firstIndex(where: { $0.id == close.workspaceID }) {
            workspaceIndex = existing
        } else {
            let insertAt = max(0, min(close.workspaceIndex, namedEndIndex))
            workspaces.insert(rebuiltWorkspaceShell(id: close.workspaceID, name: close.workspaceName), at: insertAt)
            workspaceIndex = insertAt
        }
        let insertAt = insertionIndex(for: close.session, near: close.sessionIndex, in: workspaces[workspaceIndex].sessions)
        workspaces[workspaceIndex].sessions.insert(close.session, at: insertAt)
        // the deck's `dropUnrealizedPaneOverlays` watchers are unmounted while the session sits outside the
        // tree, and `.onChange` does not fire on the remount, so the last host of a pane overlay can go away
        // unobserved: the zoom layer clears a target whose session it can no longer resolve, and a stillborn
        // slot that target was sparing comes back marked open with no surface and no program. Reconcile the
        // SAME object being reinserted; a snapshot rebuild (`session(from:)`) carries no pane overlays.
        close.session.dropUnrealizedPaneOverlays()
        let workspaceID = workspaces[workspaceIndex].id
        emitSessionCreated(close.session, workspace: workspaceID)
        return workspaceID
    }

    private func restorePendingSessions(_ close: PendingSessionsClose, selecting requestedSessionID: UUID?, wakes: Bool) {
        let destinations = Set(close.sessions.map { restorePendingSession($0) })
        // a companion can come back before its parent does, so its group is rebuilt once all are in
        for workspaceID in destinations {
            guard let index = workspaces.firstIndex(where: { $0.id == workspaceID }) else { continue }
            workspaces[index].sessions = Self.regroupedCompanions(workspaces[index].sessions)
        }
        let target = requestedSessionID.flatMap { id in close.sessions.contains { $0.session.id == id } ? id : nil }
            ?? close.selectedSessionID.flatMap { id in close.sessions.contains { $0.session.id == id } ? id : nil }
            ?? close.sessions.first?.session.id
        // the snooze timer was armed without the reinstated sessions, and a local undo is an explicit open of its target
        sweepSnoozes()
        if let target, wakes || !snoozeHiddenIDs().contains(target) {
            if wakes { wakeForOpen(target) }
            selectedSessionID = target
            replaceSidebarSelection(with: selectedSessionID)
            disableFocusIfSelectionOutsideSet(selectedSessionID)
            recordRecency()
        }
    }

    private func pendingSessionRemovalSort(_ lhs: PendingSessionClose, _ rhs: PendingSessionClose) -> Bool {
        if lhs.workspaceIndex != rhs.workspaceIndex { return lhs.workspaceIndex > rhs.workspaceIndex }
        return lhs.sessionIndex > rhs.sessionIndex
    }

    private func restorePendingWorkspace(_ close: PendingWorkspaceClose, wakes: Bool) {
        // an undone session close, or an Open Recent restore, rebuilds a missing workspace by id as a shell
        // holding just that session. merge into the shell rather than inserting a second workspace sharing
        // its id: every id-keyed lookup resolves the first match, so a duplicate strands the other copy's
        // sessions. the shell was seeded from this record and anything changed on it since is newer, so its
        // name and expansion state stand, and it keeps its slot — `workspaceIndex` and this record's session
        // order are not honored. the filter is defensive: a session held here cannot already be live elsewhere.
        if let existing = workspaces.firstIndex(where: { $0.id == close.workspace.id }) {
            let live = Set(workspaces.flatMap(\.sessions).map(\.id))
            let restored = close.workspace.sessions.filter { !live.contains($0.id) }
            workspaces[existing].sessions.append(contentsOf: restored)
            for session in restored {
                session.dropUnrealizedPaneOverlays() // reinserted live objects, as in `restorePendingSession`
                emitSessionCreated(session, workspace: workspaces[existing].id)
            }
        } else {
            let insertAt = max(0, min(close.workspaceIndex, namedEndIndex))
            workspaces.insert(close.workspace, at: insertAt)
            for session in close.workspace.sessions {
                session.dropUnrealizedPaneOverlays() // as above
                emitSessionCreated(session, workspace: close.workspace.id)
            }
            if close.workspace.sessions.isEmpty { scheduleTreeChanged() }
        }
        // re-mark BEFORE the reselect below, so a restored member is inside the set when
        // `disableFocusIfSelectionOutsideSet` runs, and ahead of the `guard` — an EMPTY workspace returns
        // there, and skipping the re-mark would leave its row filtered out, making the undo look a no-op.
        if close.focusMember { markFocusMember(close.workspace.id) }
        sweepSnoozes()
        guard let target = close.selectedSessionID ?? close.workspace.sessions.first?.id,
              wakes || !snoozeHiddenIDs().contains(target) else { return }
        if wakes { wakeForOpen(target) }
        selectedSessionID = target
        replaceSidebarSelection(with: selectedSessionID)
        disableFocusIfSelectionOutsideSet(selectedSessionID)
        recordRecency()
    }

    private func hardFinalizePendingSessions(_ sessions: [Session]) {
        finalizePaneIdentities(sessions)
        for session in sessions {
            session.surface?.teardown()
            session.splitSurface?.teardown()
            session.teardownOverlaySlot()
            session.teardownPaneOverlays()
            session.scratchSurface?.teardown()
            session.discardHudBody()
            session.discardInfo()
            WatermarkStorage.removeAllRenderedText(sessionID: session.id)
            removeFromRecency(session.id)
        }
        dropFromFlaggedOrder(sessions.map(\.id))
    }

}
