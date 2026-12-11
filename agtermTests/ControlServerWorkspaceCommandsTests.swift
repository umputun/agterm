import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for `ControlServer`'s workspace commands, which resolve a target against the real
/// window library before touching the store.
@MainActor
final class ControlServerWorkspaceCommandsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var server: ControlServer!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-control-workspace-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            let actions = AppActions(library: library)
            server = ControlServer(
                library: library,
                actions: actions,
                settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                bundleURL: stateDir.appendingPathComponent("Installed.app", isDirectory: true),
                socketPath: stateDir.appendingPathComponent("control.sock").path
            )
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            server = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testSelectingAnEmptyWorkspaceReportsAndTargetsIt() throws {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        store.selectSession(session.id)
        let empty = store.addWorkspace(name: "empty", revealNewWorkspace: false)

        let response = server.selectWorkspace(empty.id.uuidString, window: nil)

        XCTAssertTrue(response.ok, response.error ?? "")
        XCTAssertEqual(response.result?.id, empty.id.uuidString)
        XCTAssertEqual(store.selectedSessionID, session.id, "an empty workspace has nothing to select")
        XCTAssertEqual(store.currentWorkspaceID, empty.id)
    }

    func testWorkspaceOnlyCommandsRefuseTheRootByIdPrefixAndActive() throws {
        let store = try XCTUnwrap(library.activeStore)
        store.addWorkspace(name: "second")
        let root = try XCTUnwrap(store.rootWorkspace)
        let top = try XCTUnwrap(store.addSession(toWorkspace: root.id, cwd: "/tmp"))
        store.selectSession(top.id)
        let refusal = "top-level sessions are not a workspace"

        for target in [root.id.uuidString, String(root.id.uuidString.prefix(8)), "active", "root"] {
            XCTAssertEqual(server.selectWorkspace(target, window: nil).error, refusal, target)
            XCTAssertEqual(server.renameWorkspace(target, window: nil, name: "x").error, refusal, target)
            XCTAssertEqual(server.deleteWorkspace(target, window: nil).error, refusal, target)
            XCTAssertEqual(server.moveWorkspace(target, window: nil, direction: .top).error, refusal, target)
            XCTAssertEqual(server.setWorkspaceExpansion(target, window: nil, expanded: false).error, refusal, target)
            XCTAssertEqual(server.setWorkspaceTint(target, window: nil, update: .set(.red, parts: nil)).error, refusal, target)
            XCTAssertEqual(server.detachWorkspace(target, window: nil).error, refusal, target)
        }
        XCTAssertEqual(store.workspaces.last?.id, root.id)
        XCTAssertEqual(store.rootWorkspace?.name, "")
    }
}
