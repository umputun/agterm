import agtermCore
import Foundation

/// Reads and scripted typing for a pane whose zmx client takes part in explicit leadership. A pane that
/// does not lead holds output laid out for another client's grid, and the daemon drops what it types, so
/// screen text and the cursor come from the daemon's terminal and typing goes through the daemon's
/// acknowledged path. This is what keeps pane-to-pane automation working on the Mac a session runs on
/// while another Mac leads it.
///
/// The role the app holds is a REPORT, a main-queue hop and up to 250 ms behind the daemon, so it is never
/// what guarantees delivery: a local managed pane always types and reads its cursor through the daemon.
extension ControlServer {
    enum PaneSource {
        /// The pane's zmx never reported a role, or the read is of the viewport of a pane that leads.
        case surface
        case daemon(name: String, client: ZmxClient)
        case refused(String)
    }

    /// `viewport` is a default `session.text`: the one read whose meaning is the pane's own scrolled view,
    /// kept on the surface while the pane leads.
    func paneSource(_ surface: GhosttySurfaceView, viewport: Bool = false) -> PaneSource {
        let covered = surface.leadCovered
        guard covered || ZmxLeadBook.shared.role(pane: surface.leadIdentity) != nil else { return .surface }
        guard let name = surface.zmxSessionName, let client = zmxClient else {
            // an attached pane's daemon is on another Mac, out of reach of a synchronous read
            return covered
                ? .refused("pane is in use on another device; take the lead to drive it from here") : .surface
        }
        return !covered && viewport ? .surface : .daemon(name: name, client: client)
    }

    /// The refusal for a command that acts on the pane's OWN surface, `session.paste`, `.selectall`, `.copy`
    /// and an opening or navigating `.search`: while covered, that surface holds output laid out for
    /// another grid and the daemon drops what it sends, so answering ok would report a paste that never
    /// landed or a selection of the wrong text. A pane that leads keeps the native action and its
    /// read-back, with no delivery acknowledgement: a role report trails the daemon by up to 250 ms.
    func coveredRefusal(_ surface: GhosttySurfaceView) -> ControlResponse? {
        guard surface.leadCovered else { return nil }
        return ControlResponse(ok: false, error: PaneLead.coveredRefusal)
    }

    /// `session.lead`: what a key press on the pane's cover does. A pane that already leads answers ok, so
    /// a caller can ask without reading `lead` first; one whose zmx never reported a role has no lead to
    /// take and says so rather than answering ok for nothing.
    func takeSessionLead(_ target: String?, window: String?, pane: StatusPane?) -> ControlResponse {
        return resolver.resolveSession(target, window: window) { store, id in
            let session = store.session(withID: id)
            if pane == .right, session?.splitSurface == nil {
                return ControlResponse(ok: false, error: Self.missingSplit(session))
            }
            // only a Live scratch, here or on the origin, runs in a daemon another Mac can lead
            if pane == .scratch, (session?.scratchSurface as? GhosttySurfaceView)?.backedByZmx != true, session?.originScratch == nil {
                return ControlResponse(ok: false, error: "the scratch terminal has no lead")
            }
            let slot = switch pane {
            case .right: session?.splitSurface
            case .scratch: session?.scratchSurface
            default: session?.surface
            }
            return takeLead(of: slot as? GhosttySurfaceView, session: id)
        }
    }

    /// `session.lead` naming the pane by identity: whichever slot it holds now, and never the pane that replaced it.
    func takeSessionLead(_ target: String?, window: String?, identity: UUID) -> ControlResponse {
        return resolver.resolveSession(target, window: window) { store, id in
            let session = store.session(withID: id)
            let slots = [session?.surface, session?.splitSurface, session?.scratchSurface, session?.overlaySurface, session?.overlaySplitSurface]
            guard let surface = slots.compactMap({ $0 as? GhosttySurfaceView }).first(where: { $0.leadIdentity == identity }) else {
                return ControlResponse(ok: false, error: "no pane \(identity.uuidString) in this session")
            }
            return takeLead(of: surface, session: id)
        }
    }

    private func takeLead(of surface: GhosttySurfaceView?, session id: UUID) -> ControlResponse {
        guard let surface, let identity = surface.leadIdentity else {
            return ControlResponse(ok: false, error: "session not realized")
        }
        guard ZmxLeadBook.shared.role(pane: identity) != nil || surface.leadCovered else {
            return ControlResponse(ok: false, error: "pane has no lead to take")
        }
        let book = ZmxLeadBook.shared
        let reattaching = book.reattaching(pane: identity)
        if surface.leadCovered, !reattaching { PaneLead.reattach?(surface, true) }
        // a reconnect or the unowned retry attaches without the claim; its first report takes the lead
        if reattaching, book.states[identity]?.attachment.claim == false { book.claimOnReport(pane: identity) }
        return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
    }

    /// leadRestartedPane takes the lead of a pane that a `session.restart` from this Mac replaced on its origin, with a
    /// fresh claiming attach: at the reply the old attachment may still read leader or not have reported yet, so its
    /// role says nothing about the replacement. The layout is read at the reply, which may differ from the request's.
    func leadRestartedPane(_ identity: UUID, session id: UUID) {
        guard let session = library.store(forSession: id)?.session(withID: id),
              let role = session.paneRole(forIdentity: identity), session.rendersPane(role),
              let view = (role == .left ? session.surface : session.splitSurface) as? GhosttySurfaceView,
              !view.isDestroyed else { return }
        // a pending reconnect would later replace the claiming attach with its own, unclaimed one
        RemoteReconnectBook.shared.cancel(pane: identity)
        PaneLead.reattach?(view, true)
    }

    /// `session.text` answered by the daemon, nil when the pane's own surface is the source.
    func coveredText(_ surface: GhosttySurfaceView, all: Bool, lines: Int?) -> ControlResponse? {
        switch paneSource(surface, viewport: !all && lines == nil) {
        case .surface: return nil
        case .refused(let reason): return ControlResponse(ok: false, error: reason)
        case .daemon(let name, let client):
            guard let screen = client.screen(name: name, all: all || lines != nil) else {
                return ControlResponse(ok: false, error: "failed to read surface buffer")
            }
            return ControlResponse(ok: true, result: ControlResult(text: lines.map(screen.lastLines) ?? screen.text))
        }
    }

    /// `surface.cursor` answered by the daemon, nil when the pane's own surface is the source.
    func coveredCursor(_ surface: GhosttySurfaceView, controlID: String) -> ControlResponse? {
        switch paneSource(surface) {
        case .surface: return nil
        case .refused(let reason): return ControlResponse(ok: false, error: reason)
        case .daemon(let name, let client):
            guard let screen = client.screen(name: name, all: false) else {
                return ControlResponse(ok: false, error: "failed to read cursor position")
            }
            return ControlResponse(ok: true, result: ControlResult(id: controlID,
                                                                   cursor: ControlCursor(column: screen.cursorColumn)))
        }
    }

    /// `session.type` through the daemon, or its refusal; nil when the pane's own surface takes it.
    func coveredType(_ text: String, into surface: GhosttySurfaceView, session: UUID) -> ControlResponse? {
        if let refusal = surface.disconnectedRefusal { return ControlResponse(ok: false, error: refusal) }
        switch paneSource(surface) {
        case .surface: return nil
        case .refused(let reason): return ControlResponse(ok: false, error: reason)
        case .daemon(let name, let client):
            // a half-typed word goes first and on the same acknowledged path: left in place it would commit
            // after the scripted line, and committed through the surface the daemon may drop it
            let paced = KeystrokeSegments.paced(surface.pendingComposition + text)
            let bytes = KeystrokeSegments.ptyBytes(paced.head)
            guard bytes.isEmpty || client.type(name: name, bytes: bytes) else {
                return ControlResponse(ok: false, error: "could not confirm that the pane's zmx daemon queued the input; do not retry automatically")
            }
            surface.discardComposition()
            if paced.pacedReturn {
                Thread.sleep(forTimeInterval: KeystrokeSegments.submitGap)
                // a failed call does not prove the Return was dropped: the daemon queues before it answers
                guard client.type(name: name, bytes: [0x0D]) else {
                    return ControlResponse(ok: false, error: "text typed, but its final Return could not be confirmed; "
                        + "do not retype the text")
                }
            }
            // the pane-scoped status clear `injectAsUserInput` fires: the input a blocked agent waited for
            if !text.isEmpty { surface.onUserInputClearsStatus?(InterruptKeystroke.classify(text: text)) }
            return ControlResponse(ok: true, result: ControlResult(id: session.uuidString))
        }
    }
}
