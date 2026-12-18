import Foundation

/// Rows attached from another host in the launch snapshot: saved with their origin, attached again on relaunch.
extension AppStore {
    // a restored attached row seeds a host-backed surface, which the iOS app never creates
    #if !os(iOS)
    /// attachedSnapshots is `workspace`'s rows attached from another host, each with its place among the workspace's
    /// rows; nil when it has none.
    func attachedSnapshots(of workspace: Workspace) -> [AttachedSessionSnapshot]? {
        let rows = workspace.sessions.enumerated().compactMap { index, session -> AttachedSessionSnapshot? in
            session.attachedOrigin.map {
                AttachedSessionSnapshot(index: index, session: attachedSessionSnapshot(session), origin: $0,
                                        followedCompanions: session.followedCompanions.isEmpty ? nil : session.followedCompanions.sorted(),
                                        companionsBaselined: session.companionsBaselined ? true : nil, originName: session.mirroredName)
            }
        }
        return rows.isEmpty ? nil : rows
    }

    private func attachedSessionSnapshot(_ session: Session) -> SessionSnapshot {
        let split = session.content == .terminal && session.hasSplit
        return SessionSnapshot(id: session.id, paneIdentity: session.content == .terminal ? session.paneIdentity : nil,
                               splitPaneIdentity: split ? session.splitPaneIdentity : nil, customName: session.customName,
                               cwd: session.effectiveCwd, isSplit: split ? session.isSplit : nil, hasSplit: split ? true : nil,
                               splitAxis: split ? session.splitAxis : nil, fontSize: session.fontSize,
                               splitRatio: split ? session.splitRatio : nil, flagged: session.flagged,
                               backgroundWatermark: session.backgroundWatermark,
                               paneBackgrounds: session.paneBackgrounds.persisted, context: session.context,
                               lastSelectedAt: session.lastSelectedAt?.timeIntervalSince1970, tint: session.tint,
                               parentID: session.parentID, collapsed: session.isExpanded ? nil : true,
                               ended: session.ended ? true : nil,
                               snoozedUntil: session.snooze?.until.timeIntervalSince1970,
                               snoozeMode: session.snooze?.mode.rawValue,
                               snoozeParentUntil: session.mirroredParentSnooze?.snooze?.until.timeIntervalSince1970,
                               snoozeParentMode: session.mirroredParentSnooze?.snooze?.mode.rawValue,
                               snoozeParentReported: session.mirroredParentSnooze != nil ? true : nil)
    }

    /// attachedSession rebuilds a saved attached row. A terminal row runs its saved attach lines again without a lead
    /// claim, reclaiming each pane's saved lead, and a page row waits for its origin to hand the page over.
    func attachedSession(from saved: AttachedSessionSnapshot) -> Session {
        let snapshot = saved.session
        let origin = saved.origin
        let page = origin.page == true
        let binding = origin.binding
        let splitIdentity = page || snapshot.hasSplit != true ? nil : snapshot.splitPaneIdentity
        let hasSplit = splitIdentity.flatMap(binding.daemon(forLocalPane:)) != nil
        let session = Session(id: snapshot.id, initialCwd: snapshot.cwd, customName: snapshot.customName,
                              paneIdentity: snapshot.paneIdentity ?? UUID(), splitPaneIdentity: hasSplit ? splitIdentity : nil,
                              remoteHost: origin.host, remoteSessionID: origin.sessionID, content: page ? .page : .terminal)
        session.hasSplit = hasSplit
        session.isSplit = hasSplit && snapshot.isSplit == true
        session.splitAxis = hasSplit ? (snapshot.splitAxis ?? .leftRight) : .leftRight
        session.splitRatio = snapshot.splitRatio.map { min(AppStore.splitRatioMax, max(AppStore.splitRatioMin, $0)) }
        session.fontSize = snapshot.fontSize
        session.flagged = snapshot.flagged ?? false
        session.context = snapshot.context
        session.tint = snapshot.tint
        session.parentID = snapshot.parentID
        session.isExpanded = !(snapshot.collapsed ?? false)
        session.lastSelectedAt = snapshot.lastSelectedAt.map(Date.init(timeIntervalSince1970:))
        session.snooze = snapshot.restoredSnooze
        session.mirroredParentSnooze = snapshot.restoredParentSnooze
        session.backgroundWatermark = snapshot.backgroundWatermark
        session.paneBackgrounds = PaneBackgrounds(left: snapshot.paneBackgrounds?.left,
                                                  right: hasSplit ? snapshot.paneBackgrounds?.right : nil)
        session.remotePresentation = RemotePresentationState(binding: binding)
        session.awaitsOriginCheck = true
        session.followedCompanions = Set(saved.followedCompanions ?? [])
        session.companionsBaselined = saved.companionsBaselined == true
        // a pre-stream binding never hears from its origin again, so a name saved under a later build is dropped
        if session.mirrorsOriginName, binding.presentationVersion != nil {
            session.mirroredName = saved.originName
            session.dropCopiedName()
        }
        guard !page else {
            // a Mac's page row has no full stream (a root only observes membership), so its row says it waits for the
            // page until the origin hands it over
            session.remotePresentation?.connection = .connecting
            return session
        }
        session.commandWait = true
        guard let primary = attachLine(origin, pane: session.paneIdentity, role: .left) else {
            session.initialCommand = RemoteSession.endedCommand(host: origin.host)
            return session
        }
        session.initialCommand = primary
        if let split = session.splitPaneIdentity {
            session.splitInitialCommand = attachLine(origin, pane: split, role: .right)
            session.splitCommandWait = true
        }
        return session
    }

    // without a claim, so a lead someone used while this Mac was away stays theirs; the saved lead names the old
    // attach to take it back from, and zmx patch 0008 decides whether the current leader yields
    private func attachLine(_ origin: AttachedOriginSnapshot, pane: UUID, role: ZmxPaneRole) -> String? {
        guard let saved = origin.panes.first(where: { $0.pane == pane }) else { return nil }
        let lead = ZmxLeadAttachment(claim: false, reclaim: saved.lead)
        guard let line = try? RemoteSession.attachPaneCommand(host: origin.host, endpoint: origin.endpoint, daemon: saved.daemon,
                                                              session: origin.sessionName, pane: role, lead: lead) else { return nil }
        ZmxLeadBook.shared.begin(lead, pane: pane)
        return line
    }
    #endif

    /// adoptOriginCwd updates attached row `id`'s primary-pane fallback directory until that pane reports its own.
    public func adoptOriginCwd(_ cwd: String, forSession id: UUID) {
        guard let session = session(withID: id), session.attachedOrigin != nil, session.currentCwd == nil else { return }
        let path = TerminalText.sanitized(cwd)
        guard !path.isEmpty, path != session.initialCwd else { return }
        let shown = session.displayName
        session.initialCwd = path
        save()
        if shown != session.displayName { scheduleTreeChanged() }
    }

    /// closeEndedAttachedRow closes row `id`, attached from another host, once its origin no longer has the session. Its
    /// companions stay, at the top level, and nothing goes to Recent Closed.
    public func closeEndedAttachedRow(_ id: UUID) {
        guard session(withID: id)?.attachedOrigin != nil else { return }
        _ = remoteSessionEnded(forSession: id)
        _ = closeExactly([id])
    }

    #if !os(iOS)
    /// placingAttached puts each saved attached row back at its place among `sessions`, skipping an id already restored
    /// and a row saved ended, whose origin session is gone.
    func placingAttached(_ saved: [AttachedSessionSnapshot]?, among sessions: [Session], seen: inout Set<UUID>) -> [Session] {
        var placed = sessions
        for row in (saved ?? []).sorted(by: { $0.index < $1.index })
            where row.session.ended != true && seen.insert(row.session.id).inserted {
            placed.insert(attachedSession(from: row), at: min(max(row.index, 0), placed.count))
        }
        return placed
    }

    #endif
}
