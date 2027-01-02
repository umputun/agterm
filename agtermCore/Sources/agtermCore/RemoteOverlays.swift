import Foundation

/// RemoteOverlaySlot is an overlay slot of a session reserved for a job a viewer presents: nothing covers
/// the session here, but a second overlay cannot open on the slot until the job ends.
public struct RemoteOverlaySlot: Equatable, Sendable {
    public let job: String
    /// The pane role the slot covers, nil for the session-wide slot. Follows its pane across a swap.
    public fileprivate(set) var pane: OverlayPane?
    /// owner is the token of the viewer the job was handed to; only that stream can still reach its surface. Nil
    /// while a headless origin holds the slot for a viewer to come.
    public internal(set) var owner: Int?
    /// The size requested for a session-wide overlay, nil for full. What the viewer applied is not known.
    public var sizePercent: Int?
    /// points retains requested overrides even when an older presenter ignores them.
    public var points = OverlayPointSize()
    /// Whether the viewer's surface stays up after the program ends (`--wait`), which keeps the slot held
    /// until that surface is closed.
    public var wait = false
    /// Whether the program already ended, its result recorded, while a held surface keeps the slot.
    public var ended = false
    /// page is what the slot holds instead of a program; `job` is then the page id.
    public var page: RemotePage?
    /// presenterSized marks a picture or a review the presenter fitted itself, whose points only it knows, until a resize
    /// replaces its size whole.
    public var presenterSized = false
    /// panel is another session the viewer shows in the slot, with no job behind `job`.
    public var panel: RemotePanel?
    /// request is a program's request as first made, sent again at each offer.
    var request: PresentationOverlay?

    public init(job: String, pane: OverlayPane?, owner: Int?, sizePercent: Int?, wait: Bool = false,
                ended: Bool = false, page: RemotePage? = nil) {
        self.job = job
        self.pane = pane
        self.owner = owner
        self.sizePercent = sizePercent
        self.wait = wait
        self.ended = ended
        self.page = page
    }
}

public struct RemotePanel: Equatable, Sendable {
    public let session: UUID
    public let panes: Set<UUID>
    var sent: PresentationPanelState
}

/// RemotePage is a page a reserved slot holds: the origin's record of what it opened, and what the presenting
/// Mac last reported it shows.
public struct RemotePage: Equatable, Sendable {
    struct VisibilityRequest: Equatable, Sendable {
        let hidden: Bool
        let seq: Int
    }

    public internal(set) var overlay: HtmlOverlay
    /// token claims the page channel once; it is never reported. Each offer issues a new one.
    var token: String
    var claimDeadline: Date
    /// request is the page as first offered, sent again with a new token at each offer.
    var request: PresentationPage?
    public internal(set) var claimed = false
    /// withdrawnFrom and withdrawnOffer name the copy the page was last taken back from after its channel ended: that
    /// viewer's close of that copy can arrive after the channel's end, and after the page was offered again.
    var withdrawnFrom: Int?
    var withdrawnOffer: Int?
    /// recovered is whether the page was offered to its viewer after the one holding it was lost; on a Mac such a page
    /// that viewer refuses comes here.
    var recovered = false
    /// offer is the current hand-over's, which every report from its presenter echoes.
    var offer: Int?
    /// hidden is the visibility the presenter last reported.
    public internal(set) var hidden = false
    /// requested is a visibility sent and not yet echoed back by the presenter.
    private(set) var requested: VisibilityRequest?
    private(set) var lastSeq = 0
    /// loadedOffer is the offer under which the viewer last reported the page loaded: the evidence a re-offer after its
    /// connection breaks rests on, consumed by that re-offer.
    var loadedOffer: Int?
    /// retried is whether the page is offered again after a broken connection; one that breaks again before it reports
    /// loaded ends.
    var retried = false

    init(overlay: HtmlOverlay, token: String, claimDeadline: Date) {
        self.overlay = overlay
        self.token = token
        self.claimDeadline = claimDeadline
    }

    /// effectiveHidden is what a toggle and a visibility reply go by: an unacknowledged request, else the
    /// presenter's last report, so a hide made on the presenter turns the next toggle into a show.
    var effectiveHidden: Bool { requested?.hidden ?? hidden }

    /// continueSeq starts numbering past `floor`, the last command sequence the page used before it was shown here.
    mutating func continueSeq(after floor: Int) { lastSeq = max(lastSeq, floor) }

    mutating func nextSeq() -> Int {
        lastSeq += 1
        return lastSeq
    }

    mutating func request(hidden: Bool) -> Int {
        let seq = nextSeq()
        requested = VisibilityRequest(hidden: hidden, seq: seq)
        return seq
    }

    /// show makes a page that no presenter holds one to be shown by the next.
    mutating func show() {
        hidden = false
        requested = nil
    }

    /// apply takes the presenter's report, true when the reported visibility, a log's following, the search query or
    /// the wrap changed; counts alone never count. A report echoing the pending request's sequence settles it; an
    /// older one leaves the request pending.
    mutating func apply(_ state: PresentationPageState) -> Bool {
        let wasHidden = hidden
        if state.load == .loaded { loadedOffer = offer }
        overlay.loadState = state.load
        overlay.loadError = state.error
        overlay.current = state.address.map {
            HtmlPageInfo(page: $0, title: state.title, canGoBack: state.canGoBack, canGoForward: state.canGoForward)
        }
        hidden = state.hidden
        if let requested, state.appliedSeq >= requested.seq { self.requested = nil }
        let changed: Bool
        if overlay.source.folderRoot != nil {
            // a screen that has not read the folder yet says nothing of it, and what the last one showed is what it opens with
            changed = state.folder.map { overlay.mirror($0, state.text) } ?? false
        } else {
            changed = state.text.map { overlay.mirror($0) } ?? overlay.dropViewerReports()
        }
        return wasHidden != hidden || changed
    }

    /// apply takes the state a `pageResult` carried; true on the same transitions as a report.
    mutating func apply(_ result: PresentationPageResult) -> Bool {
        guard let folder = result.folder else { return result.state.map { overlay.mirror($0) } ?? false }
        overlay.current = folder.shown.map { HtmlPageInfo(page: folder.root + "/" + $0, title: nil, canGoBack: false, canGoForward: false) }
        return overlay.mirror(folder, result.state)
    }
}

/// PageRefusal is a viewer that refused a page's move, at the session's lead report count `lead`.
struct PageRefusal: Equatable, Sendable {
    let owner: Int
    let lead: Int
}

/// RemoteOverlays is a session's remote overlay state on the origin: the reserved slots, and for each slot
/// the failure a remote job ended with, which `session.overlay.result` reports until the next open there.
public struct RemoteOverlays: Equatable, Sendable {
    public private(set) var slots: [RemoteOverlaySlot] = []
    private var failures: [OverlayPane?: String] = [:]
    /// candidates are pages offered to the viewer they move to, by page id, until that viewer confirms or the offer
    /// is dropped; the page meanwhile stays where it is shown.
    private(set) var candidates: [String: PageCandidate] = [:]
    /// seqFloors are the last command sequences of pages taken back here, by page id, so a page offered out again
    /// never reuses a sequence a reply or a timeout of its earlier copy still answers.
    private(set) var seqFloors: [String: Int] = [:]
    /// refusals are the viewers that refused a page's move, by page id, with the lead report count they refused at:
    /// the page is offered to that viewer again only after the session's next lead report.
    private(set) var refusals: [String: PageRefusal] = [:]

    func candidate(job: String) -> PageCandidate? { candidates[job] }

    mutating func setCandidate(_ candidate: PageCandidate?, job: String) { candidates[job] = candidate }

    mutating func setSeqFloor(_ seq: Int, job: String) { seqFloors[job] = seq }

    mutating func setRefusal(_ refusal: PageRefusal?, job: String) { refusals[job] = refusal }

    public func slot(_ pane: OverlayPane?) -> RemoteOverlaySlot? { slots.first { $0.pane == pane } }

    public func slot(job: String) -> RemoteOverlaySlot? { slots.first { $0.job == job } }

    public func failure(_ pane: OverlayPane?) -> String? { failures[pane] }

    mutating func reserve(_ slot: RemoteOverlaySlot) {
        failures[slot.pane] = nil
        slots.append(slot)
    }

    /// The program ended: the slot is freed, unless a held surface still occupies it on the viewer.
    mutating func end(job: String) -> RemoteOverlaySlot? {
        guard let index = slots.firstIndex(where: { $0.job == job }) else { return nil }
        let slot = slots[index]
        if slot.wait {
            slots[index].ended = true
        } else {
            slots.remove(at: index)
        }
        return slot
    }

    /// `job`'s surface is gone on the viewer: a running program keeps its slot until it ends, a panel has none to wait for.
    mutating func surfaceGone(job: String) {
        guard let index = slots.firstIndex(where: { $0.job == job }) else { return }
        if slots[index].ended || slots[index].panel != nil {
            slots.remove(at: index)
        } else {
            slots[index].wait = false
        }
    }

    mutating func resize(job: String, sizePercent: Int?, points: OverlayPointSize = OverlayPointSize(),
                         presenterSized: Bool = false) {
        guard let index = slots.firstIndex(where: { $0.job == job }) else { return }
        slots[index].sizePercent = sizePercent
        slots[index].points = points
        slots[index].presenterSized = presenterSized
    }

    mutating func remove(job: String) { slots.removeAll { $0.job == job } }

    mutating func update(job: String, _ change: (inout RemoteOverlaySlot) -> Void) {
        guard let index = slots.firstIndex(where: { $0.job == job }) else { return }
        change(&slots[index])
    }

    /// updatePage changes the page held under `job`; false when no slot holds it.
    @discardableResult
    mutating func updatePage(_ job: String, _ change: (inout RemotePage) -> Void) -> Bool {
        guard let index = slots.firstIndex(where: { $0.job == job }), var page = slots[index].page else { return false }
        change(&page)
        slots[index].page = page
        return true
    }

    /// The origin swapped its panes, and each pane's slot and result go with it.
    mutating func swapPanes() {
        for index in slots.indices { slots[index].pane = Self.swapped(slots[index].pane) }
        for job in candidates.keys {
            let pane = Self.swapped(candidates[job]?.arriving?.pane)
            candidates[job]?.arriving?.pane = pane
        }
        (failures[.left], failures[.right]) = (failures[.right], failures[.left])
    }

    private static func swapped(_ pane: OverlayPane?) -> OverlayPane? {
        switch pane {
        case .left: .right
        case .right: .left
        case .scratch, nil: pane
        }
    }

    /// The split was promoted to the primary pane, whose own slot is already dropped.
    mutating func promoteRight() {
        for index in slots.indices where slots[index].pane == .right { slots[index].pane = .left }
        for job in candidates.keys where candidates[job]?.arriving?.pane == .right { candidates[job]?.arriving?.pane = .left }
        failures[.left] = failures[.right]
        failures[.right] = nil
    }

    mutating func recordFailure(_ name: String, pane: OverlayPane?) { failures[pane] = name }

    /// A local open on the slot starts a new result, as the local exit code does.
    mutating func clearFailure(_ pane: OverlayPane?) { failures[pane] = nil }
}

/// PageCandidate is a page offered to the viewer it moves to, beside its current presentation until that viewer
/// confirms it: by adopting the page channel, or with its first report for a URL page.
struct PageCandidate: Equatable, Sendable {
    let owner: Int
    let token: String
    let offer: Int?
    let claimDeadline: Date
    var claimed = false
    /// arriving is the slot a page shown on this Mac takes once the move is confirmed; nil when a viewer shows it.
    var arriving: RemoteOverlaySlot?
}

/// PageMove is a confirmed page move: the viewer that showed the page before, nil when this Mac did, is told to take
/// its copy down once the new presentation is in place.
public struct PageMove: Equatable, Sendable {
    public let page: UUID
    let session: UUID
    let previous: Int?
}
