import Foundation

// MARK: - Snapshot conversion

/// The `Snapshot` <-> model boundary: building one from the live tree and rebuilding the tree from one.
/// Split out of the main `AppStore` body for the file-size budget, like `AppStore+Restore.swift`.
///
/// `launchRestore` lives here and is the only path that arms anything executable — see `session(from:)`.
extension AppStore {

    /// Builds a `Snapshot` of the current tree; each session captures its live `currentCwd` (or `initialCwd`
    /// if no PWD report arrived). Runs on `@MainActor`; the result is `Sendable`, safe to hand to a writer.
    public func snapshot() -> Snapshot {
        let workspaceSnapshots = workspaces.map { workspace in
            var saved = workspaceSnapshot(workspace, includeCompletion: true)
            #if !os(iOS)
            saved.attached = attachedSnapshots(of: workspace)
            #endif
            return saved
        }
        // TREE order keeps the on-disk list deterministic (not the Set's hash order); an unmarked store omits
        // both focus keys, matching a file written before the set existed. `focusedWorkspaceID` stays unused.
        let focusIDs = workspaces.map(\.id).filter(focusedWorkspaceIDs.contains)
        let persistable = Set(workspaceSnapshots.flatMap { $0.sessions.map(\.id) + ($0.attached ?? []).map(\.session.id) })
        let recency = sessionRecency.items.filter(persistable.contains)
        let flaggedIDs = orderedFlaggedSessions.map(\.id).filter(persistable.contains)
        var snapshot = Snapshot(selectedSessionID: persistedSelection(among: persistable, recency: recency),
                                workspaces: workspaceSnapshots,
                                sidebarWidth: sidebarWidth, sidebarVisible: sidebarVisible, sidebarMode: sidebarMode,
                                focusedWorkspaceIDs: focusIDs.isEmpty ? nil : focusIDs,
                                focusEnabled: focusEnabled ? true : nil,
                                sessionRecency: recency,
                                flaggedOrder: flaggedIDs.isEmpty ? nil : flaggedIDs)
        snapshot.catalogOperations = catalogOperations
        snapshot.sidebarPanel = sidebarPanelSnapshot
        return snapshot
    }

    /// The selection to write. A server window's row is not in the snapshot, so naming it would restore an empty
    /// window while local rows sit there; fall back to the most recent surviving session, then the first,
    /// matching the MRU repair `reselectIfSelectionHidden` already does for a narrowed tree.
    private func persistedSelection(among persistable: Set<UUID>, recency: [UUID]) -> UUID? {
        if let selectedSessionID, persistable.contains(selectedSessionID) { return selectedSessionID }
        guard selectedSessionID != nil else { return nil }
        return recency.first ?? displayWorkspaces.flatMap(\.sessions).first { persistable.contains($0.id) }?.id
    }

    func sessionSnapshot(_ session: Session, includeCompletion: Bool = false) -> SessionSnapshot {
        // a page owns no pane, so it writes no identity a daemon claim or inventory could read
        if let page = session.pageSnapshot {
            return SessionSnapshot(id: session.id, customName: session.customName, cwd: session.currentCwd ?? session.initialCwd,
                                   flagged: session.flagged, context: session.context,
                                   lastSelectedAt: session.lastSelectedAt?.timeIntervalSince1970, tint: session.tint,
                                   parentID: session.parentID, collapsed: session.isExpanded ? nil : true, page: page,
                                   snoozedUntil: session.snooze?.until.timeIntervalSince1970,
                                   snoozeMode: session.snooze?.mode.rawValue)
        }
        var snapshot = SessionSnapshot(id: session.id, paneIdentity: session.paneIdentity,
                        splitPaneIdentity: session.hasSplit ? session.splitPaneIdentity : nil,
                        customName: session.customName, cwd: session.effectiveCwd,
                        isSplit: session.isSplit, hasSplit: session.hasSplit ? true : nil,
                        splitAxis: session.hasSplit ? session.splitAxis : nil,
                        fontSize: session.fontSize,
                        splitCwd: session.splitCwd ?? session.initialSplitCwd, splitRatio: session.splitRatio,
                        flagged: session.flagged,
                        foregroundCommand: session.savedForegroundCommand(of: .left),
                        splitForegroundCommand: session.savedForegroundCommand(of: .right),
                        initialCommand: session.initialCommand, commandWait: session.commandWait ? true : nil,
                        splitInitialCommand: session.splitInitialCommand,
                        splitCommandWait: session.splitCommandWait ? true : nil,
                        backgroundWatermark: session.backgroundWatermark,
                        paneBackgrounds: session.paneBackgrounds.persisted,
                        restoreCommand: session.restoreCommand,
                        splitRestoreCommand: session.splitRestoreCommand,
                        context: session.context,
                        lastSelectedAt: session.lastSelectedAt?.timeIntervalSince1970,
                        tint: session.tint, parentID: session.parentID,
                        collapsed: session.isExpanded ? nil : true, ended: session.ended ? true : nil,
                        scratchPaneIdentity: headless ? nil : session.localScratchIdentity,
                        leads: savedLeads(session),
                        snoozedUntil: session.snooze?.until.timeIntervalSince1970,
                        snoozeMode: session.snooze?.mode.rawValue)
        if includeCompletion { snapshot.completion = session.completionSnapshot }
        return snapshot
    }

    private func savedLeads(_ session: Session) -> [UUID: String]? {
        let leads = session.locallyManagedPaneIdentities.reduce(into: [UUID: String]()) { leads, pane in
            leads[pane] = ZmxLeadBook.shared.savedLead(pane: pane)
        }
        return leads.isEmpty ? nil : leads
    }

    /// The single workspace-to-disk producer, used by the launch snapshot and by a closed workspace's
    /// Recent Closed record. Only a collapsed workspace writes the flag, so an all-expanded tree matches a
    /// legacy snapshot. Rows attached from another host are left out; the launch snapshot adds them as `attached`.
    func workspaceSnapshot(_ workspace: Workspace, includeCompletion: Bool = false) -> WorkspaceSnapshot {
        WorkspaceSnapshot(id: workspace.id, name: workspace.name,
                          sessions: workspace.sessions.filter(\.isPersistable).map { sessionSnapshot($0, includeCompletion: includeCompletion) },
                          collapsed: workspace.isExpanded ? nil : true, tint: workspace.tint,
                          root: workspace.isRoot ? true : nil)
    }

    /// Rebuilds one session from its snapshot. `launchRestore` marks an APP-BOOTSTRAP restore, the only path
    /// allowed to arm anything executable: the captured foreground commands (a file carries them mid-run too, and a
    /// reopen must never replay a command whose program may still be running) and the persisted `restoreCommand`.
    /// It defaults to false so any other rebuild (a mid-process window reload, Reopen Closed Item) comes back with nothing armed.
    ///
    /// Everything armed goes to a TRANSIENT slot the surface factory consumes, never to the persisted
    /// field: `snapshot()` serializes those, so arming one would let any save before the surface spawns
    /// rewrite what `loadStore`'s launch strip just removed from disk.
    ///
    /// A hidden split keeps its identity and restore state so showing it reattaches the surviving daemon;
    /// focus is intentionally not persisted and therefore returns to the primary pane.
    func session(from snapshot: SessionSnapshot, launchRestore: Bool = false) -> Session {
        // a session reopened under its old id is live again, so a viewer reconnecting to it must not hear ended
        PresentationEnds.shared.forget([snapshot.id])
        if snapshot.page != nil { return pageSession(from: snapshot) }
        let hasSplit = (snapshot.isSplit ?? false) || (snapshot.hasSplit ?? false)
        let session = Session(id: snapshot.id, initialCwd: snapshot.cwd, customName: snapshot.customName,
                              paneIdentity: snapshot.paneIdentity ?? UUID(),
                              splitPaneIdentity: hasSplit ? (snapshot.splitPaneIdentity ?? UUID()) : nil)
        session.isSplit = snapshot.isSplit ?? false
        session.hasSplit = hasSplit
        session.splitAxis = hasSplit ? (snapshot.splitAxis ?? .leftRight) : .leftRight
        session.fontSize = snapshot.fontSize
        session.initialSplitCwd = snapshot.splitCwd
        session.splitRatio = snapshot.splitRatio.map { min(AppStore.splitRatioMax, max(AppStore.splitRatioMin, $0)) }
        session.flagged = snapshot.flagged ?? false
        session.context = snapshot.context
        session.tint = snapshot.tint
        session.parentID = snapshot.parentID
        session.isExpanded = !(snapshot.collapsed ?? false)
        session.ended = snapshot.ended ?? false
        session.scratchDaemon = snapshot.scratchPaneIdentity.map { Session.ScratchDaemon(identity: $0, shown: false) }
        session.lastSelectedAt = snapshot.lastSelectedAt.map(Date.init(timeIntervalSince1970:))
        session.snooze = snapshot.restoredSnooze
        session.initialCommand = snapshot.initialCommand
        session.commandWait = snapshot.commandWait ?? false
        session.splitInitialCommand = hasSplit ? snapshot.splitInitialCommand : nil
        session.splitCommandWait = hasSplit ? (snapshot.splitCommandWait ?? false) : false
        session.wasRestored = true
        session.backgroundWatermark = snapshot.backgroundWatermark
        session.paneBackgrounds = PaneBackgrounds(left: snapshot.paneBackgrounds?.left,
                                                  right: hasSplit ? snapshot.paneBackgrounds?.right : nil)
        session.restoreCommand = snapshot.restoreCommand
        session.splitRestoreCommand = hasSplit ? snapshot.splitRestoreCommand : nil
        if launchRestore {
            // into the TRANSIENT slots, leaving the persisted fields nil: `snapshot()` serializes those, so
            // arming them would let any save before the surface spawns rewrite the argv the launch strip
            // just removed from disk.
            session.pendingForegroundCommand = snapshot.foregroundCommand
            session.pendingRestoreCommand = snapshot.restoreCommand
            if hasSplit {
                session.pendingSplitForegroundCommand = snapshot.splitForegroundCommand
                // without a directory of its own a split starts wherever the main pane is once it is shown
                if snapshot.splitForegroundCommand != nil { session.initialSplitCwd = snapshot.splitCwd ?? snapshot.cwd }
                session.pendingSplitRestoreCommand = session.splitRestoreCommand
            }
        }
        return session
    }

    // the page itself opens once the row is in the tree, through `openRestoredPages`
    private func pageSession(from snapshot: SessionSnapshot) -> Session {
        let session = Session(id: snapshot.id, initialCwd: snapshot.cwd, customName: snapshot.customName, content: .page)
        session.flagged = snapshot.flagged ?? false
        session.context = snapshot.context
        session.tint = snapshot.tint
        session.parentID = snapshot.parentID
        session.isExpanded = !(snapshot.collapsed ?? false)
        session.lastSelectedAt = snapshot.lastSelectedAt.map(Date.init(timeIntervalSince1970:))
        session.snooze = snapshot.restoredSnooze
        session.wasRestored = true
        return session
    }

    /// openRestoredPages opens the saved page of every restored page row of `snapshots` now in the tree, in any
    /// restart mode. Nothing checks the source first: a missing file or a failed load leaves the row with its
    /// page in the failed state and its reload.
    func openRestoredPages(_ snapshots: [SessionSnapshot]) {
        for snapshot in snapshots {
            guard let page = snapshot.page, let session = session(withID: snapshot.id), session.content == .page,
                  session.htmlOverlay == nil else { continue }
            _ = openHtmlOverlay(session.id, pane: nil, overlay: page.makeOverlay(), sizePercent: nil,
                                backgroundColor: page.backgroundColor)
        }
    }

    // ungrouped: `placeReopenedCompanions` regroups after resolving links, which a regroup here would clear first
    func workspace(from snapshot: WorkspaceSnapshot) -> Workspace {
        Workspace(id: snapshot.id, name: snapshot.name, sessions: snapshot.sessions.map { session(from: $0) },
                  isExpanded: !(snapshot.collapsed ?? false), tint: snapshot.tint, isRoot: snapshot.root == true)
    }

    /// Rebuilds the tree from a snapshot: fresh `Session`s (surfaces and shells spawn lazily on first
    /// display) keyed by the persisted ids so the restored `selectedSessionID` still resolves, replacing the
    /// current state wholesale. A persisted selection pointing at a session that no longer exists is cleared.
    /// Deliberately does NOT call `save()` — it loads what was just read from disk; the closing snooze sweep and
    /// `reselectIfSelectionHidden` are the exceptions, since a passed return or a stranded selection is worth writing.
    /// `launchRestore` marks an APP-BOOTSTRAP restore, the only thing that arms anything executable — a
    /// persisted `session.restore` override and the captured `foregroundCommand`/`splitForegroundCommand`.
    /// It defaults to false because reopening a closed window mid-process reloads its store through here,
    /// and that RUNTIME caller must not execute anything.
    public func restore(from snapshot: Snapshot, launchRestore: Bool = false) {
        // to the end: the closing repair of a hidden selection is part of the reload too
        restoringSelection = true
        defer { restoringSelection = false }
        freshWorkspaceID = nil // live create-time state, never restored from disk
        catalogOperations = snapshot.catalogOperations
        // fold duplicate workspace ids, and a second root, into the first occurrence and keep only the first
        // snapshot of a repeated session id, else the rest stay unreachable past the first match and get re-saved.
        var seenSessionIDs: Set<UUID> = []
        workspaces = snapshot.workspaces.reduce(into: [Workspace]()) { restored, workspaceSnapshot in
            let local = workspaceSnapshot.sessions
                .filter { seenSessionIDs.insert($0.id).inserted }
                .map { saved in
                    let live = session(from: saved, launchRestore: launchRestore)
                    live.unsettledCompletion = saved.completion
                    return live
                }
            #if os(iOS)
            let sessions = local
            #else
            let sessions = placingAttached(workspaceSnapshot.attached, among: local, seen: &seenSessionIDs)
            #endif
            if let existing = restored.firstIndex(where: { $0.id == workspaceSnapshot.id || (workspaceSnapshot.root == true && $0.isRoot) }) {
                restored[existing].sessions.append(contentsOf: sessions)
                return
            }
            // absent/nil collapsed → expanded (back-compat with snapshots written before the field existed).
            restored.append(Workspace(id: workspaceSnapshot.id, name: workspaceSnapshot.name, sessions: sessions,
                                      isExpanded: !(workspaceSnapshot.collapsed ?? false),
                                      tint: workspaceSnapshot.tint, isRoot: workspaceSnapshot.root == true))
        }
        for index in workspaces.indices {
            workspaces[index].sessions = Self.regroupedCompanions(workspaces[index].sessions)
        }
        openRestoredPages(snapshot.workspaces.flatMap(\.sessions))
        // here and not in session(from:), which also rebuilds Recent Closed rows whose daemons were ended
        ZmxLeadBook.shared.arm(snapshot.workspaces.flatMap(\.sessions).reduce(into: [:]) { $0.merge($1.leads ?? [:]) { _, new in new } })
        // clamp on restore (not just nil-default) so a corrupt or hand-edited snapshot can't drive an
        // out-of-range frame width; the drag and `sidebar.width` clamp to the same bounds.
        sidebarWidth = AppStore.clampSidebarWidth(snapshot.sidebarWidth ?? AppStore.sidebarWidthDefault)
        sidebarVisible = snapshot.sidebarVisible ?? true
        sidebarMode = snapshot.sidebarMode ?? .tree
        sidebarPanel = snapshot.sidebarPanel?.makePanel()
        restoreFlaggedOrder(snapshot.flaggedOrder)
        restoreFocus(from: snapshot)
        if let id = snapshot.selectedSessionID, session(withID: id) == nil {
            selectedSessionID = nil
        } else {
            selectedSessionID = snapshot.selectedSessionID
        }
        replaceSidebarSelection(with: selectedSessionID)
        // re-seed the Ctrl-Tab order from the persisted list (dropping ids not in the restored tree); the
        // restored selection floats to the front, keeping the "previous session" slot truthful.
        let restoredIDs = Set(workspaces.flatMap(\.sessions).map(\.id))
        sessionRecency = RecencyStack(items: (snapshot.sessionRecency ?? []).filter { restoredIDs.contains($0) })
        recordRecency()
        // a return time that passed while the app was closed counts before the selection is repaired
        sweepSnoozes()
        // LAST, after the recency stack is re-seeded: the pick is MRU, so earlier finds an empty stack.
        reselectIfSelectionHidden()
        // a reload is not a pane selection either
        paneFocusBaseline = selectedPaneIdentities()
    }
}
