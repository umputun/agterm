import Foundation

/// AgentLease is one viewer's uninterrupted lead of a pane, which the agent asks opened during it belong to.
struct AgentLease: Equatable {
    let token: String
    let session: UUID
    let owner: Int
}

extension PresentationHub {
    /// agentClaimant is the viewer an agent ask for `pane` goes to: its lead claimant, when that takes agent asks.
    func agentClaimant(session: UUID, pane: UUID) -> Int? {
        leadClaimant(session: session, pane: pane).flatMap { supports(Self.askAgentKind, owner: $0) ? $0 : nil }
    }

    /// agentLeaseToken names `owner`'s lead of `pane`, the same for every ask opened during it.
    func agentLeaseToken(session: UUID, pane: UUID, owner: Int) -> String {
        if let lease = agentLeases[pane], lease.session == session, lease.owner == owner { return lease.token }
        let lease = AgentLease(token: UUID().uuidString, session: session, owner: owner)
        agentLeases[pane] = lease
        return lease.token
    }

    /// holdsAgentLease is whether `token` names the lead `pane` is under now.
    func holdsAgentLease(_ token: String, session: UUID, pane: UUID) -> Bool {
        guard let lease = agentLeases[pane], lease.token == token, lease.session == session else { return false }
        return agentClaimant(session: session, pane: pane) == lease.owner
    }

    /// revokeAgentLeases ends every lease `broken` picks.
    public func revokeAgentLeases(where broken: (_ pane: UUID) -> Bool) {
        // all removed first: ending an ask sends its dismissal, and a stalled viewer dropped by it comes back here
        let ended = agentLeases.filter { broken($0.key) }
        for pane in ended.keys { agentLeases[pane] = nil }
        for lease in ended.values { onAgentLeaseLost?(lease.session, lease.token) }
    }

    /// settleAgentLeases ends `session`'s leases whose viewer no longer leads their pane.
    func settleAgentLeases(session: UUID) {
        let kept = agentLeases.filter { $0.value.session != session || agentClaimant(session: session, pane: $0.key) == $0.value.owner }
        revokeAgentLeases { kept[$0] == nil }
    }
}
