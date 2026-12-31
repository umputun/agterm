import Foundation

/// AgentAskOpening is what became of an agent ask.
public enum AgentAskOpening: Equatable, Sendable {
    /// opened carries the token the same agent's next ask passes back.
    case opened(token: String)
    case notPresented

    /// response is how both hosts answer `ask.agent`.
    public func response(_ ask: PendingAsk, pane: OverlayPane?) -> ControlResponse {
        switch self {
        case .opened(let token):
            var result = ControlResult(id: ask.id, pane: pane?.rawValue)
            result.token = token
            return ControlResponse(ok: true, result: result)
        case .notPresented: return ControlResponse(ok: false, error: "not presented")
        }
    }
}

// MARK: - Asks an agent's own question became, on the origin

extension AppStore {
    /// openAgentAsk holds `ask` for the phone list by `holdAgentAsk`'s rule. A `token` must be one the book issued, so
    /// a later step of a call this host does not know, as after a restart, is refused.
    public func openAgentAsk(_ ask: PendingAsk, in session: Session, pane: UUID, token: String?,
                             window: WindowInfo.ID) -> AgentAskOpening {
        if let token, heldQuestions?.issued(token) != true { return .notPresented }
        return holdAgentAsk(ask, in: session, pane: pane, window: window)
    }

    /// holdAgentAsk keeps `ask` for the phone list while `mayHoldQuestion` allows it, and reserves nothing otherwise.
    func holdAgentAsk(_ ask: PendingAsk, in session: Session, pane: UUID, window: WindowInfo.ID) -> AgentAskOpening {
        guard let held = heldQuestions, session.content == .terminal, session.remoteHost == nil, !ask.expired(at: Date()),
              CatalogQuestion.fits(ask, pane: pane, in: session),
              held.admits(pane: pane, viewed: mayHoldQuestion?(session, pane) != true) else { return .notPresented }
        let token = held.hold(ask, session: session.id, pane: pane, window: window)
        noteSnoozeEpisode(session)
        notePhoneWaiting(session, pane: pane, blocked: false)
        return .opened(token: token)
    }

    /// notePhoneWaiting tells the phone push that `pane` waits on the user. Only this host's live terminal sessions
    /// count, in their primary or split pane: never a scratch pane or a row mirroring another host. The alert points
    /// at the session's held question and its pane when there is one, else at the pane blocked when it is built; a
    /// block left only in the scratch pane sends nothing.
    func notePhoneWaiting(_ session: Session, pane: UUID, blocked: Bool) {
        guard let push = phonePush, Self.pushes(pane, in: session) else { return }
        let id = session.id
        push.waiting(id, blocked: blocked, held: snoozeHoldsDelivery(session)) { [weak self] in
            guard let self, let session = self.session(withID: id), !snoozeHoldsDelivery(session) else { return nil }
            let hold = heldQuestions?.held.first { $0.session == id }
            if let hold, hold.ask.expired(at: Date()) { return nil }
            guard let target = hold?.pane ?? Self.blockedPane(of: session), Self.pushes(target, in: session), heldQuestions?.phoneOpen(pane: target) != true else { return nil }
            return PhonePush.Target(session: id, pane: target, sessionName: session.displayName, question: hold?.ask.id,
                                    expires: hold?.ask.deadline)
        }
    }

    private static func blockedPane(of session: Session) -> UUID? {
        guard session.agentIndicator.status == .blocked else { return nil }
        switch session.agentIndicator.normalizedPane(hasSplit: session.hasSplit) ?? .left {
        case .left: return session.terminalIdentity
        case .right: return session.splitPaneIdentity
        default: return nil
        }
    }

    private static func pushes(_ pane: UUID, in session: Session) -> Bool {
        session.content == .terminal && !session.ended && session.remoteHost == nil && session.remotePresentation == nil
            && (pane == session.paneIdentity || (session.hasSplit && pane == session.splitPaneIdentity))
    }
}
