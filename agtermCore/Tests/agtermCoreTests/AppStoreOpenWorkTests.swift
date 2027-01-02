import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreOpenWorkTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var bodies: [PresentationFrame.Body] { frames.map(\.body) }
        var asks: [PresentationAsk] { bodies.compactMap { if case .askRequest(let r) = $0 { r } else { nil } } }
        var picks: [PresentationPick] { bodies.compactMap { if case .pickRequest(let r) = $0 { r } else { nil } } }
        var pages: [PresentationPage] { bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } } }

        func dismissed(ask id: String) -> Bool { bodies.contains { if case .askDismiss(let r) = $0 { r.id == id } else { false } } }
        func dismissed(pick id: String) -> Bool { bodies.contains { if case .pickDismiss(let r) = $0 { r.id == id } else { false } } }
        func closed(_ page: HtmlOverlay) -> Bool {
            bodies.contains { if case .pageClose(let c) = $0 { c.page == page.id.uuidString } else { false } }
        }
    }

    struct Viewer {
        let id: PresentationHub.SubscriberID
        let gen: Int
        let sink: Sink
    }

    static let buttons = [ControlAskButton(id: "yes", label: "Yes"), ControlAskButton(id: "no", label: "No")]
    static let items = [ControlPickItem(id: "a", label: "Alpha"), ControlPickItem(id: "b", label: "Beta")]
    static let legacyKinds = PresentationHub.supportedKinds.filter { $0 != PresentationHub.offerIdentityKind }

    let store: AppStore
    let hub = PresentationHub(staleTimeout: 30)

    init() {
        store = makeStore()
        store.presentationHub = hub
    }

    private func session(headless: Bool = false) throws -> (AppStore, Session) {
        let host = headless ? makeHeadlessSession(split: false).store : store
        host.presentationHub = hub
        hub.onOwnerLost = { [host] session, owner in host.remoteOverlayOwnerLost(forSession: session, owner: owner) }
        let session = try #require(headless ? host.workspaces.first?.sessions.first
                                            : host.addSession(toWorkspace: host.addWorkspace(name: "work").id, cwd: "/tmp"))
        if !headless { setLead(.follower, pane: session.paneIdentity) }
        return (host, session)
    }

    private func setLead(_ role: ZmxLeadRole, pane: UUID) {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        _ = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):\(role.rawValue):1").map { ZmxLeadBook.shared.apply($0, pane: pane) }
    }

    private func viewer(_ session: Session, leads: Bool = false, acquire: Bool = false,
                        kinds: [String] = PresentationHub.supportedKinds) throws -> Viewer {
        let sink = Sink()
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        let viewer = Viewer(id: id, gen: sink.frames[0].gen, sink: sink)
        if acquire { hub.receive(PresentationFrame(gen: viewer.gen, rev: 0, body: .presenterAcquire), from: id) }
        if leads { lead(viewer, [session.paneIdentity]) }
        return viewer
    }

    private func phone(_ session: Session, leads: Bool = true, kinds: [String] = PresentationHub.phoneKinds) throws -> Viewer {
        let sink = Sink()
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .mirror, device: "iphone")
        let id = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        let viewer = Viewer(id: id, gen: sink.frames[0].gen, sink: sink)
        if leads { lead(viewer, [session.paneIdentity]) }
        return viewer
    }

    private func openOverlay(in session: Session, on host: AppStore, pane: OverlayPane? = nil) -> RemoteOverlayOpen {
        if host.overlayJobs == nil { host.overlayJobs = OverlayJobs(now: { Date(timeIntervalSince1970: 1_789_000_000) }) }
        return host.openRemoteOverlay(session.id, options: ControlSessionOverlayOpenOptions(
            command: "revdiff", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil, pane: pane),
            context: OverlayLaunchContext(command: "revdiff", cwd: "/tmp", sessionEnvironment: [:]))
    }

    private func lead(_ viewer: Viewer, _ panes: [UUID]) {
        hub.receive(PresentationFrame(gen: viewer.gen, rev: 0, body: .leadReport(PresentationLeadReport(leaders: panes))), from: viewer.id)
    }

    private func ask(style: ControlAskStyle = .terminal) -> PendingAsk {
        PendingAsk(id: UUID().uuidString, title: "deploy?", buttons: Self.buttons, style: style)
    }

    private func pick() -> PendingPick { PendingPick(id: UUID().uuidString, items: Self.items) }

    private func url() throws -> HtmlOverlay { HtmlOverlay(source: .url(try #require(URL(string: "https://example.com/")))) }

    private func openPage(_ page: HtmlOverlay, in session: Session, on host: AppStore? = nil, pane: OverlayPane? = nil) -> RemotePageOpen {
        (host ?? store).openRemotePage(session.id, overlay: page, options: ControlSessionOverlayOpenOptions(
            command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil, pane: pane))
    }

    private func report(_ page: HtmlOverlay, in session: Session, from viewer: Viewer, load: HtmlLoadState = .loaded,
                        on host: AppStore? = nil) {
        let offer = viewer.sink.pages.last { $0.page == page.id.uuidString }?.offer
        (host ?? store).receiveRemotePageFrame(.pageState(PresentationPageState(
            page: page.id.uuidString, title: nil, address: "https://example.com/", load: load, error: nil, canGoBack: false,
            canGoForward: false, hidden: false, appliedSeq: 0, offer: offer)), forSession: session.id, from: viewer.gen)
    }

    private func answer(_ ask: PendingAsk, from viewer: Viewer, in session: Session) -> Bool {
        let offer = viewer.sink.asks.last { $0.id == ask.id }?.offer
        return store.resolveRemoteAsk(PresentationAskAnswer(id: ask.id, owner: viewer.gen, button: "yes", offer: offer), forSession: session.id)
    }

    private func pass(_ session: Session, on host: AppStore? = nil, local: OpenWorkLocal? = nil) {
        (host ?? store).reconcileOpenWork(forSession: session.id, local: local)
    }

    private func local(_ controller: PickController, window: UUID, shows: Bool = true) -> OpenWorkLocal {
        OpenWorkLocal(modal: { _ in (controller, window) }, showsGuiAsk: { _ in shows })
    }

    @Test func theNewLeaderTakesTheAskPickAndPageAndTheOldViewersLateAnswerIsRefused() throws {
        let (_, session) = try session()
        let first = try viewer(session, leads: true, acquire: true)
        let pending = ask(), choice = pick(), page = try url()
        store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: UUID())
        _ = store.presentPickRemotely(choice, in: session, window: nil)
        #expect(openPage(page, in: session) == .opened)
        #expect(session.askRemoteOwner == first.gen)

        let second = try viewer(session, leads: true)
        pass(session)
        report(page, in: session, from: second)

        #expect(session.askRemoteOwner == second.gen)
        #expect(SessionPickBook.shared.placement(forSession: session.id) == .presenter(owner: second.gen))
        #expect(session.remoteOverlays.slot(nil)?.owner == second.gen)
        #expect(second.sink.asks.map(\.id) == [pending.id])
        #expect(second.sink.picks.map(\.id) == [choice.id])
        #expect(first.sink.dismissed(ask: pending.id))
        #expect(first.sink.dismissed(pick: choice.id))
        #expect(first.sink.closed(page))
        #expect(session.askPresentedRemotely)
        #expect(!answer(pending, from: first, in: session))
        #expect(answer(pending, from: second, in: session))
    }

    @Test func aSessionUsedInAPanelHereTakesItsQuestionHomeAndKeepsNewOnes() throws {
        let (_, session) = try session()
        let viewer = try viewer(session, leads: true, acquire: true)
        let pending = ask()
        store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: UUID())
        #expect(session.askRemoteOwner == viewer.gen)
        let panel = UUID(), attachment = ZmxLeadAttachment(claim: true)
        ZmxLeadBook.shared.begin(attachment, pane: panel, showing: session.paneIdentity)
        _ = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):leader:1").map { ZmxLeadBook.shared.apply($0, pane: panel) }

        pass(session)

        #expect(session.askPending?.id == pending.id)
        #expect(!session.askPresentedRemotely)
        #expect(!store.presentsRemotely(session, paneIdentity: nil))

        ZmxLeadBook.shared.forget(pane: panel)
        #expect(store.presentsRemotely(session, paneIdentity: nil))
    }

    @Test func aProgramOverlayStaysWithItsViewerWhenTheLeadMoves() throws {
        store.overlayJobs = OverlayJobs()
        let (_, session) = try session()
        let first = try viewer(session, leads: true, acquire: true)
        let opened = store.openRemoteOverlay(session.id, options: ControlSessionOverlayOpenOptions(
            command: "top", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil),
                                             context: OverlayLaunchContext(command: "top", cwd: "/tmp", sessionEnvironment: [:]))
        guard case .opened(let job) = opened else { Issue.record("no job: \(opened)"); return }
        let second = try viewer(session, leads: true)

        pass(session)

        #expect(session.remoteOverlays.slot(job: job)?.owner == first.gen)
        #expect(!second.sink.bodies.contains { if case .overlayRequest = $0 { true } else { false } })
    }

    @Test func theOnlyViewerQuittingBringsTheAskAndPageHereUntilAViewerClaimsThem() throws {
        let (_, session) = try session()
        let only = try viewer(session, leads: true, acquire: true)
        let pending = ask(), page = try url()
        store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: UUID())
        #expect(openPage(page, in: session) == .opened)

        hub.unsubscribe(only.id)
        pass(session)

        #expect(!session.askPresentedRemotely)
        #expect(session.askPending?.id == pending.id)
        #expect(session.htmlOverlay?.id == page.id)
        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .pending)

        let next = try viewer(session, leads: true)
        pass(session)
        report(page, in: session, from: next)

        #expect(session.askRemoteOwner == next.gen)
        #expect(session.remoteOverlays.slot(nil)?.owner == next.gen)
        #expect(session.htmlOverlay == nil)
    }

    @Test func headlessALoadedPageWhoseViewerReportsItsChannelLostIsRetriedOnceThenEnds() throws {
        let (host, session) = try session(headless: true)
        let only = try viewer(session, leads: true, acquire: true)
        let page = try url()
        #expect(openPage(page, in: session, on: host) == .opened)
        report(page, in: session, from: only, on: host)
        let lost: () -> Void = {
            host.receiveRemotePageFrame(.pageClosed(PresentationPageChange(page: page.id.uuidString, reason: PresentationPageChange.channelLost,
                                                                           offer: only.sink.pages.last?.offer)),
                                        forSession: session.id, from: only.gen)
        }

        lost()
        pass(session, on: host)
        #expect(only.sink.pages.count == 2)
        #expect(session.remoteOverlays.slot(nil)?.owner == only.gen)

        lost()
        pass(session, on: host)

        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .dismissed)
        #expect(only.sink.pages.count == 2)
    }

    @Test func aPageTakenHereAndOfferedOutAgainNeverReusesACommandSequence() throws {
        let (_, session) = try session()
        let only = try viewer(session, leads: true, acquire: true)
        let page = try url()
        #expect(openPage(page, in: session) == .opened)
        #expect(store.sendRemotePageCommand(session.id, pane: nil, action: .hide))

        setLead(.leader, pane: session.paneIdentity)
        pass(session)
        #expect(session.htmlOverlay?.id == page.id)
        setLead(.follower, pane: session.paneIdentity)
        lead(only, [session.paneIdentity])
        pass(session)

        let seqs = only.sink.bodies.compactMap { if case .pageCommand(let c) = $0 { c.seq } else { nil } }
        #expect(seqs.count == 2)
        #expect(Set(seqs).count == seqs.count)
    }

    @Test func aViewerWithoutOffersRefusingTheAskOrPickItIsHandedIsNotHandedItAgain() throws {
        let (_, session) = try session()
        let window = UUID(), controller = PickController()
        PickRegistry.shared.register(window, controller: controller)
        defer { PickRegistry.shared.unregister(window) }
        let first = try viewer(session, leads: true, acquire: true)
        let pending = ask(), choice = pick()
        store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: window)
        _ = store.presentPickRemotely(choice, in: session, window: window)
        let older = try viewer(session, leads: true, kinds: Self.legacyKinds)
        pass(session, local: local(controller, window: window))
        #expect(session.askRemoteOwner == older.gen)
        #expect(SessionPickBook.shared.placement(forSession: session.id) == .presenter(owner: first.gen))
        hub.unsubscribe(first.id)
        pass(session, local: local(controller, window: window))
        #expect(SessionPickBook.shared.placement(forSession: session.id) == .presenter(owner: older.gen))

        SessionPickBook.shared.handBack(session: session.id, owner: older.gen, refused: PresentationPickRef(id: choice.id, owner: first.gen),
                                        to: controller, window: window)
        #expect(SessionPickBook.shared.placement(forSession: session.id) == .presenter(owner: older.gen))
        _ = store.takeBackRemoteAsk(forSession: session.id, owner: older.gen)
        SessionPickBook.shared.handBack(session: session.id, owner: older.gen, refused: PresentationPickRef(id: choice.id, owner: older.gen),
                                        to: controller, window: window)
        pass(session, local: local(controller, window: window))

        #expect(older.sink.asks.count == 1)
        #expect(older.sink.picks.count == 1)
        #expect(session.askPending?.id == pending.id && !session.askPresentedRemotely)
        #expect(SessionPickBook.shared.placement(forSession: session.id) == .local(window))

        let relay = try viewer(session, leads: true)
        pass(session, local: local(controller, window: window))
        #expect(relay.sink.asks.map(\.id) == [pending.id])
        #expect(relay.sink.picks.map(\.id) == [choice.id])
        lead(older, [session.paneIdentity])
        hub.unsubscribe(relay.id)
        pass(session, local: local(controller, window: window))

        #expect(older.sink.asks.count == 1)
        #expect(older.sink.picks.count == 1)
        #expect(session.askPending?.id == pending.id && !session.askPresentedRemotely)
        #expect(SessionPickBook.shared.placement(forSession: session.id) == .local(window))
    }

    @Test func aViewerWithoutOffersTakingTheLeadLeavesTheHoldersAskAndPickWithIt() throws {
        let (_, session) = try session()
        let holder = try viewer(session, leads: true, acquire: true)
        let gui = ask(style: .gui), choice = pick()
        store.presentAskRemotely(gui, in: session, paneIdentity: nil, window: UUID())
        _ = store.presentPickRemotely(choice, in: session, window: nil)
        let older = try viewer(session, leads: true, kinds: Self.legacyKinds)

        pass(session)

        #expect(session.askRemoteOwner == holder.gen)
        #expect(SessionPickBook.shared.placement(forSession: session.id) == .presenter(owner: holder.gen))
        #expect(older.sink.asks.isEmpty)
        #expect(older.sink.picks.isEmpty)
        #expect(!holder.sink.dismissed(ask: gui.id))
        #expect(!holder.sink.dismissed(pick: choice.id))
    }

    @Test func aViewerWithoutOffersTakingTheLeadLeavesAWindowAskHere() throws {
        let (_, session) = try session()
        let window = UUID(), controller = PickController()
        let gui = ask(style: .gui)
        #expect(controller.openAsk(gui.anchored(at: AskAnchor(sessionID: session.id))))
        store.askRegistry.register(id: gui.id, owner: .window(window))
        let older = try viewer(session, leads: true, kinds: Self.legacyKinds)

        pass(session, local: local(controller, window: window))

        #expect(controller.pendingAsk?.id == gui.id)
        #expect(older.sink.asks.isEmpty)
    }

    // MARK: - a viewer that takes only asks

    static let firstPhoneKinds = ["status", PresentationHub.statusClearKind, "context", "layout", PresentationHub.askFormKind,
                                  PresentationHub.askOtherKind, PresentationHub.pendingSnapshotKind, PresentationHub.leadReportKind,
                                  PresentationHub.offerIdentityKind, PresentationHub.endedKind, PresentationHub.asksOnlyKind]

    private func acceptingPage() throws -> HtmlOverlay {
        HtmlOverlay(source: .url(try #require(URL(string: "https://example.com/"))), javascript: true, acceptFiles: true)
    }

    private func lostChannel(_ page: HtmlOverlay, in session: Session, from viewer: Viewer, on host: AppStore) {
        host.receiveRemotePageFrame(.pageClosed(PresentationPageChange(page: page.id.uuidString, reason: PresentationPageChange.channelLost,
                                                                       offer: viewer.sink.pages.last?.offer)),
                                    forSession: session.id, from: viewer.gen)
    }

    @Test(arguments: [true, false])
    func whileAPhoneLeadsAMacKeepsOverlaysAndPicksAndHandsItsAskAndPageToThePhone(macLedFirst: Bool) throws {
        let (_, session) = try session()
        let mac = try viewer(session, leads: macLedFirst, acquire: macLedFirst)
        let phone = try phone(session)
        if !macLedFirst { hub.receive(PresentationFrame(gen: mac.gen, rev: 0, body: .presenterAcquire), from: mac.id) }
        let pending = ask(), page = try url()

        #expect(openOverlay(in: session, on: store) == .notPresented)
        #expect(store.presentPickRemotely(pick(), in: session, window: nil) == nil)
        #expect(openPage(page, in: session) == .opened)
        #expect(store.presentAskRemotely(pending, in: session, paneIdentity: nil, window: UUID()) == true)

        #expect(session.remoteOverlays.slot(nil)?.owner == phone.gen)
        #expect(phone.sink.pages.map(\.page) == [page.id.uuidString])
        #expect(mac.sink.pages.isEmpty)
        #expect(phone.sink.asks.map(\.id) == [pending.id])
        #expect(answer(pending, from: phone, in: session))
    }

    @Test(arguments: [false, true])
    func aPageThePhoneCannotShowStaysOnTheMacOrGoesToACapableMacViewer(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let mac = try viewer(session, acquire: true)
        let phone = try phone(session, kinds: PresentationHub.phoneKinds.filter { $0 != PresentationHub.pageAcceptKind })
        let page = try acceptingPage()

        #expect(openPage(page, in: session, on: host) == (headless ? .opened : .local))

        #expect(phone.sink.pages.isEmpty)
        #expect(mac.sink.pages.map(\.page) == (headless ? [page.id.uuidString] : []))
    }

    @Test(arguments: [false, true])
    func headlessWorkOverAHiddenScratchWaitsUntilTheScratchShows(isPage: Bool) async throws {
        let (host, session) = try session(headless: true)
        session.scratchDaemon = Session.ScratchDaemon(identity: UUID(), shown: true)
        let page = try url()
        var held = page.id.uuidString
        if isPage {
            #expect(openPage(page, in: session, on: host, pane: .scratch) == .opened)
        } else {
            guard case .opened(let job) = openOverlay(in: session, on: host, pane: .scratch) else {
                Issue.record("the overlay did not open")
                return
            }
            held = job
        }
        session.scratchDaemon?.shown = false
        var passes = 0
        hub.onOpenWork = { [host] in
            host.reconcileOpenWork(forSession: $0)
            passes += 1
        }
        let viewer = try viewer(session, acquire: true)
        func offered() -> [String] {
            viewer.sink.pages.map(\.page) + viewer.sink.bodies.compactMap { if case .overlayRequest(let r) = $0 { r.job } else { nil } }
        }
        host.publishPaneLayout(session)
        for _ in 0..<100 where passes == 0 { await Task.yield() }
        #expect(passes > 0 && offered().isEmpty)

        session.scratchDaemon?.shown = true
        host.publishPaneLayout(session)
        for _ in 0..<100 where offered().isEmpty { await Task.yield() }
        #expect(offered() == [held])
    }

    @Test func headlessAPageThePhoneCannotShowIsHeldWithNoMacViewer() throws {
        let (host, session) = try session(headless: true)
        let phone = try phone(session, kinds: PresentationHub.phoneKinds.filter { $0 != PresentationHub.pageAcceptKind })
        let page = try acceptingPage()

        #expect(openPage(page, in: session, on: host) == .opened)

        #expect(phone.sink.pages.isEmpty)
        #expect(session.remoteOverlays.slot(nil)?.owner == nil)
    }

    @Test(arguments: [false, true])
    func aPhoneOfTheFirstReleaseIsNeverHandedAPage(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let phone = try phone(session, kinds: Self.firstPhoneKinds)

        #expect(openPage(try url(), in: session, on: host) == (headless ? .opened : .local))
        pass(session, on: host)

        #expect(phone.sink.pages.isEmpty)
    }

    @Test(arguments: [false, true])
    func aPageAlreadyOpenMovesToThePhoneWhenItTakesTheLead(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let mac = try viewer(session, leads: true, acquire: true)
        let page = try url()
        #expect(openPage(page, in: session, on: host) == .opened)
        report(page, in: session, from: mac, on: host)

        let phone = try phone(session)
        pass(session, on: host)
        report(page, in: session, from: phone, on: host)

        #expect(session.remoteOverlays.slot(nil)?.owner == phone.gen)
        #expect(mac.sink.closed(page))
    }

    @Test(arguments: [false, true])
    func aBlockingPageThePhoneHeldOutlivesTakeBackOwnerLossAndALossBeforeLoad(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let phone = try phone(session)
        let page = try url()
        #expect(openPage(page, in: session, on: host) == .opened)

        lostChannel(page, in: session, from: phone, on: host)
        pass(session, on: host)
        #expect(phone.sink.pages.count == 2)
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .pending)
        let retried = phone.sink.frames.count

        if headless {
            let mac = try viewer(session, leads: true, acquire: true)
            pass(session, on: host)
            report(page, in: session, from: mac, on: host)
            #expect(session.remoteOverlays.slot(nil)?.owner == mac.gen)
        } else {
            setLead(.leader, pane: session.paneIdentity)
            pass(session, on: host)
            #expect(session.htmlOverlay?.id == page.id)
        }
        #expect(phone.sink.bodies.dropFirst(retried).contains { if case .pageClose(let c) = $0 { c.page == page.id.uuidString } else { false } })
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .pending)
    }

    @Test(arguments: [false, true])
    func aPageThePhoneLosesTwiceBeforeLoadEnds(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let phone = try phone(session)
        let page = try url()
        #expect(openPage(page, in: session, on: host) == .opened)

        lostChannel(page, in: session, from: phone, on: host)
        pass(session, on: host)
        #expect(phone.sink.pages.count == 2)
        lostChannel(page, in: session, from: phone, on: host)
        pass(session, on: host)

        #expect(session.remoteOverlays.slots.isEmpty)
        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .dismissed)
        #expect(phone.sink.pages.count == 2)
    }

    @Test(arguments: [false, true])
    func aBlockingPageOutlivesThePhoneLeaving(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let phone = try phone(session)
        let page = try url()
        #expect(openPage(page, in: session, on: host) == .opened)
        report(page, in: session, from: phone, on: host)

        hub.unsubscribe(phone.id)
        pass(session, on: host)

        #expect(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome == .pending)
        #expect(headless ? session.remoteOverlays.slot(nil)?.owner == nil : session.htmlOverlay?.id == page.id)
    }

    // MARK: reviews

    private func openReview(_ store: AppStore, _ session: Session) throws -> UUID {
        let review = Review(title: "plan", path: "/tmp/plan.txt", kind: .document)
        return try store.openReview(ReviewSource(review: review, text: "one\n", content: .document("one\n", blocks: false)), in: session.id, pane: nil).get()
    }

    @Test func aReviewOfAPaneThatIsNotThereNeverCoversTheSession() throws {
        let (store, session) = try session(headless: true)
        let review = Review(title: "plan", path: "/tmp/plan.txt", kind: .document)
        let source = ReviewSource(review: review, text: "one\n", content: .document("one\n", blocks: false))
        #expect(throws: ReviewOpenError.self) { try store.openReview(source, in: session.id, pane: .right).get() }
        #expect(session.remoteOverlays.slots.isEmpty)
    }

    @Test(arguments: [false, true]) func aReviewWaitsOutViewersThatCannotShowIt(_ headless: Bool) throws {
        let (store, session) = try session(headless: headless)
        let old = try viewer(session, leads: true, acquire: true,
                             kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageReviewKind })
        let id = try openReview(store, session)
        store.reconcileOpenWork(forSession: session.id)
        #expect(old.sink.pages.isEmpty)
        #expect(session.agentIndicator.status == .blocked)

        let viewer = try viewer(session, leads: true)
        let page = try #require(session.remoteOverlays.slots.first?.page?.overlay.id)
        #expect(store.reconcileOpenWork(forSession: session.id).offered)
        store.expireRemotePageClaims(now: Date().addingTimeInterval(AppStore.pageClaimWindow + 1))
        #expect(viewer.sink.closed(HtmlOverlay(source: .review(id, title: "", format: .markdown), id: page)))
        store.reconcileOpenWork(forSession: session.id)
        #expect(viewer.sink.pages.count == 1)

        lead(viewer, [])
        lead(viewer, [session.paneIdentity])
        store.reconcileOpenWork(forSession: session.id)
        #expect(viewer.sink.pages.count == 2)
        let offer = try #require(viewer.sink.pages.last?.offer)
        store.receiveRemotePageFrame(.pageRejected(PresentationPageChange(page: page.uuidString, reason: "no", offer: offer)),
                                     forSession: session.id, from: viewer.gen)
        #expect(ReviewRegistry.shared.entry(id) != nil)
        #expect(session.remoteOverlays.slots.map(\.owner) == [nil])
        if !headless {
            setLead(.leader, pane: session.paneIdentity)
            store.reconcileOpenWork(forSession: session.id)
            #expect(session.htmlOverlay?.source.reviewID == id)
        }
        #expect(store.endReview(id, .cancelled, by: .control) == nil)
        #expect(session.remoteOverlays.slots.isEmpty && session.htmlOverlay == nil)
    }

    @Test func closingAReviewOverAnotherSessionOnItsViewerSendsItHome() async throws {
        let (store, session) = try session()
        let home = try #require(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        let viewer = try viewer(session, leads: true, acquire: true)
        let id = try openReview(store, home)
        #expect(await store.moveReview(id, to: session.id) == nil)
        #expect(home.htmlOverlay == nil)
        store.reconcileOpenWork(forSession: session.id)
        #expect(viewer.sink.pages.count == 1)

        #expect(store.closeRemoteOverlay(session.id, pane: nil))
        for _ in 0..<100 where !home.showsReview(id) { await Task.yield() }
        #expect(home.showsReview(id) && session.remoteOverlays.slots.isEmpty)
        #expect(viewer.sink.bodies.contains { if case .pageClose = $0 { true } else { false } })
        #expect(store.endReview(id, .cancelled, by: .control) == nil)
    }

    @Test func aReviewComesHomeAfterItsViewersConnectionBreaksTwice() throws {
        let (store, session) = try session()
        let viewer = try viewer(session, leads: true, acquire: true)
        let id = try openReview(store, session)
        store.reconcileOpenWork(forSession: session.id)
        let page = try #require(session.remoteOverlays.slots.first?.page?.overlay.id)
        let state = PresentationPageState(page: page.uuidString, title: nil, address: "/a", load: .loaded, error: nil, canGoBack: false,
                                          canGoForward: false, hidden: false, appliedSeq: 0, offer: viewer.sink.pages.last?.offer)
        store.receiveRemotePageFrame(.pageState(state), forSession: session.id, from: viewer.gen)
        #expect(store.remotePageLost(page))
        store.reconcileOpenWork(forSession: session.id)
        #expect(viewer.sink.pages.count == 2)
        #expect(store.remotePageLost(page))
        store.reconcileOpenWork(forSession: session.id)
        #expect(viewer.sink.pages.count == 2)
        #expect(session.showsReview(id) == false)
        #expect(session.agentIndicator.status == .blocked)

        hub.unsubscribe(viewer.id)
        store.reconcileOpenWork(forSession: session.id)
        #expect(session.htmlOverlay?.source.reviewID == id)
        #expect(store.endReview(id, .cancelled, by: .control) == nil)
    }

    @Test func aReviewLeftOnAHiddenPaneByItsViewerShowsWithThePane() async throws {
        let (store, session) = try session()
        let right = UUID()
        session.createSplitTerminal(id: right)
        session.hasSplit = true
        session.isSplit = true
        setLead(.follower, pane: right)
        let viewer = try viewer(session, acquire: true)
        lead(viewer, [session.paneIdentity, right])
        let review = Review(title: "plan", path: "/tmp/plan.txt", kind: .document)
        let source = ReviewSource(review: review, text: "one\n", content: .document("one\n", blocks: false))
        let id = try store.openReview(source, in: session.id, pane: .right).get()
        defer { _ = store.endReview(id, .cancelled, by: .control) }
        store.reconcileOpenWork(forSession: session.id)
        #expect(viewer.sink.pages.count == 1)
        session.isSplit = false
        var passes = 0
        hub.onOpenWork = { [store] in
            store.reconcileOpenWork(forSession: $0)
            passes += 1
        }
        hub.unsubscribe(viewer.id)
        for _ in 0..<100 where passes == 0 { await Task.yield() }
        #expect(session.paneOverlay(.right) == nil && session.placesReview(id))

        session.isSplit = true
        store.dropUnrealizedPaneOverlays(of: session)
        for _ in 0..<100 where session.paneOverlay(.right) == nil { await Task.yield() }
        #expect(session.paneOverlay(.right)?.html?.source.reviewID == id)
    }

    @Test(arguments: [false, true]) func anUndoneCloseBringsBackAReviewAViewerShowed(_ headless: Bool) throws {
        let (store, session) = try session(headless: headless)
        let viewer = try viewer(session, leads: true, acquire: true)
        let id = try openReview(store, session)
        store.reconcileOpenWork(forSession: session.id)
        #expect(store.softCloseSession(session.id, grace: 60))
        #expect(ReviewRegistry.shared.entry(id) != nil)
        #expect(store.undoPendingClose())
        store.reconcileOpenWork(forSession: session.id)
        #expect(viewer.sink.pages.count == 2)
        #expect(session.agentIndicator.status == .blocked)
        #expect(store.closeRemoteOverlay(session.id, pane: nil))
        #expect(ReviewRegistry.shared.answer(id)?.outcome == .cancelled)
    }

    @Test func aReviewTakenBackWaitsForTheTextTypedOnItsScreen() throws {
        final class Screen: ReviewScreen {
            let name = "test"
            var done: (@MainActor (ReviewFlush) -> Void)?
            var resumed = false
            func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) { self.done = done }
            func resume() { resumed = true }
        }
        let (store, session) = try session()
        let viewer = try viewer(session, leads: true, acquire: true), screen = Screen()
        let id = try openReview(store, session)
        store.reconcileOpenWork(forSession: session.id)
        ReviewRegistry.shared.setScreen(screen, of: id)
        setLead(.leader, pane: session.paneIdentity)
        store.reconcileOpenWork(forSession: session.id)
        #expect(session.htmlOverlay == nil)

        setLead(.follower, pane: session.paneIdentity)
        lead(viewer, [session.paneIdentity])
        store.reconcileOpenWork(forSession: session.id)
        #expect(screen.resumed)

        setLead(.leader, pane: session.paneIdentity)
        store.reconcileOpenWork(forSession: session.id)
        screen.done?(.saved)
        store.reconcileOpenWork(forSession: session.id)
        #expect(session.htmlOverlay?.source.reviewID == id)

        // an offer made before the text was saved had its claim refused, and the review reached no screen
        ReviewRegistry.shared.setScreen(screen, of: id)
        let offers = viewer.sink.pages.count
        setLead(.follower, pane: session.paneIdentity)
        lead(viewer, [session.paneIdentity])
        store.reconcileOpenWork(forSession: session.id)
        #expect(viewer.sink.pages.count == offers)
        screen.done?(.saved)
        store.reconcileOpenWork(forSession: session.id)
        let offer = try #require(viewer.sink.pages.dropFirst(offers).last), page = try #require(UUID(uuidString: offer.page))
        #expect(store.claimRemotePage(token: offer.token) != nil)
        #expect(store.commitPageCandidate(page, token: offer.token) != nil)
        #expect(store.endReview(id, .cancelled, by: .control) == nil)
    }
}
