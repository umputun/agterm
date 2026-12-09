import Foundation
import Testing
@testable import agtermCore

@MainActor
struct RemotePresentationClientTests {
    final class Link: RemotePresentationLink {
        var sent: [PresentationFrame] = []
        var stopped = false
        func send(_ line: Data) {
            if let frame = try? PresentationCodec.decode(line.dropLast()) { sent.append(frame) }
        }
        func stop() { stopped = true }
    }

    final class Transport: RemotePresentationTransport {
        var links: [Link] = []
        var launches: [[String]] = []
        var lineCallbacks: [@MainActor (Data) -> Void] = []
        var closeCallbacks: [@MainActor (String) -> Void] = []
        func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            launches.append(argv)
            lineCallbacks.append(onLine)
            closeCallbacks.append(onClose)
            let link = Link()
            links.append(link)
            return link
        }

        func deliver(_ line: Data) { lineCallbacks.last?(line) }
        func close(_ reason: String) { closeCallbacks.last?(reason) }
    }

    final class Recorder {
        var statuses: [PresentationStatus?] = []
        var snapshotStatuses: [PresentationStatus?] = []
        var huds: [PresentationHud?] = []
        var contexts: [String?] = []
        var names: [String?] = []
        var notifies: [PresentationNotify] = []
        var messages: [PresentationMessage] = []
        var mails: [PresentationMail?] = []
        var companions: [PresentationCompanions?] = []
        var progress: [PresentationProgress] = []
        var order: [String] = []
        var jobProgress: [PresentationJobProgress] = []
        var leadDevices: [[UUID: PresentationDevice]] = []
        var sounds: [PresentationSound] = []
        var connections: [RemotePresentationConnection] = []
        var modes: [PresentationMode] = []
        var asks: [PresentationAsk] = []
        var dismissals: [PresentationAskRef] = []
        var showsAsks = true
        var picks: [PresentationPick] = []
        var pickDismissals: [PresentationPickRef] = []
        var showsPicks = true
        var overlays: [PresentationOverlay] = []
        var showsOverlays = true
        var overlayCloses: [PresentationOverlayChange] = []
        var overlayResizes: [PresentationOverlayChange] = []
        var respawns: [(PresentationRespawns, Bool)] = []
        var linkRefusals: [RemoteLinkRefusal] = []
        var refusedClicks: [UUID] = []
        var snapshots: [PresentationLinkSnapshot] = []
        var warnings: [String] = []
        var leads: Set<UUID> = []
        var viewed: Set<UUID> = []
        var inUse: Bool?
        var ends = 0
        var acks = 0
        var renamed: [String] = []
        var onRenamed: ((String) -> Void)?
        var onName: ((String?) -> Void)?
    }

    final class Clock { var now = Date(timeIntervalSince1970: 1_789_000_000) }

    let transport = Transport()
    let recorder = Recorder()
    let clock = Clock()

    static let blocked = PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: nil,
                                            changedAt: nil)

    func makeClient(version: Int? = 1, observer: Bool = false, activeMirror: Bool = false, acceptsFiles: Bool = false,
                    kinds: [String]? = nil, device: PresentationDevice? = nil) -> RemotePresentationClient {
        let recorder = recorder
        let clock = clock
        let effects = RemotePresentationEffects(
            status: { recorder.statuses.append($0) },
            snapshotStatus: {
                recorder.statuses.append($0)
                recorder.snapshotStatuses.append($0)
            },
            hud: { recorder.huds.append($0) },
            notify: { recorder.notifies.append($0) },
            connection: { recorder.connections.append($0) },
            context: { recorder.contexts.append($0) },
            name: { recorder.names.append($0); recorder.onName?($0) },
            mode: { recorder.modes.append($0) },
            askRequest: {
                recorder.asks.append($0)
                return recorder.showsAsks
            },
            askDismiss: { recorder.dismissals.append($0) },
            pickRequest: {
                recorder.picks.append($0)
                return recorder.showsPicks
            },
            pickDismiss: { recorder.pickDismissals.append($0) },
            overlayRequest: {
                recorder.overlays.append($0)
                return recorder.showsOverlays
            },
            overlayClose: { recorder.overlayCloses.append($0) },
            overlayResize: { recorder.overlayResizes.append($0) },
            sound: { recorder.sounds.append($0) },
            respawns: { recorder.respawns.append(($0, $1)); recorder.order.append("respawns") },
            linkRefused: { recorder.linkRefusals.append($0) },
            linkClickRefused: { recorder.refusedClicks.append($0) },
            linkSnapshot: { recorder.snapshots.append($0) },
            message: { recorder.messages.append($0) },
            mail: { recorder.mails.append($0) },
            companions: { recorder.companions.append($0) },
            progress: { recorder.progress.append($0); recorder.order.append("progress") },
            jobProgress: { recorder.jobProgress.append($0) },
            leadDevices: { recorder.leadDevices.append($0) },
            leads: { recorder.leads },
            viewed: { recorder.viewed },
            inUse: { recorder.inUse },
            ended: { recorder.ends += 1 },
            acked: { recorder.acks += 1 },
            renamed: { recorder.renamed.append($0); recorder.onRenamed?($0) },
            warn: { recorder.warnings.append($0) })
        return RemotePresentationClient(argv: ["ssh", "buildbox", "present"], presentationVersion: version,
                                        transport: transport, effects: effects, now: { clock.now }, observer: observer, activeMirror: activeMirror,
                                        acceptsFiles: acceptsFiles, kinds: kinds, device: device)
    }

    func line(_ body: PresentationFrame.Body, gen: Int = 7, rev: Int) -> Data {
        (try? PresentationCodec.encode(PresentationFrame(gen: gen, rev: rev, body: body)).dropLast()) ?? Data()
    }

    func connect(_ client: RemotePresentationClient, snapshot: PresentationSnapshot? = nil, gen: Int = 7,
                 mode: PresentationMode = .mirror, kinds: [String] = ["status", "hud", "notify"]) {
        let answer = PresentationHello(version: 1, kinds: kinds, mode: mode)
        transport.deliver(line(.hello(answer), gen: gen, rev: 0))
        transport.deliver(line(.snapshot(snapshot ?? PresentationSnapshot(status: nil, hud: nil)), gen: gen, rev: 1))
    }

    @Test(arguments: [true, false])
    func endedStopsTheClientForGoodWithoutAFailure(connectedFirst: Bool) {
        let client = makeClient()
        client.start()
        if connectedFirst {
            connect(client)
        } else {
            transport.deliver(line(.hello(PresentationHello(version: 1, kinds: ["status"], mode: .mirror)), rev: 0))
        }
        let reported = recorder.connections

        transport.deliver(line(.ended, rev: connectedFirst ? 2 : 1))
        transport.close("end of stream")
        clock.now = clock.now.addingTimeInterval(3600)
        client.tick()
        client.retryNow()
        client.tick()

        #expect(recorder.ends == 1)
        #expect(transport.links[0].stopped)
        #expect(transport.launches.count == 1)
        #expect(recorder.connections == reported)
        #expect(recorder.warnings.isEmpty)
        #expect(!client.originSupports("status"))
    }

    @Test func anObserverAsksForCompanionsEndedAndViewReportsAsAMirror() throws {
        let client = makeClient(observer: true)
        client.start()

        let hello = try #require(transport.links.first?.sent.first)
        #expect(hello.body == .hello(PresentationHello(version: PresentationCodec.version, kinds: RemotePresentationClient.observerKinds,
                                                       mode: .mirror)))
        #expect(RemotePresentationClient.observerKinds
            == [PresentationHub.companionsKind, PresentationHub.endedKind, PresentationHub.viewReportKind])
    }

    @Test(arguments: [false, true])
    func aPresenterAdvertisesAcceptingPagesOnlyWhenItsRendererTakesThem(accepts: Bool) throws {
        let client = makeClient(acceptsFiles: accepts)
        client.start()

        let hello = try #require(transport.links.first?.sent.first)
        guard case .hello(let sent) = hello.body else {
            Issue.record("\(hello.body)")
            return
        }
        #expect(sent.kinds.contains(PresentationHub.pageAcceptKind) == accepts)
        #expect(Set(sent.kinds).union([PresentationHub.pageAcceptKind]) == Set(PresentationHub.supportedKinds))
    }

    @Test func aDesktopHelloCarriesNoPhoneKind() throws {
        let client = makeClient(acceptsFiles: true)
        client.start()

        guard case .hello(let sent)? = transport.links.first?.sent.first?.body else {
            Issue.record("no hello")
            return
        }
        #expect(!sent.kinds.contains(PresentationHub.asksOnlyKind))
        #expect(sent.mode == .presenter)
    }

    @Test func anActiveMirrorReportsLeadsAndAnswersButNeverAsksForTheRole() {
        let client = makeClient(activeMirror: true, kinds: PresentationHub.phoneKinds)
        let pane = UUID()
        recorder.leads = [pane]
        client.start()
        #expect(transport.links[0].sent.first?.body == .hello(PresentationHello(version: PresentationCodec.version,
                                                                                kinds: PresentationHub.phoneKinds, mode: .mirror)))
        connect(client, mode: .presenter, kinds: PresentationHub.phoneKinds)
        transport.deliver(line(.presenterVacant, rev: 2))
        transport.deliver(line(.askRequest(Self.handedOver), rev: 3))
        let answer = PresentationFrame.Body.askResolve(PresentationAskAnswer(id: Self.handedOver.id, owner: Self.handedOver.owner, button: "yes"))
        client.answer(answer)

        #expect(recorder.asks.map(\.id) == [Self.handedOver.id])
        #expect(transport.links[0].sent.map(\.body).dropFirst()
            == [.leadReport(PresentationLeadReport(leaders: [pane])), answer])
        #expect(client.claimsLead)
    }

    @Test func anObserverTakesOnlyTheMembershipAndAnswersNothingButPings() {
        let client = makeClient(observer: true)
        recorder.leads = [UUID()]
        client.start()
        let members = PresentationCompanions(members: [PresentationCompanions.Member(id: UUID(), kind: .terminal)])
        connect(client, snapshot: PresentationSnapshot(status: Self.blocked, hud: nil, context: "ctx", companions: members), mode: .presenter,
                kinds: RemotePresentationClient.observerKinds + [PresentationHub.leadReportKind])

        transport.deliver(line(.presenterVacant, rev: 2))
        transport.deliver(line(.askRequest(Self.handedOver), rev: 3))
        transport.deliver(line(.status(Self.blocked), rev: 4))
        transport.deliver(line(.companions(PresentationCompanions(members: [])), rev: 5))
        transport.deliver(line(.ping, rev: 6))
        client.refreshLeads()
        client.answer(.presenterAcquire)

        #expect(transport.links[0].sent.map(\.body).dropFirst() == [.ack])
        #expect(recorder.companions == [members, PresentationCompanions(members: [])])
        #expect(recorder.statuses.isEmpty)
        #expect(recorder.contexts.isEmpty)
        #expect(recorder.asks.isEmpty)
        #expect(recorder.connections.last == .connected)
    }

    @Test(arguments: [true, false])
    func anObserverStopsForGoodOnEndedOrAnOriginWithoutTheKind(ended: Bool) {
        let client = makeClient(observer: true)
        client.start()
        if ended {
            connect(client, kinds: RemotePresentationClient.observerKinds)
            transport.deliver(line(.ended, rev: 2))
        } else {
            transport.deliver(line(.hello(PresentationHello(version: 1, kinds: [PresentationHub.endedKind], mode: .mirror)), rev: 0))
        }
        transport.close("end of stream")
        clock.now = clock.now.addingTimeInterval(3600)
        client.retryNow()
        client.tick()

        #expect(recorder.ends == 1)
        #expect(transport.links[0].stopped)
        #expect(transport.launches.count == 1)
        #expect(recorder.warnings.isEmpty)
    }

    @Test func aPingGoesOnTheLinkAndItsAckReachesAcked() {
        let client = makeClient()
        #expect(!client.ping())
        client.start()
        connect(client)

        #expect(client.ping())
        transport.deliver(line(.ack, rev: 2))

        #expect(transport.links[0].sent.last?.body == .ping)
        #expect(recorder.acks == 1)
        #expect(recorder.ends == 0)
    }

    @Test func startingLaunchesTheBridgeAndOpensWithHello() throws {
        let client = makeClient(acceptsFiles: true)

        client.start()

        #expect(transport.launches == [["ssh", "buildbox", "present"]])
        let hello = try #require(transport.links[0].sent.first)
        #expect(hello.body == .hello(PresentationHello(version: PresentationCodec.version,
                                                       kinds: PresentationHub.supportedKinds, mode: .presenter)))
        #expect(recorder.connections == [.connecting])
    }

    @Test func aClientNamesItsDeviceInItsHello() throws {
        let client = makeClient(kinds: ["status"], device: .iphone)

        client.start()

        let hello = try #require(transport.links.first?.sent.first)
        #expect(hello.body == .hello(PresentationHello(version: PresentationCodec.version, kinds: ["status"], mode: .presenter,
                                                       device: "iphone")))
    }

    @Test func leadDevicesComeFromTheSnapshotThenTheirFrames() {
        let pane = UUID()
        let client = makeClient()
        client.start()

        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, leadDevices: PresentationLeadDevices([pane: .iphone])))
        transport.deliver(line(.leadDevices(PresentationLeadDevices()), rev: 2))

        #expect(recorder.leadDevices == [[pane: .iphone], [:]])
    }

    @Test func aSnapshotWithoutLeadDevicesClearsThem() {
        let client = makeClient()
        client.start()

        connect(client)

        #expect(recorder.leadDevices == [[:]])
    }

    @Test func aClientWithKindsOfItsOwnOpensWithExactlyThose() throws {
        let client = makeClient(acceptsFiles: true, kinds: ["status", "layout"])

        client.start()

        let hello = try #require(transport.links.first?.sent.first)
        #expect(hello.body == .hello(PresentationHello(version: PresentationCodec.version, kinds: ["status", "layout"],
                                                       mode: .presenter)))
    }

    private func pendingAsk(_ id: String, title: String = "deploy?") -> PresentationAsk {
        PresentationAsk(PendingAsk(id: id, title: title, buttons: [ControlAskButton(id: "yes", label: "Yes")]), pane: nil, owner: 2)
    }

    @Test func pendingChunksApplyInOrderOnlyAtTheirCommit() throws {
        let client = makeClient()
        client.start()
        connect(client)
        let asks = [pendingAsk("a1"), pendingAsk("a2", title: String(repeating: "x", count: 150 * 1024)), pendingAsk("a3")]
        let chunks = try PresentationPendingBatch.chunks(asks.map { .askRequest($0) })
        #expect(chunks.count > 1)

        for (index, chunk) in chunks.enumerated() { transport.deliver(line(.pendingChunk(chunk), rev: 2 + index)) }
        #expect(recorder.asks.isEmpty)
        transport.deliver(line(.pendingCommit, rev: 2 + chunks.count))

        #expect(recorder.asks == asks)
    }

    private func leadReports(_ link: Link?) -> [Set<UUID>] {
        (link?.sent ?? []).compactMap { if case .leadReport(let report) = $0.body { Set(report.leaders) } else { nil } }
    }

    private func viewReports(_ link: Link?) -> [Set<UUID>] {
        (link?.sent ?? []).compactMap { if case .viewReport(let report) = $0.body { Set(report.panes) } else { nil } }
    }

    @Test func theViewSetIsReportedOnChangeAndRepeatedOnlyWhileAPaneIsShown() {
        let client = makeClient()
        client.start()
        let pane = UUID()
        connect(client, kinds: [PresentationHub.viewReportKind])

        client.tick()
        recorder.viewed = [pane]
        client.tick()
        clock.now = clock.now.addingTimeInterval(RemotePresentationClient.viewRefresh - 1)
        client.tick()
        clock.now = clock.now.addingTimeInterval(1)
        client.tick()
        recorder.viewed = []
        client.tick()
        clock.now = clock.now.addingTimeInterval(RemotePresentationClient.viewRefresh)
        client.tick()

        #expect(viewReports(transport.links.last) == [[pane], [pane], []])
    }

    @Test func theInUseStateIsReportedOnChangeAndRepeatedOnlyWhileTheMacIsInUse() {
        let client = makeClient()
        client.start()
        connect(client, kinds: [PresentationHub.viewReportKind])

        client.tick()
        recorder.inUse = true
        client.tick()
        clock.now = clock.now.addingTimeInterval(RemotePresentationClient.viewRefresh - 1)
        client.tick()
        clock.now = clock.now.addingTimeInterval(1)
        client.tick()
        recorder.inUse = false
        client.tick()
        clock.now = clock.now.addingTimeInterval(RemotePresentationClient.viewRefresh)
        client.tick()

        let reports = (transport.links.last?.sent ?? []).compactMap { if case .viewReport(let report) = $0.body { report } else { nil } }
        #expect(reports == [PresentationViewReport(panes: [], inUse: true), PresentationViewReport(panes: [], inUse: true),
                            PresentationViewReport(panes: [], inUse: false)])
    }

    @Test func anObserverReportsWhetherTheMacIsInUse() {
        let client = makeClient(observer: true)
        recorder.inUse = true
        client.start()
        connect(client, kinds: RemotePresentationClient.observerKinds)

        client.tick()

        let reports = (transport.links.last?.sent ?? []).compactMap { if case .viewReport(let report) = $0.body { report } else { nil } }
        #expect(reports == [PresentationViewReport(panes: [], inUse: true)])
    }

    @Test func aReconnectReportsTheInUseStateAgain() {
        let client = makeClient()
        client.start()
        recorder.inUse = true
        connect(client, kinds: [PresentationHub.viewReportKind])
        transport.close("exit 255")
        client.retryNow()
        client.tick()
        connect(client, kinds: [PresentationHub.viewReportKind])

        #expect(transport.links.count == 2)
        let reports = (transport.links.last?.sent ?? []).compactMap { if case .viewReport(let report) = $0.body { report.inUse } else { nil } }
        #expect(reports == [true])
    }

    @Test(arguments: [true, false])
    func theViewSetIsReportedAtHelloOnlyToAnOriginThatTakesIt(takes: Bool) {
        let client = makeClient()
        client.start()
        let pane = UUID()
        recorder.viewed = [pane]

        connect(client, kinds: takes ? [PresentationHub.viewReportKind] : [])

        #expect(viewReports(transport.links.last) == (takes ? [[pane]] : []))
    }

    private func handBacks(_ link: Link?) -> [UUID] {
        (link?.sent ?? []).compactMap { if case .handBack(let ref) = $0.body { ref.pane } else { nil } }
    }

    @Test func aPaneHandsBackOnceAndOnlyAfterTheOriginSaidItHoldsAQuestionThere() {
        let client = makeClient()
        client.start()
        let (pane, other) = (UUID(), UUID())
        connect(client, kinds: [PresentationHub.heldQuestionKind])

        #expect(!client.handBack(pane: pane))
        transport.deliver(line(.heldPanes(PresentationHeldPanes([pane])), rev: 2))
        #expect(!client.handBack(pane: other))
        #expect(client.handBack(pane: pane))
        #expect(!client.handBack(pane: pane))
        transport.deliver(line(.heldPanes(PresentationHeldPanes([pane])), rev: 3))
        transport.deliver(line(.heldPanes(PresentationHeldPanes([])), rev: 4))
        #expect(!client.handBack(pane: pane))

        #expect(handBacks(transport.links.last) == [pane])
    }

    @Test(arguments: [true, false])
    func aSnapshotsHeldPaneHandsBackOnlyToAnOriginThatTakesIt(takes: Bool) {
        let client = makeClient()
        client.start()
        let pane = UUID()

        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, heldPanes: PresentationHeldPanes([pane])),
                kinds: takes ? [PresentationHub.heldQuestionKind] : [])

        #expect(client.handBack(pane: pane) == takes)
        #expect(handBacks(transport.links.last) == (takes ? [pane] : []))
    }

    @Test func aLostLinkHandsNothingBack() {
        let client = makeClient()
        client.start()
        let pane = UUID()
        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, heldPanes: PresentationHeldPanes([pane])),
                kinds: [PresentationHub.heldQuestionKind])

        transport.close("eof")

        #expect(!client.handBack(pane: pane))
        #expect(handBacks(transport.links.last).isEmpty)
    }

    @Test(arguments: [true, false])
    func theLeadSetIsReportedOnlyToAnOriginThatTakesIt(takes: Bool) {
        let client = makeClient()
        client.start()
        let pane = UUID()
        recorder.leads = [pane]

        connect(client, kinds: ["status"] + (takes ? [PresentationHub.leadReportKind] : []))

        #expect(leadReports(transport.links.last) == (takes ? [[pane]] : []))
        #expect(client.claimsLead == takes)
    }

    @Test func theLeadSetIsReportedEmptyAndAgainOnlyWhenItChanges() {
        let client = makeClient()
        client.start()
        let pane = UUID()
        connect(client, kinds: [PresentationHub.leadReportKind])
        #expect(!client.claimsLead)

        client.refreshLeads()
        client.tick()
        recorder.leads = [pane]
        client.tick()
        client.refreshLeads()
        recorder.leads = []
        transport.deliver(line(.layout(PresentationLayout(panes: [pane], primary: pane, axis: nil, shown: false)), rev: 2))

        #expect(leadReports(transport.links.last) == [[], [pane], []])
        #expect(!client.claimsLead)
    }

    @Test func aNewLinkReportsTheLeadSetAgain() {
        let client = makeClient()
        client.start()
        let pane = UUID()
        recorder.leads = [pane]
        connect(client, kinds: [PresentationHub.leadReportKind])

        transport.close("gone")
        clock.now = clock.now.addingTimeInterval(60)
        client.tick()
        connect(client, gen: 8, kinds: [PresentationHub.leadReportKind])

        #expect(transport.links.count == 2)
        #expect(leadReports(transport.links.first) == [[pane]])
        #expect(leadReports(transport.links.last) == [[pane]])
    }

    @Test func chunksALostStreamLeftUncommittedApplyNothing() throws {
        let client = makeClient()
        client.start()
        connect(client)
        let chunks = try PresentationPendingBatch.chunks([.askRequest(pendingAsk("a1")),
                                                          .askRequest(pendingAsk("a2", title: String(repeating: "x", count: 150 * 1024)))])

        transport.deliver(line(.pendingChunk(chunks[0]), rev: 2))
        transport.close("gone")
        clock.now = clock.now.addingTimeInterval(60)
        client.tick()
        connect(client, gen: 8)
        for (index, chunk) in chunks.dropFirst().enumerated() { transport.deliver(line(.pendingChunk(chunk), gen: 8, rev: 2 + index)) }
        transport.deliver(line(.pendingCommit, gen: 8, rev: 2 + chunks.count))

        #expect(recorder.asks.isEmpty)
    }

    @Test func theSnapshotsContextIsAppliedThenEachChangeBehindIt() {
        let client = makeClient()
        client.start()

        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, context: "PR #517"))
        transport.deliver(line(.context("PR #518"), rev: 2))
        transport.deliver(line(.context(nil), rev: 3))

        #expect(recorder.contexts == ["PR #517", "PR #518", nil])
    }

    @Test func theSnapshotsNameIsAppliedThenEachChangeAndAnOlderOriginsSnapshotSendsNone() {
        let client = makeClient()
        client.start()

        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, name: "api"))
        transport.deliver(line(.name(""), rev: 2))
        transport.deliver(line(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 3))

        #expect(recorder.names == ["api", "", nil])
    }

    @Test func aSnapshotsRespawnsAreASeedAndAFramesAreNot() {
        let client = makeClient()
        client.start()
        let counts = PresentationRespawns(epoch: "e1", generations: ["agterm-a": 1])

        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, respawns: counts))
        transport.deliver(line(.respawn(PresentationRespawns(epoch: "e1", generations: ["agterm-a": 2])), rev: 2))

        #expect(recorder.respawns.map(\.1) == [true, false])
        #expect(recorder.respawns.map(\.0.generations) == [["agterm-a": 1], ["agterm-a": 2]])
    }

    @Test func aLaterSnapshotWithoutContextClearsTheMirror() {
        let client = makeClient()
        client.start()
        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, context: "PR #517"))

        transport.deliver(line(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 2))

        #expect(recorder.contexts == ["PR #517", nil])
    }

    @Test func anOriginOfferingTheRoleIsAskedForIt() {
        let client = makeClient()
        client.start()

        connect(client, mode: .presenter)

        #expect(transport.links[0].sent.map(\.body).last == .presenterAcquire)
    }

    @Test func anOriginAnsweringMirrorIsNeverAskedForTheRole() {
        let client = makeClient()
        client.start()

        connect(client)

        #expect(!transport.links[0].sent.map(\.body).contains(.presenterAcquire))
        #expect(recorder.modes == [.mirror])
    }

    @Test func aGrantMakesThisMacThePresenter() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)

        transport.deliver(line(.presenterGranted, rev: 2))

        #expect(recorder.modes == [.mirror, .presenter])
    }

    @Test func aRefusalKeepsThisMacAMirror() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)

        transport.deliver(line(.presenterRefused, rev: 2))

        #expect(recorder.modes == [.mirror])
        #expect(recorder.connections.last == .connected)
    }

    @Test func aVacancyMakesARefusedMirrorAskAgain() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)
        transport.deliver(line(.presenterRefused, rev: 2))

        transport.deliver(line(.presenterVacant, rev: 3))
        transport.deliver(line(.presenterGranted, rev: 4))

        #expect(transport.links[0].sent.map(\.body).filter { $0 == .presenterAcquire }.count == 2)
        #expect(recorder.modes == [.mirror, .presenter])
    }

    @Test func aVacancyLeavesThePresenterAlone() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)
        transport.deliver(line(.presenterGranted, rev: 2))

        transport.deliver(line(.presenterVacant, rev: 3))

        #expect(transport.links[0].sent.map(\.body).filter { $0 == .presenterAcquire }.count == 1)
    }

    // regression: a replacement client after soft close and undo left the row reading presenter when refused
    @Test func aReplacementClientRefusedTheRoleResetsTheRowToMirror() {
        let first = makeClient()
        first.start()
        connect(first, mode: .presenter)
        transport.deliver(line(.presenterGranted, rev: 2))
        first.stop()

        let replacement = makeClient()
        replacement.start()
        connect(replacement, gen: 8, mode: .presenter)
        transport.deliver(line(.presenterRefused, gen: 8, rev: 2))

        #expect(recorder.modes.last == .mirror)
    }

    static let handedOver = PresentationAsk(PendingAsk(id: "a1", title: "deploy?",
                                                       buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                                            pane: nil, owner: 2)

    @Test func aHandedOverAskReachesTheAppAndNothingIsSentBack() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)

        transport.deliver(line(.askRequest(Self.handedOver), rev: 2))

        #expect(recorder.asks == [Self.handedOver])
        #expect(transport.links[0].sent.map(\.body).last == .presenterAcquire)
    }

    @Test func anAskTheAppCannotShowIsRefused() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)
        recorder.showsAsks = false

        transport.deliver(line(.askRequest(Self.handedOver), rev: 2))

        #expect(transport.links[0].sent.map(\.body).last == .askRejected(PresentationAskRef(id: "a1", owner: 2)))
    }

    @Test func theOriginsDismissalReachesTheApp() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)

        transport.deliver(line(.askDismiss(PresentationAskRef(id: "a1", owner: 2)), rev: 2))

        #expect(recorder.dismissals == [PresentationAskRef(id: "a1", owner: 2)])
    }

    static let handedOverPick = PresentationPick(PendingPick(id: "k1", items: [ControlPickItem(id: "a", label: "A")]), owner: 2)

    @Test func aHandedOverPickReachesTheAppAndNothingIsSentBack() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)

        transport.deliver(line(.pickRequest(Self.handedOverPick), rev: 2))

        #expect(recorder.picks == [Self.handedOverPick])
        #expect(transport.links[0].sent.map(\.body).last == .presenterAcquire)
    }

    @Test func aPickTheAppCannotShowIsRefused() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)
        recorder.showsPicks = false

        transport.deliver(line(.pickRequest(Self.handedOverPick), rev: 2))

        #expect(transport.links[0].sent.map(\.body).last == .pickRejected(PresentationPickRef(id: "k1", owner: 2)))
    }

    @Test func theOriginsPickDismissalReachesTheApp() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)

        transport.deliver(line(.pickDismiss(PresentationPickRef(id: "k1", owner: 2)), rev: 2))

        #expect(recorder.pickDismissals == [PresentationPickRef(id: "k1", owner: 2)])
    }

    static let overlay = PresentationOverlay(job: "j1", pane: nil, sizePercent: 60, backgroundColor: nil, follow: false,
                                             wait: true)

    @Test func aHandedOverOverlayReachesTheAppAndNothingIsSentBack() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)

        transport.deliver(line(.overlayRequest(Self.overlay), rev: 2))

        #expect(recorder.overlays == [Self.overlay])
        #expect(transport.links[0].sent.map(\.body).last == .presenterAcquire)
    }

    @Test func aHandedOverSoundReachesTheAppAndNothingIsSentBack() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)

        transport.deliver(line(.sound(PresentationSound(name: "Glass")), rev: 2))
        transport.deliver(line(.sound(PresentationSound(name: nil)), rev: 3))

        #expect(recorder.sounds == [PresentationSound(name: "Glass"), PresentationSound(name: nil)])
        #expect(transport.links[0].sent.map(\.body).last == .presenterAcquire)
    }

    @Test func anOverlayTheAppCannotShowIsRefused() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)
        recorder.showsOverlays = false

        transport.deliver(line(.overlayRequest(Self.overlay), rev: 2))

        #expect(transport.links[0].sent.map(\.body).last == .overlayRejected(PresentationOverlayChange(job: "j1")))
    }

    @Test func theOriginsOverlayCloseAndResizeReachTheApp() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)

        transport.deliver(line(.overlayResize(PresentationOverlayChange(job: "j1", sizePercent: 40)), rev: 2))
        transport.deliver(line(.overlayClose(PresentationOverlayChange(job: "j1")), rev: 3))

        #expect(recorder.overlayResizes == [PresentationOverlayChange(job: "j1", sizePercent: 40)])
        #expect(recorder.overlayCloses == [PresentationOverlayChange(job: "j1")])
    }

    @Test func anAnswerGoesOutOnTheLink() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)
        let answer = PresentationFrame.Body.askResolve(PresentationAskAnswer(id: "a1", owner: 2, button: "yes"))

        client.answer(answer)

        #expect(transport.links[0].sent.map(\.body).last == answer)
    }

    @Test func theOriginsAgreedKindsHoldOnlyForTheLinkTheyCameWith() {
        let client = makeClient()
        client.start()
        #expect(!client.originSupports(PresentationHub.linkClickKind))

        connect(client, mode: .presenter, kinds: ["status", PresentationHub.linkClickKind])
        #expect(client.originSupports(PresentationHub.linkClickKind))
        #expect(!client.originSupports(PresentationHub.askFormKind))

        transport.close("exit 255")
        #expect(!client.originSupports(PresentationHub.linkClickKind))

        clock.now = clock.now.addingTimeInterval(2)
        client.tick()
        connect(client, gen: 8, mode: .presenter)
        #expect(!client.originSupports(PresentationHub.linkClickKind))
    }

    @Test func anOriginsLinkRefusalReachesTheApp() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter, kinds: [PresentationHub.linkClickKind])

        transport.deliver(line(.linkRefused(PresentationLinkRefusal(reason: .notFound)), rev: 2))

        #expect(recorder.linkRefusals == [.notFound])
        #expect(recorder.refusedClicks.isEmpty)
    }

    @Test func aRefusalNamingItsClickAndASnapshotReachTheApp() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter, kinds: [PresentationHub.linkClickKind, PresentationHub.linkSnapshotKind])
        let click = UUID()
        let snapshot = PresentationLinkSnapshot(click: UUID(), token: "tok", name: "a.md", size: 3)

        transport.deliver(line(.linkRefused(PresentationLinkRefusal(reason: .notAPage, click: click)), rev: 2))
        transport.deliver(line(.linkSnapshot(snapshot), rev: 3))

        #expect(recorder.refusedClicks == [click])
        #expect(recorder.linkRefusals == [.notAPage])
        #expect(recorder.snapshots == [snapshot])
    }

    @Test func anAnswerWithTheStreamDownIsDropped() {
        let client = makeClient()
        client.start()
        transport.close("exit 255")
        let sent = transport.links[0].sent.count

        client.answer(.askResolve(PresentationAskAnswer(id: "a1", owner: 2, button: "yes")))

        #expect(transport.links[0].sent.count == sent)
    }

    @Test func losingTheStreamDropsTheRoleAndAReconnectAsksAgain() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)
        transport.deliver(line(.presenterGranted, rev: 2))

        transport.close("exit 255")
        #expect(recorder.modes == [.mirror, .presenter, .mirror])

        clock.now = clock.now.addingTimeInterval(2)
        client.tick()
        connect(client, gen: 8, mode: .presenter)
        transport.deliver(line(.presenterGranted, gen: 8, rev: 2))

        #expect(transport.links[1].sent.map(\.body).last == .presenterAcquire)
        #expect(recorder.modes == [.mirror, .presenter, .mirror, .presenter])
    }

    @Test func theSnapshotIsAppliedAndMarksTheStreamConnected() {
        let client = makeClient()
        client.start()
        let hud = PresentationHud(spec: HudSpec(message: "deploying"), pane: nil, generation: 1, remaining: nil)

        connect(client, snapshot: PresentationSnapshot(status: Self.blocked, hud: hud))

        #expect(recorder.statuses == [Self.blocked])
        #expect(recorder.huds == [hud])
        #expect(recorder.connections == [.connecting, .connected])
    }

    @Test func aSnapshotsStatusIsReportedApartFromADelta() {
        let client = makeClient()
        client.start()

        connect(client, snapshot: PresentationSnapshot(status: Self.blocked, hud: nil))
        transport.deliver(line(.status(nil), rev: 2))

        #expect(recorder.snapshotStatuses == [Self.blocked])
        #expect(recorder.statuses == [Self.blocked, nil])
    }

    @Test func deltasAreAppliedInOrder() {
        let client = makeClient()
        client.start()
        connect(client)
        let notify = PresentationNotify(title: "build", body: "done", pane: nil, source: "control")

        transport.deliver(line(.status(Self.blocked), rev: 2))
        transport.deliver(line(.hud(nil), rev: 3))
        transport.deliver(line(.notify(notify), rev: 4))
        transport.deliver(line(.status(nil), rev: 5))

        #expect(recorder.statuses == [nil, Self.blocked, nil])
        #expect(recorder.huds == [nil, nil])
        #expect(recorder.notifies == [notify])
    }

    @Test func aMirrorReportsEveryMessageFrameAndASnapshotReportsNone() {
        let client = makeClient()
        client.start()
        connect(client, mode: .mirror, kinds: ["message"])
        let afterSnapshot = recorder.messages
        let messages = [PresentationMessage(pane: UUID(), from: nil, messageID: UUID()),
                        PresentationMessage(pane: UUID(), from: "S:P", messageID: UUID())]

        transport.deliver(line(.message(messages[0]), rev: 2))
        transport.deliver(line(.message(messages[1]), rev: 3))

        #expect(afterSnapshot.isEmpty)
        #expect(recorder.messages == messages)
    }

    @Test func aSnapshotReportsItsMailEvenWhenAbsentAndAMailFrameReplacesIt() {
        let client = makeClient()
        client.start()
        let mail = PresentationMail(panes: [UUID().uuidString: 2])
        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, mail: mail), kinds: ["mail"])

        transport.deliver(line(.mail(PresentationMail(panes: [:])), rev: 2))
        transport.deliver(line(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 3))

        #expect(recorder.mails == [mail, PresentationMail(panes: [:]), nil])
    }

    @Test func aSnapshotReportsItsCompanionsEvenWhenAbsentAndACompanionsFrameReplacesThem() {
        let client = makeClient()
        client.start()
        let first = PresentationCompanions(members: [PresentationCompanions.Member(id: UUID(), kind: .page)])
        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, companions: first), kinds: [PresentationHub.companionsKind])

        transport.deliver(line(.companions(PresentationCompanions(members: [])), rev: 2))
        transport.deliver(line(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 3))

        #expect(recorder.companions == [first, PresentationCompanions(members: []), nil])
    }

    @Test func eachSnapshotEntryAndEachProgressFrameReachTheEffectInOrder() {
        let client = makeClient()
        client.start()
        let left = PresentationProgress(pane: UUID(), state: "set", percent: 42, remaining: 12)
        let right = PresentationProgress(pane: UUID(), state: "pause", percent: nil, remaining: 3)
        let clear = PresentationProgress(pane: left.pane, state: nil, percent: nil, remaining: 0)
        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, progress: [left, right]), kinds: [PresentationHub.progressKind])

        transport.deliver(line(.progress(clear), rev: 2))
        transport.deliver(line(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 3))

        #expect(recorder.progress == [left, right, clear])
    }

    @Test func aJobProgressFrameReachesItsEffect() {
        let client = makeClient()
        client.start()
        let progress = PresentationJobProgress(job: "j", state: "error", percent: nil, remaining: 15)
        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil), kinds: [PresentationHub.jobProgressKind])

        transport.deliver(line(.jobProgress(progress), rev: 2))

        #expect(recorder.jobProgress == [progress])
    }

    // a pane held at its exit drops the new shell's report until the respawn effect replaces it
    @Test func aSnapshotAppliesProgressAfterItsRespawns() {
        let client = makeClient()
        client.start()
        let progress = PresentationProgress(pane: UUID(), state: "set", percent: 42, remaining: 12)

        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, respawns: PresentationRespawns(epoch: "e", generations: ["agterm-a": 1]),
                                                       progress: [progress]),
                kinds: [PresentationHub.progressKind])

        #expect(recorder.order == ["respawns", "progress"])
    }

    @Test func aFrameFromAnotherGenerationOrAnOldRevisionIsIgnored() {
        let client = makeClient()
        client.start()
        connect(client)
        transport.deliver(line(.status(Self.blocked), rev: 5))

        transport.deliver(line(.status(nil), gen: 6, rev: 9))
        transport.deliver(line(.status(nil), rev: 5))
        transport.deliver(line(.status(nil), rev: 3))

        #expect(recorder.statuses == [nil, Self.blocked])
    }

    @Test func anUnknownKindIsSkippedAndKeepsTheStreamUp() {
        let client = makeClient()
        client.start()
        connect(client)

        transport.deliver(line(.unknown("future.kind"), rev: 2))
        transport.deliver(line(.status(Self.blocked), rev: 3))

        #expect(recorder.statuses == [nil, Self.blocked])
        #expect(!transport.links[0].stopped)
    }

    @Test func aPingIsAcked() {
        let client = makeClient()
        client.start()
        connect(client)

        transport.deliver(line(.ping, rev: 2))

        #expect(transport.links[0].sent.last?.body == .ack)
        #expect(transport.links[0].sent.last?.gen == 7)
    }

    @Test func anUndecodableLineDropsTheLinkAndReconnects() {
        let client = makeClient()
        client.start()
        connect(client)

        transport.deliver(Data("not json".utf8))

        #expect(transport.links[0].stopped)
        #expect(recorder.connections.last == .failed("bad frame"))
    }

    @Test func retryNowSkipsTheBackoffOfADroppedLink() {
        let client = makeClient()
        client.start()
        transport.close("exit 255")
        let launched = transport.launches.count
        client.tick()
        #expect(transport.launches.count == launched)

        client.retryNow()
        client.tick()

        #expect(transport.launches.count == launched + 1)
    }

    @Test func retryNowStartsTheBackoffOver() {
        let client = makeClient()
        client.start()
        for _ in 0..<3 {
            transport.close("exit 255")
            clock.now += 100
            client.tick()
        }
        transport.close("exit 255")
        client.retryNow()
        client.tick()

        transport.close("exit 255")
        let launched = transport.launches.count
        clock.now += 1
        client.tick()

        #expect(transport.launches.count == launched + 1, "a retry that failed ramps from one second again")
    }

    @Test func retryNowWhileALaunchIsConnectingStillStartsTheBackoffOver() {
        let client = makeClient()
        client.start()
        for _ in 0..<3 {
            transport.close("exit 255")
            clock.now += 100
            client.tick()
        }
        transport.close("exit 255")
        clock.now += 100
        client.tick()
        let launched = transport.launches.count

        client.retryNow()
        client.tick()
        #expect(transport.launches.count == launched, "the connecting launch is not started twice")

        transport.close("exit 255")
        clock.now += 1
        client.tick()
        #expect(transport.launches.count == launched + 1, "its failure ramps from one second again")
    }

    @Test func aLinkThatEndsIsRetriedAfterABackoffThatDoublesToThirtySeconds() {
        let client = makeClient()
        client.start()
        var delays: [TimeInterval] = []

        for _ in 0..<7 {
            transport.close("exit 255")
            let launched = transport.launches.count
            var waited: TimeInterval = 0
            while transport.launches.count == launched, waited < 1000 {
                clock.now += 1
                waited += 1
                client.tick()
            }
            delays.append(waited)
        }

        #expect(delays == [1, 2, 4, 8, 16, 30, 30])
    }

    @Test func repeatedFailuresGrowTheCapToFiveMinutesAndItNeverStops() {
        let client = makeClient()
        client.start()
        var last: TimeInterval = 0

        for _ in 0..<40 {
            transport.close("exit 255")
            let launched = transport.launches.count
            last = 0
            while transport.launches.count == launched, last < 1000 {
                clock.now += 1
                last += 1
                client.tick()
            }
        }

        #expect(last == 300)
        #expect(transport.launches.count == 41)
    }

    @Test func aHealthyConnectionResetsTheBackoff() {
        let client = makeClient()
        client.start()
        for _ in 0..<4 {
            transport.close("exit 255")
            clock.now += 100
            client.tick()
        }
        connect(client)

        transport.close("exit 255")
        clock.now += 1
        client.tick()

        #expect(transport.launches.count == 6, "one second was enough again")
    }

    @Test func oneWarningPerFailureEpisodeOrChangedReason() {
        let client = makeClient()
        client.start()

        for reason in ["exit 255", "exit 255", "exit 1"] {
            transport.close(reason)
            clock.now += 400
            client.tick()
        }
        connect(client)
        transport.close("exit 255")

        #expect(recorder.warnings.count == 3)
    }

    @Test func aQuietStreamGoesStaleAndReconnects() {
        let client = makeClient()
        client.start()
        connect(client)

        clock.now += 29
        client.tick()
        #expect(!transport.links[0].stopped)
        clock.now += 2
        client.tick()

        #expect(transport.links[0].stopped)
        #expect(recorder.connections.last == .failed("no frames for 30 seconds"))
    }

    @Test func anyFrameKeepsTheStreamFresh() {
        let client = makeClient()
        client.start()
        connect(client)

        for rev in 2..<8 {
            clock.now += 20
            transport.deliver(line(.ping, rev: rev))
            client.tick()
        }

        #expect(!transport.links[0].stopped)
    }

    @Test func anOriginWithoutTheCapabilityIsNeverLaunched() {
        let client = makeClient(version: nil)

        client.start()
        clock.now += 1000
        client.tick()

        #expect(transport.launches.isEmpty)
        #expect(recorder.connections == [.unsupported])
    }

    @Test func stoppingEndsTheLinkAndNothingReconnects() {
        let client = makeClient()
        client.start()
        connect(client)

        client.stop()
        transport.close("exit 143")
        clock.now += 1000
        client.tick()

        #expect(transport.links[0].stopped)
        #expect(transport.launches.count == 1)
    }

    @Test func startingAgainAfterAStopOpensAFreshLinkAndAcceptsANewGeneration() {
        let client = makeClient()
        client.start()
        connect(client, gen: 7)
        client.stop()

        client.start()
        connect(client, snapshot: PresentationSnapshot(status: Self.blocked, hud: nil), gen: 9)

        #expect(transport.launches.count == 2)
        #expect(recorder.statuses.last == .some(Self.blocked))
    }

    @Test func aLateCloseFromAnEarlierLinkDoesNotTouchTheCurrentOne() {
        let client = makeClient()
        client.start()
        transport.close("exit 255")
        clock.now += 1
        client.tick()
        connect(client)

        transport.closeCallbacks[0]("exit 255")

        #expect(recorder.connections.last == .connected)
    }

    // a queued callback outlived its link and was taken for the current link's first frame
    @Test func aLateLineFromAnEarlierLinkThatIsGoneIsNotTakenForTheCurrentOne() {
        let client = makeClient()
        client.start()
        connect(client, gen: 7)
        transport.close("exit 255")
        clock.now += 1
        client.tick()
        transport.links.removeFirst()
        let answer = PresentationHello(version: 1, kinds: ["status"], mode: .mirror)

        transport.lineCallbacks[0](line(.hello(answer), gen: 7, rev: 0))
        connect(client, snapshot: PresentationSnapshot(status: Self.blocked, hud: nil), gen: 9)

        #expect(recorder.connections.last == .connected)
        #expect(recorder.statuses.last == .some(Self.blocked))
    }

    private func sentRenames() -> [PresentationRename] {
        transport.links.last?.sent.compactMap { if case .rename(let rename) = $0.body { rename } else { nil } } ?? []
    }

    private func presenter(kinds: [String] = ["status", PresentationHub.nameKind]) -> RemotePresentationClient {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter, kinds: kinds)
        transport.deliver(line(.presenterGranted, rev: 2))
        return client
    }

    private func renaming(_ client: RemotePresentationClient, to name: String) async -> Task<(OriginRename, [String]), Never> {
        let before = sentRenames().count
        let recorder = recorder
        let task = Task { (await client.rename(name), recorder.renamed) }
        for _ in 0..<1000 where sentRenames().count == before { await Task.yield() }
        return task
    }

    @Test func anAcceptedRenameRecordsTheOriginsNameBeforeTheCallerResumes() async throws {
        let client = presenter()
        let pending = await renaming(client, to: "  api  ")
        let sent = try #require(sentRenames().last)

        transport.deliver(line(.renameResult(PresentationRenameResult(id: sent.id, name: "api")), rev: 3))

        #expect(sent.name == "api")
        #expect(await pending.value == (.accepted, ["api"]))
    }

    @Test func aNameLongerThanAFrameCarriesIsRefusedAndNotSent() async {
        let client = presenter()
        let long = String(repeating: "a", count: PresentationRename.maxNameScalars + 1)

        #expect(await client.rename(long) == .refused(RenameError.tooLong))
        #expect(sentRenames().isEmpty)
    }

    // the raw name was cut to the frame limit before trimming, so leading blanks turned a rename into a clear
    @Test func aNameIsTrimmedBeforeItsLengthIsChecked() async throws {
        let client = presenter()
        let pending = await renaming(client, to: String(repeating: " ", count: PresentationRename.maxNameScalars) + "api")
        let sent = try #require(sentRenames().last)

        transport.deliver(line(.renameResult(PresentationRenameResult(id: sent.id, name: "api")), rev: 3))

        #expect(sent.name == "api")
        #expect(await pending.value == (.accepted, ["api"]))
    }

    @Test func aBlankRenameSendsAnEmptyNameAndAnAcceptedNoneRecordsEmpty() async throws {
        let client = presenter()
        let pending = await renaming(client, to: "")
        let sent = try #require(sentRenames().last)

        transport.deliver(line(.renameResult(PresentationRenameResult(id: sent.id, name: "")), rev: 3))

        #expect(sent.name == "")
        #expect(await pending.value == (.accepted, [""]))
    }

    @Test func aRenameTheOriginRefusesRecordsNothing() async throws {
        let client = presenter()
        let pending = await renaming(client, to: "api")
        let sent = try #require(sentRenames().last)

        transport.deliver(line(.renameResult(PresentationRenameResult(id: sent.id, error: RenameError.closing)), rev: 3))

        #expect(await pending.value == (.refused(RenameError.closing), []))
    }

    @Test func anUnansweredRenameIsRefusedAsUnconfirmedOnceItsTimeIsUp() async throws {
        let client = presenter()
        let pending = await renaming(client, to: "api")
        clock.now += RemotePresentationClient.renameTimeout - 1
        client.tick()
        clock.now += 1
        transport.deliver(line(.status(nil), rev: 3))

        client.tick()

        #expect(await pending.value == (.refused(RenameError.unconfirmed), []))
    }

    @Test func aRenameAnsweredJustBeforeItsTimeIsUpIsAccepted() async throws {
        let client = presenter()
        let pending = await renaming(client, to: "api")
        let sent = try #require(sentRenames().last)
        clock.now += RemotePresentationClient.renameTimeout - 1
        client.tick()

        transport.deliver(line(.renameResult(PresentationRenameResult(id: sent.id, name: "api")), rev: 3))

        #expect(await pending.value == (.accepted, ["api"]))
    }

    @Test func aRenameOutstandingWhenTheLinkDropsIsRefusedAsUnconfirmed() async {
        let client = presenter()
        let pending = await renaming(client, to: "api")

        transport.close("ssh exited")

        #expect(await pending.value == (.refused(RenameError.unconfirmed), []))
    }

    @Test func aLateResultForAnExpiredRenameIsIgnored() async throws {
        let client = presenter()
        let pending = await renaming(client, to: "api")
        let sent = try #require(sentRenames().last)
        clock.now += RemotePresentationClient.renameTimeout
        transport.deliver(line(.status(nil), rev: 3))
        client.tick()
        _ = await pending.value

        transport.deliver(line(.renameResult(PresentationRenameResult(id: sent.id, name: "api")), rev: 4))

        #expect(recorder.renamed.isEmpty)
    }

    @Test func renamesStayLocalForAPreStreamOriginOrOneWithoutTheNameKind() async {
        let preStream = makeClient(version: nil)
        preStream.start()

        #expect(await preStream.rename("api") == .local)
        #expect(await presenter(kinds: ["status"]).rename("api") == .local)
        #expect(sentRenames().isEmpty)
    }

    @Test func aRenameIsRefusedWhileTheStreamIsNotUp() async {
        let client = makeClient()
        client.start()
        let connecting = await client.rename("api")
        transport.close("ssh exited")

        #expect(connecting == .refused(RenameError.notConnected))
        #expect(await client.rename("api") == .refused(RenameError.notConnected))
    }

    @Test func aMirrorThatLeadsNoPaneIsRefusedAsNotThePresenter() async {
        let client = makeClient()
        client.start()
        connect(client, kinds: ["status", PresentationHub.nameKind])

        #expect(await client.rename("api") == .refused(RenameError.notPresenter))
        #expect(sentRenames().isEmpty)
    }

    @Test func anAcceptedRenameDropsTheAliasAndANameFrameRightBehindItWins() async throws {
        let store = makeStore()
        let row = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "work").id)
        row.customName = "mine"
        recorder.onRenamed = { store.applyAcceptedRename($0, forSession: row.id) }
        recorder.onName = { store.applyRemoteName($0, forSession: row.id) }
        let client = presenter()
        let pending = Task { await store.renameSession(row.id, to: "api", origin: client) }
        for _ in 0..<1000 where sentRenames().isEmpty { await Task.yield() }
        let sent = try #require(sentRenames().last)

        transport.deliver(line(.renameResult(PresentationRenameResult(id: sent.id, name: "api")), rev: 3))
        transport.deliver(line(.name("web"), rev: 4))

        #expect(await pending.value == nil)
        #expect(row.customName == nil)
        #expect(row.displayName == "web")
    }

    @Test func aRefusedRenameKeepsTheAliasAndNamesTheReason() async throws {
        let store = makeStore()
        let row = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "work").id)
        row.customName = "mine"
        let client = makeClient()
        client.start()

        #expect(await store.renameSession(row.id, to: "api", origin: client) == RenameError.notConnected)
        #expect(row.customName == "mine")
        #expect(row.mirroredName == nil)
    }

    @Test func aStreamSessionWhoseClientIsGoneIsRefused() async throws {
        let store = makeStore()
        let row = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "work").id)

        #expect(await store.renameSession(row.id, to: "api", origin: nil) == RenameError.notConnected)
        #expect(row.customName == nil)
    }

    @Test func pageAndPreStreamSessionsRenameLocally() async throws {
        let store = makeStore()
        let page = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "pages").id, page: true)
        let preStream = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "work").id, version: nil)
        let client = presenter()

        #expect(await store.renameSession(page.id, to: "doc", origin: client) == nil)
        #expect(await store.renameSession(preStream.id, to: "web", origin: nil) == nil)
        #expect(page.customName == "doc")
        #expect(preStream.customName == "web")
        #expect(sentRenames().isEmpty)
    }

    @Test func aConnectedOriginWithoutTheNameKindRenamesLocally() async throws {
        let store = makeStore()
        let row = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "work").id)

        #expect(await store.renameSession(row.id, to: "web", origin: presenter(kinds: ["status"])) == nil)
        #expect(row.customName == "web")
        #expect(sentRenames().isEmpty)
    }

    @Test func anAcceptedNameIsSanitizedAsANameFrameIs() throws {
        let store = makeStore()
        let row = try addAttachedRow(to: store, workspace: store.addWorkspace(name: "work").id)

        store.applyAcceptedRename(" a\u{1B}b ", forSession: row.id)

        #expect(row.mirroredName == TerminalText.sanitized(" a\u{1B}b ").trimmedOrNil)
    }
}
