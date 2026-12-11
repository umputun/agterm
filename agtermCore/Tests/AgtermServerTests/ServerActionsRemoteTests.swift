import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsRemoteTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession() throws -> Session {
        try harness.session(harness.actions.createSession(ControlSessionCreateOptions(
            window: nil, cwd: nil, workspace: nil, workspaceName: nil, createWorkspace: nil, command: nil, wait: nil,
            name: nil, after: nil, before: nil, noSelect: false)))
    }

    private func running(_ identities: [UUID]) {
        harness.runner.records = identities.map { ZmxSessionRecord(name: ZmxSupport.daemonName(for: $0), clients: 0, leaderPID: 100) }
    }

    @Test func theTreeListsRunningPanesWithTheServersOwnZmx() async throws {
        let session = try newSession()
        _ = harness.actions.splitSession(session.id.uuidString, window: nil, mode: "on")
        let split = try #require(session.splitPaneIdentity)
        running([session.paneIdentity, split])

        let tree = try #require(await harness.actions.remoteTree(host: nil).result?.remote)

        #expect(tree.endpoint == ControlZmxEndpoint(executable: harness.panes.configuration.zmxPath,
                                                    socketDirectory: harness.panes.configuration.zmxSocketDirectory))
        #expect(tree.headless == true)
        let listed = try #require(tree.sessions.first { $0.id == session.id.uuidString })
        #expect(listed.windowID == harness.catalog.id.uuidString)
        #expect(Dictionary(uniqueKeysWithValues: listed.panes.map { ($0.pane, $0.daemon) })
            == ["left": ZmxSupport.daemonName(for: session.paneIdentity), "right": ZmxSupport.daemonName(for: split)])
    }
}
