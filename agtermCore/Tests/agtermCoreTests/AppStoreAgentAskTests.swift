import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreAgentAskTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []
        var stalls: (PresentationFrame.Body) -> Bool = { _ in false }

        func offer(_ frame: PresentationFrame) -> Bool {
            guard !stalls(frame.body) else { return false }
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var asks: [PresentationAsk] { frames.compactMap { if case .askRequest(let r) = $0.body { r } else { nil } } }

        func dismissed(_ id: String) -> Bool { frames.contains { if case .askDismiss(let r) = $0.body { r.id == id } else { false } } }
    }

    struct Viewer {
        let id: PresentationHub.SubscriberID
        let gen: Int
        let sink: Sink
    }

    enum Loss: CaseIterable {
        case withdrawn, splitSwitched, takenByAnotherViewer, streamLost, rejected, restarted
    }

    let hub = PresentationHub(staleTimeout: 30)
    let registry = AskRegistry()

    private func session(headless: Bool) throws -> (AppStore, Session) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let host = AppStore(persistence: PersistenceStore(directory: dir), paneFinalizer: nil, headless: headless, askRegistry: registry)
        host.presentationHub = hub
        registry.resolveOwner = { [weak host] owner in
            guard case .session(let id, _) = owner else { return nil }
            return host?.session(withID: id)?.askPending
        }
        hub.onAgentLeaseLost = { [weak host] session, token in host?.agentLeaseLost(token, session: session) }
        hub.onOwnerLost = { [weak host] session, owner in
            if headless { host?.returnAskToPending(forSession: session, owner: owner) }
        }
        let session = try #require(host.addSession(toWorkspace: host.addWorkspace(name: "work").id, cwd: "/tmp"))
        session.hasSplit = true
        session.splitPaneIdentity = UUID()
        if headless {
            session.daemonBackedPanes = Set([session.paneIdentity, session.splitPaneIdentity].compactMap { $0 })
        } else {
            setLead(.follower, pane: session.paneIdentity)
        }
        return (host, session)
    }

    private func setLead(_ role: ZmxLeadRole?, pane: UUID, claim: Bool = false) {
        let attachment = ZmxLeadAttachment(claim: claim)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        if let role {
            _ = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):\(role.rawValue):1").map { ZmxLeadBook.shared.apply($0, pane: pane) }
        }
        settleLocalLeads()
    }

    private func settleLocalLeads() { hub.revokeAgentLeases { ZmxLeadBook.shared.breaksLead(pane: $0) } }

    private func viewer(_ session: Session, kinds: [String] = PresentationHub.phoneKinds, leads: [UUID]? = nil) throws -> Viewer {
        let sink = Sink()
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .mirror, device: "iphone")
        let id = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        let viewer = Viewer(id: id, gen: sink.frames[0].gen, sink: sink)
        lead(viewer, leads ?? [session.paneIdentity])
        return viewer
    }

    private func lead(_ viewer: Viewer, _ panes: [UUID]) {
        hub.receive(PresentationFrame(gen: viewer.gen, rev: 0, body: .leadReport(PresentationLeadReport(leaders: panes))), from: viewer.id)
    }

    private func ask(seconds: Double = 180) -> PendingAsk {
        let list = AskChoiceForm(choices: [ControlAskChoice(id: "0", label: "Mac"), ControlAskChoice(id: "1", label: "Linux")], other: "Other")
        var ask = PendingAsk(id: UUID().uuidString, title: "where?", buttons: [ControlAskButton(id: "send", label: "Send")],
                             form: .choices(list))
        ask.deadline = Date().addingTimeInterval(seconds)
        return ask
    }

    private func open(_ ask: PendingAsk, in session: Session, on host: AppStore, token: String? = nil) -> AgentAskOpening {
        host.openAgentAsk(ask, in: session, pane: session.paneIdentity, token: token, window: UUID())
    }

    private func opened(_ ask: PendingAsk, in session: Session, on host: AppStore, token: String? = nil) throws -> String {
        guard case .opened(let lease) = open(ask, in: session, on: host, token: token) else {
            Issue.record("the ask was not opened")
            throw CancellationError()
        }
        return lease
    }

    private func answer(_ ask: PendingAsk, from viewer: Viewer, in session: Session, on host: AppStore) -> Bool {
        let offer = viewer.sink.asks.last { $0.id == ask.id }?.offer
        return host.resolveRemoteAsk(PresentationAskAnswer(id: ask.id, owner: viewer.gen, button: "send", selected: ["1"], offer: offer),
                                     forSession: session.id)
    }

    private func lose(_ loss: Loss, of viewer: Viewer, ask: PendingAsk, in session: Session, on host: AppStore) throws {
        switch loss {
        case .withdrawn: lead(viewer, [])
        case .splitSwitched: lead(viewer, [try #require(session.splitPaneIdentity)])
        case .takenByAnotherViewer: _ = try self.viewer(session, kinds: PresentationHub.supportedKinds)
        case .streamLost: hub.unsubscribe(viewer.id)
        case .rejected:
            if host.headless {
                host.returnAskToPending(forSession: session.id, owner: viewer.gen)
            } else {
                #expect(host.takeBackRemoteAsk(forSession: session.id, owner: viewer.gen) == nil)
            }
        case .restarted: host.clearPaneOwnedState(session.id, pane: .left)
        }
    }

    @Test(arguments: [true, false])
    func thePhoneLeadingThePaneIsHandedTheAskAndItsAnswerIsKept(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let phone = try viewer(session)
        let pending = ask()

        let token = try opened(pending, in: session, on: host)

        let handed = try #require(phone.sink.asks.first)
        #expect(handed.id == pending.id)
        #expect(handed.pane == .identity(session.paneIdentity))
        #expect(try #require(handed.remaining) > 170)
        #expect(!token.isEmpty)
        #expect(answer(pending, from: phone, in: session, on: host))
        #expect(registry.result(for: pending.id)?.result.selected == ["1"])
        #expect(session.askPending == nil)
    }

    @Test(arguments: [true, false])
    func withNoPhoneLeadingThePaneNothingIsReserved(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        #expect(open(ask(), in: session, on: host) == .notPresented)

        let mac = try viewer(session, kinds: PresentationHub.supportedKinds)
        #expect(open(ask(), in: session, on: host) == .notPresented)
        hub.unsubscribe(mac.id)

        let older = try viewer(session, kinds: PresentationHub.phoneKinds.filter { $0 != PresentationHub.askAgentKind })
        #expect(open(ask(), in: session, on: host) == .notPresented)
        hub.unsubscribe(older.id)

        let phone = try viewer(session, leads: [try #require(session.splitPaneIdentity)])
        #expect(open(ask(), in: session, on: host) == .notPresented)
        lead(phone, [session.paneIdentity])
        lead(phone, [])
        #expect(open(ask(), in: session, on: host) == .notPresented)

        #expect(session.askPending == nil)
        #expect(phone.sink.asks.isEmpty)
        #expect(hub.agentLeases.isEmpty)
    }

    @Test func aMacViewerThatTookThePaneFromThePhoneStopsAdmission() throws {
        let (host, session) = try session(headless: true)
        _ = try viewer(session)
        _ = try viewer(session, kinds: PresentationHub.supportedKinds)

        #expect(open(ask(), in: session, on: host) == .notPresented)
    }

    @Test(arguments: [ZmxLeadRole.leader, .unowned, nil])
    func aMacWhosePaneIsNotFollowingOpensNothing(role: ZmxLeadRole?) throws {
        let (host, session) = try session(headless: false)
        _ = try viewer(session)
        setLead(role, pane: session.paneIdentity)

        #expect(open(ask(), in: session, on: host) == .notPresented)
        #expect(session.askPending == nil)
    }

    @Test func theRightPaneTakesItsOwnAsk() throws {
        let (host, session) = try session(headless: true)
        let right = try #require(session.splitPaneIdentity)
        let phone = try viewer(session, leads: [right])
        let pending = ask()

        guard case .opened = host.openAgentAsk(pending, in: session, pane: right, token: nil, window: UUID()) else {
            Issue.record("the ask was not opened")
            return
        }

        #expect(phone.sink.asks.first?.pane == .identity(right))
    }

    @Test(arguments: Loss.allCases, [true, false])
    func everyLossEndsTheAskAndItNeverComesBack(loss: Loss, headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let phone = try viewer(session)
        let pending = ask()
        let token = try opened(pending, in: session, on: host)

        try lose(loss, of: phone, ask: pending, in: session, on: host)

        #expect(registry.result(for: pending.id)?.result.result == .cancelled)
        #expect(session.askPending == nil)
        host.reconcileOpenWork(forSession: session.id)
        let again = try viewer(session)
        host.reconcileOpenWork(forSession: session.id)
        #expect(again.sink.asks.isEmpty)
        #expect(!answer(pending, from: phone, in: session, on: host))
        if loss != .rejected { #expect(open(ask(), in: session, on: host, token: token) == .notPresented) }
    }

    @Test(arguments: [Loss.withdrawn, .takenByAnotherViewer, .streamLost, .restarted])
    func aLossBetweenTwoQuestionsRefusesTheNextEvenAfterAReclaim(loss: Loss) throws {
        let (host, session) = try session(headless: true)
        let phone = try viewer(session)
        let first = ask()
        let token = try opened(first, in: session, on: host)
        #expect(answer(first, from: phone, in: session, on: host))

        try lose(loss, of: phone, ask: first, in: session, on: host)
        if loss == .streamLost { _ = try viewer(session) } else { lead(phone, [session.paneIdentity]) }

        #expect(open(ask(), in: session, on: host, token: token) == .notPresented)
        #expect(session.askPending == nil)
        #expect(try opened(ask(), in: session, on: host) != token)
    }

    @Test func anotherPhoneReclaimingThePaneDoesNotContinueTheFirstOnesQuestions() throws {
        let (host, session) = try session(headless: true)
        let phone = try viewer(session)
        let first = ask()
        let token = try opened(first, in: session, on: host)
        #expect(answer(first, from: phone, in: session, on: host))

        _ = try viewer(session)

        #expect(open(ask(), in: session, on: host, token: token) == .notPresented)
    }

    @Test func aSecondAgentFindsTheSlotBusyAndLeavesTheFirstOnesTokenValid() throws {
        let (host, session) = try session(headless: true)
        let phone = try viewer(session)
        let first = ask(), second = ask()
        let token = try opened(first, in: session, on: host)

        #expect(open(ask(), in: session, on: host) == .slotTaken)
        #expect(answer(first, from: phone, in: session, on: host))
        #expect(try opened(second, in: session, on: host) == token)
        #expect(answer(second, from: phone, in: session, on: host))

        #expect(try opened(ask(), in: session, on: host, token: token) == token)
    }

    @Test(arguments: [true, false])
    func anOrdinaryAskHoldingTheSlotIsLeftAlone(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let phone = try viewer(session)
        let ordinary = PendingAsk(id: "ordinary", title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
        _ = host.presentAskRemotely(ordinary, in: session, paneIdentity: nil, window: UUID())

        #expect(open(ask(), in: session, on: host) == .slotTaken)
        lead(phone, [])

        #expect(session.askPending?.id == "ordinary")
        #expect(hub.agentLeases.isEmpty)
    }

    @Test func aMacTakingThePaneBackEndsTheAskAndRefusesALateAnswer() throws {
        let (host, session) = try session(headless: false)
        let phone = try viewer(session)
        let pending = ask()
        _ = try opened(pending, in: session, on: host)
        let offer = phone.sink.asks.first?.offer

        setLead(.leader, pane: session.paneIdentity)

        #expect(registry.result(for: pending.id)?.result.result == .cancelled)
        #expect(phone.sink.dismissed(pending.id))
        #expect(!host.resolveRemoteAsk(PresentationAskAnswer(id: pending.id, owner: phone.gen, button: "send", selected: ["1"], offer: offer),
                                       forSession: session.id))
    }

    @Test func anAnswerTheHostTakesWhileItsOwnPaneStoppedFollowingEndsTheAsk() throws {
        let (host, session) = try session(headless: false)
        let phone = try viewer(session)
        let pending = ask()
        _ = try opened(pending, in: session, on: host)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(claim: true), pane: session.paneIdentity)

        #expect(!answer(pending, from: phone, in: session, on: host))

        #expect(registry.result(for: pending.id)?.result.result == .cancelled)
    }

    @Test func aPassiveReattachKeepsTheLeadButAdmitsNothingUntilItFollowsAgain() throws {
        let (host, session) = try session(headless: false)
        let phone = try viewer(session)
        let first = ask()
        let token = try opened(first, in: session, on: host)
        #expect(answer(first, from: phone, in: session, on: host))

        setLead(nil, pane: session.paneIdentity)
        #expect(open(ask(), in: session, on: host, token: token) == .notPresented)
        setLead(.follower, pane: session.paneIdentity)

        #expect(try opened(ask(), in: session, on: host, token: token) == token)
    }

    @Test func aPlacementPassBeforeTheLossIsReportedDoesNotBringTheAskHome() throws {
        let (host, session) = try session(headless: false)
        let phone = try viewer(session)
        let pending = ask()
        _ = try opened(pending, in: session, on: host)
        let attachment = ZmxLeadAttachment(claim: true)
        ZmxLeadBook.shared.begin(attachment, pane: session.paneIdentity)
        _ = ZmxLeadBook.shared.apply(try #require(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):leader:1")), pane: session.paneIdentity)

        host.reconcileOpenWork(forSession: session.id)
        #expect(session.askPending?.id == pending.id)
        #expect(session.askRemoteOwner == phone.gen)

        settleLocalLeads()
        #expect(session.askPending == nil)
        #expect(registry.result(for: pending.id)?.result.result == .cancelled)
    }

    @Test(arguments: [true, false])
    func aPresenterThatDoesNotLeadThePaneGetsNoAgentAsk(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let sink = Sink()
        let hello = PresentationHello(version: 1, kinds: PresentationHub.phoneKinds, mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        hub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        #expect(hub.hasPresenter(session: session.id))

        #expect(open(ask(), in: session, on: host) == .notPresented)
        #expect(session.askPending == nil)
    }

    @Test func aLocalClaimOrAForgottenPaneEndsTheLeadBetweenQuestions() throws {
        for claims in [true, false] {
            let (host, session) = try session(headless: false)
            let phone = try viewer(session)
            let first = ask()
            let token = try opened(first, in: session, on: host)
            #expect(answer(first, from: phone, in: session, on: host))

            if claims {
                setLead(nil, pane: session.paneIdentity, claim: true)
            } else {
                ZmxLeadBook.shared.forget(pane: session.paneIdentity)
                settleLocalLeads()
            }
            setLead(.follower, pane: session.paneIdentity)

            #expect(open(ask(), in: session, on: host, token: token) == .notPresented)
        }
    }

    @Test func theOtherPanesLeadOutlivesALossHere() throws {
        let (host, session) = try session(headless: true)
        let right = try #require(session.splitPaneIdentity)
        let phone = try viewer(session, leads: [session.paneIdentity, right])
        let pending = ask()
        guard case .opened(let token) = host.openAgentAsk(pending, in: session, pane: right, token: nil, window: UUID()) else {
            Issue.record("the ask was not opened")
            return
        }

        lead(phone, [right])

        #expect(session.askPending?.id == pending.id)
        #expect(hub.holdsAgentLease(token, session: session.id, pane: right))
    }

    @Test func aCancelTakesTheCardDownAtOnceAndKeepsTheLead() throws {
        let (host, session) = try session(headless: true)
        let phone = try viewer(session)
        let pending = ask()
        let token = try opened(pending, in: session, on: host)

        session.cancelAsk(id: pending.id)

        #expect(phone.sink.dismissed(pending.id))
        #expect(registry.result(for: pending.id)?.result.result == .cancelled)
        #expect(try opened(ask(), in: session, on: host, token: token) == token)
    }

    @Test func anAnswerPastTheDeadlineEndsTheAsk() throws {
        let (host, session) = try session(headless: true)
        let phone = try viewer(session)
        let pending = ask()
        _ = try opened(pending, in: session, on: host)

        #expect(host.expireInteraction(pending.id, now: Date().addingTimeInterval(200)))

        #expect(phone.sink.dismissed(pending.id))
        #expect(!answer(pending, from: phone, in: session, on: host))
        #expect(registry.result(for: pending.id)?.result.result == .cancelled)
        #expect(open(ask(seconds: -1), in: session, on: host) == .notPresented)
    }

    @Test(arguments: [true, false])
    func aPhoneThatStallsOnTheRequestLeavesNothingOpen(headless: Bool) throws {
        let (host, session) = try session(headless: headless)
        let phone = try viewer(session)
        phone.sink.stalls = { if case .askRequest = $0 { true } else { false } }

        #expect(open(ask(), in: session, on: host) == .notPresented)

        #expect(session.askPending == nil)
        #expect(hub.agentLeases.isEmpty)
    }

    @Test func aPhoneThatStallsOnTheDismissalEndsTheAskOnce() throws {
        let (host, session) = try session(headless: false)
        let phone = try viewer(session)
        let pending = ask()
        _ = try opened(pending, in: session, on: host)
        phone.sink.stalls = { if case .askDismiss = $0 { true } else { false } }
        var ended = 0
        hub.onAgentLeaseLost = { [weak host] session, token in
            ended += 1
            host?.agentLeaseLost(token, session: session)
        }

        lead(phone, [])

        #expect(ended == 1)
        #expect(registry.result(for: pending.id)?.result.result == .cancelled)
        #expect(hub.agentLeases.isEmpty)
    }
}
