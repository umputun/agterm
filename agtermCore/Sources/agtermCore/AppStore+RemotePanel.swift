import Foundation
import Observation

/// PanelStateSource reads what an open panel shows of its session, wherever that session is now; nil while it is gone.
public typealias PanelStateSource = @MainActor (SessionPanel) -> PresentationPanelState?

// MARK: - A session panel on the origin

extension AppStore {
    /// openPanel shows `shown`, a session of `shownStore`, over `sessionID`: on the viewer leading that session, else
    /// here. Nil once open, else the refusal.
    public func openPanel(_ sessionID: UUID, showing shown: UUID, in shownStore: AppStore, options: ControlSessionPanelOpenOptions,
                          state: @escaping PanelStateSource) -> String? {
        guard sessionID != shown else { return SessionPanelError.itself }
        guard let session = session(withID: sessionID), !session.overlayHidden(nil) else { return OverlayVisibilityError.hidden }
        guard var panel = shownStore.panel(showing: shown) else { return SessionPanelError.noPanes }
        panel.titleBar = options.titleBar
        let owner = remoteRecipient(session, paneIdentity: nil, for: .overlay)
        guard owner != nil || !headless else { return OverlayResultError.noViewer }
        guard session.remoteOverlays.slot(nil) == nil, !localOverlayHolds(nil, in: session) else { return OverlayResultError.slotTaken }
        if let owner { return handPanel(panel, to: owner, over: session, options: options, state: state) }
        openSessionPanel(sessionID, panel: panel, sizePercent: options.sizePercent, points: options.points)
        if options.follow { followSession(sessionID) }
        return nil
    }

    private func handPanel(_ panel: SessionPanel, to owner: Int, over session: Session, options: ControlSessionPanelOpenOptions,
                           state: @escaping PanelStateSource) -> String? {
        guard let hub = presentationHub, hub.supports(PresentationHub.sessionPanelKind, owner: owner) else { return SessionPanelError.oldViewer }
        guard panel.panes.allSatisfy({ $0.source.remoteRow == nil }) else { return SessionPanelError.thirdHost }
        guard let sent = state(panel) else { return SessionPanelError.noPanes }
        // a HUD yields the session-wide slot to a panel, as it does to a local one
        if session.hudActive { closeHud(session.id) }
        let job = UUID().uuidString
        var slot = RemoteOverlaySlot(job: job, pane: nil, owner: owner, sizePercent: options.sizePercent)
        slot.points = options.points
        slot.panel = RemotePanel(session: panel.session, panes: Set(panel.panes.map(\.sourcePane)), sent: sent)
        trackingSlots(of: session) { session.remoteOverlays.reserve(slot) }
        clearOverlayExitCode(nil, in: session)
        let request = PresentationSessionPanel(job: job, panel: panel, sizePercent: options.sizePercent, points: options.points,
                                               follow: options.follow, state: sent)
        guard hub.send(.panelRequest(request), toOwner: owner) else {
            trackingSlots(of: session) { session.remoteOverlays.remove(job: job) }
            return OverlayResultError.viewerGone
        }
        trackPanel(panel, job: job, over: session.id, state: state)
        return nil
    }

    private func trackPanel(_ panel: SessionPanel, job: String, over sessionID: UUID, state: @escaping PanelStateSource) {
        withObservationTracking {
            _ = session(withID: sessionID)?.remoteOverlays.slot(job: job)
            _ = state(panel)
        } onChange: { [weak self] in
            Task { @MainActor in self?.refreshPanel(panel, job: job, over: sessionID, state: state) }
        }
    }

    private func refreshPanel(_ panel: SessionPanel, job: String, over sessionID: UUID, state: @escaping PanelStateSource) {
        guard let session = session(withID: sessionID), let slot = session.remoteOverlays.slot(job: job), let owner = slot.owner,
              let sent = slot.panel?.sent else { return }
        let current = state(panel) ?? sent
        if current != sent { session.remoteOverlays.update(job: job) { $0.panel?.sent = current } }
        // armed between the two: tracking reads the slot, which storing `sent` changes and a failed send frees
        trackPanel(panel, job: job, over: sessionID, state: state)
        if current != sent {
            presentationHub?.send(.panelState(PresentationPanelUpdate(job: job, state: current)), toOwner: owner)
        }
    }

    /// panelState reads the state of `panel`, a panel of a session of this store in the window named `window`.
    public func panelState(of panel: SessionPanel, window: String?) -> PresentationPanelState? {
        guard let session = session(withID: panel.session) else { return nil }
        let held = heldQuestions?.heldPanes[session.id] ?? []
        return PresentationPanelState(held: held.intersection(panel.panes.map(\.sourcePane)), title: panel.titleBar ? .init(
            workspace: workspace(forSession: session.id)?.name, session: session.displayName, window: window,
            context: session.effectiveContext) : nil)
    }

    /// sessionTyped is the session viewer `sender` typed into through its panel over `sessionID`, nil when that viewer
    /// shows no such pane there.
    public func sessionTyped(_ typed: PresentationPanelTyped, over sessionID: UUID, from sender: Int) -> UUID? {
        guard let slot = session(withID: sessionID)?.remoteOverlays.slot(job: typed.job), slot.owner == sender,
              let panel = slot.panel, panel.panes.contains(typed.pane) else { return nil }
        return panel.session
    }

    /// applyPanelTyped gives typing in another Mac's panel the effects it has in the shown session itself, `id` here.
    public func applyPanelTyped(_ typed: PresentationPanelTyped, forSession id: UUID, reset: StatusReset, badgeReset: StatusReset) {
        if typed.reason == PresentationPanelTyped.handBack {
            heldQuestions?.handBack(pane: typed.pane)
            return
        }
        guard let reason = typed.keystroke.map(PresentationClearReason.init) else { return }
        applyPresenterClear(PresentationStatusClear(reason: reason, pane: .identity(typed.pane)), forSession: id, reset: reset)
        applyPresenterSeen(PresentationSeen(reason: reason), forSession: id, badgeReset: badgeReset)
    }
}

// MARK: - A session panel another host opened here

extension AppStore {
    /// presentReplicaPanel shows the panel `id`'s origin handed over, attaching its panes on the row's own host.
    /// `closed` is the session's one replica callback, shared with its program overlays. False when it cannot be shown.
    public func presentReplicaPanel(_ request: PresentationSessionPanel, forSession id: UUID,
                                    closed: @escaping @MainActor (String) -> Void) -> Bool {
        guard let session = session(withID: id), let origin = session.remotePresentation?.binding.origin,
              (1...2).contains(request.panes.count), Set(request.panes).count == request.panes.count else { return false }
        let panes = request.panes.map {
            SessionPanel.Pane(sourcePane: $0, source: .remote(row: id, origin: origin, daemon: ZmxSupport.daemonName(for: $0)))
        }
        var panel = SessionPanel(session: request.session, name: TerminalText.sanitized(request.name), panes: panes, axis: request.axis,
                                 ratio: request.ratio, secondFocused: request.secondFocused)
        panel.titleBar = request.state.title != nil
        panel.handOver = SessionPanel.HandOver(state: request.state)
        guard openSessionPanel(id, panel: panel, sizePercent: request.sizePercent, points: request.points) else { return false }
        session.setOverlayReplica(OverlayReplica(job: request.job), pane: nil)
        session.onReplicaOverlayClosed = closed
        if request.follow { followSession(id) }
        return true
    }

    public func applyPanelState(_ update: PresentationPanelUpdate, forSession id: UUID) {
        guard let session = session(withID: id), session.overlayReplica?.job == update.job else { return }
        session.sessionPanel?.handOver?.update(update.state)
    }

    /// reportPanelKey tells the origin a key went to its `pane` in the panel over `id`.
    public func reportPanelKey(_ keystroke: StatusKeystroke, pane: UUID, forSession id: UUID) {
        guard let job = session(withID: id)?.overlayReplica?.job else { return }
        _ = onOriginFrame?(id, .panelTyped(PresentationPanelTyped(job: job, pane: pane, keystroke: keystroke)))
    }

    /// handBackPanelQuestion returns the question held for the origin's `pane` to its agent; false when none is held
    /// there, and the key goes to the program.
    public func handBackPanelQuestion(pane: UUID, forSession id: UUID) -> Bool {
        guard let session = session(withID: id), let job = session.overlayReplica?.job,
              session.sessionPanel?.handOver?.takeHeld(pane) == true else { return false }
        _ = onOriginFrame?(id, .panelTyped(PresentationPanelTyped(job: job, pane: pane, keystroke: nil)))
        return true
    }
}
