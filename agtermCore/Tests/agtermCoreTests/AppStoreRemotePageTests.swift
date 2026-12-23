import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreRemotePageTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var bodies: [PresentationFrame.Body] { frames.map(\.body) }

        var commands: [PresentationPageCommand] {
            bodies.compactMap { if case .pageCommand(let command) = $0 { command } else { nil } }
        }

        func offer(_ page: HtmlOverlay) -> Int? {
            bodies.compactMap { if case .pageRequest(let r) = $0, r.page == page.id.uuidString { r.offer } else { nil } }.last
        }
    }

    final class Drafts {
        var kinds: [ControlEventKind] = []
    }

    static let start = Date(timeIntervalSince1970: 1_789_000_000)

    let store: AppStore
    let drafts = Drafts()
    let hub = PresentationHub(staleTimeout: 30)
    let presenter = Sink()

    init() {
        let drafts = drafts
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        store = AppStore(persistence: PersistenceStore(directory: dir), controlEventSink: { drafts.kinds.append($0.kind) })
    }

    // a presenter that predates document pages cannot decode one and would drop its whole stream
    @Test func aPresenterWithoutDocumentPagesIsNotHandedOne() throws {
        let (session, _) = try origin(kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageDocumentKind })
        let page = HtmlOverlay(source: .document(path: "/tmp/agdoc/pr.html"))
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil)

        #expect(store.openRemotePage(session.id, overlay: page, options: options, now: Self.start) == .unsupported)
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(presenter.bodies.allSatisfy { if case .pageRequest = $0 { false } else { true } })
    }

    @Test(arguments: [true, false]) func aTablePageOpensInColumnsOnlyWhereTheViewerHasThem(shows: Bool) throws {
        let (session, _) = try origin(kinds: PresentationHub.supportedKinds.filter { shows || $0 != PresentationHub.pageTableKind })

        #expect(open(session, HtmlOverlay(source: .text(path: "/tmp/a.csv", line: nil))) == .opened)

        let request = try #require(presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.last)
        #expect(request.textSeed?.expand == (shows ? true : nil))
    }

    @Test func losingThePresenterBringsItsPagesHereAndKeepsAnAcceptedAnswer() throws {
        let (session, presenterID) = try origin(split: true)
        let pending = file(), answered = file()
        #expect(open(session, pending) == .opened)
        #expect(open(session, answered, pane: .left) == .opened)
        HtmlPageOutcomes.shared.submit(answered.id, value: "kept")

        hub.unsubscribe(try #require(presenterID))
        store.reconcileOpenWork(forSession: session.id)

        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(session.htmlOverlay?.id == pending.id)
        #expect(session.paneOverlay(.left)?.html?.id == answered.id)
        #expect(HtmlPageOutcomes.shared.outcome(for: pending.id)?.outcome == .pending)
        #expect(HtmlPageOutcomes.shared.outcome(for: answered.id)?.value == "kept")
    }

    @Test func aTokenClaimsOnceWithinItsDeadlineForTheSamePresenter() throws {
        let (session, _) = try origin()
        let page = file()
        #expect(open(session, page) == .opened)
        let token = try requestToken()

        #expect(store.claimRemotePage(token: UUID().uuidString, now: Self.start) == nil)
        let claim = try #require(store.claimRemotePage(token: token, now: Self.start.addingTimeInterval(5)))
        #expect(claim == RemotePageClaim(sessionID: session.id, pane: nil, overlay: page))
        #expect(store.claimRemotePage(token: token, now: Self.start.addingTimeInterval(6)) == nil)
    }

    @Test func aLateClaimIsRefusedAndExpiryEndsOnlyAnUnclaimedFilePage() throws {
        let (session, _) = try origin(split: true)
        let filePage = file(), webPage = try url("https://example.com/")
        #expect(open(session, filePage) == .opened)
        let token = try requestToken()
        #expect(open(session, webPage, pane: .left) == .opened)
        let late = Self.start.addingTimeInterval(AppStore.pageClaimWindow + 1)

        #expect(store.claimRemotePage(token: token, now: late) == nil)
        store.expireRemotePageClaims(now: late)

        #expect(session.remoteOverlays.slot(nil) == nil)
        #expect(session.remoteOverlays.slot(.left)?.page?.overlay.id == webPage.id)
        #expect(HtmlPageOutcomes.shared.outcome(for: filePage.id)?.outcome == .dismissed)
    }

    @Test func aCloseFromAnEarlierOfferLeavesThePageReofferedToTheSameViewer() throws {
        let headless = AppStore(persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-tests-\(UUID().uuidString)")), paneFinalizer: nil, headless: true)
        headless.presentationHub = hub
        let workspace = headless.addWorkspace(name: "work")
        let session = try #require(headless.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        let viewer = try claimant(session, leads: [session.paneIdentity])
        let page = file()
        #expect(headless.openRemotePage(session.id, overlay: page, options: ControlSessionOverlayOpenOptions(
            command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil), now: Self.start) == .opened)
        headless.withdrawRemotePage(page.id)
        #expect(headless.offerPendingPage(try #require(session.remoteOverlays.slot(nil)), in: session, now: Self.start))

        let offers = viewer.sink.bodies.compactMap { if case .pageRequest(let r) = $0 { r.offer } else { nil } }
        let first = try #require(offers.first)
        #expect(offers.count == 2 && offers.last != first)

        let echo = PresentationPageChange(page: page.id.uuidString, reason: PresentationPageChange.channelLost)
        headless.receiveRemotePageFrame(.pageClosed(echo), forSession: session.id, from: viewer.gen)
        var stale = echo
        stale.offer = first
        headless.receiveRemotePageFrame(.pageClosed(stale), forSession: session.id, from: viewer.gen)
        headless.receiveRemotePageFrame(.pageState(PresentationPageState(
            page: page.id.uuidString, title: "stale", address: nil, load: .loaded, error: nil, canGoBack: false,
            canGoForward: false, hidden: true, appliedSeq: 0, offer: first)), forSession: session.id, from: viewer.gen)

        #expect(session.remoteOverlays.slot(nil)?.owner == viewer.gen)
        #expect(session.remoteOverlays.slot(nil)?.page?.hidden == false)
    }

    private func claimant(_ session: Session, leads: [UUID], kinds: [String] = PresentationHub.supportedKinds)
        throws -> (id: PresentationHub.SubscriberID, gen: Int, sink: Sink) {
        let sink = Sink()
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        let gen = sink.frames[0].gen
        hub.receive(PresentationFrame(gen: gen, rev: 0, body: .leadReport(PresentationLeadReport(leaders: leads))), from: id)
        return (id, gen, sink)
    }

    private func clicked(_ path: String) -> HtmlOverlay {
        HtmlOverlay(source: .markdown(path: path), clicked: true)
    }

    private func origin(kinds: [String] = PresentationHub.supportedKinds,
                        split: Bool = false) throws -> (Session, PresentationHub.SubscriberID?) {
        store.presentationHub = hub
        hub.onOwnerLost = { [store] session, owner in store.remoteOverlayOwnerLost(forSession: session, owner: owner) }
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        if split {
            store.toggleSplit(session.id)
            session.surface = SpySurface(paneToken: "left")
            session.splitSurface = SpySurface(paneToken: "right")
        }
        setLead(.follower, pane: session.paneIdentity)
        if let pane = session.splitPaneIdentity { setLead(.follower, pane: pane) }
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: presenter) { PresentationSnapshot(status: nil, hud: nil) }
        hub.receive(PresentationFrame(gen: presenter.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        return (session, id)
    }

    private func open(_ session: Session, _ page: HtmlOverlay, pane: OverlayPane? = nil, size: Int? = nil,
                      forwarded: Bool = false) -> RemotePageOpen {
        store.openRemotePage(session.id, overlay: page, options: ControlSessionOverlayOpenOptions(
            command: "", cwd: nil, wait: false, sizePercent: size, backgroundColor: nil, follow: true, pane: pane,
            forwardedTo: forwarded ? presenter.frames[0].gen : nil), now: Self.start)
    }

    private func file() -> HtmlOverlay {
        HtmlOverlay(source: .file(path: "/tmp/docs/index.html", grantRoot: "/tmp/docs"), javascript: true)
    }

    private func url(_ address: String) throws -> HtmlOverlay {
        HtmlOverlay(source: .url(try #require(URL(string: address))))
    }

    private func requestToken() throws -> String {
        try #require(presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r.token } else { nil } }.last)
    }

    private func setLead(_ role: ZmxLeadRole?, pane: UUID) {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        if let role, let notice = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):\(role.rawValue):1") {
            _ = ZmxLeadBook.shared.apply(notice, pane: pane)
        }
    }
}
