import agtermCore
import AppKit

/// App side of explicit zmx leadership: a pane's zmx client reports its role, a pane that does not lead
/// is covered, and taking the lead is always a FRESH attach into a new surface. The covered surface drew
/// output laid out for another grid, so repairing it in place would need a resize and a replay ordered
/// against libghostty's own queued resize; a new surface starts from the daemon's snapshot instead.
/// `.claude/rules/control-api.md` owns the contract.
@MainActor
enum PaneLead {
    static let coveredRefusal = "pane is covered while another device leads it; take the lead first (session lead)"
    /// Replaces a pane's surface with a fresh attach. Installed once by the app, which owns the factories.
    static var reattach: ((_ old: GhosttySurfaceView, _ claim: Bool) -> Void)?
    /// replace swaps a pane's surface for one built from `launch`, uncovered. Installed once by the app.
    static var replace: ((_ old: GhosttySurfaceView, _ launch: PaneReattach, _ lead: ZmxLeadAttachment) -> GhosttySurfaceView?)?
    /// Tells the pane's store that read-back changed.
    static var roleChanged: ((_ view: GhosttySurfaceView) -> Void)?
    /// Parks a pane whose ssh lost the connection until the host answers again, with the nonce of the attach
    /// that led when it dropped. Installed by the app.
    static var waitToReconnect: ((_ view: GhosttySurfaceView, _ cover: Bool, _ reclaim: String?) -> Void)?
    /// Attaches a parked pane again without the claim, covered until its first report when `cover`, taking back
    /// the lead `reclaim` names while nobody used it since. False when nothing was attached.
    static var reconnect: ((_ old: GhosttySurfaceView, _ cover: Bool, _ reclaim: String?) -> Bool)?
    /// awaitsDaemon tells the pane's store that its origin has not started it yet, or now has. Installed by the app.
    static var awaitsDaemon: ((_ view: GhosttySurfaceView, _ waits: Bool) -> Void)?
    /// scratchStopped parks a remote window's scratch whose attach lost its link or ended, clearing its progress with
    /// `reason`; false for any other view.
    /// Installed by the app.
    static var scratchStopped: ((_ view: GhosttySurfaceView, _ reason: ProgressClearReason) -> Bool)?
    /// catalogPool holds the ssh channels of a remote window's row; nil for every other row.
    static var catalogPool: ((_ session: UUID) -> SshConnectionPool?)?
    /// localEndpoint is how a panel pane reaches this Mac's own daemons, nil outside Live sessions.
    static var localEndpoint: (() -> ControlZmxEndpoint?)?
    /// heldExit hands a remote pane's clean exit to the respawn join. Installed by the app.
    static var heldExit: ((_ view: GhosttySurfaceView) -> Void)?
    /// ownerRespawn reads a daemon's leader before a parent respawns, then returns what publishes the respawn.
    static var ownerRespawn: ((_ session: UUID, _ daemon: String) -> () -> Void)?

    /// A role report parsed off the title callback. One from a surface this pane already replaced
    /// carries that attachment's token and the book drops it.
    static func report(_ notice: ZmxLeadNotice, from view: GhosttySurfaceView) {
        guard !view.isDestroyed, let pane = view.leadIdentity,
              let role = ZmxLeadBook.shared.apply(notice, pane: pane) else { return }
        RemoteRespawnBook.shared.acknowledged(pane: pane)
        roleChanged?(view)
        // a pane this Mac created or opened, whose attach started before it knew to claim
        if ZmxLeadBook.shared.takeClaim(pane: pane), role != .leader {
            reattach?(view, true)
            return
        }
        // without the claim, so this attach leads only if nobody claimed the session in the meantime
        if role == .unowned { reattach?(view, false) }
    }

    /// linkReport takes the attach's word on its connection. A pane waiting for its origin to start it counts as held, so
    /// a removal there closes even a row's last pane.
    static func linkReport(_ notice: RemoteLinkNotice, from view: GhosttySurfaceView) {
        guard notice.event != .lost else { return linkLost(notice, from: view) }
        guard !view.isDestroyed, let pane = view.leadIdentity,
              ZmxLeadBook.shared.setAwaitsDaemon(notice.event == .waiting, nonce: notice.nonce, pane: pane) else { return }
        awaitsDaemon?(view, notice.event == .waiting)
    }

    /// The attach wrapper's lost-connection report. Only the pane's current attachment is believed, and
    /// only an origin that reported a role before will report one after the attach, so only it is covered.
    /// A reconnect that lost the link before its first report inherits that from the attach it replaced.
    static func linkLost(_ notice: RemoteLinkNotice, from view: GhosttySurfaceView) {
        if !view.isDestroyed, scratchStopped?(view, .linkLost) == true { return }
        guard !view.isDestroyed, let pane = view.leadIdentity,
              let state = ZmxLeadBook.shared.states[pane], state.attachment.nonce == notice.nonce else { return }
        waitToReconnect?(view, state.role != nil || state.reattaching, state.reclaimAfterDrop)
    }

    /// A click on the pane's cover asks for what its first key asks for: a retry while the pane waits to reconnect,
    /// else the takeover. The pane is focused first, since the replacement surface takes focus only from one that holds it.
    static func coverClicked(_ view: GhosttySurfaceView) {
        view.focusAfterReparent()
        if !retryReconnect(view) { take(view) }
    }

    /// A click on the reconnect notice retries now, as its key does, and never takes the lead.
    static func noticeClicked(_ view: GhosttySurfaceView) {
        view.focusAfterReparent()
        retryReconnect(view)
    }

    /// Makes a waiting pane's next probe due now. False when the pane is not waiting.
    @discardableResult
    static func retryReconnect(_ view: GhosttySurfaceView) -> Bool {
        guard let pane = view.leadIdentity, RemoteReconnectBook.shared.waiting(pane: pane) else { return false }
        RemoteReconnectBook.shared.retryNow(pane: pane, now: Date())
        return true
    }

    /// Takes the lead of a covered pane for the cover's key and click. False when there is nothing to ask for:
    /// the pane is not covered, or a takeover is already on its way.
    @discardableResult
    static func take(_ view: GhosttySurfaceView) -> Bool {
        guard view.leadCovered else { return false }
        if let pane = view.leadIdentity, let state = ZmxLeadBook.shared.states[pane], state.reattaching {
            // a reconnect or the unowned retry claims nothing, so the press makes its first report take the lead;
            // a takeover is already on its way, its fresh surface covered until that report
            guard !state.attachment.claim else { return false }
            ZmxLeadBook.shared.claimOnReport(pane: pane)
            return true
        }
        reattach?(view, true)
        return true
    }
}

/// What a fresh attach of an existing pane spawns with. It attaches and never creates: the trailing
/// `/bin/sh -c` runs only when the daemon is gone, and fails, so a vanished session ends the pane
/// instead of handing back a new shell under the old identity.
struct PaneReattach {
    let command: String
    let wait: Bool
    let environment: [String: String]
    let workingDirectory: String

    @MainActor
    static func launch(replacing old: GhosttySurfaceView, session: Session, identity: UUID,
                       lead: ZmxLeadAttachment) -> PaneReattach? {
        if old.backedByZmx {
            guard let zmx = ZmxLaunch.configuration(paneIdentity: identity, pane: old.isSplitPane ? "split" : "primary",
                                                    environment: old.env, lead: lead) else { return nil }
            let gone = "printf '%s\\n' 'agterm: session is gone'; exit 1"
            return PaneReattach(command: CommandRestore.shellQuotedLine(zmx.attachArguments + ["/bin/sh", "-c", gone]),
                                wait: false, environment: zmx.environment, workingDirectory: old.workingDirectory)
        }
        guard let binding = session.remotePresentation?.binding, let origin = binding.origin,
              let daemon = binding.daemon(forLocalPane: identity),
              let command = try? RemoteSession.attachPaneCommand(
                  host: origin.host, endpoint: origin.endpoint, daemon: daemon, session: origin.sessionName,
                  pane: old.isSplitPane ? .right : .left, lead: lead,
                  awaitsDaemon: session.remotePresentation?.originMayStart(local: identity) == true,
                  controlPath: PaneLead.catalogPool?(session.id)?.lease("pane:\(identity)"))
        else { return nil }
        return PaneReattach(command: command, wait: true, environment: old.env, workingDirectory: old.workingDirectory)
    }

    /// originScratch is a fresh attach of the scratch an attached row shows from its origin.
    @MainActor
    static func originScratch(replacing old: GhosttySurfaceView, session: Session, identity: UUID,
                              lead: ZmxLeadAttachment) -> PaneReattach? {
        guard let binding = session.remotePresentation?.binding, let origin = binding.origin,
              let command = try? RemoteSession.attachPaneCommand(host: origin.host, endpoint: origin.endpoint,
                                                                 daemon: binding.scratchDaemon(for: identity), session: "scratch",
                                                                 pane: .left, lead: lead,
                                                                 awaitsDaemon: session.remotePresentation?.originLists(scratch: identity) == true)
        else { return nil }
        return PaneReattach(command: command, wait: true, environment: old.env, workingDirectory: old.workingDirectory)
    }
}

extension GhosttySurfaceView {
    /// Whether this pane's terminal must not be seen or typed into: it follows another client's grid, or
    /// it is a fresh attach that has not reported yet.
    var leadCovered: Bool { ZmxLeadBook.shared.covered(pane: leadIdentity) }

    /// disconnectedRefusal is why a remote pane whose attach stopped takes no input: nothing here is left to read it.
    var disconnectedRefusal: String? {
        let pane = leadIdentity
        if RemoteReconnectBook.shared.waiting(pane: pane) { return "pane is not connected; it is waiting for its host to answer" }
        if let pane, ZmxLeadBook.shared.awaitsDaemon(pane: pane) { return "pane is not connected; it is waiting for its host to start it" }
        // a remote window's ended or held pane runs a placeholder; `session` is nil for a scratch, which can outlive both
        let placeholder = session.map { row in row.ended || pane.map(row.catalogPaneHeld) == true } ?? false
        return placeholder || RemoteEndBook.shared.ended(pane: pane) ? "pane is not connected; it has stopped on its host" : nil
    }
}
