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
    /// openAgentAsk holds `ask` for the phone list; with `token` only while that token is one the book issued, so a
    /// later step of the same call stays on the list and nothing else reopens it there.
    public func openAgentAsk(_ ask: PendingAsk, in session: Session, pane: UUID, token: String?,
                             window: WindowInfo.ID) -> AgentAskOpening {
        if let token, heldQuestions?.issued(token) != true { return .notPresented }
        return holdAgentAsk(ask, in: session, pane: pane, window: window)
    }

    /// holdAgentAsk keeps `ask` for the phone list while nobody views `pane`, and reserves nothing otherwise.
    func holdAgentAsk(_ ask: PendingAsk, in session: Session, pane: UUID, window: WindowInfo.ID) -> AgentAskOpening {
        guard let held = heldQuestions, session.content == .terminal, session.remoteHost == nil, !ask.expired(at: Date()),
              CatalogQuestion.fits(ask, pane: pane, in: session),
              held.admits(pane: pane, viewed: mayHoldQuestion?(session, pane) != true) else { return .notPresented }
        return .opened(token: held.hold(ask, session: session.id, pane: pane, window: window))
    }
}
