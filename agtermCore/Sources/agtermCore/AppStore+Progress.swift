import Foundation

extension AppStore {
    /// reportProgress applies a pane's OSC 9;4 report. `token` is the reporting surface's pane token; the caller
    /// drops a report from a surface that no longer holds its slot. Emits `progress` on a transition only.
    public func reportProgress(_ report: ProgressReport, token: String, session: Session, now: Date = Date()) {
        guard case .update(let progress) = report else {
            clearProgress(token: token, reason: .remove)
            return
        }
        let pane = session.paneRole(forToken: token)
        let transition = progressBook.report(progress, token: token, session: session.id, pane: pane, now: now)
        armProgressTick()
        guard let transition else { return }
        emitProgress(transition, session: session, pane: pane, progress: progress, reason: nil)
    }

    /// clearProgress drops `token`'s report and emits `cleared` with `reason`; a no-op when it holds none.
    public func clearProgress(token: String, reason: ProgressClearReason) {
        guard let entry = progressBook.remove(token), let session = session(withID: entry.session) else { return }
        emitProgress(.cleared, session: session, pane: session.paneRole(forToken: token) ?? entry.pane, progress: nil, reason: reason)
    }

    /// clearProgress drops every report `session`'s panes hold.
    func clearProgress(of session: Session, reason: ProgressClearReason) {
        progressBook.tokens(of: session.id).forEach { clearProgress(token: $0, reason: reason) }
    }

    /// clearAllProgress drops every report, as turning `progress-style` off does.
    public func clearAllProgress(reason: ProgressClearReason) {
        progressBook.allTokens.forEach { clearProgress(token: $0, reason: reason) }
    }

    /// tickProgress publishes queued percents that are due and expires reports past their deadline.
    func tickProgress(now: Date) {
        for (token, entry) in progressBook.tick(now: now) {
            guard let session = session(withID: entry.session) else { continue }
            emitProgress(.cleared, session: session, pane: session.paneRole(forToken: token) ?? entry.pane, progress: nil,
                         reason: .expired)
        }
        armProgressTick()
    }

    /// nextProgressWake is when `tickProgress` next has work, nil with no report held.
    var nextProgressWake: Date? { progressBook.nextWake }

    // an earlier armed tick is kept rather than rescheduled on every report; it re-arms for what is left when it fires
    private func armProgressTick() {
        guard let wake = progressBook.nextWake else { return }
        if let armed = progressTickAt, armed <= wake { return }
        progressTickAt = wake
        progressTicker.schedule(after: max(0, wake.timeIntervalSince(progressNow()))) { [weak self] in
            guard let self else { return }
            progressTickAt = nil
            tickProgress(now: progressNow())
        }
    }

    /// shownProgress is what `session`'s row shows: the report of the terminal on screen, scratch while it is shown,
    /// else the focused pane, and nothing when that terminal reports nothing.
    public func shownProgress(of session: Session) -> ShownProgress? {
        // read before the surface: its slots are not observed, so a read that stopped at a missing surface
        // would never re-run when that surface arrived and reported
        let published = progressBook.published
        guard let surface = session.onScreenSurface, let progress = published[surface.paneToken] else { return nil }
        let pane: StatusPane = surface === session.scratchSurface ? .scratch : surface === session.splitSurface ? .right : .left
        return ShownProgress(pane: pane, progress: progress)
    }

    /// progressNodes is the `progress` read-back: each reporting pane's published report, left to scratch.
    func progressNodes(of session: Session) -> [ControlPaneProgress]? {
        let slots: [(StatusPane, (any TerminalSurface)?)] = [(.left, session.surface), (.right, session.splitSurface),
                                                             (.scratch, session.scratchSurface)]
        let nodes = slots.compactMap { pane, surface -> ControlPaneProgress? in
            guard let surface, let progress = progressBook.published[surface.paneToken] else { return nil }
            return ControlPaneProgress(pane: pane.rawValue, state: progress.state.rawValue, percent: progress.percent)
        }
        return nodes.isEmpty ? nil : nodes
    }

    private func emitProgress(_ transition: ProgressTransition, session: Session, pane: StatusPane?, progress: PaneProgress?,
                              reason: ProgressClearReason?) {
        emitControlEvent(.progress, workspace: workspace(forSession: session.id)?.id, session: session.id,
                         payload: ControlEventPayload(name: session.displayName, pane: pane?.rawValue,
                                                     state: progress?.state.rawValue, transition: transition.rawValue,
                                                     percent: progress?.percent, reason: reason?.rawValue))
    }
}
