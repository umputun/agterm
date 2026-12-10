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

    @Test func everyLocalPageKindTravelsToAnotherMacButAReplica() throws {
        #expect(AppStore.presentationSource(.file(path: "/a.html", grantRoot: "/")) == .file(path: "/a.html", grantRoot: "/"))
        #expect(AppStore.presentationSource(.url(try #require(URL(string: "https://x.io/")))) == .url("https://x.io/"))
        #expect(AppStore.presentationSource(.image(path: "/a.png"), imagePixels: ImagePixels(width: 800, height: 600))
            == .image(path: "/a.png", width: 800, height: 600))
        #expect(AppStore.presentationSource(.markdown(path: "/a.md")) == .markdown(path: "/a.md"))
        #expect(AppStore.presentationSource(.text(path: "/a.go", line: 3)) == .text(path: "/a.go", line: 3))
        #expect(AppStore.presentationSource(.replica(path: "/a.html", content: .html)) == nil)
        #expect(AppStore.presentationSource(.replica(path: "/a.png", content: .image(width: 1, height: 1))) == nil)
    }

    @Test func aProgressWriteToAPresentedPageIsRefused() throws {
        let (session, _) = try origin()
        #expect(open(session, try url("https://example.com/review/42"), size: 70) == .opened)

        let response = store.writeProgress(ControlProgressWrite(report: .update(PaneProgress(state: .set, percent: 42)), pane: .overlay),
                                           session: session)

        #expect(response == .failure(ProgressWriteRefusal(message: "no running terminal in overlay")))
        #expect(presenter.bodies.allSatisfy { if case .jobProgress = $0 { false } else { true } })
    }

    @Test func anImageWithoutItsProbedSizeDoesNotTravel() {
        #expect(AppStore.presentationSource(.image(path: "/a.png")) == nil)
    }

    @Test func aPageOpensOnAPresenterThatSpeaksPages() throws {
        let (session, _) = try origin()
        let page = try url("https://example.com/review/42?token=abc")
        var result: RemotePageOpen = .local

        #expect(treeChanges { result = open(session, page, size: 70) } == 1)

        #expect(result == .opened)
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .pending)
        #expect(!session.overlayActive)
        let request = try #require(presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.first)
        #expect(request.page == page.id.uuidString)
        #expect(request.source == .url("https://example.com/review/42?token=abc"))
        #expect(request.sizePercent == 70)
        #expect(request.follow)
        #expect(UUID(uuidString: request.token) != nil)
        let node = try #require(store.htmlOverlayNodes(session, zoom: 1.5)?.first)
        #expect(node.remote == true)
        #expect(node.url == "https://example.com/review/42?token=abc")
        #expect(node.zoom == nil)
        #expect(store.remoteOverlayNodes(of: session) == [ControlRemoteOverlayNode(pane: nil, sizePercent: 70,
                                                                                   pageID: page.id.uuidString)])
    }

    @Test(arguments: [
        (HtmlSource.image(path: "/tmp/shot.png"), PresentationPageSource.image(path: "/tmp/shot.png", width: 640, height: 480)),
        (.markdown(path: "/tmp/notes/README.md"), .markdown(path: "/tmp/notes/README.md")),
        (.text(path: "/tmp/src/main.go", line: 3), .text(path: "/tmp/src/main.go", line: 3)),
        (.document(path: "/tmp/agdoc/pr.html"), .document(path: "/tmp/agdoc/pr.html")),
        (.pdf(path: "/tmp/docs/spec.pdf"), .pdf(path: "/tmp/docs/spec.pdf")),
    ])
    func aContentPageOpensOnAPresenterThatBuildsIt(source: HtmlSource, sent: PresentationPageSource) throws {
        let (session, _) = try origin()
        let page = HtmlOverlay(source: source)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       imagePixels: ImagePixels(width: 640, height: 480))

        #expect(store.openRemotePage(session.id, overlay: page, options: options, now: Self.start) == .opened)

        let request = try #require(presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.first)
        #expect(request.source == sent)
        #expect(request.sizePercent == nil)
        #expect(session.remoteOverlays.slot(nil)?.page?.overlay.id == page.id)
        #expect(!session.overlayActive)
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

    // a presenter that predates pdf pages cannot decode one and would drop its whole stream
    @Test func aPresenterWithoutPdfPagesIsNotHandedOne() throws {
        let (session, _) = try origin(kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.pagePdfKind })
        let page = HtmlOverlay(source: .pdf(path: "/tmp/docs/spec.pdf"))
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil)

        #expect(store.openRemotePage(session.id, overlay: page, options: options, now: Self.start) == .unsupported)
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(presenter.bodies.allSatisfy { if case .pageRequest = $0 { false } else { true } })
    }

    @Test func anAcceptingPageIsOfferedWithItsOptionAndAnOrdinaryOneWithout() throws {
        let (session, _) = try origin(split: true)
        #expect(open(session, accepting(), pane: .left) == .opened)
        #expect(open(session, file(), pane: .right) == .opened)

        let requests = presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }
        #expect(requests.map(\.acceptFiles) == [true, nil])
    }

    @Test func aPresenterWithoutAcceptingPagesIsNotHandedOneButStillShowsAnOrdinaryPage() throws {
        let (session, _) = try origin(kinds: Self.preAcceptKinds)

        #expect(open(session, accepting()) == .unsupported)
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(presenter.bodies.allSatisfy { if case .pageRequest = $0 { false } else { true } })
        #expect(open(session, file()) == .opened)
    }

    @Test func aHeadlessOriginHoldsAnAcceptingPageUntilAViewerThatShowsItAsks() throws {
        let headless = AppStore(persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-tests-\(UUID().uuidString)")), paneFinalizer: nil, headless: true)
        headless.presentationHub = hub
        let workspace = headless.addWorkspace(name: "work")
        let session = try #require(headless.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        let older = try claimant(session, leads: [session.paneIdentity], kinds: Self.preAcceptKinds)
        let page = accepting()

        #expect(headless.openRemotePage(session.id, overlay: page, options: ControlSessionOverlayOpenOptions(
            command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil), now: Self.start) == .opened)
        let held = try #require(session.remoteOverlays.slot(nil))
        #expect(held.owner == nil)
        #expect(pageRequests(older.sink).isEmpty)
        #expect(!headless.offerPendingPage(held, in: session, now: Self.start))

        hub.unsubscribe(older.id)
        let current = try claimant(session, leads: [session.paneIdentity])
        #expect(headless.offerPendingPage(try #require(session.remoteOverlays.slot(nil)), in: session, now: Self.start))
        #expect(pageRequests(current.sink) == [page.id.uuidString])
    }

    @Test(arguments: [true, false])
    func aLinkGrantReachesOnlyAPresenterThatFollowsLinks(supported: Bool) throws {
        let kinds = PresentationHub.supportedKinds.filter { supported || $0 != PresentationHub.pageLinksKind }
        let (session, _) = try origin(kinds: kinds)
        let grant = MarkdownLinkGrant(path: "/tmp/docs/a.md", root: "/tmp/docs")
        let page = HtmlOverlay(source: .markdown(path: "/tmp/docs/a.md"), navigation: true, markdownLinks: grant)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil)

        #expect(store.openRemotePage(session.id, overlay: page, options: options, now: Self.start) == .opened)
        let request = presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.last
        #expect(request?.markdownLinks == (supported ? grant : nil))
        #expect(request?.navigation == supported)
        #expect(session.remoteOverlays.slot(nil)?.page?.overlay.markdownLinks == (supported ? grant : nil))
        #expect(session.remoteOverlays.slot(nil)?.page?.overlay.id == page.id)
    }

    @Test(arguments: [HtmlSource.image(path: "/tmp/shot.png"), .markdown(path: "/tmp/a.md"), .text(path: "/tmp/a.go", line: nil)])
    func aPresenterWithoutContentPagesKeepsTheRefusal(source: HtmlSource) throws {
        let (session, _) = try origin(kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageContentKind })
        let page = HtmlOverlay(source: source)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       imagePixels: ImagePixels(width: 10, height: 10))

        #expect(store.openRemotePage(session.id, overlay: page, options: options, now: Self.start) == .unsupported)
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil) == .presenter)
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(!session.overlayActive)
        #expect(presenter.bodies.allSatisfy { if case .pageRequest = $0 { false } else { true } })
    }

    // an auto-sized image left its origin slot without a size, so the tree read it full and a point resize was refused
    @Test func anAutoSizedImageReservesTheBasePercentAndTakesAPointResize() throws {
        let (session, _) = try origin()
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       imagePixels: ImagePixels(width: 640, height: 480))

        #expect(store.openRemotePage(session.id, overlay: HtmlOverlay(source: .image(path: "/tmp/a.png")), options: options,
                                     now: Self.start) == .opened)

        let request = try #require(presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.first)
        #expect(request.sizePercent == nil)
        #expect(session.remoteOverlays.slot(nil)?.sizePercent == ImagePage.basePercent)
        #expect(store.remoteOverlayNodes(of: session)?.first?.sizePercent == ImagePage.basePercent)
        #expect(store.resizeRemoteOverlay(session.id, sizePercent: nil, points: OverlayPointSize(width: 600)) == .sent)
        #expect(presenter.commands.last?.sizePercent == ImagePage.basePercent)
        #expect(presenter.commands.last?.points == OverlayPointSize(width: 600))
    }

    // a width-only resize replaced the presenter's fitted size, dropping the fitted height
    @Test func pointResizesOfAPresenterSizedImageSendOnlyTheirAxesToMergeUntilASizeReplacesIt() throws {
        let (session, _) = try origin()
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       imagePixels: ImagePixels(width: 640, height: 480))
        #expect(store.openRemotePage(session.id, overlay: HtmlOverlay(source: .image(path: "/tmp/a.png")), options: options,
                                     now: Self.start) == .opened)
        let resize = { (size: Int?, points: OverlayPointSize) -> PresentationPageCommand? in
            #expect(self.store.resizeRemoteOverlay(session.id, sizePercent: size, points: points) == .sent)
            return self.presenter.commands.last
        }

        let width = try #require(resize(nil, OverlayPointSize(width: 600)))
        #expect(width.merge == true && width.points == OverlayPointSize(width: 600) && width.sizePercent == ImagePage.basePercent)
        let height = try #require(resize(nil, OverlayPointSize(height: 300)))
        #expect(height.merge == true && height.points == OverlayPointSize(height: 300))
        #expect(session.remoteOverlays.slot(nil)?.points == OverlayPointSize(width: 600, height: 300))

        let replaced = try #require(resize(60, OverlayPointSize(width: 500)))
        #expect(replaced.merge == nil && replaced.sizePercent == 60 && replaced.points == OverlayPointSize(width: 500))
        let after = try #require(resize(nil, OverlayPointSize(height: 200)))
        #expect(after.merge == nil && after.points == OverlayPointSize(width: 500, height: 200))
    }

    @Test func aFullResizeEndsThePresenterSizing() throws {
        let (session, _) = try origin()
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       imagePixels: ImagePixels(width: 640, height: 480))
        #expect(store.openRemotePage(session.id, overlay: HtmlOverlay(source: .image(path: "/tmp/a.png")), options: options,
                                     now: Self.start) == .opened)

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: nil, points: OverlayPointSize()) == .sent)

        #expect(presenter.commands.last?.merge == nil)
        #expect(session.remoteOverlays.slot(nil)?.presenterSized == false)
        #expect(store.resizeRemoteOverlay(session.id, sizePercent: nil, points: OverlayPointSize(width: 600)) == .notFloating)
    }

    @Test func aSizedImageAndOtherPagesNeverAskToMerge() throws {
        let (session, _) = try origin()
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: 70, backgroundColor: nil,
                                                       imagePixels: ImagePixels(width: 640, height: 480))
        #expect(store.openRemotePage(session.id, overlay: HtmlOverlay(source: .image(path: "/tmp/a.png")), options: options,
                                     now: Self.start) == .opened)

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: nil, points: OverlayPointSize(width: 600)) == .sent)

        #expect(presenter.commands.last?.merge == nil)
        #expect(presenter.commands.last?.sizePercent == 70)
    }

    @Test(arguments: [
        (HtmlSource.image(path: "/tmp/a.png"), OverlayPane?.some(.left), Int?.none, Int?.none),
        (.image(path: "/tmp/a.png"), nil, 60, 60),
        (.markdown(path: "/tmp/a.md"), nil, nil, nil),
    ])
    func onlyAnUnsizedSessionWideImageTakesTheBasePercent(source: HtmlSource, pane: OverlayPane?, size: Int?, reserved: Int?) throws {
        let (session, _) = try origin(split: true)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: size, backgroundColor: nil,
                                                       pane: pane, imagePixels: ImagePixels(width: 640, height: 480))

        #expect(store.openRemotePage(session.id, overlay: HtmlOverlay(source: source), options: options, now: Self.start) == .opened)

        #expect(session.remoteOverlays.slot(pane)?.sizePercent == reserved)
    }

    @Test func pageBelongsRemoteAnswersBySessionID() throws {
        let (session, _) = try origin()

        #expect(store.pageBelongsRemote(session.id, pane: nil))
        setLead(.leader, pane: session.paneIdentity)
        #expect(!store.pageBelongsRemote(session.id, pane: nil))
        #expect(!store.pageBelongsRemote(UUID(), pane: nil))
    }

    @Test func wrapRefusesAPageThePresenterShows() throws {
        let (session, _) = try origin()

        #expect(store.setTextWrap(session.id, pane: nil, mode: .on) == .failure(.remote))
    }

    @Test func aPresenterWithoutPageKindsKeepsTheRefusal() throws {
        let (session, _) = try origin(kinds: [])
        let page = file()

        #expect(open(session, page) == .unsupported)
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil) == .presenter)
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(!session.overlayActive)
    }

    @Test(arguments: [ZmxLeadRole.leader, .unowned, nil] as [ZmxLeadRole?])
    func aPaneThatDoesNotFollowKeepsThePageHere(role: ZmxLeadRole?) throws {
        let (session, _) = try origin()
        setLead(role, pane: session.paneIdentity)
        let page = file()

        #expect(open(session, page) == .local)
        #expect(store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil) == nil)
        #expect(session.htmlOverlayActive)
    }

    @Test func aSessionWidePageFollowsThePrimaryPane() throws {
        let (session, _) = try origin(split: true)
        setLead(.leader, pane: session.paneIdentity)

        #expect(open(session, file()) == .local)
        #expect(open(session, file(), pane: .right) == .opened)
    }

    @Test(arguments: [true, false])
    func pointSizesReachOnlyAPresenterThatTakesThem(supported: Bool) throws {
        let (session, _) = try origin(kinds: supported ? PresentationHub.supportedKinds : PresentationHub.pageKinds)
        let points = OverlayPointSize(height: 240)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: 60,
                                                       backgroundColor: nil, points: points)

        #expect(store.openRemotePage(session.id, overlay: file(), options: options, now: Self.start) == .opened)

        let request = try #require(presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.first)
        #expect(request.sizePercent == 60)
        #expect(request.points == (supported ? points : OverlayPointSize()))
        #expect(session.remoteOverlays.slot(nil)?.points == points)
    }

    @Test func aPointResizeReachesThePresenterMergedWithTheSlot() throws {
        let (session, _) = try origin()
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: 60,
                                                       backgroundColor: nil, points: OverlayPointSize(width: 900))
        #expect(store.openRemotePage(session.id, overlay: file(), options: options, now: Self.start) == .opened)

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: nil, points: OverlayPointSize(height: 300)) == .sent)

        let command = try #require(presenter.commands.last)
        #expect(command.action == .resize)
        #expect(command.sizePercent == 60)
        #expect(command.points == OverlayPointSize(width: 900, height: 300))
    }

    @Test(arguments: ["http://127.0.0.1:8080/app?x=1", "http://app.localhost:8080/app?x=1"])
    func aLoopbackUrlGoesToAPresenterThatForwardsIt(_ address: String) throws {
        let (session, _) = try origin()
        #expect(open(session, try url(address)) == .opened)
        let request = try #require(presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.first)
        #expect(request.source == .forwarded(address))
    }

    @Test func aLoopbackUrlStaysOnThisMacForAPresenterThatCannotForwardIt() throws {
        let (session, _) = try origin(kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageForwardKind })
        #expect(open(session, try url("http://127.0.0.1:8080/")) == .loopback)
        setLead(.leader, pane: session.paneIdentity)
        #expect(open(session, try url("http://127.0.0.1:8080/")) == .local)
    }

    @Test func aRequestOverOneFrameIsRefusedBeforeAnythingChanges() throws {
        let (session, _) = try origin(split: true)
        let shown = file()
        #expect(open(session, shown, pane: .left) == .opened)
        store.openHud(session.id, command: "hud.sh", spec: HudSpec(message: "working"), file: "/tmp/hud",
                      size: HudPanelSize(widthPercent: 30, heightPercent: 8))
        let sent = presenter.frames.count
        let query = String(repeating: "q", count: PresentationCodec.maxFrameBytes)
        let page = try url("https://example.com/report?data=\(query)")

        var result: RemotePageOpen = .opened

        #expect(treeChanges { result = open(session, page) } == 0)

        #expect(result == .tooLarge)
        #expect(session.hudActive)
        #expect(presenter.frames.count == sent)
        #expect(hub.hasPresenter(session: session.id))
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id) == nil)
        #expect(session.remoteOverlays.slots.map(\.job) == [shown.id.uuidString])
    }

    @Test func aTakenSlotAndAMissingPaneAreRefused() throws {
        let (session, _) = try origin()
        #expect(open(session, file()) == .opened)
        #expect(open(session, file()) == .slotTaken)
        #expect(open(session, file(), pane: .right) == .paneMissing)
    }

    @Test func theMirroredStateIsReportedAndOnlyAHiddenChangeTouchesTheTree() throws {
        let (session, _) = try origin()
        let page = file()
        #expect(open(session, page) == .opened)

        #expect(treeChanges { report(page, session, title: "Review") } == 0)
        var node = try #require(store.htmlOverlayNodes(session, zoom: nil)?.first)
        #expect(node.title == "Review")
        #expect(node.page == "/tmp/docs/b.html")
        #expect(node.state == "loaded")
        #expect(node.hidden == nil)

        #expect(treeChanges { report(page, session, hidden: true) } == 1)
        node = try #require(store.htmlOverlayNodes(session, zoom: nil)?.first)
        #expect(node.hidden == true)
        #expect(session.hiddenOverlayNames == ["session"])
    }

    @Test func aPageReportFromAViewerThatDoesNotOwnThePageIsIgnored() throws {
        let (session, presenterID) = try origin()
        let page = file()
        #expect(open(session, page) == .opened)
        hub.onPresenterFrame = { [store] session, sender, body in store.receiveRemotePageFrame(body, forSession: session, from: sender) }
        let mirror = Sink()
        let mirrorID = try hub.subscribe(session: session.id, hello: PresentationHello(
            version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror), sink: mirror) { PresentationSnapshot(status: nil, hud: nil) }
        let closed = PresentationFrame.Body.pageClosed(PresentationPageChange(page: page.id.uuidString, offer: presenter.offer(page)))

        hub.receive(PresentationFrame(gen: mirror.frames[0].gen, rev: 1, body: closed), from: mirrorID)
        #expect(session.remoteOverlays.slots.count == 1)
        hub.receive(PresentationFrame(gen: presenter.frames[0].gen, rev: 1, body: closed), from: try #require(presenterID))
        #expect(session.remoteOverlays.slots.isEmpty)
    }

    @Test func closingSendsTheCloseAndDismissesThePage() throws {
        let (session, _) = try origin()
        let page = file()
        #expect(open(session, page) == .opened)
        var ended: [UUID] = []
        RemotePageEnds.shared.onEnd = { ended.append($0) }
        defer { RemotePageEnds.shared.onEnd = nil }

        #expect(treeChanges { store.closeRemoteOverlay(session.id, pane: nil) } == 1)
        #expect(presenter.bodies.contains(.pageClose(PresentationPageChange(page: page.id.uuidString))))
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(ended == [page.id])
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .dismissed)
    }

    @Test func aSubmitRecordsTheAnswerAndALaterCloseKeepsIt() throws {
        let (session, _) = try origin()
        let page = file()
        #expect(open(session, page) == .opened)

        #expect(store.submitHtmlOverlay(session.id, pane: nil, value: "notes") == nil)
        store.receiveRemotePageFrame(.pageClosed(PresentationPageChange(page: page.id.uuidString, offer: presenter.offer(page))), forSession: session.id, from: presenter.frames[0].gen)

        let outcome = try #require(HtmlPageOutcomes.shared.outcome(for: page.id))
        #expect(outcome.outcome == .submitted)
        #expect(outcome.value == "notes")
        #expect(session.remoteOverlays.slots.isEmpty)
    }

    @Test func aRejectionEndsThePageDismissed() throws {
        let (session, _) = try origin()
        let page = file()
        #expect(open(session, page) == .opened)

        store.receiveRemotePageFrame(.pageRejected(PresentationPageChange(page: page.id.uuidString, reason: "slot taken", offer: presenter.offer(page))),
                                     forSession: session.id, from: presenter.frames[0].gen)
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .dismissed)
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

    @Test func removingTheSessionEndsItsPage() throws {
        let (session, _) = try origin()
        let page = file()
        #expect(open(session, page) == .opened)

        #expect(store.softCloseSession(session.id))
        #expect(presenter.bodies.contains(.pageClose(PresentationPageChange(page: page.id.uuidString))))
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .dismissed)
    }

    @Test func twoTogglesBeforeAnyReportHideThenShow() throws {
        let (session, _) = try origin()
        #expect(open(session, file()) == .opened)

        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .toggle) == nil)
        #expect(!session.anyOverlayShown(nil))
        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .toggle) == nil)
        #expect(session.anyOverlayShown(nil))

        #expect(presenter.commands.map(\.action) == [.hide, .show])
        #expect(presenter.commands.map(\.seq) == [1, 2])
    }

    @Test func aStaleReportDoesNotOverrideANewerRequest() throws {
        let (session, _) = try origin()
        let page = file()
        #expect(open(session, page) == .opened)
        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .hide) == nil)
        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .show) == nil)

        report(page, session, hidden: true, seq: 1)
        #expect(session.anyOverlayShown(nil))
        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .toggle) == nil)
        #expect(presenter.commands.last?.action == .hide)
    }

    @Test func aHideMadeOnThePresenterTurnsTheNextToggleIntoAShow() throws {
        let (session, _) = try origin()
        let page = file()
        #expect(open(session, page) == .opened)
        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .hide) == nil)
        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .show) == nil)
        #expect(presenter.commands.map(\.action) == [.hide, .show])
        let show = try #require(presenter.commands.last).seq
        report(page, session, hidden: false, seq: show)

        report(page, session, hidden: true, seq: show)
        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .toggle) == nil)

        #expect(presenter.commands.map(\.action) == [.hide, .show, .show])
    }

    @Test func aRemoteProgramStillRefusesToHide() throws {
        let (session, _) = try origin()
        store.overlayJobs = OverlayJobs(now: { Self.start })
        let opened = store.openRemoteOverlay(session.id, options: ControlSessionOverlayOpenOptions(
            command: "revdiff", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil),
                                    context: OverlayLaunchContext(command: "revdiff", cwd: "/tmp", sessionEnvironment: [:]))
        guard case .opened = opened else { Issue.record("program was not handed over"); return }
        #expect(store.applyOverlayVisibility(session.id, pane: nil, mode: .hide) == .remote)
    }

    @Test func resizeReachesThePresenterAsACommand() throws {
        let (session, _) = try origin()
        #expect(open(session, file()) == .opened)

        #expect(store.resizeRemoteOverlay(session.id, sizePercent: 40) == true)
        #expect(presenter.commands.last == PresentationPageCommand(page: presenter.commands.last?.page ?? "", seq: 1,
                                                                   action: .resize, sizePercent: 40))
        #expect(store.remoteOverlayNodes(of: session)?.first?.sizePercent == 40)
    }

    @Test(arguments: [(HtmlNavigation.back, PresentationPageAction.back), (.forward, .forward), (.browser, .browser)])
    func aUrlPageNavigationReachesThePresenter(navigation: HtmlNavigation, action: PresentationPageAction) throws {
        let (session, _) = try origin()
        #expect(open(session, try url("https://example.com/a")) == .opened)

        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: navigation) == .sent)

        #expect(presenter.commands.last?.action == action)
    }

    @Test func aFilePageGoesBackAndForwardButFinderAndBrowserAreRefused() throws {
        let (session, _) = try origin()
        #expect(open(session, file()) == .opened)

        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: .back) == .sent)
        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: .forward) == .sent)
        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: .browser) == .refused(OverlayHtmlError.remotePage))
        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: .finder) == .refused(OverlayHtmlError.remotePage))

        #expect(presenter.commands.map(\.action) == [.back, .forward])
    }

    @Test func aContentPageRefusesFinderAndBrowserLikeAFilePage() throws {
        let (session, _) = try origin()
        #expect(open(session, HtmlOverlay(source: .markdown(path: "/tmp/notes/README.md"))) == .opened)

        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: .browser) == .refused(OverlayHtmlError.remotePage))
        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: .finder) == .refused(OverlayHtmlError.remotePage))
        #expect(presenter.commands.isEmpty)
    }

    @Test func expiryEndsAnUnclaimedContentPage() throws {
        let (session, _) = try origin()
        let page = HtmlOverlay(source: .text(path: "/tmp/src/main.go", line: nil))
        #expect(open(session, page) == .opened)

        store.expireRemotePageClaims(now: Self.start.addingTimeInterval(AppStore.pageClaimWindow + 1))

        #expect(session.remoteOverlays.slot(nil) == nil)
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .dismissed)
    }

    @Test func finderOnAUrlPageGivesTheLocalAnswer() throws {
        let (session, _) = try origin()
        #expect(open(session, try url("https://example.com/a")) == .opened)

        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: .finder) == .refused(OverlayHtmlError.finderRequiresFile))
        #expect(presenter.commands.isEmpty)
    }

    @Test(arguments: [false, true])
    func reloadReachesThePresenter(current: Bool) throws {
        let (session, _) = try origin()
        #expect(open(session, file()) == .opened)

        #expect(store.reloadRemotePage(session.id, pane: nil, current: current) == .sent)

        #expect(presenter.commands.last?.action == (current ? .reloadCurrent : .reloadOriginal))
    }

    @Test func aSlotWithoutARemotePageIsLeftToThisMac() throws {
        let (session, _) = try origin()

        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: .back) == .local)
        #expect(store.reloadRemotePage(session.id, pane: nil, current: false) == .local)
    }

    @Test func aReservationWhoseStreamIsGoneRefusesWithoutReopening() throws {
        let (session, presenterID) = try origin()
        #expect(open(session, file()) == .opened)
        hub.onOwnerLost = nil
        hub.unsubscribe(try #require(presenterID))

        #expect(store.reloadRemotePage(session.id, pane: nil, current: false) == .refused(OverlayResultError.viewerGone))
        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: .back) == .refused(OverlayResultError.viewerGone))
        #expect(!session.overlayActive)
    }

    @Test func aPageThePresenterLossBroughtHereIsDrivenHere() throws {
        let (session, presenterID) = try origin()
        #expect(open(session, file()) == .opened)
        hub.unsubscribe(try #require(presenterID))
        store.reconcileOpenWork(forSession: session.id)

        #expect(store.navigateRemotePage(session.id, pane: nil, navigation: .back) == .local)
        #expect(store.htmlOverlayCommandFailure(session.id, pane: nil) == nil)
        #expect(session.overlayActive)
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

    @Test func aForwardedClickReplacesAHiddenClickedPage() throws {
        let (session, _) = try origin()
        let old = clicked("/tmp/a.md")
        #expect(open(session, old) == .opened)
        report(old, session, hidden: true)
        let new = clicked("/tmp/b.md")

        #expect(open(session, new, forwarded: true) == .opened)

        #expect(session.remoteOverlays.slot(nil)?.page?.overlay.id == new.id)
        #expect(presenter.bodies.contains(.pageClose(PresentationPageChange(page: old.id.uuidString))))
    }

    @Test func aForwardedClickLeavesAShownOrUnclickedPageInPlace() throws {
        let (session, _) = try origin()
        let shown = clicked("/tmp/a.md")
        #expect(open(session, shown) == .opened)
        #expect(open(session, clicked("/tmp/b.md"), forwarded: true) == .slotTaken)
        #expect(store.closeRemoteOverlay(session.id, pane: nil))

        let unclicked = HtmlOverlay(source: .markdown(path: "/tmp/c.md"))
        #expect(open(session, unclicked) == .opened)
        report(unclicked, session, hidden: true)
        #expect(open(session, clicked("/tmp/d.md"), forwarded: true) == .slotTaken)
        #expect(session.remoteOverlays.slot(nil)?.page?.overlay.id == unclicked.id)
    }

    @Test func aRefusedForwardedClickKeepsTheHiddenPage() throws {
        let (session, _) = try origin(split: true)
        let old = clicked("/tmp/a.md")
        #expect(open(session, old) == .opened)
        report(old, session, hidden: true)

        let huge = HtmlOverlay(source: .markdown(path: "/" + String(repeating: "a", count: 300_000)), clicked: true)
        #expect(open(session, huge, forwarded: true) == .tooLarge)
        setLead(.leader, pane: session.paneIdentity)
        #expect(open(session, clicked("/tmp/b.md"), forwarded: true) == .local)

        #expect(session.remoteOverlays.slot(nil)?.page?.overlay.id == old.id)
        #expect(!presenter.bodies.contains(.pageClose(PresentationPageChange(page: old.id.uuidString))))
    }

    @Test func aForwardedClickAPresenterCannotShowKeepsTheHiddenPage() throws {
        let (session, _) = try origin(kinds: PresentationHub.pageKinds)
        let old = HtmlOverlay(source: .file(path: "/tmp/docs/a.html", grantRoot: "/tmp/docs"), clicked: true)
        #expect(open(session, old) == .opened)
        report(old, session, hidden: true)

        #expect(open(session, clicked("/tmp/b.md"), forwarded: true) == .unsupported)

        #expect(session.remoteOverlays.slot(nil)?.page?.overlay.id == old.id)
    }

    @Test func anOlderPresenterRefusesALogPageButTakesAPlainTextPage() throws {
        let (older, _) = try origin(kinds: Self.olderKinds)
        #expect(open(older, logPage()) == .unsupported)
        #expect(open(older, HtmlOverlay(source: .text(path: "/tmp/app.log", line: nil))) == .opened)
    }

    @Test func aPresenterWithLiveTextPagesIsHandedTheLogRequest() throws {
        #expect(open(try liveTextOrigin(), logPage()) == .opened)
        let requests = presenter.bodies.compactMap { if case .pageRequest(let page) = $0 { page } else { nil } }
        #expect(requests.last?.textLog == TextLog(tail: 20, follow: true))
    }

    @Test func aTextReportEmitsOnlyWhenFollowingTheQueryOrTheWrapChanges() throws {
        let session = try liveTextOrigin()
        let page = logPage()
        #expect(open(session, page) == .opened)
        let following = PresentationTextState(following: true, log: TextLogReport(lines: 3), revision: 0)

        #expect(treeChanges { textReport(page, session, following) } == 0)
        var counts = following
        counts.log = TextLogReport(lines: 9, clipped: true)
        #expect(treeChanges { textReport(page, session, counts) } == 0)

        for change in [PresentationTextState(following: false, revision: 0), PresentationTextState(following: false, query: "x", revision: 1),
                       PresentationTextState(following: false, query: "x", revision: 1, wrap: true),
                       PresentationTextState(following: false, query: "x", revision: 1, wrap: true, expand: true),
                       PresentationTextState(following: false, query: "x", revision: 1, wrap: true)] {
            #expect(treeChanges { textReport(page, session, change) } == 1)
        }
        var matches = PresentationTextState(following: false, query: "x", revision: 1, matches: 4, current: 2, wrap: true)
        #expect(treeChanges { textReport(page, session, matches) } == 0)
        matches.changes = TextChanges(count: 2, current: 1)
        #expect(treeChanges { textReport(page, session, matches) } == 0)
        matches.files = TextFiles(count: 3, current: 2, path: "b.go")
        #expect(treeChanges { textReport(page, session, matches) } == 0)

        let node = try #require(store.htmlOverlayNodes(session, zoom: nil)?.first?.text)
        #expect(node.following == false)
        #expect(node.search == ControlTextSearchNode(query: "x", matches: 4, current: 2))
        #expect(node.wrap == true)
        #expect(node.expand == nil)
        #expect(node.lines == 9)
        #expect(node.files == ControlTextFilesNode(count: 3, current: 2, path: "b.go"))
    }

    @Test func aTextActionAnswersWithItsResultAfterApplyingItsState() async throws {
        let session = try liveTextOrigin()
        let page = logPage()
        #expect(open(session, page) == .opened)

        let action = Task { await store.remoteTextAction(session.id, pane: nil, .follow(.off)) }
        let command = try await sentCommand()
        #expect(TextPageAction(command) == .follow(.off))
        let result = PresentationPageResult(page: page.id.uuidString, seq: command.seq, ok: true, text: "paused",
                                            state: PresentationTextState(following: false, revision: 0), offer: presenter.offer(page))
        store.receiveRemotePageFrame(.pageResult(PresentationPageResult(page: page.id.uuidString, seq: command.seq + 1, ok: true)),
                                     forSession: session.id, from: presenter.frames[0].gen)
        store.receiveRemotePageFrame(.pageResult(result), forSession: session.id, from: presenter.frames[0].gen)

        #expect(await action.value == .answered(result))
        #expect(session.remoteOverlays.slot(nil)?.page?.overlay.logState?.following == false)
    }

    @Test func anOlderPresenterIsSentNoTextAction() async throws {
        let (session, _) = try origin(kinds: Self.olderKinds)
        #expect(open(session, HtmlOverlay(source: .text(path: "/tmp/a.txt", line: nil))) == .opened)

        #expect(await store.remoteTextAction(session.id, pane: nil, .search(.query("x"))) == .local)
        #expect(presenter.commands.isEmpty)
    }

    @Test func aPresenterWithoutFileNavigationIsSentNoFileAction() async throws {
        let (session, _) = try origin(kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageFilesKind })
        #expect(open(session, HtmlOverlay(source: .text(path: "/tmp/a.diff", line: nil))) == .opened)

        #expect(await store.remoteTextAction(session.id, pane: nil, .files("2")) == .local)
        #expect(presenter.commands.isEmpty)
    }

    @Test func aPresenterWithoutExpandIsSentNoExpandAction() async throws {
        let (session, _) = try origin(kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageExpandKind })
        #expect(open(session, HtmlOverlay(source: .text(path: "/tmp/a.jsonl", line: nil))) == .opened)

        #expect(await store.remoteTextAction(session.id, pane: nil, .expand(.on)) == .local)
        #expect(presenter.commands.isEmpty)
    }

    @Test func anUnansweredTextActionEndsAtTheDeadline() async throws {
        let session = try liveTextOrigin()
        #expect(open(session, logPage()) == .opened)
        store.remoteTextDeadline = .milliseconds(20)

        #expect(await store.remoteTextAction(session.id, pane: nil, .wrap(.on)) == .failed(OverlayResultError.presenterSilent))
    }

    @Test func aHeadlessOriginLosingItsPresenterAnswersTheWaitAndSeedsTheNextOffer() async throws {
        let headless = AppStore(persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-tests-\(UUID().uuidString)")), paneFinalizer: nil, headless: true)
        headless.presentationHub = hub
        hub.onOwnerLost = { [headless] session, owner in headless.remoteOverlayOwnerLost(forSession: session, owner: owner) }
        let workspace = headless.addWorkspace(name: "work")
        let session = try #require(headless.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        setLead(.follower, pane: session.paneIdentity)
        let id = try acquire(session, presenter, kinds: PresentationHub.supportedKinds)
        let page = logPage()
        #expect(headless.openRemotePage(session.id, overlay: page, options: ControlSessionOverlayOpenOptions(
            command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil), now: Self.start) == .opened)
        let seed = PresentationTextState(following: false, query: "err", revision: 2, wrap: true)
        headless.receiveRemotePageFrame(.pageState(PresentationPageState(
            page: page.id.uuidString, title: nil, address: nil, load: .loaded, error: nil, canGoBack: false,
            canGoForward: false, hidden: false, appliedSeq: 0, text: seed, offer: presenter.offer(page))), forSession: session.id, from: presenter.frames[0].gen)

        let action = Task { await headless.remoteTextAction(session.id, pane: nil, .search(.next)) }
        _ = try await sentCommand()
        hub.unsubscribe(id)
        #expect(await action.value == .failed(OverlayResultError.viewerGone))
        let held = try #require(session.remoteOverlays.slot(nil))
        #expect(held.owner == nil)

        let next = Sink()
        _ = try acquire(session, next, kinds: PresentationHub.supportedKinds)
        #expect(headless.offerPendingPage(held, in: session, now: Self.start))
        let offered = next.bodies.compactMap { if case .pageRequest(let request) = $0 { request } else { nil } }.last
        #expect(offered?.textSeed == PresentationTextState(following: false, log: TextLogReport(), query: "err", revision: 2,
                                                           matches: 0, current: 0, wrap: true))
    }

    @Test(arguments: [
        TextPageAction.follow(.toggle), .wrap(.off), .expand(.on), .expand(.toggle), .search(.query("q")), .search(.next), .search(.previous), .search(.close),
        .changes(forward: true), .changes(forward: false), .files("3"), .files("src/b.go"),
    ])
    func aTextActionTravelsAsAPageCommand(action: TextPageAction) {
        #expect(TextPageAction(action.command(page: "p", seq: 3)) == action)
    }

    @Test func aMalformedTextCommandIsNoActionAndALongQueryIsCut() {
        #expect(TextPageAction(PresentationPageCommand(page: "p", seq: 1, action: .search)) == nil)
        #expect(TextPageAction(PresentationPageCommand(page: "p", seq: 1, action: .follow)) == nil)
        #expect(TextPageAction(PresentationPageCommand(page: "p", seq: 1, action: .changes, step: .close)) == nil)
        #expect(TextPageAction(PresentationPageCommand(page: "p", seq: 1, action: .files)) == nil)
        #expect(TextPageAction(PresentationPageCommand(page: "p", seq: 1, action: .hide)) == nil)
        let long = TextPageAction.search(.query(String(repeating: "q", count: TextSearch.maxQuery + 5)))
        #expect(long.command(page: "p", seq: 1).query?.count == TextSearch.maxQuery)
    }

    static let olderKinds = PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageTextKind }
    static let preAcceptKinds = PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageAcceptKind }

    @Test func twoViewersEachGetTheirPanesPageAndOnlyItsOwnerReportsOnIt() throws {
        let (session, _) = try origin(split: true)
        let left = try claimant(session, leads: [session.paneIdentity])
        let right = try claimant(session, leads: [try #require(session.splitPaneIdentity)])
        let leftPage = file(), rightPage = file()
        #expect(open(session, leftPage, pane: .left) == .opened)
        #expect(open(session, rightPage, pane: .right) == .opened)

        #expect(pageRequests(left.sink) == [leftPage.id.uuidString])
        #expect(pageRequests(right.sink) == [rightPage.id.uuidString])
        let closed = PresentationFrame.Body.pageClosed(PresentationPageChange(page: rightPage.id.uuidString, offer: right.sink.offer(rightPage)))
        store.receiveRemotePageFrame(closed, forSession: session.id, from: left.gen)
        #expect(session.remoteOverlays.slot(.right)?.page != nil)
        store.receiveRemotePageFrame(closed, forSession: session.id, from: right.gen)
        #expect(session.remoteOverlays.slot(.right) == nil)
        #expect(session.remoteOverlays.slot(.left)?.page?.overlay.id == leftPage.id)
    }

    @Test func aPageCommandAndCloseReachTheOriginalOwnerAfterTheLeadMoves() throws {
        let (session, _) = try origin()
        let first = try claimant(session, leads: [session.paneIdentity])
        let page = file()
        #expect(open(session, page) == .opened)
        let second = try claimant(session, leads: [session.paneIdentity])

        #expect(store.sendRemotePageCommand(session.id, pane: nil, action: .reloadCurrent))
        #expect(store.closeRemoteOverlay(session.id, pane: nil))

        #expect(first.sink.commands.map(\.action) == [.reloadCurrent])
        #expect(first.sink.bodies.contains(.pageClose(PresentationPageChange(page: page.id.uuidString))))
        #expect(second.sink.commands.isEmpty)
        #expect(!second.sink.bodies.contains { if case .pageClose = $0 { true } else { false } })
    }

    @Test func losingOneViewerPlacesOnlyThePageItHeld() throws {
        let (session, _) = try origin(split: true)
        let left = try claimant(session, leads: [session.paneIdentity])
        let right = try claimant(session, leads: [try #require(session.splitPaneIdentity)])
        let leftPage = file(), rightPage = file()
        #expect(open(session, leftPage, pane: .left) == .opened)
        #expect(open(session, rightPage, pane: .right) == .opened)

        hub.unsubscribe(left.id)
        store.reconcileOpenWork(forSession: session.id)

        #expect(session.remoteOverlays.slot(.left)?.owner == presenter.frames[0].gen)
        #expect(pageRequests(presenter) == [leftPage.id.uuidString])
        #expect(HtmlPageOutcomes.shared.outcome(for: leftPage.id)?.outcome == .pending)
        #expect(session.remoteOverlays.slot(.right)?.owner == right.gen)
        #expect(pageRequests(right.sink) == [rightPage.id.uuidString])
    }

    @Test func aLostViewersPageForAPaneNotShownHereEndsDismissed() throws {
        let (session, presenterID) = try origin(split: true)
        let page = file()
        #expect(open(session, page, pane: .right) == .opened)
        session.splitFocused = false
        store.setSplitVisibility(session.id, shown: false)
        #expect(!session.rendersPane(.right))

        hub.unsubscribe(try #require(presenterID))
        store.reconcileOpenWork(forSession: session.id)

        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(store.htmlOverlayCommandFailure(session.id, pane: .right) == .noOverlay)
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .dismissed)
    }

    @Test func aHeadlessWithdrawalAfterTheLeadMovesClosesOnTheOriginalOwner() throws {
        let headless = AppStore(persistence: PersistenceStore(directory: FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-tests-\(UUID().uuidString)")), paneFinalizer: nil, headless: true)
        headless.presentationHub = hub
        let workspace = headless.addWorkspace(name: "work")
        let session = try #require(headless.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        let first = try claimant(session, leads: [session.paneIdentity])
        let page = file()
        #expect(headless.openRemotePage(session.id, overlay: page, options: ControlSessionOverlayOpenOptions(
            command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil), now: Self.start) == .opened)
        let second = try claimant(session, leads: [session.paneIdentity])

        headless.withdrawRemotePage(page.id)

        let lost = PresentationFrame.Body.pageClose(PresentationPageChange(page: page.id.uuidString, reason: PresentationPageChange.channelLost))
        #expect(first.sink.bodies.contains(lost))
        #expect(!second.sink.bodies.contains(lost))
        let dismissed = PresentationFrame.Body.pageClosed(PresentationPageChange(page: page.id.uuidString, offer: first.sink.offer(page)))
        headless.receiveRemotePageFrame(dismissed, forSession: session.id, from: second.gen)
        #expect(session.remoteOverlays.slot(nil) != nil)
        headless.receiveRemotePageFrame(dismissed, forSession: session.id, from: first.gen)
        #expect(session.remoteOverlays.slot(nil) == nil)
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

    @Test func aViewerWithoutOfferIdentityReportsOnItsPageWithoutAnOffer() throws {
        let (session, _) = try origin(kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.offerIdentityKind })
        let page = file()
        #expect(open(session, page) == .opened)
        #expect(presenter.offer(page) == nil)

        report(page, session, hidden: true)
        #expect(session.remoteOverlays.slot(nil)?.page?.hidden == true)
        store.receiveRemotePageFrame(.pageClosed(PresentationPageChange(page: page.id.uuidString)), forSession: session.id,
                                     from: presenter.frames[0].gen)
        #expect(session.remoteOverlays.slots.isEmpty)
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

    private func pageRequests(_ sink: Sink) -> [String] {
        sink.bodies.compactMap { if case .pageRequest(let request) = $0 { request.page } else { nil } }
    }

    private func liveTextOrigin() throws -> Session {
        let (session, _) = try origin()
        return session
    }

    private func logPage() -> HtmlOverlay {
        HtmlOverlay(source: .text(path: "/tmp/app.log", line: nil), textLog: TextLog(tail: 20, follow: true))
    }

    private func textReport(_ page: HtmlOverlay, _ session: Session, _ text: PresentationTextState) {
        store.receiveRemotePageFrame(.pageState(PresentationPageState(
            page: page.id.uuidString, title: nil, address: nil, load: .loaded, error: nil, canGoBack: false,
            canGoForward: false, hidden: false, appliedSeq: 0, text: text, offer: presenter.offer(page))), forSession: session.id,
            from: presenter.frames[0].gen)
    }

    private func sentCommand() async throws -> PresentationPageCommand {
        for _ in 0..<250 where presenter.commands.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        return try #require(presenter.commands.last)
    }

    private func acquire(_ session: Session, _ sink: Sink, kinds: [String]) throws -> PresentationHub.SubscriberID {
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        hub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        return id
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

    private func accepting() -> HtmlOverlay {
        HtmlOverlay(source: .file(path: "/tmp/docs/drop.html", grantRoot: "/tmp/docs"), javascript: true, acceptFiles: true)
    }

    private func url(_ address: String) throws -> HtmlOverlay {
        HtmlOverlay(source: .url(try #require(URL(string: address))))
    }

    private func report(_ page: HtmlOverlay, _ session: Session, title: String? = nil, hidden: Bool = false, seq: Int = 0) {
        store.receiveRemotePageFrame(.pageState(PresentationPageState(
            page: page.id.uuidString, title: title, address: "/tmp/docs/b.html", load: .loaded, error: nil, canGoBack: true,
            canGoForward: false, hidden: hidden, appliedSeq: seq, offer: presenter.offer(page))), forSession: session.id,
            from: presenter.frames[0].gen)
    }

    private func requestToken() throws -> String {
        try #require(presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r.token } else { nil } }.last)
    }

    private func treeChanges(during action: () -> Void) -> Int {
        let before = drafts.kinds.filter { $0 == .treeChanged }.count
        action()
        return drafts.kinds.filter { $0 == .treeChanged }.count - before
    }

    private func setLead(_ role: ZmxLeadRole?, pane: UUID) {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        if let role, let notice = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):\(role.rawValue):1") {
            _ = ZmxLeadBook.shared.apply(notice, pane: pane)
        }
    }
}
