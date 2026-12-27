import Foundation
import agtermCore

extension ControlServer {
    /// installRemoteLinkClicks points the link opener's forward, save, refuse and loopback hooks at this server.
    func installRemoteLinkClicks() {
        // optional chaining would fold a sent click's nil into the missing-server case
        LinkOpener.shared.forward = { [weak self] click, surface in
            guard let self else { return .notOpened }
            return forwardRemoteLinkClick(click, surface: surface)
        }
        LinkOpener.shared.save = { [weak self] click, surface in self?.saveRemoteLinkClick(click, surface: surface) }
        LinkOpener.shared.refuse = { [weak self] session, reason in self?.refuseRemoteLinkClick(reason, session: session) }
        LinkOpener.shared.loopback = { [weak self] page, row, done in
            guard let self else { return done(nil) }
            forwardLoopback(page, row: row, done: done)
        }
    }

    /// forwardRemoteLinkClick sends a path clicked in an attached pane to its origin; nil when sent, else why not.
    /// `surface` is the clicked pane when the click may run an `open` rule: a rule taking a name the path may resolve
    /// to books it for a snapshot. A booked click goes out even where a page would be hidden, asking for the snapshot
    /// alone, since a rule shows nothing over the session.
    func forwardRemoteLinkClick(_ click: RemoteLinkClick, surface: GhosttySurfaceView? = nil) -> RemoteLinkRefusal? {
        guard let store = library.store(forSession: click.session) else { return .notPresenter }
        let client = remoteClients[click.session]
        let supported = client?.originSupports(PresentationHub.linkClickKind) == true
        let hidden = remoteLinkPageHidden(click.session)
        let snapshots = surface != nil && client?.originSupports(PresentationHub.linkSnapshotKind) == true
        switch store.linkClickRequest(click, originSupportsClick: supported, hidden: hidden && !snapshots,
                                      originTakesLeads: client?.claimsLead == true) {
        case .failure(let reason): return reason
        case .success(var frame):
            if snapshots, let surface, click.pane != nil, let connection = remoteConnectionIDs[click.session],
               let booked = remoteOpeners.record(raw: click.raw, connection: connection, session: click.session,
                                                 surface: surface) {
                frame.click = booked
                frame.openers = remoteOpeners.book.selectors(for: booked)
                frame.snapshotOnly = hidden ? true : nil
            } else if hidden {
                return .hidden
            }
            client?.answer(.linkClick(frame))
            return nil
        }
    }

    /// refuseRemoteLinkClick reports a click that was not carried out with a panel that hides itself, as a failed
    /// attach does, or with the alert sound when that panel would replace another HUD or not be seen.
    func refuseRemoteLinkClick(_ reason: RemoteLinkRefusal, session id: UUID) {
        if reason != .hidden, !remoteLinkPageHidden(id), let host = library.store(forSession: id)?.session(withID: id)?.remoteHost {
            let spec = HudSpec(message: reason.message(host: host), hideAfter: AppActions.remoteAttachErrorSeconds)
            if openHud(id.uuidString, window: nil, spec: spec).ok {
                remoteLinkRefusalHuds[id] = hudGeneration(session: id.uuidString)
                return
            }
        }
        let player = statusSoundPlayer
        Task { await player.play("default") }
    }

    /// showsRemoteLinkRefusal says whether `id`'s live HUD is still the refusal panel a forwarded click opened, which a
    /// mirrored HUD replaces rather than waiting behind; a newer HUD in the slot has another generation.
    func showsRemoteLinkRefusal(_ id: UUID) -> Bool {
        guard let generation = remoteLinkRefusalHuds[id] else { return false }
        if hudGeneration(session: id.uuidString) == generation { return true }
        remoteLinkRefusalHuds[id] = nil
        return false
    }

    /// remoteLinkPageHidden says whether this Mac would hide a page or panel over `id`: a HUD already up, which a new
    /// one would replace, other than a refusal panel the page replaces anyway, or what `remotePanelCovered` names.
    private func remoteLinkPageHidden(_ id: UUID) -> Bool {
        guard let session = library.store(forSession: id)?.session(withID: id) else { return true }
        if session.hudActive, !showsRemoteLinkRefusal(id) { return true }
        return remotePanelCovered(id)
    }

    /// remotePanelCovered says whether a panel over `id` would not be seen: a shown cover; a hidden one of this Mac's
    /// own, which only a hidden replica page the origin replaces would not be; or a zoomed terminal in its window.
    func remotePanelCovered(_ id: UUID) -> Bool {
        guard let session = library.store(forSession: id)?.session(withID: id) else { return true }
        if session.coverOverlayVisible { return true }
        if session.coverOverlayActive, session.htmlOverlay?.replicaOf == nil { return true }
        guard let windowID = library.windowID(forSession: id) else { return false }
        return TerminalZoomRegistry.shared.controller(for: windowID)?.target != nil
    }
}
