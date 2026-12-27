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
        var saves: Set<UUID> = []
        var snapshots: [PresentationLinkSnapshot] = []
        var warnings: [String] = []
        var leads: Set<UUID> = []
        var viewed: Set<UUID> = []
        var inUse: Bool?
        var ends = 0
        var acks = 0
        var renamed: [String] = []
        var statusSinces: [Double?] = []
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
                    kinds: [String]? = nil, device: PresentationDevice? = nil,
                    firstFrameAfter: TimeInterval? = nil) -> RemotePresentationClient {
        let recorder = recorder
        let clock = clock
        let effects = RemotePresentationEffects(
            status: { recorder.statuses.append($0); recorder.order.append("status") },
            snapshotStatus: {
                recorder.order.append("status")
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
            linkSaveRefused: { click, _ in recorder.saves.contains(click) },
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
            statusSince: { recorder.statusSinces.append($0); recorder.order.append("since") },
            warn: { recorder.warnings.append($0) })
        return RemotePresentationClient(argv: ["ssh", "buildbox", "present"], presentationVersion: version,
                                        transport: transport, effects: effects, now: { clock.now }, observer: observer, activeMirror: activeMirror,
                                        acceptsFiles: acceptsFiles, kinds: kinds, device: device,
                                        firstFrameAfter: firstFrameAfter)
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

    private func pendingAsk(_ id: String, title: String = "deploy?") -> PresentationAsk {
        PresentationAsk(PendingAsk(id: id, title: title, buttons: [ControlAskButton(id: "yes", label: "Yes")]), pane: nil, owner: 2)
    }

    private func leadReports(_ link: Link?) -> [Set<UUID>] {
        (link?.sent ?? []).compactMap { if case .leadReport(let report) = $0.body { Set(report.leaders) } else { nil } }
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

    @Test func aVacancyMakesARefusedMirrorAskAgain() {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter)
        transport.deliver(line(.presenterRefused, rev: 2))

        transport.deliver(line(.presenterVacant, rev: 3))
        transport.deliver(line(.presenterGranted, rev: 4))

        #expect(transport.links[0].sent.filter { $0.body == .presenterAcquire }.count == 2)
        #expect(recorder.modes == [.mirror, .presenter])
    }

    static let handedOver = PresentationAsk(PendingAsk(id: "a1", title: "deploy?",
                                                       buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                                            pane: nil, owner: 2)

    static let overlay = PresentationOverlay(job: "j1", pane: nil, sizePercent: 60, backgroundColor: nil, follow: false,
                                             wait: true)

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

    @Test func theOriginsStatusStampFollowsTheSnapshotAndEachStatus() throws {
        let client = makeClient()
        client.start()
        connect(client, snapshot: PresentationSnapshot(status: nil, hud: nil, statusSince: 10))
        let live = PresentationFrame(gen: 7, rev: 2, body: .status(Self.blocked), statusSince: 20)
        transport.deliver(try PresentationCodec.encode(live).dropLast())

        #expect(recorder.statuses == [nil, Self.blocked])
        #expect(recorder.statusSinces == [10, 20])
        #expect(recorder.order == ["status", "since", "status", "since"])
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

    @Test func aLoginTheAgentRefusedWaitsForReconnectThroughTicksAndWakes() {
        let client = makeClient()
        client.start()

        transport.close(RemotePresentationConnection.agentRefusedReason)
        client.retryNow()
        clock.now += 3600
        client.tick()

        #expect(transport.launches.count == 1)
        #expect(recorder.connections.last?.pausesStream == true)
        #expect(client.waiting)
        #expect(client.reconnect())
        #expect(transport.launches.count == 2)
        #expect(recorder.connections.last == .connecting)
    }

    @Test func aLaunchWaitsItsFirstFrameLimitForTheHelloThenTheHeartbeatLimit() {
        let client = makeClient(firstFrameAfter: 120)
        client.start()

        clock.now += 119
        client.tick()
        #expect(!transport.links[0].stopped)
        connect(client)
        clock.now += 31
        client.tick()

        #expect(transport.links[0].stopped)
        #expect(recorder.connections.last == .failed("no frames for 30 seconds"))
    }

    @Test func reconnectRefusesAStreamThatIsNotRunning() {
        let client = makeClient(version: nil)
        client.start()

        #expect(!client.reconnect())
        #expect(transport.launches.isEmpty)
    }

    @Test func aRefusedSaveIsNotReportedAsAPageRefusalToo() {
        let client = presenter()
        let save = UUID(), page = UUID()
        recorder.saves = [save]

        transport.deliver(line(.linkRefused(PresentationLinkRefusal(reason: .tooLarge, click: save)), rev: 3))
        transport.deliver(line(.linkRefused(PresentationLinkRefusal(reason: .notFound, click: page)), rev: 4))

        #expect(recorder.refusedClicks == [page])
        #expect(recorder.linkRefusals == [.notFound])
        client.stop()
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

    private func presenter(kinds: [String] = ["status", PresentationHub.nameKind]) -> RemotePresentationClient {
        let client = makeClient()
        client.start()
        connect(client, mode: .presenter, kinds: kinds)
        transport.deliver(line(.presenterGranted, rev: 2))
        return client
    }
}
