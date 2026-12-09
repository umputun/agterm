import Foundation
import Testing
@testable import AgtermServerKit
@testable import agtermCore

@MainActor
struct ServerActionsHeldQuestionsTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession() throws -> Session {
        try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
    }

    private func attached(_ session: Session, clients: Int) {
        let records = [ZmxSessionRecord(name: ZmxSupport.daemonName(for: session.paneIdentity), clients: clients, leaderPID: 100)]
        harness.runner.records = records
        harness.panes.listing = (records, Date())
    }

    private func openAgent(_ session: Session) -> (response: ControlResponse, id: String) {
        let id = UUID().uuidString
        let ask = PendingAsk(id: id, title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
        let response = harness.actions.openAgentAsk(ask, target: session.id.uuidString, window: nil,
                                                    placement: ControlAskPlacement(paneID: session.paneIdentity.uuidString),
                                                    token: nil)
        return (response, id)
    }

    @Test(arguments: [(true, 0, true, true), (true, 1, true, false), (false, 0, true, false), (true, 0, false, false)])
    func aPaneIsHeldOnlyWithAPairedPhoneAndNoTerminalAttached(paired: Bool, clients: Int, listed: Bool, holds: Bool) throws {
        let session = try newSession()
        harness.actions.phonePaired = { paired }
        attached(session, clients: clients)
        if !listed { harness.panes.listing = nil }

        #expect(harness.actions.mayHoldQuestion(pane: session.paneIdentity) == holds)
    }

    @Test func noPaneIsHeldWhileAnAttachedMacIsInUseAndTheSweepHandsOneBack() async throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 0)
        let hub = try #require(harness.store.presentationHub)
        let mac = MacSink()
        let hello = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror)
        let viewer = try hub.subscribe(session: session.id, hello: hello, sink: mac) { PresentationSnapshot(status: nil, hud: nil) }
        let (opened, id) = openAgent(session)
        #expect(opened.ok)

        hub.receive(PresentationFrame(gen: mac.gen, rev: 0, body: .viewReport(PresentationViewReport(panes: [], inUse: true))), from: viewer)
        #expect(!harness.actions.mayHoldQuestion(pane: session.paneIdentity))
        await harness.actions.sweepHeldQuestions()
        #expect(harness.actions.heldQuestions?.result(id)?.result.result == .cancelled)
    }

    @Test func admissionReadsTheObserversListingWithoutListingTheDaemons() throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 0)
        let before = harness.runner.listCalls

        #expect(harness.actions.mayHoldQuestion(pane: session.paneIdentity))
        #expect(harness.runner.listCalls == before)
    }

    @Test func aListingOlderThanItsLifeHoldsNothing() throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 0)
        harness.panes.listing?.at = Date().addingTimeInterval(-ServerActions.listingLife - 1)

        #expect(!harness.actions.mayHoldQuestion(pane: session.paneIdentity))
    }

    @Test func aPaneTheDaemonListDoesNotNameIsNotHeld() throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        harness.runner.records = []
        harness.panes.listing = ([], Date())

        #expect(!harness.actions.mayHoldQuestion(pane: session.paneIdentity))
    }

    @Test func anAgentAskOnAPaneNobodyWatchesIsHeldForTheList() throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 0)

        let (response, id) = openAgent(session)

        #expect(response.ok)
        #expect(response.result?.token != nil)
        #expect(harness.actions.heldQuestions?.catalogQuestion(forSession: session.id)?.ask.id == id)
        #expect(session.askPending == nil)
    }

    @Test func anAgentAskOnAnAttachedPaneIsNotHeld() throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 1)

        #expect(openAgent(session).response == ControlResponse(ok: false, error: "not presented"))
        #expect(harness.actions.heldQuestions?.held.isEmpty == true)
    }

    @Test func aTerminalAttachingWhileHeldHandsTheQuestionBackOnTheNextSweep() async throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 0)
        let (_, id) = openAgent(session)
        await harness.actions.sweepHeldQuestions()
        #expect(harness.actions.heldQuestions?.question(id) != nil)

        attached(session, clients: 1)
        await harness.actions.sweepHeldQuestions()

        #expect(harness.actions.heldQuestions?.question(id) == nil)
        #expect(harness.actions.askResult(id, window: nil).result?.ask?.result == .cancelled)
    }

    @Test func theSweepRunsOnlyWhileAQuestionIsHeld() async throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 0)
        #expect(harness.actions.heldSweep == nil)

        let first = openAgent(session).id
        let firstSweep = try #require(harness.actions.heldSweep)
        #expect(harness.actions.cancelAsk(first, window: nil).ok)
        await firstSweep.value
        #expect(harness.actions.heldSweep == nil)

        attached(session, clients: 0)
        let (secondResponse, second) = openAgent(session)
        #expect(secondResponse.ok)
        let secondSweep = try #require(harness.actions.heldSweep)
        attached(session, clients: 1)

        await secondSweep.value
        #expect(harness.actions.heldSweep == nil)
        #expect(harness.actions.heldQuestions?.question(second) == nil)
    }

    @Test func removingThePairedPhoneHandsTheQuestionBack() async throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 0)
        let (_, id) = openAgent(session)

        harness.actions.phonePaired = { false }
        await harness.actions.sweepHeldQuestions()

        #expect(harness.actions.heldQuestions?.question(id) == nil)
    }

    @Test func theHooksPollReadsAHeldQuestionAsPendingAndItsCancelEndsIt() throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 0)
        let (_, id) = openAgent(session)

        #expect(harness.actions.askResult(id, window: nil).result?.ask?.result == .pending)
        #expect(harness.actions.cancelAsk(id, window: nil).ok)

        #expect(harness.actions.heldQuestions?.question(id) == nil)
        #expect(harness.actions.askResult(id, window: nil).result?.ask?.result == .cancelled)
    }

    @Test func anUnreadableListingAtTheSweepHandsTheQuestionBack() async throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 0)
        let (_, id) = openAgent(session)

        harness.runner.listFails = true
        await harness.actions.sweepHeldQuestions()

        #expect(harness.actions.heldQuestions?.question(id) == nil)
    }

    actor Relay {
        var alerts: [PhonePush.Alert] = []

        func take(_ alert: PhonePush.Alert) -> PhonePush.Answer {
            alerts.append(alert)
            return .sent
        }
    }

    @MainActor
    final class Settled {
        var count = 0
    }

    @Test(arguments: [(0, false, 1), (1, false, 1), (1, true, 0)])
    func theQuestionHooksSequenceAlertsAPaneNoMacShowsOnce(clients: Int, viewed: Bool, alerts: Int) async throws {
        let scratch = try ServerScratch()
        let blob = try PhoneKey.parse(PhoneKeyFixture.p256).blob
        let phones = AuthorizedPhones(file: URL(fileURLWithPath: scratch.root + "/authorized_keys"))
        let phone = AuthorizedPhone(id: UUID(), paired: "2026-12-05", name: "Pocket")
        try (AuthorizedPhones.entryLine(phone, blob: blob) + Data("\n".utf8)).write(to: phones.file)
        let book = PhonePushBook(stateDirectory: scratch.state)
        try book.set("reg_1", for: try PhoneKey.parse(PhoneKeyFixture.p256), phones: phones)
        let relay = Relay()
        let push = PhonePush(book: book, phones: phones, hostName: "linux-box", send: { await relay.take($0) })
        let settled = Settled()
        push.settled = { settled.count += 1 }
        let harness = try ServerHarness(phonePush: push)
        let session = try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
        harness.actions.phonePaired = { true }
        let records = [ZmxSessionRecord(name: ZmxSupport.daemonName(for: session.paneIdentity), clients: clients, leaderPID: 100)]
        harness.runner.records = records
        harness.panes.listing = (records, Date())
        let hub = try #require(harness.store.presentationHub)
        let mac = MacSink()
        let hello = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror)
        let viewer = try hub.subscribe(session: session.id, hello: hello, sink: mac) { PresentationSnapshot(status: nil, hud: nil) }
        if viewed {
            let report = PresentationViewReport(panes: [session.paneIdentity])
            hub.receive(PresentationFrame(gen: mac.gen, rev: 0, body: .viewReport(report)), from: viewer)
        }

        let ask = PendingAsk(id: UUID().uuidString, title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
        _ = harness.actions.openAgentAsk(ask, target: session.id.uuidString, window: nil,
                                         placement: ControlAskPlacement(paneID: session.paneIdentity.uuidString), token: nil)
        let status = await harness.actions.serve(ControlRequest(cmd: .sessionStatus, target: session.id.uuidString,
                                                                args: ControlArgs(status: "blocked")))
        #expect(status.ok)
        var attempts = 0
        while settled.count < 1, attempts < 6000 {
            attempts += 1
            try await Task.sleep(for: .milliseconds(5))
        }

        #expect(settled.count == 1)
        let sent = await relay.alerts
        #expect(sent.count == alerts)
        #expect(sent.allSatisfy { $0.window == harness.catalog.id.uuidString.lowercased() && $0.hostName == "linux-box" })
        #expect(sent.allSatisfy { $0.question == (clients == 0 ? ask.id : nil) })
    }

    @Test func thePushWaitsWhileAnAttachedMacIsInUse() throws {
        let scratch = try ServerScratch()
        let phones = AuthorizedPhones(file: URL(fileURLWithPath: scratch.root + "/authorized_keys"))
        let push = PhonePush(book: PhonePushBook(stateDirectory: scratch.state), phones: phones, hostName: "linux-box",
                             send: { _ in .sent })
        let harness = try ServerHarness(phonePush: push)
        let session = try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
        let hub = try #require(harness.store.presentationHub)
        let mac = MacSink()
        let hello = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror)
        let viewer = try hub.subscribe(session: session.id, hello: hello, sink: mac) { PresentationSnapshot(status: nil, hud: nil) }
        #expect(push.away())

        hub.receive(PresentationFrame(gen: mac.gen, rev: 0, body: .viewReport(PresentationViewReport(panes: [], inUse: true))), from: viewer)
        #expect(!push.away())
        hub.receive(PresentationFrame(gen: mac.gen, rev: 1, body: .viewReport(PresentationViewReport(panes: [], inUse: false))), from: viewer)
        #expect(push.away())
    }

    @Test func aMacViewerLearnsTheHeldPaneAndItsHandBackReturnsTheQuestion() throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        attached(session, clients: 0)
        let hub = try #require(harness.store.presentationHub)
        let mac = MacSink()
        let hello = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror)
        let viewer = try hub.subscribe(session: session.id, hello: hello, sink: mac) { PresentationSnapshot(status: nil, hud: nil) }

        let (_, id) = openAgent(session)
        #expect(mac.bodies.last == .heldPanes(PresentationHeldPanes([session.paneIdentity])))
        let handBack = PresentationHandBack(pane: session.paneIdentity)
        hub.receive(PresentationFrame(gen: mac.gen, rev: 0, body: .handBack(handBack)), from: viewer)

        #expect(harness.actions.heldQuestions?.question(id) == nil)
        #expect(harness.actions.askResult(id, window: nil).result?.ask?.result == .cancelled)
        #expect(mac.bodies.last == .heldPanes(PresentationHeldPanes([])))
    }

    private final class MacSink: PresentationSink {
        var gen = 0
        var bodies: [PresentationFrame.Body] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            if gen == 0 { gen = frame.gen }
            bodies.append(frame.body)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}
    }
}

enum PhoneKeyFixture {
    static let p256 = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI= agterm-phone"
}
