import Foundation

/// RemoteBinding ties a session attached from another Mac to the origin's own model: which session it is
/// there, and which local pane stands for each of the origin's panes. Both sides create their own pane
/// identities, so presentation state names the origin's and is routed through this mapping.
public struct RemoteBinding: Equatable, Sendable {
    /// What attaching one of the origin's panes again takes. Taking the lead back is a fresh attach, and
    /// the pane's first command line cannot be reused: it carries that attachment's token.
    public struct Origin: Equatable, Sendable {
        public let host: String
        public let endpoint: ControlZmxEndpoint
        public let sessionName: String

        public init(host: String, endpoint: ControlZmxEndpoint, sessionName: String) {
            self.host = host
            self.endpoint = endpoint
            self.sessionName = sessionName
        }
    }

    public let remoteSessionID: String
    /// The origin's presentation protocol version, nil for an origin that predates the stream.
    public let presentationVersion: Int?
    /// Nil for a binding built without one, which can then not be attached again.
    public let origin: Origin?
    /// catalogOwned marks a row of a remote window: its server's catalog is the only writer of its pane
    /// structure, so presentation layout never moves, hides or closes its panes.
    public let catalogOwned: Bool
    /// originHeadless marks an origin with no screen of its own, which keeps what this Mac cannot show yet for
    /// this Mac rather than taking it back.
    public let originHeadless: Bool
    private let localByRemotePane: [UUID: UUID]
    private let daemonsByLocalPane: [UUID: String]

    /// `daemonsByLocalPane` is what an attach knows: the daemon each local pane runs `zmx attach` against.
    /// A daemon name encodes the origin's pane identity, so the mapping is decoded once, here.
    public init(remoteSessionID: String, daemonsByLocalPane: [UUID: String], presentationVersion: Int?,
                origin: Origin? = nil, catalogOwned: Bool = false, originHeadless: Bool = false) {
        self.remoteSessionID = remoteSessionID
        self.catalogOwned = catalogOwned
        self.originHeadless = originHeadless
        self.presentationVersion = presentationVersion
        self.origin = origin
        self.daemonsByLocalPane = daemonsByLocalPane
        var mapping: [UUID: UUID] = [:]
        for (local, daemon) in daemonsByLocalPane {
            if let remote = ZmxSupport.paneIdentity(fromDaemonName: daemon) { mapping[remote] = local }
        }
        localByRemotePane = mapping
    }

    public func localPane(forRemote identity: UUID) -> UUID? { localByRemotePane[identity] }

    /// replacingOrigin is this binding reached through `origin`, every pane mapping and flag kept.
    func replacingOrigin(_ origin: Origin) -> RemoteBinding {
        RemoteBinding(remoteSessionID: remoteSessionID, daemonsByLocalPane: daemonsByLocalPane,
                      presentationVersion: presentationVersion, origin: origin, catalogOwned: catalogOwned,
                      originHeadless: originHeadless)
    }

    /// adding is this binding with one more local pane attached to `daemon`, for a pane the origin added after the
    /// attach or one brought back here. It takes over the daemon's mapping, so one daemon never has two panes here.
    func adding(local: UUID, daemon: String) -> RemoteBinding {
        RemoteBinding(remoteSessionID: remoteSessionID, daemonsByLocalPane: daemonsByLocalPane.filter { $0.value != daemon }.merging([local: daemon]) { $1 },
                      presentationVersion: presentationVersion, origin: origin, catalogOwned: catalogOwned,
                      originHeadless: originHeadless)
    }

    /// daemonsByPane is the origin daemon each local pane attaches to.
    public var daemonsByPane: [UUID: String] { daemonsByLocalPane }

    public func daemon(forLocalPane identity: UUID) -> String? { daemonsByLocalPane[identity] }

    /// scratchDaemon is the name the origin's scratch `identity` runs under there.
    public func scratchDaemon(for identity: UUID) -> String {
        originHeadless ? ZmxSupport.scratchDaemonName(for: identity) : ZmxSupport.daemonName(for: identity)
    }

    func remotePane(forLocal identity: UUID) -> UUID? {
        localByRemotePane.first { $0.value == identity }?.key
    }
}

/// RemotePresentationConnection is the state of a viewer's presentation stream, as read-back reports it.
public enum RemotePresentationConnection: Equatable, Sendable {
    case connecting
    case connected
    /// The origin predates the stream. Terminal for the row: nothing is ever launched.
    case unsupported
    case failed(String)

    /// agentRefusedReason closes a stream whose login the SSH agent refused to sign. It waits for an explicit
    /// retry, since each automatic one is another prompt from a confirming agent.
    public static let agentRefusedReason = "the SSH agent refused to sign the login"

    /// refusalMarkers are the stderr lines `refusedByAgent` needs, so a reader can keep just those.
    public static let refusalMarkers = ["agent refused operation", "Permission denied ("]

    /// refusedByAgent says ssh's exit status and stderr show a login failed by an agent refusal. The denial line
    /// matters too: without it the refusal was one key declined before another got in.
    public static func refusedByAgent(exitStatus: Int32, stderr: [String]) -> Bool {
        exitStatus == 255 && refusalMarkers.allSatisfy { marker in stderr.contains { $0.contains(marker) } }
    }

    /// pausesStream says the stream stopped retrying and waits for `session.reconnect`.
    public var pausesStream: Bool { self == .failed(Self.agentRefusedReason) }

    /// What a remote row tells the user while its stream is not up, nil when there is nothing to say. Read
    /// from the state itself, so the notice clears the moment the stream is back. An origin too old for the
    /// stream gets none: nothing the user does here changes it.
    public func rowNotice(host: String) -> String? {
        switch self {
        case .connected, .unsupported: return nil
        case .connecting: return "Connecting to \(host) for status, context, notifications, dialogs and overlays"
        case .failed(let reason):
            return "Lost the connection to \(host) (\(reason)), retrying. "
                + "Choose Retry Connection from the session's menu to retry now."
        }
    }
}

/// RemotePresentationState is everything a viewer keeps about one attached session's presentation.
public struct RemotePresentationState: Equatable, Sendable {
    public internal(set) var binding: RemoteBinding
    public var connection: RemotePresentationConnection
    public var mode: PresentationMode = .mirror
    /// streamPaused is set while the stream waits for an explicit retry after the agent refused its login. Kept
    /// apart from `connection`, which a page row's page channel also writes.
    public internal(set) var streamPaused = false
    public internal(set) var layout: PresentationLayout?
    /// originSendsLayouts is what the last connected origin agreed; it counts only while connected.
    var originSendsLayouts = true
    /// originEnded is set once the origin said it removed the session for good. Unlike `Session.ended`, which a
    /// catalog or headless row keeps, the row itself is on its way out.
    public internal(set) var originEnded = false
    /// followsCompanions is the `tree` read-back of the app holding the origin's companion list for this row.
    public internal(set) var followsCompanions = false
    /// splitRequests are the requests sent for a split this Mac does not show yet, each with whether it leads the pane.
    var splitRequests: [UUID: Bool] = [:]
    /// splitRequested is whether the next split to arrive is led and focused here.
    public var splitRequested: Bool { splitRequests.values.contains(true) }
    /// SplitGrant is a request the origin carried out: only then does a pane closed here come back. It ends, since the
    /// origin can hide or close the split again before its layout gets here.
    struct SplitGrant: Equatable {
        static let life: TimeInterval = 10
        let request: UUID
        let until: Date
    }
    var splitGrant: SplitGrant?
    /// status is the origin's last one, for a pane that comes back after it was reported.
    var status: PresentationStatus?
    /// statusSince is the origin's stamp that came with `status`.
    var statusSince: Double?
    var heldPanes: Set<UUID> = []
    /// Whether the glyph on the row is the bridge's. A flag and not a comparison of values: a pane swap
    /// rewrites the indicator without changing who set it, and a local write of the very same value does
    /// change who set it. Every local write clears this.
    public internal(set) var statusBridged = false
    /// False when the origin named a pane this Mac has no counterpart for: one the attach never mapped,
    /// one closed here since, or the origin's scratch. The glyph then carries no local owner.
    public internal(set) var statusOwnerResolved = true
    /// activePanes is the origin's list of panes still reporting work, kept as origin panes so it follows a swap or
    /// promotion here; nil when an older origin sends none. It describes the bridged glyph only.
    var activePanes: [PresentationPane]?
    /// Whether the live HUD was opened by the bridge. Cleared whenever the HUD is discarded, so a panel the
    /// viewer's own program opens afterwards is never the bridge's to close.
    public internal(set) var hudBridged = false
    /// mail is the origin's unacked mail keyed by origin pane, as the stream last reported it; nil while the origin
    /// sends none. A catalog-owned row reads its catalog instead.
    var mail: PresentationMail?
    /// leadDevices are the devices leading the origin's panes, by origin pane, as the stream last reported them.
    var leadDevices: [UUID: PresentationDevice] = [:]
    /// statusKeySent is set once plain typing on the bridged status went to the origin; a submit or an interrupt
    /// still goes, so an origin clearing only on those hears them.
    var statusKeySent = false
    /// seenKeySent and seenSubmitSent bound the typing reported to the origin's unseen badge to the first key and
    /// the first submit after the stream connects or a notification arrives.
    var seenKeySent = false
    var seenSubmitSent = false

    mutating func grantSplit(_ request: UUID, now: Date) {
        if let earlier = splitGrant?.request, earlier != request { splitRequests[earlier] = nil }
        splitGrant = SplitGrant(request: request, until: now.addingTimeInterval(SplitGrant.life))
    }

    /// expireSplitGrant forgets a granted split request once its time ran out.
    mutating func expireSplitGrant(now: Date) {
        guard let grant = splitGrant, grant.until <= now else { return }
        splitRequests[grant.request] = nil
        splitGrant = nil
    }

    /// Whether the glyph on the row stands for a pane this Mac has no counterpart for. Every layer that
    /// turns `statusPane` into a local pane reads this first, since nil otherwise means the primary.
    public var statusOwnerUnknown: Bool { statusBridged && !statusOwnerResolved }

    /// Typing in a pane here must not clear a status that pane does not stand for.
    public var allowsKeystrokeStatusClear: Bool { !statusOwnerUnknown }

    /// originMayStart is whether the pane `local` attaches can still come up on its origin, so an attach waits for it:
    /// the last layout lists it, or none has arrived on this stream yet. A headless origin keeps a lost pane in its
    /// layout and never starts it again by itself.
    public func originMayStart(local: UUID) -> Bool {
        guard !originEnded, !connectedWithoutLayouts, !binding.originHeadless, !binding.catalogOwned, binding.presentationVersion != nil,
              let remote = binding.remotePane(forLocal: local) else { return false }
        return layout.map { $0.panes.contains(remote) } ?? (connection != .connected)
    }

    /// originLists is whether a Mac origin's last layout still has that scratch, so it can still come up there.
    public func originLists(scratch: UUID) -> Bool {
        !originEnded && !connectedWithoutLayouts && !binding.originHeadless && layout?.scratch == scratch
    }

    /// layoutWithoutLost is the origin's layout less what this row waits for and the daemons `claimed` there leave out:
    /// one of its `panes` while the other is still claimed, so a row never loses its last one, and its scratch. Nil when
    /// neither is gone.
    public func layoutWithoutLost(panes: [UUID], waiting: Set<UUID>, scratchWaits: Bool, claimed: Set<String>) -> PresentationLayout? {
        func isClaimed(_ pane: UUID) -> Bool { binding.daemon(forLocalPane: pane).map(claimed.contains) == true }
        var result = layout
        if panes.contains(where: { waiting.contains($0) && !isClaimed($0) }),
           let remaining = panes.first(where: isClaimed).flatMap({ binding.remotePane(forLocal: $0) }) {
            result = PresentationLayout(panes: [remaining], primary: remaining, shown: false, scratch: layout?.scratch,
                                        scratchShown: layout?.scratchShown)
        }
        if scratchWaits, !binding.originHeadless, let scratch = result?.scratch, !claimed.contains(binding.scratchDaemon(for: scratch)) {
            result?.scratch = nil
            result?.scratchShown = false
        }
        return result == layout ? nil : result
    }

    private var connectedWithoutLayouts: Bool { connection == .connected && !originSendsLayouts }

    init(binding: RemoteBinding) {
        self.binding = binding
        connection = binding.presentationVersion == nil ? .unsupported : .connecting
    }
}
