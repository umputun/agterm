import Foundation

/// RemoteAttachLines builds the command attaching an origin daemon into a row attached from another host, for a pane
/// or scratch the origin added after the attach.
@MainActor
public protocol RemoteAttachLines: AnyObject {
    func paneAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID) -> String
    /// paneAttach(_:daemon:local:claim:) takes the pane's lead when `claim` is set, for a split this Mac asked for.
    func paneAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID, claim: Bool) -> String
    func scratchAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID) -> String
    /// scratchAttach(_:daemon:local:reclaim:) attaches a scratch again after its link dropped, taking back the lead the
    /// attach whose nonce is `reclaim` held then if nobody used it since.
    func scratchAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID, reclaim: String?) -> String
}

extension RemoteAttachLines {
    public func paneAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID, claim _: Bool) -> String {
        paneAttach(origin, daemon: daemon, local: local)
    }

    public func scratchAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID, reclaim _: String?) -> String {
        scratchAttach(origin, daemon: daemon, local: local)
    }
}

/// PanePlaces is where a row's panes are on screen; the axis of a hidden split places nothing.
@MainActor
private struct PanePlaces: Equatable {
    let primary: UUID
    let split: UUID?
    let shownAxis: SplitAxis?

    init(_ session: Session) {
        primary = session.paneIdentity
        split = session.openSplitIdentity
        shownAxis = session.isSplit ? session.splitAxis : nil
    }
}

extension AppStore {
    /// applyRemoteLayout applies layout to the row's replicas, attaching a split or scratch the origin added after
    /// the attach, and returns local identities eligible for confirmed-removal handling.
    @discardableResult
    public func applyRemoteLayout(_ layout: PresentationLayout, forSession id: UUID, attach: RemoteAttachLines,
                                  now: Date = Date()) -> [UUID] {
        guard layout.isValid, let session = session(withID: id),
              let binding = session.remotePresentation?.binding, !binding.catalogOwned else { return [] }
        session.remotePresentation?.layout = layout
        session.remotePresentation?.expireSplitGrant(now: now)
        movingRemotePanes(of: session) {
            if let origin = binding.origin {
                addOriginSplit(session, layout: layout, binding: binding, origin: origin, attach: attach)
                applyOriginScratch(session, layout: layout, binding: binding, origin: origin, attach: attach)
            }
            arrangeMappedPair(session, as: layout)
        }
        return [session.splitPaneIdentity, session.paneIdentity].compactMap { $0 }.filter {
            canCloseRemovedRemotePane($0, forSession: id)
        }
    }

    /// missesOriginPane is whether row `id`'s origin has a split of which this Mac shows one pane.
    public func missesOriginPane(forSession id: UUID) -> Bool {
        guard let session = session(withID: id), !session.hasSplit, let state = session.remotePresentation else { return false }
        // saved mappings keep a pane the origin has since replaced
        return state.layout.map { $0.panes.count == 2 } ?? (state.binding.daemonsByPane.count >= 2)
    }

    /// expectSplit notes a request to row `id`'s origin for the split this Mac does not show, called before it is sent:
    /// the layout can beat the reply. With `leads` the pane arrives led and focused here. It answers the note's token,
    /// nil when there is nothing to note.
    @discardableResult
    public func expectSplit(forSession id: UUID, leads: Bool = true) -> UUID? {
        guard let session = session(withID: id), !session.hasSplit, let state = session.remotePresentation,
              state.connection == .connected, state.layout != nil else { return nil }
        let request = UUID()
        session.remotePresentation?.splitRequests[request] = leads
        return request
    }

    /// dropExpectedSplit forgets the noted `request` once it was refused or its outcome is unknown.
    public func dropExpectedSplit(_ request: UUID, forSession id: UUID) {
        session(withID: id)?.remotePresentation?.splitRequests[request] = nil
    }

    /// awaitsSplit is false once `request` was forgotten, as a dropped stream does, even one that is back up.
    public func awaitsSplit(_ request: UUID, forSession id: UUID) -> Bool {
        session(withID: id)?.remotePresentation?.splitRequests[request] != nil
    }

    /// grantExpectedSplit records that the origin carried the noted `request` out, and returns the layout to apply again when
    /// it already showed the split, for which it publishes nothing.
    public func grantExpectedSplit(_ request: UUID, forSession id: UUID, now: Date = Date()) -> PresentationLayout? {
        guard let state = session(withID: id)?.remotePresentation, state.splitRequests[request] != nil else { return nil }
        session(withID: id)?.remotePresentation?.grantSplit(request, now: now)
        return missesOriginPane(forSession: id) && state.layout?.shown == true ? state.layout : nil
    }

    /// attachOriginAdditions attaches a pane the saved layout lists once a removal here freed the split slot for it.
    public func attachOriginAdditions(forSession id: UUID, attach: RemoteAttachLines) {
        guard let session = session(withID: id), let state = session.remotePresentation, !state.binding.catalogOwned,
              !state.originEnded, let origin = state.binding.origin, let layout = state.layout else { return }
        session.remotePresentation?.expireSplitGrant(now: Date())
        movingRemotePanes(of: session) {
            addOriginSplit(session, layout: layout, binding: state.binding, origin: origin, attach: attach)
            arrangeMappedPair(session, as: layout)
        }
    }

    /// applyMissedHide retries a hide skipped before both panes were realized.
    public func applyMissedHide(forSession id: UUID) {
        guard let session = session(withID: id), session.isSplit, let layout = session.remotePresentation?.layout, !layout.shown else { return }
        movingRemotePanes(of: session) { arrangeMappedPair(session, as: layout) }
    }

    func movingRemotePanes<Result>(of session: Session, _ change: () -> Result) -> Result {
        let before = PanePlaces(session)
        let result = change()
        if PanePlaces(session) != before { onRemotePanesMoved?(session) }
        return result
    }

    private func arrangeMappedPair(_ session: Session, as layout: PresentationLayout) {
        guard let binding = session.remotePresentation?.binding, session.hasSplit, let split = session.splitPaneIdentity,
              let primaryOrigin = binding.remotePane(forLocal: session.paneIdentity),
              let splitOrigin = binding.remotePane(forLocal: split),
              Set(layout.panes) == Set([primaryOrigin, splitOrigin]) else { return }
        // a replica whose attach has not realized its surface yet moves as a slot, as a catalog row's does
        let realized = session.surface?.isRealized == true && session.splitSurface?.isRealized == true
        if layout.primary == splitOrigin {
            guard swapPanes(session.id, allowingUnrealized: !realized) == nil else { return }
        }
        // hiding an unrealized pane strands its pending lead claim, so the hide and its axis wait for applyMissedHide
        guard realized || layout.shown || !session.isSplit else { return }
        if let axis = layout.axis.flatMap(SplitAxis.init(rawValue:)) { session.splitAxis = axis }
        setSplitVisibility(session.id, shown: layout.shown)
    }

    /// addOriginSplit attaches a pane the origin added after the attach into the row's empty split slot. A pane the
    /// binding already maps was closed here, and comes back only for a request from here that the origin carried out.
    private func addOriginSplit(_ session: Session, layout: PresentationLayout, binding: RemoteBinding,
                                origin: RemoteBinding.Origin, attach: RemoteAttachLines) {
        guard !session.hasSplit else { return }
        let returning = layout.shown && session.remotePresentation?.splitGrant != nil
        guard let added = layout.panes.first(where: { binding.localPane(forRemote: $0) == nil })
            ?? layout.panes.first(where: { returning && binding.localPane(forRemote: $0) != session.paneIdentity }) else { return }
        dropPreparedSplit(of: session)
        let local = UUID()
        let daemon = ZmxSupport.daemonName(for: added)
        let requested = layout.shown && session.remotePresentation?.splitRequested == true
        session.remotePresentation?.binding = binding.adding(local: local, daemon: daemon)
        session.remotePresentation?.splitRequests = [:]
        session.remotePresentation?.splitGrant = nil
        session.createSplitTerminal(id: local, initialCommand: attach.paneAttach(origin, daemon: daemon, local: local, claim: requested),
                                    commandWait: true)
        session.hasSplit = true
        session.splitFocused = requested
        session.splitAxis = layout.axis.flatMap(SplitAxis.init(rawValue:)) ?? .leftRight
        session.isSplit = layout.shown
        returnRemoteStatus(to: local, of: session)
        if layout.shown { emitPaneVisibility(.paneSplit, session: session, shown: true) }
        save()
        scheduleTreeChanged()
    }

    /// applyOriginScratch keeps a row's scratch on its origin's once the origin publishes one: a shown one attaches
    /// its daemon, a hidden one keeps its surface, and a replaced or gone one, or a scratch of this Mac's, closes.
    private func applyOriginScratch(_ session: Session, layout: PresentationLayout, binding: RemoteBinding,
                                    origin: RemoteBinding.Origin, attach: RemoteAttachLines) {
        guard let shown = layout.scratchShown else { return }
        let identity = layout.scratch
        if session.scratchDaemon?.identity != identity || (identity == nil && session.scratchSurface != nil) {
            dropOriginScratch(of: session)
            session.scratchDaemon = identity.map { Session.ScratchDaemon(identity: $0, shown: shown) }
        }
        guard let identity else { return }
        session.scratchDaemon?.shown = shown
        let client = session.originScratchClient ?? UUID()
        session.originScratchClient = client
        if shown, session.scratchSurface == nil, session.scratchCommand == nil {
            session.scratchCommand = attach.scratchAttach(origin, daemon: binding.scratchDaemon(for: identity), local: client)
        }
        if session.scratchActive != shown { toggleScratch(session.id) }
    }

    /// dropOriginScratch closes a row's origin scratch, parked or running, and ends its wait to reconnect.
    private func dropOriginScratch(of session: Session) {
        if let client = session.scratchClientIdentity { RemoteReconnectBook.shared.cancel(pane: client) }
        // between two attaches there is no surface to close, and what the old scratch owned still goes
        if !closeScratch(session.id), session.scratchActive { toggleScratch(session.id) }
        if let current = session.scratchDaemon { releaseScratchOwnedState(of: session, token: current.identity.uuidString) }
        // a mirrored report can be held under this row's key before any surface took it, and would outlive the scratch
        if let client = session.originScratchClient { clearProgress(token: client.uuidString, reason: .closed) }
        session.scratchCommand = nil
        session.scratchDaemon = nil
        session.originScratchClient = nil
        scheduleTreeChanged()
    }

    /// originScratchStopped marks row `id`'s origin scratch attach as ended while the saved layout still lists that
    /// scratch, answering the row's key for it to reconnect; nil when the layout no longer has it.
    public func originScratchStopped(_ id: UUID) -> UUID? {
        guard let row = session(withID: id), row.scratchFollowsOrigin, row.scratchSurface != nil,
              let identity = row.scratchDaemon?.identity, row.remotePresentation?.layout?.scratch == identity,
              let client = row.scratchClientIdentity else { return nil }
        row.scratchStoppedGeneration = row.scratchGeneration
        return client
    }

    /// replaceOriginScratchAttachment swaps a stopped origin scratch attach for a fresh one, leaving it shown or hidden as
    /// the origin has it. False when the layout changed that scratch or another attach already replaced it.
    public func replaceOriginScratchAttachment(_ id: UUID, identity: UUID, attach: RemoteAttachLines, reclaim: String? = nil) -> Bool {
        guard let row = session(withID: id), row.scratchFollowsOrigin, let binding = row.remotePresentation?.binding,
              let origin = binding.origin, row.remotePresentation?.layout?.scratch == identity,
              row.scratchDaemon?.identity == identity, row.scratchStoppedGeneration == row.scratchGeneration,
              let client = row.scratchClientIdentity else { return false }
        replaceScratchSurface(row, command: attach.scratchAttach(origin, daemon: binding.scratchDaemon(for: identity), local: client,
                                                                 reclaim: reclaim))
        return true
    }

    /// remoteSessionEnded marks row `id`'s origin session as removed for good, takes down what the stream put on the
    /// row, and returns the replicas that may close now.
    public func remoteSessionEnded(forSession id: UUID) -> [UUID] {
        guard let session = session(withID: id), let state = session.remotePresentation, !state.binding.catalogOwned,
              !state.originEnded else { return [] }
        session.remotePresentation?.originEnded = true
        session.remoteConnectionRevision += 1
        withdrawRemoteReplicas(of: session)
        if session.scratchFollowsOrigin, session.scratchDaemon != nil { dropOriginScratch(of: session) }
        return [session.splitPaneIdentity, session.paneIdentity].compactMap { $0 }.filter {
            canCloseRemovedRemotePane($0, forSession: id)
        }
    }

    /// Whether confirmed origin removal permits closing this replica without discarding a pending local split.
    public func canCloseRemovedRemotePane(_ local: UUID, forSession id: UUID) -> Bool {
        guard let session = session(withID: id), session.paneRole(forIdentity: local) != nil,
              let state = session.remotePresentation, !state.binding.catalogOwned,
              let remote = state.binding.remotePane(forLocal: local),
              state.originEnded || state.layout.map({ !$0.panes.contains(remote) }) == true else { return false }
        // ordinary primary close would discard a local split that has not produced its surface yet
        if local == session.paneIdentity, let split = session.openSplitIdentity,
           state.binding.remotePane(forLocal: split) == nil, session.splitSurface?.isRealized != true { return false }
        return true
    }

    /// Records an SSH exit held by the current mapped replica, for a later removal frame.
    public func remotePaneHeld(_ local: UUID, forSession id: UUID) {
        guard let session = session(withID: id), session.paneRole(forIdentity: local) != nil,
              session.remotePresentation?.binding.remotePane(forLocal: local) != nil else { return }
        session.remotePresentation?.heldPanes.insert(local)
    }

    /// Whether a held exit was recorded for this local replica identity.
    public func remotePaneIsHeld(_ local: UUID, forSession id: UUID) -> Bool {
        session(withID: id)?.remotePresentation?.heldPanes.contains(local) == true
    }

    /// The held replica attached again.
    public func remotePaneResumed(_ local: UUID, forSession id: UUID) {
        session(withID: id)?.remotePresentation?.heldPanes.remove(local)
    }
}
