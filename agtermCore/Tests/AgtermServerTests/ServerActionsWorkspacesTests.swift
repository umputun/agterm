import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsWorkspacesTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    @Test func deletingAWorkspaceEndsItsSessionsDaemons() throws {
        let workspace = try #require(harness.actions.createWorkspace(window: nil, name: "doomed", collapsed: false).result?.id)
        let reply = harness.actions.createSession(ControlSessionCreateOptions(window: nil, cwd: nil, workspace: workspace,
                                                                              workspaceName: nil, createWorkspace: nil, command: nil,
                                                                              wait: nil, name: nil, after: nil, before: nil,
                                                                              noSelect: false))
        let session = try harness.session(reply)

        #expect(harness.actions.deleteWorkspace(workspace, window: nil).ok)

        #expect(harness.runner.kills == [ZmxSupport.daemonName(for: session.paneIdentity)])
    }

    private func rootTargets() throws -> [String] {
        let root = try #require(harness.store.rootWorkspace)
        let session = try #require(harness.store.addSession(toWorkspace: root.id, cwd: "/top"))
        _ = harness.store.selectSession(session.id)
        return [root.id.uuidString, String(root.id.uuidString.prefix(8)), "active", "root"]
    }

    @Test func workspaceOnlyCommandsRefuseTheRootByIdPrefixAndActive() throws {
        let refusal = ControlResponse(ok: false, error: "top-level sessions are not a workspace")
        _ = harness.actions.createWorkspace(window: nil, name: "second", collapsed: false)
        for target in try rootTargets() {
            #expect(harness.actions.renameWorkspace(target, window: nil, name: "x") == refusal, "\(target)")
            #expect(harness.actions.deleteWorkspace(target, window: nil) == refusal, "\(target)")
            #expect(harness.actions.moveWorkspace(target, window: nil, direction: .top) == refusal, "\(target)")
            #expect(harness.actions.setWorkspaceTint(target, window: nil, update: .set(.red, parts: nil)) == refusal, "\(target)")
        }
        #expect(harness.store.rootWorkspace?.name.isEmpty == true)
        #expect(harness.store.workspaces.last?.isRoot == true)
    }
}
