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
