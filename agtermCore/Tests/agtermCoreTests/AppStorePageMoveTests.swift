import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStorePageMoveTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var bodies: [PresentationFrame.Body] { frames.map(\.body) }

        var requests: [PresentationPage] { bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } } }

        var commands: [PresentationPageCommand] { bodies.compactMap { if case .pageCommand(let c) = $0 { c } else { nil } } }

        func closed(_ page: UUID) -> Bool {
            bodies.contains(.pageClose(PresentationPageChange(page: page.uuidString, reason: PresentationPageChange.channelLost)))
        }
    }

    struct Viewer {
        let id: PresentationHub.SubscriberID
        let gen: Int
        let sink: Sink
    }

    static let start = Date(timeIntervalSince1970: 1_789_000_000)

    let store = makeStore()
    let hub = PresentationHub(staleTimeout: 30)

    private func viewer(_ session: Session, acquire: Bool = false, kinds: [String] = PresentationHub.supportedKinds) throws -> Viewer {
        let sink = Sink()
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        let gen = sink.frames[0].gen
        if acquire { hub.receive(PresentationFrame(gen: gen, rev: 0, body: .presenterAcquire), from: id) }
        return Viewer(id: id, gen: gen, sink: sink)
    }

    private func session(following: Bool = true) throws -> Session {
        store.presentationHub = hub
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: session.paneIdentity)
        if following, let notice = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):follower:1") {
            _ = ZmxLeadBook.shared.apply(notice, pane: session.paneIdentity)
        }
        return session
    }

    private func open(_ session: Session, _ page: HtmlOverlay, size: Int? = nil,
                      points: OverlayPointSize = OverlayPointSize()) -> RemotePageOpen {
        store.openRemotePage(session.id, overlay: page, options: ControlSessionOverlayOpenOptions(
            command: "", cwd: nil, wait: false, sizePercent: size, backgroundColor: nil, points: points), now: Self.start)
    }

    private func state(_ page: HtmlOverlay, offer: Int?, hidden: Bool = false, title: String? = nil,
                       text: PresentationTextState? = nil) -> PresentationFrame.Body {
        .pageState(PresentationPageState(page: page.id.uuidString, title: title, address: "/a", load: .loaded, error: nil,
                                         canGoBack: false, canGoForward: false, hidden: hidden, appliedSeq: 0, text: text,
                                         offer: offer))
    }

    private func file() -> HtmlOverlay { HtmlOverlay(source: .file(path: "/tmp/docs/index.html", grantRoot: "/tmp/docs")) }

    private func url() throws -> HtmlOverlay { HtmlOverlay(source: .url(try #require(URL(string: "https://example.com/")))) }

    @Test func aChannelPageStaysWithItsHolderUntilItsOfferIsClaimedAndCommitted() throws {
        let session = try session()
        let first = try viewer(session, acquire: true)
        let second = try viewer(session)
        let page = file()
        #expect(open(session, page) == .opened)
        let held = try #require(first.sink.requests.last?.token)
        #expect(store.offerPageCandidate(page.id, forSession: session.id, to: second.gen, now: Self.start))
        let offered = try #require(second.sink.requests.last)

        store.receiveRemotePageFrame(state(page, offer: offered.offer), forSession: session.id, from: second.gen)
        #expect(session.remoteOverlays.slot(nil)?.owner == first.gen)
        #expect(store.claimRemotePage(token: offered.token, now: Self.start)?.overlay.id == page.id)
        #expect(store.claimRemotePage(token: offered.token, now: Self.start) == nil)
        #expect(store.remotePageClaimToken(page.id) == held)
        #expect(store.pageCandidateClaimed(page.id, token: offered.token))
        let move = try #require(store.commitPageCandidate(page.id, token: offered.token))
        #expect(!first.sink.closed(page.id))
        store.finishPageMove(move)

        #expect(session.remoteOverlays.slot(nil)?.owner == second.gen)
        #expect(store.remotePageClaimToken(page.id) == offered.token)
        #expect(session.remoteOverlays.slot(nil)?.page?.offer == offered.offer)
        #expect(first.sink.closed(page.id))
    }

    @Test func aPageClosedBeforeItsOfferIsConfirmedTakesTheOfferDownAndStaysClosed() throws {
        let session = try session()
        _ = try viewer(session, acquire: true)
        let second = try viewer(session)
        let page = file()
        #expect(open(session, page) == .opened)
        #expect(store.offerPageCandidate(page.id, forSession: session.id, to: second.gen, now: Self.start))
        let offered = try #require(second.sink.requests.last)
        #expect(store.claimRemotePage(token: offered.token, now: Self.start) != nil)

        store.closeRemoteOverlay(session.id, pane: nil)

        #expect(second.sink.closed(page.id))
        #expect(!store.pageCandidateClaimed(page.id, token: offered.token))
        #expect(store.commitPageCandidate(page.id, token: offered.token) == nil)
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .dismissed)
    }

    @Test func anAcceptingPageShownHereMovesOnlyToAViewerThatShowsAcceptingPages() throws {
        let session = try session(following: false)
        let older = try viewer(session, kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageAcceptKind })
        let current = try viewer(session)
        let page = HtmlOverlay(source: .file(path: "/tmp/docs/drop.html", grantRoot: "/tmp/docs"), javascript: true, acceptFiles: true)
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil) == nil)

        #expect(!store.offerPageCandidate(page.id, forSession: session.id, to: older.gen, now: Self.start))
        #expect(older.sink.requests.isEmpty)
        #expect(store.offerPageCandidate(page.id, forSession: session.id, to: current.gen, now: Self.start))
        #expect(current.sink.requests.last?.acceptFiles == true)
    }

    @Test func aViewersPageMountsHereWithItsOutcomeStillOpen() throws {
        let session = try session()
        let first = try viewer(session, acquire: true)
        let page = file()
        #expect(open(session, page, size: 50) == .opened)
        store.receiveRemotePageFrame(state(page, offer: first.sink.requests.last?.offer, hidden: true), forSession: session.id,
                                     from: first.gen)

        #expect(store.mountRemotePageHere(page.id, forSession: session.id))

        #expect(session.htmlOverlay?.id == page.id)
        #expect(session.overlaySizePercent == 50)
        #expect(session.overlayHidden)
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(first.sink.closed(page.id))
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .pending)
    }

    @Test(arguments: [false, true])
    func aViewerWithoutFoldersIsNeverSentOne(isReview: Bool) throws {
        let missing = isReview ? PresentationHub.pageFolderReviewKind : PresentationHub.pageFolderKind
        let kinds = PresentationHub.supportedKinds.filter { $0 != missing }, review = Review(title: "docs", path: "/tmp/docs", kind: .folder)
        let page = HtmlOverlay(source: isReview ? review.page : .files(root: "/tmp/docs"))
        let led = try session()
        let leading = try viewer(led, acquire: true, kinds: kinds)
        #expect(open(led, page) == .unsupported)
        #expect(leading.sink.requests.isEmpty)

        let shown = try session(following: false)
        #expect(store.openHtmlOverlay(shown.id, pane: nil, overlay: page, sizePercent: nil) == nil)
        for _ in 0..<2 {
            let older = try viewer(shown, kinds: kinds)
            #expect(!store.offerPageCandidate(page.id, forSession: shown.id, to: older.gen, now: Self.start))
            #expect(older.sink.requests.isEmpty)
        }
        #expect(shown.htmlOverlay?.id == page.id)
    }

    @Test func aFolderPageStartsOnTheNextScreenAtTheFilePickedAfterItsOffer() throws {
        let session = try session()
        let first = try viewer(session, acquire: true)
        let second = try viewer(session)
        let page = HtmlOverlay(source: .files(root: "/tmp/docs")), place = FolderPlace(root: "/tmp/docs", key: "/tmp/docs", prefix: "")
        #expect(open(session, page) == .opened)
        #expect(store.offerPageCandidate(page.id, forSession: session.id, to: second.gen, now: Self.start))
        let offered = try #require(second.sink.requests.last)

        var folder = FolderState(root: "/tmp/docs")
        (folder.open, folder.selected, folder.kind, folder.shown, folder.narrowed) = (["src"], "src/b.swift", .file, "src/b.swift", "src")
        store.receiveRemotePageFrame(.pageState(PresentationPageState(
            page: page.id.uuidString, title: nil, address: nil, load: .loaded, error: nil, canGoBack: false, canGoForward: false, hidden: false,
            appliedSeq: 0, text: PresentationTextState(query: "x"), folder: folder, offer: first.sink.requests.last?.offer)), forSession: session.id, from: first.gen)
        #expect(store.claimRemotePage(token: offered.token, now: Self.start) != nil)

        let start = try #require(store.startFolder(page.id, at: place))
        #expect(start.state == folder)
        #expect(start.text?.query == "x")

        var remembered = FilePlaces.Place(), tree = FileTree()
        (remembered.open, remembered.selected) = (folder.open, folder.selected)
        tree.restore(remembered, narrowed: folder.narrowed)
        tree.take(.init(FileTreeListing(entries: ["src/a.swift", "src/b.swift"].map { .init(path: $0, kind: .file) }, isGit: true)))
        #expect(tree.selected == "src/b.swift")
        #expect(tree.base == "src")
    }

    @Test func closingTheSplitTakesDownThePageOfferedFromItsRightPane() throws {
        let session = try session(following: false)
        store.toggleSplit(session.id)
        _ = try viewer(session)
        let second = try viewer(session)
        let page = try url()
        #expect(store.openHtmlOverlay(session.id, pane: .right, overlay: page, sizePercent: nil) == nil)
        #expect(store.offerPageCandidate(page.id, forSession: session.id, to: second.gen, now: Self.start))

        store.closeSplit(session.id)

        #expect(second.sink.closed(page.id))
    }

    @Test func aPageShownHereFollowsItsPaneWhenThePanesSwapBeforeItsOfferIsConfirmed() throws {
        let session = try session(following: false)
        store.toggleSplit(session.id)
        _ = try viewer(session)
        let second = try viewer(session)
        let page = file()
        #expect(store.openHtmlOverlay(session.id, pane: .left, overlay: page, sizePercent: nil) == nil)
        #expect(store.offerPageCandidate(page.id, forSession: session.id, to: second.gen, now: Self.start))
        let offered = try #require(second.sink.requests.last)

        #expect(store.swapPanes(session.id, allowingUnrealized: true) == nil)
        #expect(store.claimRemotePage(token: offered.token, now: Self.start) != nil)
        #expect(store.commitPageCandidate(page.id, token: offered.token) != nil)

        #expect(session.remoteOverlays.slot(.right)?.owner == second.gen)
        #expect(session.remoteOverlays.slot(.left) == nil)
        #expect(session.openPaneOverlays.isEmpty)
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .pending)
    }
}
