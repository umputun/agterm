import Foundation

extension AppStore {
    /// reportProgress applies a terminal's OSC 9;4 report. `token` is the reporting surface's `progressToken`; the caller
    /// drops a report from a surface that no longer holds its slot. Emits `progress` on a transition only.
    public func reportProgress(_ report: ProgressReport, token: String, session: Session, now: Date = Date()) {
        guard case .update(let progress) = report else {
            clearProgress(token: token, reason: .remove)
            return
        }
        let pane = session.progressSlot(forToken: token)
        let transition = progressBook.report(progress, token: token, session: session.id, pane: pane, now: now)
        armProgressTick()
        guard let transition else { return }
        emitProgress(transition, session: session, pane: pane, progress: progress, reason: nil)
    }

    /// clearProgress drops `token`'s report and emits `cleared` with `reason`; a no-op when it holds none.
    public func clearProgress(token: String, reason: ProgressClearReason) {
        guard let entry = progressBook.remove(token), let session = session(withID: entry.session) else { return }
        emitProgress(.cleared, session: session, pane: session.progressSlot(forToken: token) ?? entry.pane, progress: nil, reason: reason)
    }

    /// clearProgress drops the report `surface` holds; a no-op for nil. Called before the surface leaves its slot,
    /// so the `cleared` event names the slot it held.
    func clearProgress(of surface: (any TerminalSurface)?, reason: ProgressClearReason) {
        guard let surface else { return }
        clearProgress(token: surface.progressToken, reason: reason)
    }

    /// clearProgress drops every report `session`'s terminals hold, overlays included.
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
            emitProgress(.cleared, session: session, pane: session.progressSlot(forToken: token) ?? entry.pane, progress: nil,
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

    /// shownProgress is what `session`'s row shows: the report of the terminal on top (a shown program overlay,
    /// the scratch, the focused pane's overlay, then the pane), and nothing when that terminal reports nothing.
    /// Under a shown page the row keeps the scratch while it stays visible beneath the page, else the focused pane.
    public func shownProgress(of session: Session) -> ShownProgress? {
        // read before the surface: its slots are not observed, so a read that stopped at a missing surface
        // would never re-run when that surface arrived and reported
        let published = progressBook.published
        let onTop: (any TerminalSurface)?
        if session.topmostHtmlOverlay == nil {
            onTop = session.topmostSurface
        } else {
            // a full session page hides the scratch along with the panes
            onTop = session.scratchActive && !session.fullOverlayVisible ? session.scratchSurface : session.activeSurface
        }
        guard let surface = onTop, let progress = published[surface.progressToken],
              let pane = session.progressSlot(of: surface) else { return nil }
        return ShownProgress(pane: pane, progress: progress)
    }

    /// progressNodes is the `progress` read-back: each reporting terminal's published report, panes then overlays.
    func progressNodes(of session: Session) -> [ControlPaneProgress]? {
        let nodes = TerminalZoomSurface.allCases.compactMap { slot -> ControlPaneProgress? in
            guard let surface = slot.surface(in: session), let progress = progressBook.published[surface.progressToken] else {
                return nil
            }
            return ControlPaneProgress(pane: slot.rawValue, state: progress.state.rawValue, percent: progress.percent)
        }
        return nodes.isEmpty ? nil : nodes
    }

    private func emitProgress(_ transition: ProgressTransition, session: Session, pane: TerminalZoomSurface?, progress: PaneProgress?,
                              reason: ProgressClearReason?) {
        emitControlEvent(.progress, workspace: workspace(forSession: session.id)?.id, session: session.id,
                         payload: ControlEventPayload(name: session.displayName, pane: pane?.rawValue,
                                                     state: progress?.state.rawValue, transition: transition.rawValue,
                                                     percent: progress?.percent, reason: reason?.rawValue))
    }
}

extension Session {
    /// progressSlot is the slot `surface` holds now, among the six terminals that report progress.
    public func progressSlot(of surface: any TerminalSurface) -> TerminalZoomSurface? {
        TerminalZoomSurface.allCases.first { $0.surface(in: self) === surface }
    }

    /// progressSlot resolves a report's token to the slot its surface holds now, or the pane a surfaceless
    /// pane identity names, as `paneRole(forToken:)` does; nil for an empty or unknown token.
    func progressSlot(forToken token: String) -> TerminalZoomSurface? {
        guard !token.isEmpty else { return nil }
        if let slot = TerminalZoomSurface.allCases.first(where: { $0.surface(in: self)?.progressToken == token }) { return slot }
        return paneRole(forToken: token).flatMap { TerminalZoomSurface(rawValue: $0.rawValue) }
    }
}
