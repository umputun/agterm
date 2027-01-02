import Foundation

extension AppStore {
    /// reportProgress applies an OSC 9;4 report or a `session.progress` write under `token`, the slot's `progressToken`;
    /// the OSC caller drops a report from a surface that no longer holds its slot. Emits `progress` on a transition only.
    public func reportProgress(_ report: ProgressReport, token: String, session: Session, now: Date = Date()) {
        guard case .update(let progress) = report else {
            clearProgress(token: token, reason: .remove)
            return
        }
        recordProgress(progress, token: token, session: session, now: now, lifetime: ProgressBook.lifetime)
    }

    func recordProgress(_ progress: PaneProgress, token: String, session: Session, now: Date, lifetime: TimeInterval) {
        let pane = session.progressSlot(forToken: token)
        let transition = progressBook.report(progress, token: token, session: session.id, pane: pane, now: now, lifetime: lifetime)
        armProgressTick()
        guard let transition else { return }
        emitProgress(transition, session: session, pane: pane, progress: progress, reason: nil)
    }

    /// writeProgress applies a `session.progress` write to the terminal it addresses and returns that terminal's
    /// slot. The write shares the terminal's entry with its own OSC 9;4 reports, so the latest of either shows.
    public func writeProgress(_ write: ControlProgressWrite, session: Session, now: Date = Date())
        -> Result<TerminalZoomSurface, ProgressWriteRefusal> {
        var slot = write.pane
        if let paneID = write.paneID {
            // strict: a stale id falling back to `pane` would draw on a pane that never reported
            guard let resolved = session.paneRole(forToken: paneID).flatMap({ TerminalZoomSurface(rawValue: $0.rawValue) }) else {
                return .failure(ProgressWriteRefusal(message: "unknown pane id: \(paneID)"))
            }
            slot = resolved
        }
        if let reserved = remoteOverlaySlot(slot, in: session) { return sendJobProgress(write.report, to: reserved, slot: slot) }
        guard let token = progressWriteToken(of: session, slot: slot) else {
            return .failure(.noTerminal(slot))
        }
        reportProgress(write.report, token: token, session: session, now: now)
        publishProgressWrite(token: token, slot: slot, session: session, now: now)
        return .success(slot)
    }

    /// progressWriteToken is the key a command writes `slot` under: a realized surface's token, else a pane whose
    /// daemon runs, which this Mac owns or a headless store backs. An attached row's pane, an overlay without a
    /// realized program, a HUD and a terminal held at its exit prompt have none, nor does a structural identity
    /// whose shell is gone.
    func progressWriteToken(of session: Session, slot: TerminalZoomSurface) -> String? {
        if slot == .overlay, !session.programOverlayActive || session.sessionPanel != nil { return nil }
        if let surface = slot.surface(in: session), surface.isRealized, !surface.progressToken.isEmpty {
            // a held exit already cleared its report, and a later write would put the bar back over a dead program
            return surface.childExitHeld ? nil : surface.progressToken
        }
        let pane: CommandContext.Pane
        let identity: UUID?
        switch slot {
        case .primary: (pane, identity) = (.left, session.terminalIdentity)
        case .split: (pane, identity) = (.right, session.openSplitIdentity)
        case .scratch: (pane, identity) = (.scratch, session.localScratchIdentity)
        case .overlay, .overlayLeft, .overlayRight, .overlayScratch: return nil
        }
        if headless {
            let token = session.paneToken(for: pane)
            return token.isEmpty ? nil : token
        }
        guard let identity, session.locallyManagedPaneIdentities.contains(identity),
              case .running = daemonProbe?(identity) else { return nil }
        return identity.uuidString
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

    /// clearPaneProgress drops the primary's and the split's reports, surface or not, and leaves the scratch's,
    /// which runs on its own.
    func clearPaneProgress(of session: Session, reason: ProgressClearReason) {
        [TerminalZoomSurface.primary, .split].compactMap(session.progressToken(of:)).forEach { clearProgress(token: $0, reason: reason) }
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
        // read before the slot: an overlay's surface is not observed, so a read that stopped at a missing one
        // would never re-run when it arrived and reported
        let published = progressBook.published
        guard let slot = session.progressSlotOnTop, let token = session.progressToken(of: slot),
              let progress = published[token] else { return nil }
        return ShownProgress(pane: slot, progress: progress)
    }

    /// progressNodes is the `progress` read-back: each reporting terminal's published report, panes then overlays.
    func progressNodes(of session: Session) -> [ControlPaneProgress]? {
        let nodes = TerminalZoomSurface.allCases.compactMap { slot -> ControlPaneProgress? in
            guard let token = session.progressToken(of: slot), let progress = progressBook.published[token] else { return nil }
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
    /// progressSlotOnTop is the slot whose report the row shows, chosen from observed state rather than from the
    /// surfaces: a focused pane whose surface is not realized yet still names its own slot.
    var progressSlotOnTop: TerminalZoomSurface? {
        let pane: TerminalZoomSurface = focusedPane == .right ? .split : .primary
        if topmostHtmlOverlay != nil {
            // a full session page hides the scratch along with the panes
            return scratchActive && !fullOverlayVisible ? .scratch : pane
        }
        if programOverlayVisible, sessionPanel == nil { return .overlay }
        if let overlay = topmostOverlayPane { return overlay.zoomSurface }
        if scratchActive { return .scratch }
        return pane
    }

    /// progressToken is `slot`'s progress book key: its surface's token when the slot has a surface, else the pane
    /// identity that surface will carry, so a report written before mount stays its report after. An overlay has no
    /// identity of its own, and an ordinary scratch's token exists only on its surface.
    func progressToken(of slot: TerminalZoomSurface) -> String? {
        if let surface = slot.surface(in: self) { return surface.progressToken }
        switch slot {
        case .primary: return terminalIdentity?.uuidString
        case .split: return openSplitIdentity?.uuidString
        case .scratch: return scratchClientIdentity?.uuidString
        case .overlay, .overlayLeft, .overlayRight, .overlayScratch: return nil
        }
    }

    /// progressSlot is the slot `surface` holds now, among the terminals that report progress.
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

/// ProgressWriteRefusal is why a `session.progress` write changed nothing.
public struct ProgressWriteRefusal: Error, Equatable, Sendable {
    public let message: String

    static func noTerminal(_ slot: TerminalZoomSurface) -> Self { Self(message: "no running terminal in \(slot.rawValue)") }
}
