import Foundation
import Testing
@testable import agtermCore

@MainActor
struct SessionPickTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []
        var refusesDismissal = false

        func offer(_ frame: PresentationFrame) -> Bool {
            if refusesDismissal, case .pickDismiss = frame.body { return false }
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var bodies: [PresentationFrame.Body] { frames.map(\.body) }
    }

    static let items = [ControlPickItem(id: "a", label: "Alpha"), ControlPickItem(id: "b", label: "Beta")]

    let book = SessionPickBook.shared
    let store = makeStore()
    let hub = PresentationHub(staleTimeout: 30)
    let presenter = Sink()

    private func pick(allowCustom: Bool = false) -> PendingPick {
        PendingPick(id: UUID().uuidString, items: Self.items, allowCustom: allowCustom)
    }

    private func window() -> (WindowInfo.ID, PickController) {
        let id = UUID()
        let controller = PickController()
        PickRegistry.shared.register(id, controller: controller)
        return (id, controller)
    }

    private func session() throws -> Session {
        let workspace = store.addWorkspace(name: "work")
        return try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
    }

    @discardableResult
    private func presented(_ session: Session, kinds: [String] = PresentationHub.pickKinds) throws -> PresentationHub.SubscriberID {
        store.presentationHub = hub
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: session.paneIdentity)
        let notice = try #require(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):follower:1"))
        _ = ZmxLeadBook.shared.apply(notice, pane: session.paneIdentity)
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        let id = try hub.subscribe(session: session.id, hello: hello, sink: presenter) { PresentationSnapshot(status: nil, hud: nil) }
        hub.receive(PresentationFrame(gen: presenter.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        return id
    }

    private func owner(of session: Session) -> Int { hub.presenter(of: session.id) ?? -1 }

    @Test(arguments: [("zzz", nil), (nil, "text"), ("a", "text")] as [(String?, String?)])
    func anAnswerThePickCannotProduceIsRefused(item: String?, query: String?) {
        #expect(pick().validatedResult(item: item, query: query) == nil)
    }

    @Test func aLocalPickAnsweredWithNoPollFreesTheSessionForTheNextOne() throws {
        let session = try session()
        let (windowID, controller) = window()
        let first = pick()

        #expect(book.openLocal(first, session: session.id, window: windowID, controller: controller) == nil)
        #expect(book.node(forSession: session.id) == ControlSessionPick(id: first.id))
        controller.resolve(ControlPickResult(result: .picked, id: "b", label: "Beta", index: 1))

        #expect(book.placement(forSession: session.id) == nil)
        #expect(book.result(for: first.id) == ControlPickResult(result: .picked, id: "b", label: "Beta", index: 1))
        #expect(book.openLocal(pick(), session: session.id, window: windowID, controller: controller) == nil)
    }

    @Test func theSessionLeavingCancelsItsPick() throws {
        let session = try session()
        let (windowID, controller) = window()
        let local = pick()
        _ = book.openLocal(local, session: session.id, window: windowID, controller: controller)

        store.closeSession(session.id)

        #expect(controller.pending == nil)
        #expect(book.result(for: local.id) == ControlPickResult(result: .cancelled))
    }

    @Test(arguments: [false, true])
    func aPresenterThatCannotShowThePickKeepsItLocal(search: Bool) throws {
        let session = try session()
        try presented(session, kinds: search ? PresentationHub.pickKinds : ["status"])
        let items = search ? [ControlPickItem(id: "a", label: "Alpha", search: "worked on abc")] : Self.items
        let pick = PendingPick(id: UUID().uuidString, items: items)

        #expect(store.presentPickRemotely(pick, in: session, window: nil) == nil)
        #expect(book.placement(forSession: session.id) == nil)
    }

    @Test func thePresentersAnswerResolvesUnderItsOwnerOnly() throws {
        let session = try session()
        try presented(session)
        let remote = pick()
        _ = store.presentPickRemotely(remote, in: session, window: nil)
        let owner = owner(of: session)

        #expect(!book.resolveRemote(PresentationPickAnswer(id: remote.id, owner: owner + 1, item: "a"), session: session.id))
        #expect(!book.resolveRemote(PresentationPickAnswer(id: remote.id, owner: owner, item: "zzz"), session: session.id))
        #expect(book.resolveRemote(PresentationPickAnswer(id: remote.id, owner: owner, item: "b"), session: session.id))

        #expect(book.result(for: remote.id) == ControlPickResult(result: .picked, id: "b", label: "Beta", index: 1))
        #expect(book.node(forSession: session.id) == nil)
    }

    @Test func aRefusedPickMovesIntoTheSessionsWindow() throws {
        let session = try session()
        try presented(session)
        let (windowID, controller) = window()
        let remote = pick()
        _ = store.presentPickRemotely(remote, in: session, window: nil)

        book.handBack(session: session.id, owner: owner(of: session) + 1,
                      refused: PresentationPickRef(id: remote.id, owner: owner(of: session) + 1), to: controller, window: windowID)
        #expect(controller.pending == nil, "a refusal under another owner takes nothing back")
        book.handBack(session: session.id, owner: owner(of: session),
                      refused: PresentationPickRef(id: remote.id, owner: owner(of: session)), to: controller, window: windowID)

        #expect(controller.pending == remote)
        #expect(book.node(forSession: session.id) == ControlSessionPick(id: remote.id))
        controller.resolve(ControlPickResult(result: .picked, id: "a", label: "Alpha", index: 0))
        #expect(book.result(for: remote.id) == ControlPickResult(result: .picked, id: "a", label: "Alpha", index: 0))
    }

    @Test(arguments: [true, false])
    func aHandbackIntoAnOccupiedWindowCancelsAndLeavesTheOtherModal(lost: Bool) throws {
        let session = try session()
        let subscriber = try presented(session)
        let (windowID, controller) = window()
        let unrelated = pick()
        controller.open(unrelated)
        let remote = pick()
        _ = store.presentPickRemotely(remote, in: session, window: nil)
        let held = owner(of: session)

        if lost {
            hub.unsubscribe(subscriber)
            book.handBack(session: session.id, owner: held, to: controller, window: windowID)
        } else {
            book.handBack(session: session.id, owner: held, refused: PresentationPickRef(id: remote.id, owner: held),
                          to: controller, window: windowID)
        }

        #expect(controller.pending == unrelated)
        #expect(book.result(for: remote.id) == ControlPickResult(result: .cancelled))
    }

    @Test func aReplyToAnEarlierOfferOfThePickToTheSameViewerIsRefused() throws {
        let session = try session()
        try presented(session, kinds: PresentationHub.pickKinds + [PresentationHub.offerIdentityKind, PresentationHub.pendingSnapshotKind,
                                                                   PresentationHub.jobTokenKind])
        let (windowID, controller) = window()
        let remote = pick()
        _ = store.presentPickRemotely(remote, in: session, window: windowID)
        let owner = owner(of: session)
        book.returnToPending(session: session.id, owner: owner)
        #expect(store.offerPendingPick(forSession: session.id))
        let offers = presenter.bodies.compactMap { if case .pickRequest(let r) = $0 { r.offer } else { nil } }
        let (first, second) = (try #require(offers.first), try #require(offers.last))
        #expect(first != second)

        book.handBack(session: session.id, owner: owner, refused: PresentationPickRef(id: remote.id, owner: owner, offer: first),
                      to: controller, window: windowID)
        #expect(!book.resolveRemote(PresentationPickAnswer(id: remote.id, owner: owner, item: "a", offer: first), session: session.id))
        #expect(!book.resolveRemote(PresentationPickAnswer(id: remote.id, owner: owner, item: "a"), session: session.id))
        #expect(controller.pending == nil)
        #expect(book.resolveRemote(PresentationPickAnswer(id: remote.id, owner: owner, item: "a", offer: second), session: session.id))
    }

    private static let heldKinds = PresentationHub.pickKinds + [PresentationHub.offerIdentityKind, PresentationHub.pendingSnapshotKind,
                                                                PresentationHub.jobTokenKind]

    private func secondViewer(_ session: Session) throws -> (gen: Int, sink: Sink) {
        let sink = Sink()
        let hello = PresentationHello(version: 1, kinds: Self.heldKinds, mode: .presenter)
        _ = try hub.subscribe(session: session.id, hello: hello, sink: sink) { PresentationSnapshot(status: nil, hud: nil) }
        return (sink.frames[0].gen, sink)
    }

    private func requests(_ sink: Sink) -> [PresentationPick] {
        sink.bodies.compactMap { if case .pickRequest(let r) = $0 { r } else { nil } }
    }

    @Test func aPickMovesToAnotherViewerWithItsIdAndDeadlineAndOnlyThatViewersAnswerCounts() throws {
        let session = try session()
        try presented(session, kinds: Self.heldKinds)
        var remote = pick()
        remote.deadline = Date().addingTimeInterval(60)
        _ = store.presentPickRemotely(remote, in: session, window: nil)
        let old = owner(of: session)
        let oldOffer = requests(presenter).last?.offer
        let next = try secondViewer(session)

        #expect(store.movePick(forSession: session.id, to: next.gen))

        #expect(presenter.bodies.last == .pickDismiss(PresentationPickRef(id: remote.id, owner: old)))
        let moved = try #require(requests(next.sink).last)
        #expect(moved.id == remote.id)
        #expect(book.placement(forSession: session.id) == .presenter(owner: next.gen))
        #expect(!book.resolveRemote(PresentationPickAnswer(id: remote.id, owner: old, item: "a", offer: oldOffer), session: session.id))
        #expect(book.resolveRemote(PresentationPickAnswer(id: remote.id, owner: next.gen, item: "b", offer: moved.offer), session: session.id))
        #expect(book.result(for: remote.id) == ControlPickResult(result: .picked, id: "b", label: "Beta", index: 1))
    }

    private func replica(owner: Int = 4) -> PresentationPick { PresentationPick(pick(allowCustom: true), owner: owner) }

    @Test func aReplicaAnswerGoesBackToTheOrigin() throws {
        let session = try session()
        let (windowID, controller) = window()
        let request = replica()
        var answers: [PresentationFrame.Body] = []

        #expect(book.openReplica(request, session: session.id, window: windowID, controller: controller) { answers.append($0) })
        #expect(book.node(forSession: session.id) == ControlSessionPick(id: request.id, replica: true))
        controller.resolve(ControlPickResult(result: .custom, query: "typed"))

        #expect(answers == [.pickResolve(PresentationPickAnswer(id: request.id, owner: 4, query: "typed"))])
        #expect(book.node(forSession: session.id) == nil)
    }

    @Test func aReplicaInAnOccupiedWindowWaitsAndIsShownWhenTheSlotFrees() throws {
        let session = try session()
        let (windowID, controller) = window()
        let local = pick()
        controller.open(local)
        let request = replica()

        #expect(book.openReplica(request, session: session.id, window: windowID, controller: controller) { _ in })
        #expect(controller.pending == local)
        #expect(book.node(forSession: session.id) == ControlSessionPick(id: request.id, replica: true))
        controller.cancel()

        #expect(controller.pending?.id == request.id)
    }

    @Test func aClosingWindowDetachesItsShownAndQueuedReplicasWithoutAnsweringOrMountingThem() throws {
        let first = try session(), second = try session()
        let (windowID, controller) = window()
        let shown = replica(), waiting = replica()
        var answers: [PresentationFrame.Body] = []
        _ = book.openReplica(shown, session: first.id, window: windowID, controller: controller) { answers.append($0) }
        _ = book.openReplica(waiting, session: second.id, window: windowID, controller: controller) { answers.append($0) }

        PickRegistry.shared.unregister(windowID)

        #expect(answers.isEmpty)
        #expect(controller.pending == nil)
        #expect(book.node(forSession: first.id) == nil)
        #expect(book.node(forSession: second.id) == nil)
    }

    @Test func losingTheStreamClosesTheReplicaAndALateDismissalSparesTheNextOne() throws {
        let session = try session()
        let (windowID, controller) = window()
        let first = replica(owner: 4)
        var answers: [PresentationFrame.Body] = []
        _ = book.openReplica(first, session: session.id, window: windowID, controller: controller) { answers.append($0) }

        book.dropReplicas(forSession: session.id)
        #expect(controller.pending == nil)
        #expect(book.node(forSession: session.id) == nil)
        let second = replica(owner: 5)
        #expect(book.openReplica(second, session: session.id, window: windowID, controller: controller) { answers.append($0) })
        book.dismissReplica(PresentationPickRef(id: first.id, owner: 4), session: session.id)

        #expect(controller.pending?.id == second.id)
        #expect(answers.isEmpty)
    }
}
