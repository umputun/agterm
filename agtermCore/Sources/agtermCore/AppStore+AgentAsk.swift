import Foundation

/// AgentAskOpening is what became of an agent ask.
public enum AgentAskOpening: Equatable, Sendable {
    /// opened carries the token the same agent's next ask passes back.
    case opened(token: String)
    case slotTaken
    case notPresented

    /// response is how both hosts answer `ask.agent`.
    public func response(_ ask: PendingAsk, pane: OverlayPane?) -> ControlResponse {
        switch self {
        case .opened(let token):
            var result = ControlResult(id: ask.id, pane: pane?.rawValue)
            result.token = token
            return ControlResponse(ok: true, result: result)
        case .slotTaken: return ControlResponse(ok: false, error: "ask already pending")
        case .notPresented: return ControlResponse(ok: false, error: "not presented")
        }
    }
}

// MARK: - Asks an agent's own question became, on the origin

extension AppStore {
    /// openAgentAsk hands `ask` to the viewer leading `pane` when that viewer takes agent asks, and reserves nothing
    /// otherwise. With `token` the lead must still be the one that token was given for.
    public func openAgentAsk(_ ask: PendingAsk, in session: Session, pane: UUID, token: String?,
                             window: WindowInfo.ID) -> AgentAskOpening {
        guard let hub = presentationHub, session.content == .terminal, !ask.expired(at: Date()), yieldsLead(pane),
              let owner = hub.agentClaimant(session: session.id, pane: pane) else { return .notPresented }
        if let token, !hub.holdsAgentLease(token, session: session.id, pane: pane) { return .notPresented }
        let request = PresentationAsk(ask, pane: .identity(pane), owner: owner, offer: hub.newOffer(toOwner: owner))
        guard askOfferRefusal(request, hub: hub) == nil, request.needsFormSupport || request.fitsFrames() else { return .notPresented }
        guard session.askPending == nil else { return .slotTaken }
        let lease = hub.agentLeaseToken(session: session.id, pane: pane, owner: owner)
        var ask = ask
        ask.agentToken = lease
        guard session.openAsk(ask, paneIdentity: pane, remoteOwner: owner, registry: askRegistry) else { return .slotTaken }
        askRegistry.register(id: ask.id, owner: .session(session.id, window: window))
        handOver(request, in: session, hub: hub)
        // a viewer that stalled on the request was dropped by it, and the ask ended with its lead
        guard session.askPending?.id == ask.id else { return .notPresented }
        return .opened(token: lease)
    }

    /// agentLeaseLost ends the ask opened under lease `token`; its agent then asks its question itself.
    public func agentLeaseLost(_ token: String, session id: UUID) {
        guard let session = session(withID: id), session.askPending?.agentToken == token else { return }
        endAgentAsk(session)
    }

    /// endAgentAsk cancels `session`'s pending ask when it is an agent's; false for any other.
    @discardableResult
    func endAgentAsk(_ session: Session) -> Bool {
        guard let ask = session.askPending, ask.agentToken != nil else { return false }
        return session.resolveAsk(id: ask.id, ControlAskResult(result: .cancelled))
    }

    /// agentAskStands is whether an agent's `ask` may still be answered: its lead never broke. True for any other ask.
    func agentAskStands(_ ask: PendingAsk, in session: Session) -> Bool {
        guard let token = ask.agentToken else { return true }
        guard let hub = presentationHub, let pane = session.askPaneIdentity else { return false }
        return yieldsLead(pane) && hub.holdsAgentLease(token, session: session.id, pane: pane)
    }

    // a Mac's own pane says whether another client leads it; a headless origin has no client of its own
    private func yieldsLead(_ pane: UUID) -> Bool { headless || ZmxLeadBook.shared.role(pane: pane) == .follower }
}
