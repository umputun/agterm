import Foundation

// MARK: - Agent status & attention

/// The outcome of a control-channel status write through `AppStore.applyControlStatus`.
public enum StatusWriteResult: Equatable, Sendable {
    /// `applied` is an accepted pane update, even when another pane's status keeps the row unchanged.
    case applied
    /// `skipped` is an `ifIdle` write that met a non-idle row and was dropped whole: no change, stamp or event.
    case skipped
    /// `refused` is never returned; it keeps downstream matches on the retired pane-precedence refusal compiling.
    case refused(owner: StatusPane)
}

/// The per-session agent-status indicator (the sidebar glyph driven by the control channel's `session.status`)
/// and the window-wide attention list derived from it. Split out of the main `AppStore` body for the file-size
/// budget, like `AppStore+AutoFollow`/`+Recency`/`+PendingClose`; the stored state lives on that main body.
extension AppStore {
    /// Applies a control-channel `session.status` write. The writing pane's activity is recorded first, then the row
    /// shows what the panes say together: a block holds against another pane's writes (`idle` included, which the
    /// bundled hooks emit unprompted from their own pane), and a pane's completed or idle shows another pane's
    /// retained `active` while one is still working. Every write but an `ifIdle` skip is accepted, so a write the
    /// row does not show still counts and its sound still plays. Panes are compared AFTER `normalizedPane`, so a
    /// promoted survivor's stale `.right` matches the `.left` it is stored as.
    @discardableResult
    public func applyControlStatus(_ indicator: AgentIndicator, forSession id: UUID,
                                   ifIdle: Bool = false) -> StatusWriteResult {
        guard let session = session(withID: id) else { return .applied }
        if ifIdle, session.reportedIndicator.status != .idle { return .skipped }
        let writer = indicator.normalizedPane(hasSplit: session.hasSplit) ?? .left
        let before = session.paneActivity[writer] != nil
        session.paneActivity[writer] = indicator.status == .active ? indicator : nil
        let shown = session.reportedIndicator
        let ending = indicator.status == .completed || indicator.status == .idle
        // another pane finishing here says nothing about the origin's ongoing work
        let originWorks = ending && shown.status == .active && session.remotePresentation?.statusBridged == true
        if (shown.status == .blocked && indicator.status != .blocked) || originWorks,
           (shown.normalizedPane(hasSplit: session.hasSplit) ?? .left) != writer {
            noteMirroredActivity(indicator.status == .active, pane: writer, of: session)
            if before != (session.paneActivity[writer] != nil) { publishStatus(of: session) }
            return .applied
        }
        setAgentIndicator(ending ? remainingActivity(of: session) ?? indicator : indicator, forSession: id)
        if indicator.status == .blocked, session.openReviews.isEmpty, let pane = writer == .left ? session.paneIdentity : writer == .right ? session.splitPaneIdentity : nil {
            notePhoneWaiting(session, pane: pane, blocked: true)
        }
        return .applied
    }

    /// clearStatus(by:) applies typing in `pane`. An interrupt ends that pane's retained activity whether or not the
    /// row shows it, or a cancelled turn would come back when the shown pane finishes. The shown status clears when
    /// `pane` owns it and `reset` allows, leaving what the other panes still run.
    public func clearStatus(by keystroke: StatusKeystroke, pane: StatusPane, reset: StatusReset, forSession id: UUID) {
        guard let session = session(withID: id) else { return }
        let dropped = keystroke == .interrupt && session.paneActivity.removeValue(forKey: pane) != nil
        if session.reportedIndicator.clearedBy(pane: pane, keystroke: keystroke, reset: reset) {
            showRemainingActivity(of: session)
        } else if dropped {
            publishStatus(of: session)
        }
    }

    /// clearPaneStatus ends what `pane` reported when it goes away: its retained activity, and the shown status when
    /// it owns that, leaving what the other panes still run. Without it a pane-tagged block would outlive the only
    /// surface that could keystroke-clear it. A nil tag counts as `.left`.
    func clearPaneStatus(_ pane: StatusPane, of session: Session) {
        let dropped = session.paneActivity.removeValue(forKey: pane) != nil
        if session.reportedIndicator.status != .idle, (session.reportedIndicator.statusPane ?? .left) == pane {
            showRemainingActivity(of: session)
        } else if dropped {
            publishStatus(of: session)
        }
    }

    func showRemainingActivity(of session: Session) {
        setAgentIndicator(remainingActivity(of: session) ?? AgentIndicator(), forSession: session.id)
    }

    /// activePanes is the read-back of the panes still reporting work: the origin's list on a row showing its
    /// status, nil when that origin sends none, otherwise this store's own.
    func activePanes(of session: Session) -> [String]? {
        if session.remotePresentation?.statusBridged == true { return mirroredActivePanes(of: session)?.map(\.rawValue) }
        return StatusPane.allCases.filter { session.paneActivity[$0] != nil }.map(\.rawValue)
    }

    private func remainingActivity(of session: Session) -> AgentIndicator? {
        for pane in StatusPane.allCases {
            guard var activity = session.paneActivity[pane] else { continue }
            activity.statusPane = pane
            return activity
        }
        return nil
    }

    func publishStatus(of session: Session) {
        presentationHub?.publish(.status(presentationStatus(of: session)), session: session.id,
                                 statusSince: session.statusSince?.timeIntervalSince1970)
    }

    /// Sets a session's agent status indicator, the single mutation point for `session.status`. Stamps
    /// `statusChangedAt` on every set, idle and repeated values included. Idle also ends every pane's retained
    /// activity, so a direct clear cannot leave cancelled work to reappear. A transition into blocked re-arms
    /// idle auto-follow. Saves when a restorable completion is set or cleared.
    public func setAgentIndicator(_ indicator: AgentIndicator, forSession id: UUID) {
        writeAgentIndicator(indicator, forSession: id, announce: true)
    }

    /// writeAgentIndicator is `setAgentIndicator` with the status event optional: a viewer applies an origin's restored
    /// completion without one, since its hooks already ran for that turn.
    func writeAgentIndicator(_ indicator: AgentIndicator, forSession id: UUID, announce: Bool) {
        guard let session = session(withID: id) else { return }
        changeStatus(of: session, announce: announce) {
            session.unsettledCompletion = nil
            session.statusRestored = false
            // any write through here is a local one until `applyRemoteStatus` says otherwise right after it
            session.remotePresentation?.statusBridged = false
            var indicator = indicator
            // the fold itself is `AgentIndicator.normalizedPane`; gated on `hasSplit`, NOT `splitSurface == nil`:
            // `toggleSplit`/restore set `hasSplit` synchronously while the deck creates `splitSurface` a render
            // pass later, so a scripted `session.split` + immediate `session.status --pane right` lands in that
            // realization window, where `.right` is the correct forward tag and must NOT be rewritten.
            // `splitSurface != nil` implies `hasSplit` (only `closeSplit`/`closePrimaryPane` clear it, tearing the
            // surface down with it), so `!hasSplit` still covers every genuinely splitless session.
            indicator.statusPane = indicator.normalizedPane(hasSplit: session.hasSplit)
            session.reportedIndicator = indicator
            session.completionLeader = indicator.status == .completed ? daemonShell(session, indicator.statusPane ?? .left) : nil
            if indicator.status == .idle { session.paneActivity.removeAll() }
        }
    }

    /// changeStatus runs `change`, which moves what `session` reports or its open reviews, and follows the status the
    /// session shows after it: the stamps, the alerts, the viewers and, when it moved and `announce` is set, the event.
    func changeStatus(of session: Session, announce: Bool, _ change: () -> Void) {
        let savedCompletion = session.completionSnapshot
        defer {
            if session.completionSnapshot != savedCompletion { saveStatusChange() }
        }
        let previous = session.agentIndicator, since = session.statusSince
        let reported = session.reportedIndicator.status, reviews = session.openReviews
        change()
        let indicator = session.agentIndicator
        noteSnoozeEpisode(session)
        // one time for both stamps: a restored completion keeps `statusChangedAt` alone, and a viewer compares the two
        let now = Date()
        // hooks repeat `blocked` for one wait, which asks for no pane the user has not already seen
        let repeatsBlock = previous.status == .blocked && indicator.status == .blocked
            && (previous.statusPane ?? .left) == (indicator.statusPane ?? .left)
        if indicator.status.needsAttention, !repeatsBlock {
            session.dropPaneChoice()
            session.attentionSince = now
        }
        let shown = StatusTimes(changedAt: now, since: previous.status == indicator.status ? since : now)
        if session.openReviews == reviews {
            session.reportedTimes.changedAt = now
            if reported != session.reportedIndicator.status { session.reportedTimes.since = now }
        } else if session.openReviews.isEmpty {
            session.reportedTimes = shown
        } else if reviews.isEmpty {
            session.reviewTimes = shown
        }
        // a re-asserted blocked-over-blocked is not a new episode and stays muted (Session.autoFollowConsumed).
        if previous.status != .blocked, indicator.status == .blocked { session.autoFollowConsumed = false }
        // a block arriving while delivery is held was never offered, so its return does not pull the selection to it
        if indicator.status == .blocked, snoozeHoldsDelivery(session) { session.autoFollowConsumed = true }
        if indicator.status != .blocked { phonePush?.unblocked(session.id) }
        // ahead of the unchanged guard: a repeated write restamps `statusChangedAt`, which a viewer orders by
        publishStatus(of: session)
        guard previous != indicator else { return }
        // a silent write still changes what `tree` reads back, which `session wait` follows
        guard announce else {
            scheduleTreeChanged()
            return
        }
        emitControlEvent(
            .status,
            workspace: workspace(forSession: session.id)?.id,
            session: session.id,
            payload: ControlEventPayload(
                name: session.displayName,
                status: indicator.status.rawValue,
                pane: indicator.statusPane?.rawValue,
                blink: indicator.blink,
                color: indicator.color,
                shape: indicator.shape?.rawValue,
                previous: previous.status.rawValue
            )
        )
    }

    /// daemonShell is the shell of `role`'s own daemon, read now: a surface marked as a client may not have started
    /// its daemon yet, and one that is no client runs a plain shell while a daemon may keep its pane identity.
    private func daemonShell(_ session: Session, _ role: StatusPane) -> DaemonShell? {
        guard session.remoteHost == nil, role != .scratch, let pane = session.paneIdentity(for: role) else { return nil }
        if let surface = role == .left ? session.surface : session.splitSurface, !surface.backedByZmx { return nil }
        guard case .running(let leader) = daemonProbe?(pane) else { return nil }
        return leader
    }

    /// clearStatus ends a session's status by hand or by selection. By hand clears every pane's activity; a selection
    /// ends only the shown pane's, so another pane still working stays on the row. An attached row also asks its
    /// origin, whose answer is the same, so the glyph does not come back with the next snapshot.
    public func clearStatus(_ id: UUID, reason: PresentationClearReason = .manual) {
        guard let session = session(withID: id) else { return }
        if session.remotePresentation?.statusBridged == true {
            _ = sendToOrigin(.statusClear(PresentationStatusClear(reason: reason)), forSession: id)
        }
        endStatus(of: session, reason: reason)
    }

    /// applyPresenterClear is the origin's side of `status.clear`: a keystroke clears what its pane owns under this
    /// origin's `reset`, a selection clears an auto-reset status, a manual clear always clears. A clear naming no
    /// pane of the session, or a reason this build does not know, changes nothing.
    public func applyPresenterClear(_ clear: PresentationStatusClear, forSession id: UUID, reset: StatusReset) {
        guard let session = session(withID: id), let reason = clear.reason else { return }
        guard session.reportedIndicator.status != .idle else {
            // the viewer took the block of an open review off its own row
            if !session.openReviews.isEmpty { publishStatus(of: session) }
            return
        }
        switch reason {
        case .manual: endStatus(of: session, reason: .manual)
        case .select:
            guard session.reportedIndicator.autoReset else { return }
            endStatus(of: session, reason: .select)
        case .viewed: return
        case .key, .submit, .interrupt:
            guard let keystroke = reason.keystroke, let pane = clear.pane.flatMap({ originPane($0, in: session) }) else { return }
            clearStatus(by: keystroke, pane: pane, reset: reset, forSession: id)
        }
    }

    private func endStatus(of session: Session, reason: PresentationClearReason) {
        if reason == .select {
            session.paneActivity[session.reportedIndicator.statusPane ?? .left] = nil
            showRemainingActivity(of: session)
            return
        }
        session.paneActivity.removeAll()
        setAgentIndicator(AgentIndicator(), forSession: session.id)
    }

    /// applyPresenterSeen is the origin's side of `status.seen`: a viewed session loses its badge, and typing does
    /// when this origin's `badgeReset` says it does.
    public func applyPresenterSeen(_ seen: PresentationSeen, forSession id: UUID, badgeReset: StatusReset) {
        guard let reason = seen.reason else { return }
        switch reason {
        case .viewed: break
        case .key, .submit, .interrupt:
            guard let keystroke = reason.keystroke, badgeReset.clearsBadge(on: keystroke) else { return }
        case .select, .manual: return
        }
        clearUnseen(id)
    }

    private func originPane(_ pane: PresentationPane, in session: Session) -> StatusPane? {
        switch pane {
        case .scratch: return .scratch
        case .identity(let identity):
            if identity == session.paneIdentity { return .left }
            if session.hasSplit, identity == session.splitPaneIdentity { return .right }
            return identity == session.scratchDaemon?.identity ? .scratch : nil
        }
    }

    /// Marks each idle session `completed` so it rejoins the attention list until the usual keystroke, Clear
    /// Status or hook write clears it. No `autoReset`, or merely visiting the session would undo the mark; a
    /// non-idle session is skipped so a live `active` or `blocked` is never overwritten.
    public func markForAttention(_ sessionIDs: [UUID]) {
        batchStatusChanges {
            for id in sessionIDs where session(withID: id)?.agentIndicator.status == .idle {
                setAgentIndicator(AgentIndicator(status: .completed), forSession: id)
            }
        }
    }

    /// clearStatuses is `clearStatus` by hand on several sessions, saved once.
    public func clearStatuses(_ sessionIDs: [UUID]) {
        batchStatusChanges {
            for id in sessionIDs { clearStatus(id) }
        }
    }

    /// batchStatusChanges runs `changes` with one save at the end for every saved completion they set or clear.
    private func batchStatusChanges(_ changes: () -> Void) {
        guard statusBatchNeedsSave == nil else { changes(); return }
        statusBatchNeedsSave = false
        changes()
        let needsSave = statusBatchNeedsSave == true
        statusBatchNeedsSave = nil
        if needsSave { save() }
    }

    private func saveStatusChange() {
        if statusBatchNeedsSave == nil { save() } else { statusBatchNeedsSave = true }
    }

    /// The window's non-idle sessions across ALL workspaces, ignoring the focus/flagged sidebar filter
    /// (unlike `navigableSessions`) so they stay visible with the sidebar hidden, less those a snooze holds.
    /// Ordered by `attentionPrecedes`.
    public var attentionSessions: [Session] {
        let held = snoozeHeldIDs()
        return workspaces.flatMap(\.sessions)
            .filter { $0.agentIndicator.status != .idle && !held.contains($0.id) }
            .sorted(by: Self.attentionPrecedes)
    }

    /// Whether attention navigation lands on `session`: `needsAttention`, or `active` under
    /// `attentionIncludesActive`, unless a snooze holds its delivery. Shared with `WindowLibrary.attentionStep`.
    func stopsAttentionNavigation(_ session: Session) -> Bool {
        guard !snoozeHoldsDelivery(session) else { return false }
        let status = session.agentIndicator.status
        return status.needsAttention || (attentionIncludesActive && status == .active)
    }

    /// The attention order every attention list shares, so the per-window and cross-window lists cannot
    /// drift: `attentionRank` ascending (blocked → active → completed), then `statusChangedAt` DESCENDING
    /// (newest first; a nil stamp sorts last within its rank group).
    public static func attentionPrecedes(_ lhs: Session, _ rhs: Session) -> Bool {
        let lrank = lhs.agentIndicator.status.attentionRank
        let rrank = rhs.agentIndicator.status.attentionRank
        if lrank != rrank { return lrank < rrank }
        switch (lhs.statusChangedAt, rhs.statusChangedAt) {
        case let (l?, r?): return l > r
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return false
        }
    }
}
