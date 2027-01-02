import Foundation
import Observation

/// Which client of a pane's zmx daemon owns the pty size. Only the leader's grid is applied, so every
/// other client draws output laid out for a grid it does not have. `scripts/zmx-patches/README.md`
/// describes the daemon side.
public enum ZmxLeadRole: String, Codable, Sendable, Equatable, CaseIterable {
    /// No client leads; the pty keeps its last size until one attaches.
    case unowned
    case leader
    case follower
}

/// One attachment of a pane to its daemon: the token its zmx client echoes in every role report, and
/// whether it asked for the lead.
public struct ZmxLeadAttachment: Equatable, Sendable {
    /// Read by the zmx client, which opts into explicit leadership when it is set.
    public static let nonceVariable = "ZMX_MANAGED"
    public static let claimVariable = "ZMX_MANAGED_CLAIM"
    public static let reclaimVariable = "ZMX_MANAGED_RECLAIM"

    public let nonce: String
    /// False for the automatic re-attach after the leader left: that one leads only if the session is
    /// still unowned when it arrives, so it cannot take a lead someone claimed in the meantime.
    public let claim: Bool
    /// The nonce of the attach that led when its link dropped. The daemon gives this attach the lead
    /// only while that attach still holds it, or while the leader took the pane only because it was
    /// free and has not been typed into or clicked since.
    public let reclaim: String?

    public init(nonce: String = ZmxLeadAttachment.makeNonce(), claim: Bool, reclaim: String? = nil) {
        self.nonce = nonce
        self.claim = claim
        self.reclaim = reclaim
    }

    public static func makeNonce() -> String {
        UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    public var environment: [String: String] {
        var environment = [Self.nonceVariable: nonce]
        if claim { environment[Self.claimVariable] = "1" }
        if let reclaim { environment[Self.reclaimVariable] = reclaim }
        return environment
    }

    /// The same variables as `NAME=value` words for an `env` command line on another machine.
    public var assignments: [String] {
        environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
    }
}

/// A role report from a pane's zmx client, carried as a terminal title with a reserved prefix. A title
/// because libghostty delivers every one; it drops a desktop notification that follows another within
/// a second, app-wide, and a lost report leaves the app wrong about a role the daemon enforces.
public struct ZmxLeadNotice: Equatable, Sendable {
    public static let prefix = "zmx-role;"

    public let nonce: String
    public let role: ZmxLeadRole
    /// Counts the daemon's leadership changes, so a report that arrives late can be told from a newer one.
    public let generation: UInt32

    /// Nil for any other title, and for one that is not `zmx-role;<nonce>:<role>:<generation>`.
    public init?(title: String) {
        guard title.hasPrefix(Self.prefix) else { return nil }
        let fields = title.dropFirst(Self.prefix.count).split(separator: ":", omittingEmptySubsequences: false)
        guard fields.count == 3, !fields[0].isEmpty, let role = ZmxLeadRole(rawValue: String(fields[1])),
              let generation = UInt32(fields[2]) else { return nil }
        self.nonce = String(fields[0])
        self.role = role
        self.generation = generation
    }
}

/// What one pane knows about its lead, fed by the reports of its current attachment only.
public struct ZmxLeadState: Equatable, Sendable {
    public private(set) var attachment: ZmxLeadAttachment
    /// Nil until the first report: a daemon or zmx client without explicit leadership never sends one,
    /// and such a pane behaves as it did before.
    public private(set) var role: ZmxLeadRole?
    /// True from a fresh attach that replaced a covered surface until its first report, so the cover
    /// stays up over a terminal that has nothing to show yet.
    public private(set) var reattaching: Bool
    /// awaitsDaemon is set while this attachment says its origin has not started the pane yet.
    public fileprivate(set) var awaitsDaemon = false
    private var generation: UInt32 = 0

    public init(attachment: ZmxLeadAttachment, reattaching: Bool = false) {
        self.attachment = attachment
        self.reattaching = reattaching
    }

    /// True when the pane draws output laid out for another client's grid, or nothing yet, and must be
    /// covered.
    public var covered: Bool { reattaching || role == .follower || role == .unowned }

    /// The nonce a reconnect after this attachment's link dropped takes the lead back from: its own when
    /// it led or claimed, or the one it was taking back itself when no report arrived before the drop.
    public var reclaimAfterDrop: String? {
        if role == .leader { return attachment.nonce }
        guard role == nil else { return nil }
        return attachment.claim ? attachment.nonce : attachment.reclaim
    }

    /// Applies `notice` and says whether the role changed. A report for another attachment's nonce is
    /// forged or left over from a surface this pane replaced; an older generation lost a race.
    public mutating func apply(_ notice: ZmxLeadNotice) -> Bool {
        guard notice.nonce == attachment.nonce else { return false }
        guard role == nil || notice.generation >= generation else { return false }
        generation = notice.generation
        // a re-attach starts with no role, so its first report always changes it
        guard role != notice.role else { return false }
        reattaching = false
        role = notice.role
        return true
    }
}

/// The reply of `zmx screen`: a line of six numbers, then the text of the daemon's own terminal.
public struct ZmxScreen: Equatable, Sendable {
    public let revision: UInt64
    public let columns: Int
    public let rows: Int
    /// Zero-based, in the active screen.
    public let cursorColumn: Int
    public let cursorRow: Int
    public let alternate: Bool
    public let text: String

    public init?(output: String) {
        let parts = output.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        guard let header = parts.first else { return nil }
        let fields = header.split(separator: " ").map { UInt64($0) }
        guard fields.count == 6, !fields.contains(nil) else { return nil }
        let numbers = fields.compactMap { $0 }
        // the header may come from a remote host, so an out-of-range number is refused rather than trapped on
        guard let columns = Int(exactly: numbers[1]), let rows = Int(exactly: numbers[2]),
              let cursorColumn = Int(exactly: numbers[3]), let cursorRow = Int(exactly: numbers[4]) else { return nil }
        revision = numbers[0]
        self.columns = columns
        self.rows = rows
        self.cursorColumn = cursorColumn
        self.cursorRow = cursorRow
        alternate = numbers[5] != 0
        text = parts.count > 1 ? String(parts[1]) : ""
    }

    /// grid bounds what a viewer allocates from a header a remote host sent; nil outside those bounds.
    public var grid: (columns: Int, rows: Int)? {
        guard (2...1000).contains(columns), (2...500).contains(rows), columns * rows <= 200_000 else { return nil }
        return (columns, rows)
    }

    /// The last `count` content lines, trailing blank rows dropped first, matching what a pane's own
    /// surface returns for the same request.
    public func lastLines(_ count: Int) -> String {
        var rows = text.components(separatedBy: "\n")
        while let last = rows.last, last.allSatisfy(\.isWhitespace) { rows.removeLast() }
        return rows.suffix(count).joined(separator: "\n")
    }
}

/// Every pane's lead state, keyed by pane identity so it follows a pane through a swap or a promoted
/// split. One book for the app: pane identities are unique across windows.
@Observable
@MainActor
public final class ZmxLeadBook {
    public static let shared = ZmxLeadBook()

    public private(set) var states: [UUID: ZmxLeadState] = [:]
    /// Counts attachments begun. A pane's surface slot is not observed, so a view hosting one reads this
    /// to learn that a fresh attach replaced the surface.
    public private(set) var attachments = 0
    /// panelSources names the pane of this Mac each panel pane here shows.
    private var panelSources: [UUID: UUID] = [:]
    /// claims are panes whose attach started without the claim this Mac owes them; the first role report takes it.
    @ObservationIgnored private var claims: Set<UUID> = []
    /// pendingReclaims are saved leads a restore armed, by pane identity, until that pane's next attach begins.
    @ObservationIgnored private var pendingReclaims: [UUID: String] = [:]
    /// onChange runs after any pane's state is replaced, changed or forgotten, so an attached row can report
    /// what it now leads to its origin.
    @ObservationIgnored public var onChange: (() -> Void)?

    init() {}

    /// claimOnReport makes `pane`'s next role report take the lead unless it already leads.
    public func claimOnReport(pane: UUID) { claims.insert(pane) }

    /// takeClaim answers whether `pane` owes a claim, ending it.
    public func takeClaim(pane: UUID) -> Bool { claims.remove(pane) != nil }

    /// arm stages saved leads, by pane identity, for each pane's first attach after a restore.
    func arm(_ leads: [UUID: String]) { pendingReclaims.merge(leads) { _, new in new } }

    /// disarm drops the armed leads of `panes` that no attach took.
    func disarm(_ panes: some Sequence<UUID>) { panes.forEach { pendingReclaims[$0] = nil } }

    /// pendingReclaim is the saved lead `pane`'s next attach takes back; that attach's `begin` drops it.
    public func pendingReclaim(pane: UUID) -> String? { pendingReclaims[pane] }

    /// savedLead is what a snapshot keeps for `pane`: its attachment's reclaim target, the armed lead of a pane that
    /// has not attached since the restore, or the one a pane parked to reconnect will take back.
    func savedLead(pane: UUID) -> String? {
        if let state = states[pane] { return state.reclaimAfterDrop }
        return pendingReclaims[pane] ?? RemoteReconnectBook.shared.entries[pane]?.reclaim
    }

    /// begin starts over for `pane`: reports of its previous attachment no longer match and are dropped. `source` is the
    /// pane of this Mac a panel pane shows.
    public func begin(_ attachment: ZmxLeadAttachment, pane: UUID, reattaching: Bool = false, showing source: UUID? = nil) {
        pendingReclaims[pane] = nil
        panelSources[pane] = source
        states[pane] = ZmxLeadState(attachment: attachment, reattaching: reattaching)
        attachments &+= 1
        onChange?()
    }

    /// The role `notice` moved `pane` to, nil when it changed nothing.
    public func apply(_ notice: ZmxLeadNotice, pane: UUID) -> ZmxLeadRole? {
        guard var state = states[pane], state.apply(notice) else { return nil }
        states[pane] = state
        onChange?()
        return state.role
    }

    /// setAwaitsDaemon records what `pane`'s attachment `nonce` said about its daemon; false for any other attachment.
    public func setAwaitsDaemon(_ waits: Bool, nonce: String, pane: UUID) -> Bool {
        guard states[pane]?.attachment.nonce == nonce else { return false }
        states[pane]?.awaitsDaemon = waits
        return true
    }

    public func awaitsDaemon(pane: UUID?) -> Bool { pane.flatMap { states[$0]?.awaitsDaemon } ?? false }

    public func role(pane: UUID?) -> ZmxLeadRole? { pane.flatMap { states[$0]?.role } }

    /// leadsHere is whether `pane` or a panel of it on this Mac leads: a pane covered by such a panel follows, yet its
    /// session is used here.
    public func leadsHere(pane: UUID) -> Bool {
        role(pane: pane) == .leader || panelSources.contains { $0.value == pane && role(pane: $0.key) == .leader }
    }

    public func covered(pane: UUID?) -> Bool { pane.flatMap { states[$0]?.covered } ?? false }

    public func reattaching(pane: UUID?) -> Bool { pane.flatMap { states[$0]?.reattaching } ?? false }

    public func forget(pane: UUID) {
        states[pane] = nil
        panelSources[pane] = nil
        claims.remove(pane)
        pendingReclaims[pane] = nil
        onChange?()
    }
}

/// RemoteWork is the kind of work an origin hands to a viewer, which decides the viewers that can take it.
enum RemoteWork {
    case ask, statusSound, overlay, pick
    case page(RemotePageNeeds)
}

/// RemotePageNeeds is what a page asks of the viewer showing it; with no source, whatever its source needs is not judged.
struct RemotePageNeeds {
    var source: PresentationPageSource?
    var log = false
    var accepts = false
}

extension PresentationPage {
    var needs: RemotePageNeeds { RemotePageNeeds(source: source, log: textLog != nil, accepts: acceptFiles == true) }
}

extension PresentationHub {
    /// takes is whether viewer `owner` is one `work` may go to at all: a viewer listing `asks.only` takes asks, status
    /// sounds and the pages it can show, never an overlay or a pick.
    func takes(_ work: RemoteWork, owner: Int) -> Bool {
        guard supports(Self.asksOnlyKind, owner: owner) else { return true }
        switch work {
        case .ask, .statusSound: return true
        case .page(let needs): return presenterShows(needs, owner: owner)
        case .overlay, .pick: return false
        }
    }

    /// presenterShows is whether viewer `owner` speaks the page frames and, for a content page, its sources; a log page
    /// also needs live text pages, which an older viewer would show as a static page, and an accepting page `page.accept`.
    func presenterShows(_ needs: RemotePageNeeds, owner: Int) -> Bool {
        guard Self.pageKinds.allSatisfy({ supports($0, owner: owner) }) else { return false }
        if needs.log, !supports(Self.pageTextKind, owner: owner) { return false }
        if needs.accepts, !supports(Self.pageAcceptKind, owner: owner) { return false }
        if needs.source?.isContent == true, !supports(Self.pageContentKind, owner: owner) { return false }
        if case .document? = needs.source { return supports(Self.pageDocumentKind, owner: owner) }
        if case .pdf? = needs.source { return supports(Self.pagePdfKind, owner: owner) }
        if case .review(_, _, .folder)? = needs.source { return supports(Self.pageFolderReviewKind, owner: owner) }
        if case .review? = needs.source { return supports(Self.pageReviewKind, owner: owner) }
        if case .folder? = needs.source { return supports(Self.pageFolderKind, owner: owner) }
        if case .forwarded? = needs.source { return supports(Self.pageForwardKind, owner: owner) }
        return true
    }
}

extension AppStore {
    /// presentsRemotely is whether a session effect goes to a viewer: always when headless, else when it follows.
    func presentsRemotely(_ session: Session, paneIdentity: UUID?) -> Bool {
        headless || session.followsRemotely(paneIdentity: paneIdentity)
    }

    /// remoteRecipient is the token of the viewer new `work` for `paneIdentity` of `session`, or for the whole session
    /// when nil, goes to; nil keeps it on this Mac or, headless, holds it for a viewer to come.
    func remoteRecipient(_ session: Session, paneIdentity: UUID?, for work: RemoteWork) -> Int? {
        recipient(session, paneIdentity: paneIdentity, for: work, held: false)
    }

    /// pendingRecipient is `remoteRecipient` for `work` already open, nil when that viewer cannot take held work; an
    /// older one sees only what opens while it is connected.
    func pendingRecipient(_ session: Session, paneIdentity: UUID?, for work: RemoteWork) -> Int? {
        guard let owner = recipient(session, paneIdentity: paneIdentity, for: work, held: true), takesHeld(work, owner) else { return nil }
        return owner
    }

    // a viewer that cannot take this work is passed over: a Mac keeps the work, its own pane being the one the viewer
    // covered, and a headless origin gives it to the next viewer able to take it
    private func recipient(_ session: Session, paneIdentity: UUID?, for work: RemoteWork, held: Bool) -> Int? {
        let pane = paneIdentity ?? session.terminalIdentity
        guard let hub = presentationHub, presentsRemotely(session, paneIdentity: paneIdentity),
              let routed = hub.route(session: session.id, pane: pane) else { return nil }
        let covers = coversPane(paneIdentity, of: session)
        if hub.takes(work, owner: routed), covers(routed) { return routed }
        guard headless else { return nil }
        return hub.route(session: session.id, pane: pane) { takesInstead(work, $0) && covers($0) && (!held || takesHeld(work, $0)) }
    }

    /// leadRecipient is the viewer newest leading `pane` of `session` that `work` already open moves to, nil when it
    /// stays where it is: on a Mac, as long as the newest one cannot take this work.
    func leadRecipient(session: UUID, pane: UUID, for work: RemoteWork) -> Int? {
        guard let hub = presentationHub, let claimant = hub.leadClaimant(session: session, pane: pane) else { return nil }
        let covers = coversPane(pane, of: self.session(withID: session))
        if hub.takes(work, owner: claimant), covers(claimant) { return takesHeld(work, claimant) ? claimant : nil }
        guard headless else { return nil }
        return hub.leadClaimant(session: session, pane: pane) { takesInstead(work, $0) && covers($0) && takesHeld(work, $0) }
    }

    // an older viewer knows the scratch of a session but no slot over it, so it would refuse what it is sent
    private func coversPane(_ pane: UUID?, of session: Session?) -> (Int) -> Bool {
        guard let pane, pane == session?.localScratchIdentity else { return { _ in true } }
        return { [presentationHub] in presentationHub?.supports(PresentationHub.scratchOverlayKind, owner: $0) == true }
    }

    /// takesInstead is whether viewer `owner` can stand in for one that cannot take `work`.
    private func takesInstead(_ work: RemoteWork, _ owner: Int) -> Bool {
        guard let hub = presentationHub, hub.takes(work, owner: owner) else { return false }
        switch work {
        case .page(let needs): return hub.presenterShows(needs, owner: owner)
        case .pick: return hub.supports("pick.request", owner: owner)
        case .ask, .statusSound, .overlay: return true
        }
    }

    /// takesHeld is whether viewer `owner` can be handed `work` already open.
    private func takesHeld(_ work: RemoteWork, _ owner: Int) -> Bool {
        switch work {
        case .ask: return takesHeldAsk(owner)
        case .page(let needs): return takesHeldPage(needs, owner)
        case .statusSound, .overlay, .pick: return takesHeldWork(owner)
        }
    }

    /// takesHeldPage is whether viewer `owner` can be handed a page already open, which carries no job token.
    func takesHeldPage(_ needs: RemotePageNeeds, _ owner: Int) -> Bool {
        takesHeldAsk(owner) && presentationHub?.presenterShows(needs, owner: owner) == true
    }

    /// takesHeldWork is whether viewer `owner` can be handed work already open, which reaches it in a pending batch
    /// and may carry a job token.
    func takesHeldWork(_ owner: Int) -> Bool {
        takesHeldAsk(owner) && presentationHub?.supports(PresentationHub.jobTokenKind, owner: owner) == true
    }

    /// takesHeldAsk is whether viewer `owner` can be handed an ask already open, which carries no job token.
    func takesHeldAsk(_ owner: Int) -> Bool {
        presentationHub?.supports(PresentationHub.pendingSnapshotKind, owner: owner) == true
    }
}

extension Session {
    /// Remote presentation requires the target pane, or the primary pane for session-wide work, to follow on this Mac,
    /// the same pane whose leader the work is routed to.
    func followsRemotely(paneIdentity: UUID?) -> Bool {
        guard let pane = paneIdentity ?? terminalIdentity else { return false }
        return ZmxLeadBook.shared.role(pane: pane) == .follower && !ZmxLeadBook.shared.leadsHere(pane: pane)
    }

    /// The identity of the pane behind a surface slot, a Live scratch's included; nil for the ephemeral ones, which
    /// have no daemon, and for a page row's primary.
    public func paneIdentity(for surface: TerminalZoomSurface) -> UUID? {
        switch surface {
        case .primary: terminalIdentity
        case .split: splitPaneIdentity
        case .scratch: scratchClientIdentity
        default: nil
        }
    }

    /// overlayIdentity is the pane identity an origin routes `pane`'s overlay by, nil for a pane that does not exist and
    /// for a scratch with no daemon of this host's behind it.
    func overlayIdentity(_ pane: OverlayPane) -> UUID? {
        switch pane {
        case .left: terminalIdentity
        case .right: splitPaneIdentity
        case .scratch: localScratchIdentity
        }
    }

    /// The identity of the terminal in `pane`, nil when there is none, as for a page row's left pane.
    public func paneIdentity(for pane: StatusPane) -> UUID? {
        switch pane {
        case .left: terminalIdentity
        case .right: splitPaneIdentity
        case .scratch: scratchClientIdentity
        }
    }
}

extension AppStore {
    /// A pane's `lead` read-back changed, as each attach of `pane` reports.
    public func leadRoleChanged(pane: UUID? = nil) {
        scheduleTreeChanged()
        if let pane { paneAttached(pane) }
    }
}
