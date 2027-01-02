import Foundation

/// PresentationSink is where the hub hands a subscriber's frames. The bounded queue and the socket live behind
/// it, off the main actor; the hub only learns whether a frame was taken.
@MainActor
public protocol PresentationSink: AnyObject {
    /// Returns false when the consumer's queue is full, which the hub treats as a stalled subscriber.
    func offer(_ frame: PresentationFrame) -> Bool
    func close(_ reason: PresentationHub.CloseReason)
    /// finish hands `frame` as the stream's last line and closes once it is written.
    func finish(_ frame: PresentationFrame)
}

extension PresentationSink {
    public func finish(_ frame: PresentationFrame) { _ = offer(frame) }
}

/// PresentationHub fans a session's presentation state out to the viewers subscribed to it.
@MainActor
public final class PresentationHub {
    public enum CloseReason: Equatable, Sendable {
        case stalled
        case stale
        case ended
    }

    public enum SubscribeError: Error, Equatable {
        case unsupportedVersion(Int)
    }

    public struct SubscriberID: Hashable, Sendable {
        let generation: Int
    }

    private final class Subscriber {
        let session: UUID
        let generation: Int
        let sink: PresentationSink
        var kinds: Set<String> = []
        var revision = 0
        // the first ping still unanswered; a late heartbeat sends a ping before it can call the viewer stale
        var pingedAt: Date?
        /// held is the deltas published while the snapshot is being taken, so they land after it, each with its status stamp.
        var held: [(body: PresentationFrame.Body, statusSince: Double?)]? = []
        /// mail is the counts this viewer last accepted, from its snapshot or a mail frame.
        var mail: PresentationMail?
        /// companions is the membership this viewer last accepted, from its snapshot or a companions frame.
        var companions: PresentationCompanions?
        /// leads are the origin panes this viewer last reported leading; leadsAt orders its report among all viewers'.
        var leads: Set<UUID> = []
        var leadsAt = 0
        /// views are the origin panes this viewer last reported showing, received at viewsAt.
        var views: Set<UUID> = []
        var viewsAt: Date?
        /// inUse is the Mac in use as this viewer last reported it, received at viewsAt.
        var inUse = false
        let device: PresentationDevice?
        /// leadDevices are the devices this viewer last accepted, from its snapshot or a lead.device frame.
        var leadDevices = PresentationLeadDevices()

        init(session: UUID, generation: Int, sink: PresentationSink, device: PresentationDevice?) {
            self.session = session
            self.generation = generation
            self.sink = sink
            self.device = device
        }

        @MainActor func decodable(_ body: PresentationFrame.Body) -> PresentationFrame.Body {
            let accepted = PresentationHub.acceptedShapes(kinds)
            let restored = kinds.contains(PresentationHub.statusRestoredKind)
            guard accepted.count < StatusShape.allCases.count || !restored else { return body }
            switch body {
            case .status(let status):
                return .status(status.flatMap { Self.decodable($0, shapes: accepted, restored: restored) })
            case .snapshot(var snapshot):
                snapshot.status = snapshot.status.flatMap { Self.decodable($0, shapes: accepted, restored: restored) }
                return .snapshot(snapshot)
            default:
                return body
            }
        }

        // a viewer that cannot tell a restored status would announce it as new, running its hooks again
        private static func decodable(_ status: PresentationStatus, shapes accepted: Set<StatusShape>,
                                      restored: Bool) -> PresentationStatus? {
            if status.restored == true, !restored { return nil }
            guard let shape = status.shape, !accepted.contains(shape) else { return status }
            var status = status
            status.shape = nil
            return status
        }
    }

    /// The kinds a desktop viewer lists in its hello.
    public static let supportedKinds = ["status", "hud", "notify", "message", "mail", "context", "info", "layout", "sound", askFormKind, askOtherKind,
                                        overlayPointsKind, pageContentKind, pageDocumentKind, pagePdfKind, pageLinksKind, statusShapesKind,
                                        statusCheckmarkKind, linkClickKind, linkSnapshotKind, pendingSnapshotKind, jobTokenKind, pageForwardKind,
                                        pageTextKind, pageFilesKind, pageExpandKind, pageTableKind, pageAcceptKind, statusClearKind, restartRespawnKind, presenterVacantKind,
                                        leadReportKind, offerIdentityKind, endedKind, companionsKind, progressKind,
                                        jobProgressKind, leadDeviceKind, viewReportKind, heldQuestionKind, nameKind, pickSearchKind,
                                        statusRestoredKind, pageReviewKind, linkSaveKind, pageFolderKind, pageFolderReviewKind, sessionPanelKind,
                                        scratchOverlayKind]
                                        + pageKinds + pickKinds
    /// nameKind is the capability of taking the session's manual name and of sending `rename`, answered by
    /// `rename.result`.
    public static let nameKind = "name"
    /// sessionPanelKind is a viewer's capability of showing another session of the origin in the overlay slot.
    public static let sessionPanelKind = "overlay.session"
    /// scratchOverlayKind is a viewer's capability of showing a program or page over the origin's scratch.
    public static let scratchOverlayKind = "overlay.scratch"
    /// progressKind is a viewer's capability of taking `session.progress` writes to the session's panes.
    public static let progressKind = "progress"
    /// jobProgressKind is a presenter's capability of taking `session.progress` writes to an overlay job it shows.
    public static let jobProgressKind = "job.progress"
    /// hostKinds are what this origin agrees with a viewer: the desktop's kinds and those only a phone lists.
    static let hostKinds = supportedKinds + [asksOnlyKind, appearanceKind]
    /// phoneKinds are what a phone lists in its hello.
    public static let phoneKinds = ["status", statusClearKind, "context", "layout", askFormKind, askOtherKind, pendingSnapshotKind,
                                    leadReportKind, offerIdentityKind, endedKind, asksOnlyKind, pageContentKind, pageDocumentKind,
                                    pagePdfKind, pageLinksKind, pageTextKind, pageFilesKind, pageExpandKind, pageTableKind, pageForwardKind,
                                    pageAcceptKind, appearanceKind, statusRestoredKind, pageReviewKind,
                                    pageFolderKind, pageFolderReviewKind] + pageKinds
    /// appearanceKind is a phone's capability of drawing the origin's terminal look; a Mac viewer keeps its own.
    public static let appearanceKind = "appearance"
    /// asksOnlyKind is a viewer's word that no overlay or pick goes to it; it still takes the pages its kinds show.
    public static let asksOnlyKind = "asks.only"
    /// companionsKind is a viewer's capability of following the session's companion membership.
    public static let companionsKind = "companions"
    /// leadDeviceKind is a viewer's capability of taking the devices leading the session's panes.
    public static let leadDeviceKind = "lead.device"
    /// endedKind is a viewer's capability of taking `ended`, the origin's word that the session is gone for good.
    public static let endedKind = "ended"
    /// pageKinds are the presentation kinds a presenter must speak to be handed a page.
    public static let pageKinds = ["page.request", "page.rejected", "page.close", "page.closed", "page.command",
                                   "page.state"]
    /// pickKinds are the presentation kinds a presenter must speak to be handed a session-bound pick.
    public static let pickKinds = ["pick.request", "pick.resolve", "pick.rejected", "pick.dismiss"]
    /// pickSearchKind advertises matching pick items' hidden `search` text; an older presenter drops the field and
    /// would offer a different row for the same query.
    public static let pickSearchKind = "pick.search"
    /// restartRespawnKind is an origin's capability of publishing a restarted pane's respawn, which carries every viewer's
    /// attach across the restart.
    public static let restartRespawnKind = "restart.respawn"
    /// leadReportKind is a viewer's capability of reporting the panes it leads, so new work for them is routed to it.
    public static let leadReportKind = "lead.report"
    /// viewReportKind is a viewer's capability of reporting the panes it shows on a Mac in use, which silences phone
    /// alerts for them, and whether that Mac is in use, which silences them all.
    public static let viewReportKind = "view.report"
    /// heldQuestionKind is a viewer's capability of taking the panes whose question waits on the phone list, so its first
    /// key in one hands the question back instead of reaching the agent.
    public static let heldQuestionKind = "question.held"
    /// viewLife is how long a view report counts; a viewer still showing panes repeats it sooner, so one that slept or
    /// went quiet mid-report stops counting.
    public static let viewLife: TimeInterval = 15
    /// offerIdentityKind is the capability of echoing each hand-over's `offer` in every reply about it, so a reply to an
    /// earlier offer of the same work to the same viewer is told apart. A viewer holds what an origin listing it hands
    /// over and it cannot show yet, instead of refusing it.
    public static let offerIdentityKind = "offer.id"
    /// presenterVacantKind is a viewer's capability of asking for the role again when the origin reports it vacant.
    public static let presenterVacantKind = "presenter.vacant"
    /// statusClearKind is an origin's capability of taking `status.clear` and `status.seen` from its presenter.
    public static let statusClearKind = "status.clear"
    /// pendingSnapshotKind is a presenter's capability of taking a headless origin's pending interactions.
    public static let pendingSnapshotKind = "pending.snapshot"
    /// jobTokenKind is a presenter's capability of passing an overlay job's offer token to its helper.
    public static let jobTokenKind = "job.token"
    /// askFormKind is the capability of drawing an ask's text field, choice list and cancel role. It names no
    /// frame body: an ask needing it travels as an ordinary `ask.request`, sent only to a presenter listing it.
    public static let askFormKind = "ask.form"
    /// askOtherKind is the capability of drawing a choice list's free-form row; a presenter with only
    /// `ask.form` would drop the row, so such an ask needs both.
    public static let askOtherKind = "ask.other"
    /// overlayPointsKind advertises point sizing without adding a frame kind.
    public static let overlayPointsKind = "overlay.points"
    /// pageContentKind advertises the image, markdown and text page sources without adding a frame kind.
    public static let pageContentKind = "page.content"
    /// pageDocumentKind advertises the clicked-HTML document page source.
    public static let pageDocumentKind = "page.document"
    /// pagePdfKind advertises the PDF page source.
    public static let pagePdfKind = "page.pdf"
    /// pageReviewKind advertises the review page source and its channel.
    public static let pageReviewKind = "page.review"
    /// pageFolderReviewKind advertises reviews of a folder, which an older viewer cannot read.
    public static let pageFolderReviewKind = "page.review.folder"
    /// pageFolderKind advertises Files pages, on the origin the `folder.open` a viewer sends for one too.
    public static let pageFolderKind = "page.folder"
    /// pageLinksKind advertises a markdown page that follows its links under `PresentationPage.markdownLinks`; an older
    /// presenter would fetch the original spelling and `.md` pictures, so it is handed the page without links.
    public static let pageLinksKind = "page.links"
    /// pageForwardKind is a presenter's capability of reaching an origin's loopback URL page through an ssh forward it
    /// opens.
    public static let pageForwardKind = "page.forward"
    /// pageTextKind advertises live text pages: log pages, the text page actions, their `pageResult` answers and the
    /// text state in `pageState`.
    public static let pageTextKind = "page.text"
    /// pageFilesKind advertises the diff page file jump, a page action an older `page.text` presenter cannot decode.
    public static let pageFilesKind = "page.files"
    /// pageExpandKind advertises the JSON Lines expand toggle, a page action an older `page.text` presenter cannot decode.
    public static let pageExpandKind = "page.expand"
    /// pageTableKind advertises CSV and TSV columns under the expand toggle; an older `page.expand` presenter shows such
    /// a file raw while reporting a seeded expand back.
    public static let pageTableKind = "page.table"
    /// pageAcceptKind advertises a page that takes dropped and pasted files as paths; a presenter without it would hand
    /// an image pasted or dropped there to WebKit, so it is never handed such a page.
    public static let pageAcceptKind = "page.accept"
    /// statusShapesKind advertises the expanded status-shape set.
    public static let statusShapesKind = "status.shapes"
    /// statusCheckmarkKind advertises `StatusShape.checkmark`, added after `status.shapes` shipped.
    public static let statusCheckmarkKind = "status.checkmark"
    /// statusRestoredKind advertises a viewer that shows `PresentationStatus.restored` without a status event; one without
    /// it is sent idle in its place.
    public static let statusRestoredKind = "status.restored"

    /// acceptedShapes is the shape set a viewer advertising `kinds` decodes; a shape outside it is cleared, and
    /// that viewer draws its own Settings shape instead.
    static func acceptedShapes(_ kinds: Set<String>) -> Set<StatusShape> {
        var shapes = kinds.contains(statusShapesKind) ? StatusShape.expanded : StatusShape.original
        if kinds.contains(statusCheckmarkKind) { shapes.insert(.checkmark) }
        return shapes
    }
    /// linkClickKind advertises forwarded clicks and the refusal frame that answers one.
    public static let linkClickKind = "link.click"
    /// linkSnapshotKind advertises snapshots: a forwarded click carrying an id and `open` selectors may be answered with
    /// the file instead of a page.
    public static let linkSnapshotKind = "link.snapshot"
    /// linkSaveKind advertises saves: a forwarded click asking to save its file is answered with that file as a
    /// `link.snapshot`, or with a refusal, never with a page.
    public static let linkSaveKind = "link.save"

    private let staleTimeout: TimeInterval
    private let now: () -> Date
    private var subscribers: [SubscriberID: Subscriber] = [:]
    private var lastGeneration = 0
    private var lastLeadReport = 0
    private var sessionLeadReports: [UUID: Int] = [:]
    private var lastOffer = 0
    private var layouts: [UUID: PresentationLayout] = [:]
    private var heldPanes: [UUID: Set<UUID>] = [:]
    private var appearance: PresentationAppearance?
    private var grant = PresenterGrant()

    /// onOwnerLost runs with a session and the token of a viewer of it whose stream ended, after any role it held is
    /// released: the work that viewer owned has nobody left to answer it.
    public var onOwnerLost: (@MainActor (UUID, Int) -> Void)?
    private var batches: [Int: [PresentationFrame.Body]] = [:]
    /// onPresenterGranted runs once a viewer took `session`'s presenter role and was told so.
    public var onPresenterGranted: (@MainActor (UUID) -> Void)?
    /// onLeadReport runs once a viewer of `session` replaced the set of panes it leads.
    public var onLeadReport: (@MainActor (UUID) -> Void)?
    /// onHandBack runs with a session and a pane of it whose held question a viewer's first key returned.
    public var onHandBack: (@MainActor (UUID, UUID) -> Void)?
    /// onOpenWork runs a placement pass for a session one main turn after `scheduleOpenWork` asked for it, once
    /// however often it was asked meanwhile, so a pass never runs inside the call that changed a place.
    public var onOpenWork: (@MainActor (UUID) -> Void)?
    private var openWorkDue: Set<UUID> = []
    /// onPresenterFrame runs with what a viewer sent about work, and that viewer's token. An answer echoing another
    /// viewer's owner, and a clear, seen or click from a viewer neither holding the role nor leading a pane, are dropped
    /// before this is reached; the receiver checks that the sender owns the page or overlay a frame names.
    public var onPresenterFrame: (@MainActor (UUID, Int, PresentationFrame.Body) -> Void)?

    public init(staleTimeout: TimeInterval, now: @escaping () -> Date = Date.init) {
        self.staleTimeout = staleTimeout
        self.now = now
    }

    /// Registers a viewer and sends it hello, then the snapshot, then whatever was published meanwhile.
    ///
    /// The subscriber is registered BEFORE `snapshot` runs, so a change made while the snapshot is taken is
    /// held and delivered after it and nothing falls between the two.
    @discardableResult
    public func subscribe(session: UUID, hello: PresentationHello, sink: PresentationSink,
                          snapshot: () -> PresentationSnapshot) throws -> SubscriberID {
        guard let version = PresentationCodec.negotiatedVersion(ours: PresentationCodec.version,
                                                                theirs: hello.version) else {
            throw SubscribeError.unsupportedVersion(hello.version)
        }
        lastGeneration += 1
        let id = SubscriberID(generation: lastGeneration)
        let subscriber = Subscriber(session: session, generation: lastGeneration, sink: sink,
                                    device: hello.device.flatMap(PresentationDevice.init(rawValue:)))
        subscribers[id] = subscriber

        var state = snapshot()
        if layouts[session] == nil { layouts[session] = state.layout }
        let held = subscriber.held ?? []
        subscriber.held = nil
        let kinds = Self.hostKinds.filter(hello.kinds.contains)
        subscriber.kinds = Set(kinds)
        let devices = leadDevices(of: session)
        if !devices.isEmpty, subscriber.kinds.contains(Self.leadDeviceKind) { state.leadDevices = PresentationLeadDevices(devices) }
        if let panes = heldPanes[session], subscriber.kinds.contains(Self.heldQuestionKind) { state.heldPanes = PresentationHeldPanes(panes) }
        if !subscriber.kinds.contains(Self.nameKind) { state.name = nil }
        state.appearance = subscriber.kinds.contains(Self.appearanceKind) ? appearance : nil
        // presenter is offered only to a viewer that asked for it, so a slice-1 viewer stays a mirror
        let answer = PresentationHello(version: version, kinds: kinds, mode: hello.mode)
        let opening: [(body: PresentationFrame.Body, statusSince: Double?)] = [(.hello(answer), nil), (.snapshot(state), nil)]
        for (body, statusSince) in opening + held where takes(body, subscriber) {
            guard send(body, to: id, statusSince: statusSince) else { break }
        }
        return id
    }

    /// end tells every viewer of `sessions` that its session is gone for good and drops it: `ended` as the stream's last
    /// frame, or a plain close for a viewer that did not list the kind.
    public func end(sessions: [UUID]) {
        let ending = Set(sessions)
        for (id, subscriber) in subscribers where ending.contains(subscriber.session) {
            subscribers.removeValue(forKey: id)
            if subscriber.kinds.contains(Self.endedKind) {
                subscriber.sink.finish(PresentationFrame(gen: subscriber.generation, rev: subscriber.revision, body: .ended))
            } else {
                subscriber.sink.close(.ended)
            }
            release(id, session: subscriber.session)
        }
        for session in ending where subscriberCount(session: session) == 0 { layouts[session] = nil }
        ending.forEach { heldPanes[$0] = nil }
    }

    /// answerEnded answers a viewer's hello for a session already gone: hello, so the viewer has a generation, then
    /// `ended` as the last frame. A viewer that did not list the kind is closed with nothing sent.
    public func answerEnded(session: UUID, hello: PresentationHello, sink: PresentationSink) throws {
        guard let version = PresentationCodec.negotiatedVersion(ours: PresentationCodec.version, theirs: hello.version) else {
            throw SubscribeError.unsupportedVersion(hello.version)
        }
        guard hello.kinds.contains(Self.endedKind) else {
            sink.close(.ended)
            return
        }
        lastGeneration += 1
        let answer = PresentationHello(version: version, kinds: Self.hostKinds.filter(hello.kinds.contains), mode: hello.mode)
        guard sink.offer(PresentationFrame(gen: lastGeneration, rev: 0, body: .hello(answer))) else {
            sink.close(.stalled)
            return
        }
        sink.finish(PresentationFrame(gen: lastGeneration, rev: 1, body: .ended))
    }

    /// newOffer numbers a hand-over to viewer `owner`, nil when that viewer does not echo offers and its replies are
    /// matched by owner alone.
    public func newOffer(toOwner owner: Int) -> Int? {
        guard supports(Self.offerIdentityKind, owner: owner) else { return nil }
        lastOffer += 1
        return lastOffer
    }

    public func unsubscribe(_ id: SubscriberID) {
        guard let subscriber = subscribers.removeValue(forKey: id) else { return }
        if subscriberCount(session: subscriber.session) == 0 { layouts[subscriber.session] = nil }
        release(id, session: subscriber.session)
    }

    /// send hands `body` to the viewer `owner` names. False when it is gone, it stalled and was dropped, or `body` is a
    /// negotiated kind its hello did not list, which an older viewer would skip.
    @discardableResult
    public func send(_ body: PresentationFrame.Body, toOwner owner: Int) -> Bool {
        let id = SubscriberID(generation: owner)
        guard let subscriber = subscribers[id] else { return false }
        if Self.supportedKinds.contains(body.kind), !subscriber.kinds.contains(body.kind) { return false }
        if batches[owner] != nil {
            batches[owner]?.append(body)
            return true
        }
        return send(body, to: id)
    }

    /// batch sends what `fill` hands each viewer of `session` as pending chunks and one commit of its own, so each
    /// applies its share together or, when its stream ends first, none of it.
    public func batch(session: UUID, _ fill: () -> Void) {
        let owners = subscribers.values.filter { $0.session == session }.map(\.generation)
        for owner in owners { batches[owner] = [] }
        fill()
        for owner in owners {
            let bodies = batches.removeValue(forKey: owner) ?? []
            guard !bodies.isEmpty, let chunks = try? PresentationPendingBatch.chunks(bodies) else { continue }
            for chunk in chunks { send(.pendingChunk(chunk), toOwner: owner) }
            send(.pendingCommit, toOwner: owner)
        }
    }

    /// publishMail sends `session`'s mail counts to each viewer whose last accepted counts differ, so every viewer
    /// converges on the current map whatever it saw in between.
    public func publishMail(_ mail: PresentationMail, session: UUID) {
        for (id, subscriber) in subscribers where subscriber.session == session {
            if subscriber.held != nil {
                subscriber.held?.append((.mail(mail), nil))
                continue
            }
            if subscriber.mail != mail { send(.mail(mail), to: id) }
        }
    }

    /// publishCompanions sends `session`'s companion membership to each viewer listing the kind whose last accepted
    /// membership differs.
    public func publishCompanions(_ companions: PresentationCompanions, session: UUID) {
        for (id, subscriber) in subscribers where subscriber.session == session {
            if subscriber.held != nil {
                subscriber.held?.append((.companions(companions), nil))
                continue
            }
            if takes(.companions(companions), subscriber) { send(.companions(companions), to: id) }
        }
    }

    // a held frame is judged at replay, once the hello settled the kinds and the snapshot the last companions list
    private func takes(_ body: PresentationFrame.Body, _ subscriber: Subscriber) -> Bool {
        switch body {
        case .companions(let companions): subscriber.kinds.contains(Self.companionsKind) && subscriber.companions != companions
        case .progress: subscriber.kinds.contains(Self.progressKind)
        case .heldPanes: subscriber.kinds.contains(Self.heldQuestionKind)
        case .name: subscriber.kinds.contains(Self.nameKind)
        case .appearance: subscriber.kinds.contains(Self.appearanceKind)
        default: true
        }
    }

    private func leadDevices(of session: UUID) -> [UUID: PresentationDevice] {
        let panes = subscribers.values.filter { $0.session == session }.reduce(into: Set()) { $0.formUnion($1.leads) }
        return panes.reduce(into: [:]) { $0[$1] = claimant(session: session, pane: $1)?.device }
    }

    private func publishLeadDevices(session: UUID) {
        LeadDeviceBook.shared.set(leadDevices(of: session), session: session)
        for (id, subscriber) in subscribers where subscriber.session == session && subscriber.kinds.contains(Self.leadDeviceKind) {
            // read again for each viewer: a send can drop a stalled one, and its claims go with it
            let devices = PresentationLeadDevices(leadDevices(of: session))
            if subscriber.leadDevices != devices { send(.leadDevices(devices), to: id) }
        }
    }

    /// subscribedSessions are the sessions at least one viewer follows.
    public var subscribedSessions: Set<UUID> { Set(subscribers.values.map(\.session)) }

    func publishLayout(_ layout: PresentationLayout, session: UUID) {
        guard subscriberCount(session: session) > 0, layouts[session] != layout else { return }
        layouts[session] = layout
        publish(.layout(layout), session: session)
        scheduleOpenWork(session)
    }

    /// publishHeld replaces the panes each session holds a question for, `panes` naming every such session, and tells
    /// the viewers of each session whose set changed.
    public func publishHeld(_ panes: [UUID: Set<UUID>]) {
        let previous = heldPanes
        heldPanes = panes.filter { !$0.value.isEmpty }
        for session in Set(previous.keys).union(heldPanes.keys) where previous[session] != heldPanes[session] {
            publish(.heldPanes(PresentationHeldPanes(heldPanes[session] ?? [])), session: session)
        }
    }

    /// publishAppearance replaces the origin's terminal look and sends a change to every viewer listing the kind.
    public func publishAppearance(_ value: PresentationAppearance) {
        guard value != appearance else { return }
        appearance = value
        for session in subscribedSessions { publish(.appearance(value), session: session) }
    }

    /// publish sends `body` to every viewer of `session`; `statusSince` rides beside a status body.
    public func publish(_ body: PresentationFrame.Body, session: UUID, statusSince: Double? = nil) {
        for (id, subscriber) in subscribers where subscriber.session == session {
            if subscriber.held != nil {
                subscriber.held?.append((body, statusSince))
                continue
            }
            if takes(body, subscriber) { send(body, to: id, statusSince: statusSince) }
        }
    }

    /// Handles a frame a viewer sent. One from another generation is left over from an earlier connection.
    public func receive(_ frame: PresentationFrame, from id: SubscriberID) {
        guard let subscriber = subscribers[id], frame.gen == subscriber.generation else { return }
        switch frame.body {
        case .ack: subscriber.pingedAt = nil
        case .ping: send(.ack, to: id)
        case .presenterAcquire:
            // a vacancy can cross a viewer's first acquire, so the holder may ask twice; pending work goes out once
            let repeated = grant.holder(of: subscriber.session) == id
            let granted = grant.acquire(session: subscriber.session, by: id)
            send(granted ? .presenterGranted : .presenterRefused, to: id)
            guard granted, !repeated else { return }
            onPresenterGranted?(subscriber.session)
            scheduleOpenWork(subscriber.session)
        case .leadReport(let report):
            guard subscriber.kinds.contains(Self.leadReportKind) else { return }
            lastLeadReport += 1
            subscriber.leads = Set(report.leaders)
            subscriber.leadsAt = lastLeadReport
            sessionLeadReports[subscriber.session, default: 0] += 1
            onLeadReport?(subscriber.session)
            scheduleOpenWork(subscriber.session)
            publishLeadDevices(session: subscriber.session)
        case .viewReport(let report):
            guard subscriber.kinds.contains(Self.viewReportKind) else { return }
            subscriber.views = Set(report.panes)
            subscriber.inUse = subscriber.device == nil && report.inUse == true
            subscriber.viewsAt = now()
        case .handBack(let ref):
            guard subscriber.kinds.contains(Self.heldQuestionKind), heldPanes[subscriber.session]?.contains(ref.pane) == true else { return }
            onHandBack?(subscriber.session, ref.pane)
        case .askResolve(let answer):
            if answer.owner == id.generation { onPresenterFrame?(subscriber.session, id.generation, frame.body) }
        case .askRejected(let ref):
            if ref.owner == id.generation { onPresenterFrame?(subscriber.session, id.generation, frame.body) }
        case .pickResolve(let answer):
            if answer.owner == id.generation { onPresenterFrame?(subscriber.session, id.generation, frame.body) }
        case .pickRejected(let ref):
            if ref.owner == id.generation { onPresenterFrame?(subscriber.session, id.generation, frame.body) }
        case .overlayRejected, .overlayClosed, .panelTyped, .pageRejected, .pageClosed, .pageState, .pageResult:
            onPresenterFrame?(subscriber.session, id.generation, frame.body)
        case .linkClick, .folderOpen, .statusClear, .statusSeen:
            guard grant.holder(of: subscriber.session) == id || !subscriber.leads.isEmpty else { return }
            onPresenterFrame?(subscriber.session, id.generation, frame.body)
        case .rename(let rename):
            guard subscriber.kinds.contains(Self.nameKind) else { return }
            guard grant.holder(of: subscriber.session) == id || !subscriber.leads.isEmpty else {
                send(.renameResult(PresentationRenameResult(id: rename.id, error: RenameError.notPresenter)), to: id)
                return
            }
            onPresenterFrame?(subscriber.session, id.generation, frame.body)
        default: break
        }
    }

    /// heartbeat closes every subscriber that left a ping unanswered past the stale timeout and pings the rest.
    /// The owner of the streams calls this on its own timer.
    public func heartbeat() {
        let current = now()
        for (id, subscriber) in subscribers {
            if let pingedAt = subscriber.pingedAt, current.timeIntervalSince(pingedAt) > staleTimeout {
                drop(id, reason: .stale)
                continue
            }
            if subscriber.pingedAt == nil { subscriber.pingedAt = current }
            send(.ping, to: id)
        }
    }

    public func subscriberCount(session: UUID) -> Int {
        subscribers.values.count { $0.session == session }
    }

    /// route is the token of the viewer that takes new work for `pane` of `session`, or for the session as a whole when
    /// `pane` is nil: the viewer leading that pane (the primary one for session-wide work), else the grant holder.
    public func route(session: UUID, pane: UUID?) -> Int? { route(session: session, pane: pane) { _ in true } }

    /// route among the viewers `eligible` accepts.
    func route(session: UUID, pane: UUID?, eligible: (Int) -> Bool) -> Int? {
        if let target = pane ?? layouts[session]?.primary, let claimant = claimant(session: session, pane: target, eligible: eligible) {
            return claimant.generation
        }
        return grant.holder(of: session).map(\.generation).flatMap { eligible($0) ? $0 : nil }
    }

    // the newest report still naming the pane wins, so withdrawing a claim hands the pane back to an older claimant
    private func claimant(session: UUID, pane: UUID, eligible: (Int) -> Bool = { _ in true }) -> Subscriber? {
        subscribers.values.filter { $0.session == session && $0.leads.contains(pane) && eligible($0.generation) }
            .max { $0.leadsAt < $1.leadsAt }
    }

    /// Whether a viewer holds `session`'s presenter role.
    public func hasPresenter(session: UUID) -> Bool { grant.holder(of: session) != nil }

    /// presenter is the token of the viewer holding `session`'s presenter role, nil when none does.
    public func presenter(of session: UUID) -> Int? { grant.holder(of: session)?.generation }

    /// supports is whether viewer `owner` is connected and listed `kind` in its hello.
    public func supports(_ kind: String, owner: Int) -> Bool {
        subscribers[SubscriberID(generation: owner)]?.kinds.contains(kind) == true
    }

    func supports(pick: PendingPick, owner: Int) -> Bool {
        supports("pick.request", owner: owner) && (!pick.usesSearch || supports(Self.pickSearchKind, owner: owner))
    }

    /// device is the device viewer `owner` named in its hello, nil for a Mac or a viewer no longer connected.
    func device(owner: Int) -> PresentationDevice? { subscribers[SubscriberID(generation: owner)]?.device }

    /// isConnected is whether the stream of viewer `owner` is still up, so work it owns can still be answered.
    public func isConnected(owner: Int) -> Bool { subscribers[SubscriberID(generation: owner)] != nil }

    /// viewed is whether a viewer of `session` reported showing `pane` within `viewLife`, or the pane's leader is a Mac
    /// that sends no view reports, whose lead is the only sign it shows the pane.
    public func viewed(session: UUID, pane: UUID) -> Bool {
        if let leader = claimant(session: session, pane: pane), leader.device == nil, !leader.kinds.contains(Self.viewReportKind) {
            return true
        }
        let current = now()
        return subscribers.values.contains {
            guard $0.session == session, $0.views.contains(pane), let at = $0.viewsAt else { return false }
            return current.timeIntervalSince(at) < Self.viewLife
        }
    }

    /// viewerInUse is whether a Mac viewing any session reported itself in use within `viewLife`.
    public func viewerInUse() -> Bool {
        let current = now()
        return subscribers.values.contains {
            guard $0.inUse, let at = $0.viewsAt else { return false }
            return current.timeIntervalSince(at) < Self.viewLife
        }
    }

    /// leadReports counts the lead reports session `id`'s viewers sent.
    func leadReports(of id: UUID) -> Int { sessionLeadReports[id] ?? 0 }

    /// leadClaimant is the token of the viewer newest leading `pane` of `session`, nil when none does; unlike `route`
    /// it never falls back to the grant holder.
    public func leadClaimant(session: UUID, pane: UUID) -> Int? { claimant(session: session, pane: pane)?.generation }

    /// leadClaimant among the viewers `eligible` accepts.
    func leadClaimant(session: UUID, pane: UUID, eligible: (Int) -> Bool) -> Int? {
        claimant(session: session, pane: pane, eligible: eligible)?.generation
    }

    /// scheduleOpenWork asks for a placement pass over `session`'s open work (`onOpenWork`).
    public func scheduleOpenWork(_ session: UUID) {
        guard openWorkDue.insert(session).inserted else { return }
        Task { @MainActor [weak self] in
            guard let self, self.openWorkDue.remove(session) != nil else { return }
            self.onOpenWork?(session)
        }
    }

    @discardableResult
    private func send(_ body: PresentationFrame.Body, to id: SubscriberID, statusSince: Double? = nil) -> Bool {
        guard let subscriber = subscribers[id] else { return false }
        let frame = PresentationFrame(gen: subscriber.generation, rev: subscriber.revision, body: subscriber.decodable(body),
                                      statusSince: statusSince)
        guard subscriber.sink.offer(frame) else {
            drop(id, reason: .stalled)
            return false
        }
        subscriber.revision += 1
        switch body {
        case .snapshot(let snapshot):
            subscriber.mail = snapshot.mail
            subscriber.companions = snapshot.companions
            subscriber.leadDevices = snapshot.leadDevices ?? PresentationLeadDevices()
        case .mail(let mail): subscriber.mail = mail
        case .companions(let companions): subscriber.companions = companions
        case .leadDevices(let devices): subscriber.leadDevices = devices
        default: break
        }
        return true
    }

    private func drop(_ id: SubscriberID, reason: CloseReason) {
        guard let subscriber = subscribers.removeValue(forKey: id) else { return }
        if subscriberCount(session: subscriber.session) == 0 { layouts[subscriber.session] = nil }
        subscriber.sink.close(reason)
        release(id, session: subscriber.session)
    }

    private func release(_ id: SubscriberID, session: UUID) {
        let vacated = grant.release(id)
        onOwnerLost?(session, id.generation)
        scheduleOpenWork(session)
        for session in vacated { announceVacancy(session: session) }
        publishLeadDevices(session: session)
    }

    // a refused mirror asks only once per stream, so without this the role stays empty until a viewer reconnects.
    // the mirrors ask through `presenterAcquire` after the drop that freed the role has fully unwound
    private func announceVacancy(session: UUID) {
        for (id, subscriber) in subscribers where subscriber.session == session && subscriber.kinds.contains(Self.presenterVacantKind) {
            send(.presenterVacant, to: id)
        }
    }
}
