import Foundation
import Testing
@testable import agtermCore

@MainActor
struct SessionRestartTests {
    @Test(arguments: [StatusPane.left, .right])
    func clearPaneOwnedStateDropsOnlyThatPanesStatusAskAndOverlay(pane: StatusPane) throws {
        let (store, session) = try splitSession()
        store.openPaneOverlay(session.id, pane: .left, command: "revdiff")
        store.openPaneOverlay(session.id, pane: .right, command: "htop")
        let owned: OverlayPane = pane == .left ? .left : .right
        let identity = pane == .left ? session.paneIdentity : session.splitPaneIdentity
        #expect(session.openAsk(makeAsk(), paneIdentity: identity))
        store.setAgentIndicator(AgentIndicator(status: .blocked, statusPane: pane), forSession: session.id)
        let (left, right) = (session.paneIdentity, session.splitPaneIdentity)

        session.splitCwd = "/a"
        #expect(session.recordForegroundSample(["make", "deploy"], pane: pane))
        store.save()

        store.clearPaneOwnedState(session.id, pane: pane)

        let saved = store.persistence.load().workspaces[0].sessions[0]
        #expect((pane == .left ? saved.foregroundCommand : saved.splitForegroundCommand) == nil)
        #expect(session.agentIndicator.status == .idle)
        #expect(session.askPending == nil)
        #expect(session.paneOverlay(owned) == nil)
        #expect(session.paneOverlay(owned == .left ? .right : .left) != nil)
        #expect(session.paneIdentity == left)
        #expect(session.splitPaneIdentity == right)
        #expect(session.hasSplit)
    }

    private func splitSession() throws -> (AppStore, Session) {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/a"))
        session.surface = SpySurface()
        store.toggleSplit(session.id)
        session.splitSurface = SpySurface()
        return (store, session)
    }

    private func makeAsk() -> PendingAsk {
        PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
    }
}
