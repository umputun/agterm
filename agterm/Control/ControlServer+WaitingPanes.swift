import Foundation
import agtermCore

/// Ends the wait of a remote pane whose origin will never start it, when no layout can say so.
extension ControlServer {
    /// settleWaitingPanes runs when a pane of row `id` starts to wait and when the row's stream connects or fails. A
    /// connected origin that sends no layouts gets the panes attached without the wait; one with no stream up is asked
    /// whether it still has the session, since a relaunched origin refuses the stream without an `ended`.
    func settleWaitingPanes(of id: UUID) {
        guard let store = library.store(forSession: id), let row = store.session(withID: id),
              let state = row.remotePresentation, !state.originEnded else { return }
        switch state.connection {
        case .connected:
            let sendsLayouts = remoteClients[id]?.originSupports("layout") == true
            store.setOriginSendsLayouts(sendsLayouts, forSession: id)
            guard !sendsLayouts else { return }
            for (pane, view) in waitingPanes(of: row) {
                guard let lead = ZmxLeadBook.shared.states[pane],
                      PaneLead.reconnect?(view, lead.role != nil || lead.reattaching, lead.reclaimAfterDrop) == true else { continue }
                store.remotePaneResumed(pane, forSession: id)
            }
        case .connecting, .failed:
            // a restored row's own check answers the same question
            guard !row.awaitsOriginCheck, !waitingPanes(of: row).isEmpty, waitingOriginChecks.insert(id).inserted else { return }
            Task { await checkWaitingOrigin(id) }
        case .unsupported: break
        }
    }

    /// checkWaitingOrigin ends row `id` when its origin answers that it has no such session. Anything else leaves the
    /// wait, and the stream's next failure asks again.
    func checkWaitingOrigin(_ id: UUID) async {
        defer { waitingOriginChecks.remove(id) }
        guard let row = library.store(forSession: id)?.session(withID: id), let host = row.remoteHost,
              let session = row.remoteSessionID, await originLost(session, host: host),
              let state = row.remotePresentation, state.connection != .connected, !state.originEnded,
              library.store(forSession: id)?.session(withID: id) === row, !waitingPanes(of: row).isEmpty else { return }
        originSessionEnded(id)
    }

    /// originLost is whether `host` answers that it has no `session`, by the rule `checkRestoredOrigin` closes a row on.
    private func originLost(_ session: String, host: String) async -> Bool {
        let key = session.lowercased()
        let discovery = await remoteTree(host: host)
        guard discovery.ok, let tree = discovery.result?.remote, !tree.sessions.contains(where: { $0.id.lowercased() == key }),
              let inventory = await originInventory(host), inventory.inventoryComplete else { return false }
        return !inventory.entries.contains { $0.sessionID?.lowercased() == key }
    }

    private func waitingPanes(of row: Session) -> [(pane: UUID, view: GhosttySurfaceView)] {
        [(row.paneIdentity, row.surface), (row.splitPaneIdentity, row.splitSurface), (row.scratchClientIdentity, row.scratchSurface)]
            .compactMap { pane, surface in
                guard let pane, ZmxLeadBook.shared.awaitsDaemon(pane: pane), let view = surface as? GhosttySurfaceView else { return nil }
                return (pane, view)
            }
    }
}
