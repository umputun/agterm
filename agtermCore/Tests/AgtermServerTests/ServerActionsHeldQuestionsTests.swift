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
        harness.runner.records = [ZmxSessionRecord(name: ZmxSupport.daemonName(for: session.paneIdentity), clients: clients,
                                                   leaderPID: 100)]
    }

    private func openAgent(_ session: Session) -> (response: ControlResponse, id: String) {
        let id = UUID().uuidString
        let ask = PendingAsk(id: id, title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
        let response = harness.actions.openAgentAsk(ask, target: session.id.uuidString, window: nil,
                                                    placement: ControlAskPlacement(paneID: session.paneIdentity.uuidString),
                                                    token: nil)
        return (response, id)
    }

    @Test(arguments: [(true, 0, false, true), (true, 1, false, false), (false, 0, false, false), (true, 0, true, false)])
    func aPaneIsHeldOnlyWithAPairedPhoneAndNoTerminalAttached(paired: Bool, clients: Int, listFails: Bool, holds: Bool) throws {
        let session = try newSession()
        harness.actions.phonePaired = { paired }
        attached(session, clients: clients)
        harness.runner.listFails = listFails

        #expect(harness.actions.mayHoldQuestion(pane: session.paneIdentity) == holds)
    }

    @Test func aPaneTheDaemonListDoesNotNameIsNotHeld() throws {
        let session = try newSession()
        harness.actions.phonePaired = { true }
        harness.runner.records = []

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
}
