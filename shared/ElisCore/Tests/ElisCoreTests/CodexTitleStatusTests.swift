import Foundation
import Testing
@testable import ElisCore

@MainActor
struct CodexTitleStatusTests {
    private let spinner = "\u{280B} Create x.txt file | work"
    private let otherFrame = "\u{2819} Create x.txt file | work"

    @Test(arguments: [
        ("\u{280B} work", CodexTitleState.working),
        ("[ ! ] Action Required | Create x.txt file | work", .blocked),
        ("[ . ] Action Required | Create x.txt file | work", .blocked),
        ("Create x.txt file | work", .ready),
        ("\u{2733} Claude Code", .ready),
        ("", .ready),
    ])
    func titleState(title: String, state: CodexTitleState) {
        #expect(CodexTitleState(title: title) == state)
    }

    private func codexSession(pane: StatusPane = .left) throws -> (AppStore, Session) {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/repo"))
        if pane == .right { store.toggleSplit(session.id) }
        store.applyAgentSamples([AgentPaneSample(pane: pane, agent: .codex, claudeSessionJSON: nil)], focused: pane,
                                forSession: session.id)
        return (store, session)
    }

    private func submit(_ store: AppStore, _ session: Session, pane: StatusPane = .left) {
        store.clearStatus(by: .submit, pane: pane, reset: .firstKey, forSession: session.id)
    }

    @Test func aTurnReportsActiveBlockedThenCompleted() throws {
        let (store, session) = try codexSession()
        submit(store, session)

        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)
        #expect(session.agentIndicator == AgentIndicator(status: .active, blink: true, statusPane: .left))
        store.applyTerminalTitle("[ ! ] Action Required | Create x.txt file | work", pane: .left, forSession: session.id)
        #expect(session.agentIndicator.status == .blocked)
        store.applyTerminalTitle("Create x.txt file | work", pane: .left, forSession: session.id)
        #expect(session.agentIndicator == AgentIndicator(status: .completed, autoReset: true, statusPane: .left))
    }

    @Test func spinnerFramesWriteOnce() throws {
        let (store, session) = try codexSession()
        submit(store, session)
        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)
        let stamp = session.statusChangedAt

        store.applyTerminalTitle(otherFrame, pane: .left, forSession: session.id)

        #expect(session.statusChangedAt == stamp)
    }

    @Test func bootingBeforeTheFirstPromptReportsNothing() throws {
        let (store, session) = try codexSession()

        store.applyTerminalTitle("\u{280B} work", pane: .left, forSession: session.id)
        store.applyTerminalTitle("work", pane: .left, forSession: session.id)

        #expect(session.agentIndicator.status == .idle)
    }

    @Test func aPaneWithoutCodexIgnoresItsTitle() throws {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/repo"))
        submit(store, session)

        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)

        #expect(session.agentIndicator.status == .idle)
    }

    @Test func aHookWriteHandsThePaneToTheHooks() throws {
        let (store, session) = try codexSession()
        submit(store, session)
        store.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: session.id)

        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)
        store.applyTerminalTitle("Create x.txt file | work", pane: .left, forSession: session.id)

        #expect(session.agentIndicator.status == .blocked)
    }

    @Test func codexLeavingMidTurnEndsItsStatus() throws {
        let (store, session) = try codexSession()
        submit(store, session)
        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)

        store.applyAgentSamples([AgentPaneSample(pane: .left, agent: nil, claudeSessionJSON: nil)], focused: .left,
                                forSession: session.id)
        store.applyTerminalTitle("~/repo", pane: .left, forSession: session.id)

        #expect(session.agentIndicator.status == .idle)
    }

    @Test func codexLeavingAfterItsTurnKeepsCompleted() throws {
        let (store, session) = try codexSession()
        submit(store, session)
        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)
        store.applyTerminalTitle("work", pane: .left, forSession: session.id)

        store.applyAgentSamples([AgentPaneSample(pane: .left, agent: nil, claudeSessionJSON: nil)], focused: .left,
                                forSession: session.id)

        #expect(session.agentIndicator.status == .completed)
    }

    @Test func theSplitPaneReportsAsRight() throws {
        let (store, session) = try codexSession(pane: .right)
        submit(store, session, pane: .right)

        store.applyTerminalTitle(spinner, pane: .right, forSession: session.id)
        store.applyTerminalTitle(spinner, pane: .left, forSession: session.id)

        #expect(session.agentIndicator == AgentIndicator(status: .active, blink: true, statusPane: .right))
    }
}
