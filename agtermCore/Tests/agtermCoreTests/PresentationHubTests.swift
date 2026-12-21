import Foundation
import Testing
@testable import agtermCore

@MainActor
struct PresentationHubTests {
    class Sink: PresentationSink {
        var frames: [PresentationFrame] = []
        var closed: PresentationHub.CloseReason?
        var capacity = Int.max

        func offer(_ frame: PresentationFrame) -> Bool {
            guard frames.count < capacity else { return false }
            frames.append(frame)
            return true
        }

        func close(_ reason: PresentationHub.CloseReason) { closed = reason }

        var finished: PresentationFrame?
        func finish(_ frame: PresentationFrame) { finished = frame }

        var bodies: [PresentationFrame.Body] { frames.map(\.body) }
    }

    static let endedHello = PresentationHello(version: 1, kinds: ["status", PresentationHub.endedKind], mode: .mirror)

    @Test func endingASessionFinishesItsViewersWithEndedAndForgetsThem() throws {
        let hub = makeHub()
        let viewer = Sink()
        let other = Sink()
        let otherSession = UUID()
        try hub.subscribe(session: Self.session, hello: Self.endedHello, sink: viewer) { Self.empty }
        try hub.subscribe(session: otherSession, hello: Self.endedHello, sink: other) { Self.empty }

        hub.end(sessions: [Self.session])
        hub.publish(.status(Self.blocked), session: Self.session)

        let finished = try #require(viewer.finished)
        #expect(finished.body == .ended)
        #expect(finished.rev == 2)
        #expect(finished.gen == viewer.frames.first?.gen)
        #expect(viewer.bodies.count == 2)
        #expect(hub.subscriberCount(session: Self.session) == 0)
        #expect(other.finished == nil)
        #expect(hub.subscriberCount(session: otherSession) == 1)
    }

    final class Clock {
        var now = Date(timeIntervalSince1970: 1_789_000_000)
    }

    static let hello = PresentationHello(version: 1, kinds: ["status", "hud", "notify"], mode: .mirror)
    static let session = UUID()
    static let blocked = PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: nil,
                                            changedAt: nil)
    static let empty = PresentationSnapshot(status: nil, hud: nil)

    let clock = Clock()

    func makeHub() -> PresentationHub {
        let clock = clock
        return PresentationHub(staleTimeout: 30, now: { clock.now })
    }

    @Test func aChangeMadeWhileTheSnapshotIsTakenLandsAfterIt() throws {
        let hub = makeHub()
        let sink = Sink()

        try hub.subscribe(session: Self.session, hello: Self.hello, sink: sink) {
            hub.publish(.status(Self.blocked), session: Self.session, statusSince: 5)
            return Self.empty
        }
        hub.publish(.status(nil), session: Self.session, statusSince: 6)

        #expect(sink.bodies == [.hello(Self.hello), .snapshot(Self.empty), .status(Self.blocked), .status(nil)])
        #expect(sink.frames.map(\.statusSince) == [nil, nil, 5, 6])
    }

    @Test func aFullQueueDisconnectsThatSubscriberOnly() throws {
        let hub = makeHub()
        let stalled = Sink()
        let healthy = Sink()
        stalled.capacity = 2

        try hub.subscribe(session: Self.session, hello: Self.hello, sink: stalled) { Self.empty }
        try hub.subscribe(session: Self.session, hello: Self.hello, sink: healthy) { Self.empty }
        hub.publish(.status(Self.blocked), session: Self.session)

        #expect(stalled.closed == .stalled)
        #expect(healthy.closed == nil)
        #expect(healthy.bodies.last == .status(Self.blocked))
        #expect(hub.subscriberCount(session: Self.session) == 1)
    }

    static let heldHello = PresentationHello(version: 1, kinds: [PresentationHub.heldQuestionKind], mode: .mirror)

    @Test func onlyAPhoneGetsTheOriginsLookInItsSnapshotAndOnceForEachChangeInEverySession() throws {
        let hub = makeHub()
        let look = PresentationAppearance(foreground: "#ffffff", background: "#000000", cursor: nil, palette: [], cursorStyle: "bar",
                                          cursorBlink: nil)
        var changed = look
        changed.background = "#fdf6e3"
        hub.publishAppearance(look)
        let (mac, phone, otherPhone) = (Sink(), Sink(), Sink())
        let desktop = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror)
        let phoneHello = PresentationHello(version: 1, kinds: PresentationHub.phoneKinds, mode: .mirror)
        try hub.subscribe(session: Self.session, hello: desktop, sink: mac) { PresentationSnapshot(status: nil, hud: nil, appearance: look) }
        try hub.subscribe(session: Self.session, hello: phoneHello, sink: phone) { Self.empty }
        try hub.subscribe(session: UUID(), hello: phoneHello, sink: otherPhone) { Self.empty }

        hub.publishAppearance(changed)
        hub.publishAppearance(changed)

        let snapshots = { (sink: Sink) in sink.bodies.compactMap { if case .snapshot(let snapshot) = $0 { snapshot } else { nil } } }
        let looks = { (sink: Sink) in sink.bodies.compactMap { if case .appearance(let look) = $0 { look } else { nil } } }
        #expect(snapshots(mac).map(\.appearance) == [nil])
        #expect(looks(mac).isEmpty)
        #expect(snapshots(phone).map(\.appearance) == [look])
        #expect(looks(phone) == [changed])
        #expect(looks(otherPhone) == [changed])
    }

    @Test func aHandBackReachesTheHostOnlyForAPaneHeldInTheViewersOwnSession() throws {
        final class Calls { var list: [[UUID]] = [] }
        let hub = makeHub()
        let calls = Calls()
        hub.onHandBack = { calls.list.append([$0, $1]) }
        let (sink, plainSink, otherSink) = (Sink(), Sink(), Sink())
        let (pane, unheld) = (UUID(), UUID())
        let viewer = try hub.subscribe(session: Self.session, hello: Self.heldHello, sink: sink) { Self.empty }
        let plain = try hub.subscribe(session: Self.session, hello: Self.hello, sink: plainSink) { Self.empty }
        let other = try hub.subscribe(session: UUID(), hello: Self.heldHello, sink: otherSink) { Self.empty }
        hub.publishHeld([Self.session: [pane]])
        let handBack = { (pane: UUID, id: PresentationHub.SubscriberID, sink: Sink) in
            hub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .handBack(PresentationHandBack(pane: pane))), from: id)
        }

        handBack(unheld, viewer, sink)
        handBack(pane, plain, plainSink)
        handBack(pane, other, otherSink)
        #expect(calls.list.isEmpty)

        handBack(pane, viewer, sink)
        #expect(calls.list == [[Self.session, pane]])
    }

    @Test(arguments: [false, true])
    func aNewSubscriberReceivesAReturnToThePreviousLayout(staleHeartbeat: Bool) throws {
        let hub = makeHub()
        let first = Sink()
        let primary = UUID()
        let initial = PresentationLayout(panes: [primary], primary: primary, shown: false)
        let changed = PresentationLayout(panes: [primary, UUID()], primary: primary, axis: "vertical", shown: true)
        let id = try hub.subscribe(session: Self.session, hello: Self.hello, sink: first) {
            PresentationSnapshot(status: nil, hud: nil, layout: initial)
        }
        if staleHeartbeat {
            hub.heartbeat()
            clock.now += 31
            hub.heartbeat()
            #expect(first.closed == .stale)
        } else {
            hub.unsubscribe(id)
        }
        #expect(hub.subscriberCount(session: Self.session) == 0)
        hub.publishLayout(changed, session: Self.session)
        let next = Sink()
        let snapshot = PresentationSnapshot(status: nil, hud: nil, layout: changed)
        try hub.subscribe(session: Self.session, hello: Self.hello, sink: next) { snapshot }
        #expect(next.bodies.last == .snapshot(snapshot))

        hub.publishLayout(initial, session: Self.session)

        #expect(next.bodies.last == .layout(initial))
        #expect(next.frames.count == 3)
    }

    static let shapesHello = PresentationHello(version: 1, kinds: hello.kinds + [PresentationHub.statusShapesKind],
                                               mode: .mirror)
    static let checkmarkHello = PresentationHello(version: 1, kinds: shapesHello.kinds + [PresentationHub.statusCheckmarkKind],
                                                  mode: .mirror)

    static func status(shape: StatusShape?) -> PresentationStatus {
        PresentationStatus(status: .blocked, blink: true, color: "#ff8800", shape: shape, pane: .scratch, changedAt: 42)
    }

    @Test(arguments: StatusShape.allCases)
    func oneStatusReachesEachViewerWithOnlyAShapeItDecodes(shape: StatusShape) throws {
        let hub = makeHub()
        let legacy = Sink()
        let shapes = Sink()
        let current = Sink()

        try hub.subscribe(session: Self.session, hello: Self.hello, sink: legacy) { Self.empty }
        try hub.subscribe(session: Self.session, hello: Self.shapesHello, sink: shapes) { Self.empty }
        try hub.subscribe(session: Self.session, hello: Self.checkmarkHello, sink: current) { Self.empty }
        hub.publish(.status(Self.status(shape: shape)), session: Self.session)

        #expect(current.bodies.last == .status(Self.status(shape: shape)))
        #expect(shapes.bodies.last == .status(Self.status(shape: StatusShape.expanded.contains(shape) ? shape : nil)))
        #expect(legacy.bodies.last == .status(Self.status(shape: StatusShape.original.contains(shape) ? shape : nil)))
        let line = String(decoding: try PresentationCodec.encode(try #require(legacy.frames.last)), as: UTF8.self)
        #expect(line.contains("\"\(shape.rawValue)\"") == StatusShape.original.contains(shape))
    }

    @Test func aViewerThatCannotTellARestoredCompletionGetsIdleInItsPlace() throws {
        let hub = makeHub()
        let old = Sink()
        let current = Sink()
        let restored = PresentationStatus(status: .completed, blink: false, color: nil, shape: nil, pane: nil, changedAt: 42,
                                          restored: true)
        let snapshot = PresentationSnapshot(status: restored, hud: nil)
        let currentHello = PresentationHello(version: 1, kinds: Self.checkmarkHello.kinds + [PresentationHub.statusRestoredKind],
                                             mode: .mirror)

        try hub.subscribe(session: Self.session, hello: Self.checkmarkHello, sink: old) { snapshot }
        try hub.subscribe(session: Self.session, hello: currentHello, sink: current) { snapshot }
        hub.publish(.status(restored), session: Self.session)

        #expect(Array(old.bodies.dropFirst()) == [.snapshot(Self.empty), .status(nil)])
        #expect(Array(current.bodies.dropFirst()) == [.snapshot(snapshot), .status(restored)])
    }

    @Test(arguments: [true, false])
    func aNegotiatedKindReachesOnlyAPresenterThatAdvertisedIt(advertised: Bool) throws {
        let hub = makeHub()
        let sink = Sink()
        let kinds = advertised ? ["status", "sound"] : ["status"]
        let id = try hub.subscribe(session: Self.session, hello: PresentationHello(version: 1, kinds: kinds, mode: .presenter),
                                   sink: sink) { Self.empty }
        hub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        let sound = PresentationFrame.Body.sound(PresentationSound(name: "Glass"))
        let ask = PresentationFrame.Body.askRequest(PresentationAsk(
            PendingAsk(id: "a1", title: "deploy?", buttons: [ControlAskButton(id: "y", label: "Yes")]), pane: nil, owner: 1))

        #expect(hub.send(sound, toOwner: sink.frames[0].gen) == advertised)
        #expect(hub.send(ask, toOwner: sink.frames[0].gen))

        #expect(sink.bodies.contains(sound) == advertised)
        #expect(sink.bodies.last == ask)
    }

    @Test func aBatchGoesAsChunksOfOneArrayWithEveryEntryBehindTheCommit() throws {
        let hub = makeHub()
        let sink = Sink()
        let id = try hub.subscribe(session: Self.session, hello: PresentationHello(version: 1, kinds: ["notify"], mode: .presenter),
                                   sink: sink) { Self.empty }
        hub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        let small = (0..<40).map { PresentationNotify(title: "t", body: String(repeating: "x", count: 5000) + "\($0)", pane: nil, source: "osc") }
        let big = PresentationNotify(title: "t", body: String(repeating: "y", count: 150 * 1024), pane: nil, source: "osc")
        let before = sink.frames.count

        hub.batch(session: Self.session) {
            for notify in small { hub.send(.notify(notify), toOwner: sink.frames[0].gen) }
            hub.send(.notify(big), toOwner: sink.frames[0].gen)
        }

        let sent = sink.bodies.dropFirst(before)
        let chunks = sent.compactMap { if case .pendingChunk(let chunk) = $0 { chunk } else { nil } }
        #expect(chunks.count > 1)
        #expect(chunks.map(\.index) == Array(chunks.indices))
        #expect(Array(sent.dropLast()).allSatisfy { if case .pendingChunk = $0 { true } else { false } })
        #expect(sent.last == .pendingCommit)
        var batch = PresentationPendingBatch()
        for chunk in chunks { batch.add(chunk) }
        #expect(try batch.commit() == small.map { .notify($0) } + [.notify(big)])
    }

    @Test func aMissedAckPastTheStaleTimeoutClosesTheSubscriber() throws {
        let hub = makeHub()
        let sink = Sink()
        try hub.subscribe(session: Self.session, hello: Self.hello, sink: sink) { Self.empty }

        clock.now += 20
        hub.heartbeat()
        clock.now += 20
        hub.heartbeat()
        #expect(sink.closed == nil)
        clock.now += 11
        hub.heartbeat()

        #expect(sink.closed == .stale)
        #expect(hub.subscriberCount(session: Self.session) == 0)
    }

    // regression: a heartbeat late past the stale timeout dropped viewers it had never given a ping to answer
    @Test func aLongGapBetweenHeartbeatsLeavesTheViewerAPingToAnswer() throws {
        let hub = makeHub()
        let sink = Sink()
        let id = try hub.subscribe(session: Self.session, hello: Self.hello, sink: sink) { Self.empty }

        clock.now += 60
        hub.heartbeat()
        #expect(sink.closed == nil)
        hub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .ack), from: id)
        clock.now += 60
        hub.heartbeat()

        #expect(sink.closed == nil)
        #expect(sink.bodies.filter { $0 == .ping }.count == 2)
    }

    static let pane = UUID().uuidString

    static func mail(_ count: Int?) -> PresentationMail { PresentationMail(panes: count.map { [pane: $0] } ?? [:]) }

    static let progress = PresentationProgress(pane: UUID(), state: "set", percent: 42, remaining: 15)

    static func companions(_ ids: [UUID]) -> PresentationCompanions {
        PresentationCompanions(members: ids.map { PresentationCompanions.Member(id: $0, kind: .terminal) })
    }

    static let leadHello = PresentationHello(version: 1, kinds: ["status", "sound", PresentationHub.leadReportKind], mode: .presenter)
    static let left = UUID()
    static let right = UUID()
    static let split = PresentationSnapshot(status: nil, hud: nil,
                                            layout: PresentationLayout(panes: [left, right], primary: left, axis: "horizontal", shown: true))

    func viewer(_ hub: PresentationHub, hello: PresentationHello = Self.leadHello,
                sink: Sink = Sink()) throws -> (id: PresentationHub.SubscriberID, gen: Int) {
        let id = try hub.subscribe(session: Self.session, hello: hello, sink: sink) { Self.split }
        return (id, sink.frames[0].gen)
    }

    func report(_ hub: PresentationHub, _ viewer: (id: PresentationHub.SubscriberID, gen: Int), _ leaders: [UUID]) {
        hub.receive(PresentationFrame(gen: viewer.gen, rev: 0, body: .leadReport(PresentationLeadReport(leaders: leaders))), from: viewer.id)
    }

    @Test func anUnclaimedPaneFallsToTheGrantHolder() throws {
        let hub = makeHub()
        let holder = try viewer(hub)
        let leader = try viewer(hub)
        hub.receive(PresentationFrame(gen: holder.gen, rev: 0, body: .presenterAcquire), from: holder.id)

        report(hub, leader, [Self.right])

        #expect(hub.route(session: Self.session, pane: Self.left) == holder.gen)
        #expect(hub.route(session: Self.session, pane: nil) == holder.gen)
        #expect(hub.route(session: Self.session, pane: Self.right) == leader.gen)
    }

    @Test func aPaneAnAndroidPhoneLeadsIsNotViewedLikeOneAMacLeads() throws {
        let hub = makeHub()
        let mac = try viewer(hub)
        let android = try viewer(hub, hello: PresentationHello(version: 1, kinds: PresentationHub.phoneKinds, mode: .mirror,
                                                               device: "android"))
        report(hub, mac, [Self.left])
        report(hub, android, [Self.right])

        #expect(hub.viewed(session: Self.session, pane: Self.left))
        #expect(!hub.viewed(session: Self.session, pane: Self.right))
    }

    @Test func aDroppedViewersClaimsVanish() throws {
        let hub = makeHub()
        let first = try viewer(hub)
        report(hub, first, [Self.left])

        hub.unsubscribe(first.id)

        #expect(hub.route(session: Self.session, pane: Self.left) == nil)
    }

    @Test func aWithdrawnClaimLeavesThePaneWithTheOlderClaimant() throws {
        let hub = makeHub()
        let first = try viewer(hub)
        let second = try viewer(hub)

        report(hub, second, [Self.left])
        report(hub, first, [Self.left])
        #expect(hub.route(session: Self.session, pane: Self.left) == first.gen)
        report(hub, first, [])

        #expect(hub.route(session: Self.session, pane: Self.left) == second.gen)
    }

    @Test func anAnswerEchoingAnotherViewersOwnerIsDropped() throws {
        let hub = makeHub()
        let owner = try viewer(hub)
        let other = try viewer(hub)
        var received: [(Int, PresentationFrame.Body)] = []
        hub.onPresenterFrame = { _, sender, body in received.append((sender, body)) }
        let answer = PresentationFrame.Body.askResolve(PresentationAskAnswer(id: "a1", owner: owner.gen, button: "y"))

        hub.receive(PresentationFrame(gen: other.gen, rev: 0, body: answer), from: other.id)
        hub.receive(PresentationFrame(gen: owner.gen, rev: 0, body: answer), from: owner.id)

        #expect(received.map(\.0) == [owner.gen])
        #expect(received.map(\.1) == [answer])
    }

    @Test func clearsSeenAndClicksComeFromTheHolderOrALeader() throws {
        let hub = makeHub()
        let holder = try viewer(hub)
        let leader = try viewer(hub)
        let bystander = try viewer(hub)
        hub.receive(PresentationFrame(gen: holder.gen, rev: 0, body: .presenterAcquire), from: holder.id)
        report(hub, leader, [Self.right])
        var senders: [Int] = []
        hub.onPresenterFrame = { _, sender, _ in senders.append(sender) }
        let bodies: [PresentationFrame.Body] = [
            .statusSeen(PresentationSeen(reason: .viewed)), .statusClear(PresentationStatusClear(reason: .manual)),
            .linkClick(PresentationLinkClick(raw: "a.md", pane: Self.right, mode: .overlay)),
        ]

        for body in bodies {
            for viewer in [holder, leader, bystander] {
                hub.receive(PresentationFrame(gen: viewer.gen, rev: 0, body: body), from: viewer.id)
            }
        }

        #expect(senders == [holder.gen, leader.gen, holder.gen, leader.gen, holder.gen, leader.gen])
    }

    @Test func everyDroppedViewerReportsTheLossOfItsOwnWork() throws {
        let hub = makeHub()
        let holder = try viewer(hub)
        let other = try viewer(hub)
        hub.receive(PresentationFrame(gen: holder.gen, rev: 0, body: .presenterAcquire), from: holder.id)
        var lost: [Int] = []
        hub.onOwnerLost = { session, owner in
            #expect(session == Self.session)
            lost.append(owner)
        }

        hub.unsubscribe(other.id)
        hub.unsubscribe(holder.id)

        #expect(lost == [other.gen, holder.gen])
    }
}
