import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreAgentAskTests {
    final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var asks: [PresentationAsk] { frames.compactMap { if case .askRequest(let r) = $0.body { r } else { nil } } }
    }

    let hub = PresentationHub(staleTimeout: 30)

    private func session(headless: Bool) throws -> (AppStore, Session) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let host = AppStore(persistence: PersistenceStore(directory: dir), paneFinalizer: nil, headless: headless, askRegistry: AskRegistry())
        host.presentationHub = hub
        let session = try #require(host.addSession(toWorkspace: host.addWorkspace(name: "work").id, cwd: "/tmp"))
        if headless { session.daemonBackedPanes = [session.paneIdentity] }
        return (host, session)
    }

    private func ask() -> PendingAsk {
        let list = AskChoiceForm(choices: [ControlAskChoice(id: "0", label: "Mac"), ControlAskChoice(id: "1", label: "Linux")], other: "Other")
        var ask = PendingAsk(id: UUID().uuidString, title: "where?", buttons: [ControlAskButton(id: "send", label: "Send")],
                             form: .choices(list))
        ask.deadline = Date().addingTimeInterval(180)
        return ask
    }

    private func open(_ ask: PendingAsk, in session: Session, on host: AppStore, token: String? = nil) -> AgentAskOpening {
        host.openAgentAsk(ask, in: session, pane: session.paneIdentity, token: token, window: UUID())
    }

    @Test func aHeldQuestionsTokenKeepsTheNextStepOnTheList() throws {
        let (host, session) = try session(headless: false)
        let held = HeldQuestions()
        host.heldQuestions = held
        host.mayHoldQuestion = { _, _ in true }
        let first = ask()
        guard case .opened(let token) = open(first, in: session, on: host) else {
            Issue.record("first question was not held")
            return
        }
        #expect(held.answer(first.id, button: "send", text: nil, selected: ["0"]) == .accepted)

        let second = ask()
        #expect(open(second, in: session, on: host, token: token) != .notPresented)
        #expect(held.question(second.id) != nil)
    }

    enum PaneEnd: CaseIterable { case closeSplit, restartSplit, restartPrimary, promoteSplit, respawnPrimary }

    @Test(arguments: PaneEnd.allCases)
    func aPaneThatEndsHandsBackOnlyItsOwnQuestion(end: PaneEnd) throws {
        let (host, session) = try session(headless: false)
        let split = UUID()
        session.createSplitTerminal(id: split)
        session.hasSplit = true
        let held = HeldQuestions()
        host.heldQuestions = held
        host.mayHoldQuestion = { _, _ in true }
        let primary = session.paneIdentity
        let onPrimary = ask(), onSplit = ask()
        #expect(host.openAgentAsk(onPrimary, in: session, pane: primary, token: nil, window: UUID()) != .notPresented)
        #expect(host.openAgentAsk(onSplit, in: session, pane: split, token: nil, window: UUID()) != .notPresented)

        switch end {
        case .closeSplit: host.closeSplit(session.id)
        case .restartSplit: host.clearPaneOwnedState(session.id, pane: .right)
        case .restartPrimary: host.clearPaneOwnedState(session.id, pane: .left)
        case .promoteSplit: host.promoteSplit(session)
        case .respawnPrimary: host.respawnPrimaryPane(session, now: Date())
        }

        let splitEnded = [.closeSplit, .restartSplit, .respawnPrimary].contains(end)
        let primaryEnded = [.restartPrimary, .promoteSplit, .respawnPrimary].contains(end)
        #expect((held.question(onSplit.id) == nil) == splitEnded)
        #expect((held.question(onPrimary.id) == nil) == primaryEnded)
    }
}
