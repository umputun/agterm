import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsProgressTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession() throws -> Session {
        try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
    }

    private func node(_ session: Session) -> ControlSessionNode? {
        harness.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
    }

    @Test func aDaemonBackedPaneTakesTheWriteAndReadsItBack() throws {
        let session = try newSession()
        session.daemonBackedPanes = [session.paneIdentity]
        let write = ControlProgressWrite(report: .update(PaneProgress(state: .set, percent: 42)))

        let response = harness.actions.setSessionProgress(session.id.uuidString, window: nil, write: write)

        #expect(response.ok)
        #expect(response.result?.pane == "left")
        #expect(node(session)?.progress == [ControlPaneProgress(pane: "left", state: "set", percent: 42)])
    }

    @Test func aPaneWithoutADaemonIsRefused() throws {
        let session = try newSession()
        session.daemonBackedPanes = []
        let write = ControlProgressWrite(report: .update(PaneProgress(state: .set, percent: 42)))

        let response = harness.actions.setSessionProgress(session.id.uuidString, window: nil, write: write)

        #expect(response == ControlResponse(ok: false, error: "no running terminal in left"))
        #expect(node(session)?.progress == nil)
    }
}
