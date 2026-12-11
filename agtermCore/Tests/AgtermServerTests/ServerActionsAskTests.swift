import Foundation
import Testing
@testable import AgtermServerKit
@testable import agtermCore

@MainActor
struct ServerActionsAskTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession() throws -> Session {
        try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
    }

    private func ask(style: ControlAskStyle = .terminal) -> PendingAsk {
        PendingAsk(id: UUID().uuidString, title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")], style: style)
    }

    @Test func aWaitingAskEndsAtItsDeadline() async throws {
        let session = try newSession()
        var timed = ask()
        timed.deadline = Date().addingTimeInterval(0.1)
        let opened = harness.actions.openAsk(timed, target: session.id.uuidString, window: nil, placement: ControlAskPlacement(),
                                             follow: false)
        try #require(opened.ok)
        // read at resolution: the registry's retained results are process-wide, and parallel tests can evict this one
        var resolved: (reply: ControlResponse, owner: AskRegistry.Owner?)?
        let earlier = session.onRemoteAskEnded
        session.onRemoteAskEnded = { [harness] id in
            resolved = (harness.actions.askResult(id, window: nil), harness.store.askRegistry.owner(for: id))
            earlier?(id)
        }
        let node = harness.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
        #expect(node?.interactions?.first?.deadline == timed.deadline?.timeIntervalSince1970)

        let ended = await eventually { resolved != nil }
        #expect(ended, "pending \(String(describing: session.askPending?.id))")
        #expect(resolved?.reply.result?.ask?.result == .cancelled, "\(String(describing: resolved))")
        #expect(session.askPending == nil)
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<100 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }
}
