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
            if !sendsLayouts { attachWithoutWait(row, in: store) }
        case .connecting, .failed:
            // a paused stream waits for the user, since another login is another prompt from the SSH agent, and a
            // restored row's own check answers the same question
            guard !state.connection.pausesStream, !row.awaitsOriginCheck, !waitingPanes(of: row).isEmpty, waitingOriginChecks.insert(id).inserted else { return }
            Task { await checkWaitingOrigin(id) }
        case .unsupported: break
        }
    }

    /// checkWaitingOrigin ends row `id` when its Mac origin answers that it has no such session, and closes a waiting split
    /// or scratch that went before the session's window was closed there. agterm-server claims only running panes and keeps
    /// the session of lost ones, so its panes attach without the wait and read as ended. Anything else leaves the wait,
    /// and the stream's next failure asks again.
    func checkWaitingOrigin(_ id: UUID) async {
        defer { waitingOriginChecks.remove(id) }
        guard let row = library.store(forSession: id)?.session(withID: id), let host = row.remoteHost,
              let session = row.remoteSessionID?.lowercased(), let claims = await claimsWithoutSession(session, host: host, row: row),
              let store = library.store(forSession: id), store.session(withID: id) === row,
              let state = row.remotePresentation, state.connection != .connected, !state.originEnded else { return }
        let waiting = waitingPanes(of: row)
        guard !waiting.isEmpty else { return }
        guard claims.contains(where: { $0.sessionID?.lowercased() == session }) else {
            return state.binding.originHeadless ? attachWithoutWait(row, in: store) : originSessionEnded(id)
        }
        let waits = Set(waiting.map(\.pane))
        guard let layout = state.layoutWithoutLost(panes: [row.terminalIdentity, row.splitPaneIdentity].compactMap { $0 }, waiting: waits,
                                                   scratchWaits: row.scratchClientIdentity.map(waits.contains) == true,
                                                   claimed: Set(claims.map(\.daemon))) else { return }
        agtermApp.applyRemoteLayout(layout, store: store, sessionID: id, attach: self)
    }

    /// claimsWithoutSession is what `host` claims once its tree leaves `session` out, as `checkRestoredOrigin` asks;
    /// nil when the tree still lists it, the answer is incomplete, or the agent refused `row`'s stream meanwhile, since
    /// the second question is another login.
    private func claimsWithoutSession(_ session: String, host: String, row: Session) async -> [ControlZmxEntry]? {
        let discovery = await remoteTree(host: host)
        guard discovery.ok, let tree = discovery.result?.remote, !tree.sessions.contains(where: { $0.id.lowercased() == session }),
              row.remotePresentation?.connection.pausesStream == false,
              let inventory = await originInventory(host), inventory.inventoryComplete else { return nil }
        return inventory.entries.filter { $0.sessionID != nil }
    }

    /// attachWithoutWait attaches the waiting panes of `row` again, once `originMayStart` no longer holds for them.
    private func attachWithoutWait(_ row: Session, in store: AppStore) {
        for (pane, view) in waitingPanes(of: row) {
            guard let lead = ZmxLeadBook.shared.states[pane],
                  PaneLead.reconnect?(view, lead.role != nil || lead.reattaching, lead.reclaimAfterDrop) == true else { continue }
            store.remotePaneResumed(pane, forSession: row.id)
        }
    }

    private func waitingPanes(of row: Session) -> [(pane: UUID, view: GhosttySurfaceView)] {
        [(row.terminalIdentity, row.surface), (row.splitPaneIdentity, row.splitSurface), (row.scratchClientIdentity, row.scratchSurface)]
            .compactMap { pane, surface in
                guard let pane, ZmxLeadBook.shared.awaitsDaemon(pane: pane), let view = surface as? GhosttySurfaceView else { return nil }
                return (pane, view)
            }
    }
}
