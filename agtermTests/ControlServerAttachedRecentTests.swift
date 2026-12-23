import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerAttachedRecentTests: XCTestCase {
    private static let endpoint = ControlZmxEndpoint(executable: "/Applications/agterm.app/zmx", socketDirectory: "/tmp/agterm-zmx-abc")
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private var servers: [ControlServer] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-attached-recent-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
    }

    override func tearDown() async throws {
        for server in servers { server.stopRemotePresentations() }
        servers = []
        library.finalizeAllPendingCloses()
        settings = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        stateDir = nil
        try await super.tearDown()
    }

    func testAnUnreachableOriginKeepsTheEntryAndAddsNoRow() async throws {
        let runner = ScriptedRunner([ok(ControlResult(closed: ["origin-1"])),
                                     RemoteCommandResult(status: 255, stdout: "", stderr: "no route to host")])
        let (server, store) = try makeServer(runner)
        try await terminate(try attachedRow(in: store), server)
        let entry = try XCTUnwrap(library.remoteRecentClosedItems.first)
        let rows = store.workspaces.flatMap(\.sessions).count

        let reply = await server.reopenAttached(entry.id, window: nil)

        XCTAssertFalse(reply.ok)
        XCTAssertEqual(library.remoteRecentClosedItems.map(\.id), [entry.id])
        XCTAssertEqual(store.workspaces.flatMap(\.sessions).count, rows)
    }

    func testAReopenAsksTheOriginToStartEveryPane() async throws {
        let open = ControlRecentOpen(item: ControlRecentItem(id: "r1", kind: "session", title: "c", subtitle: nil, closedAt: 0,
                                                             workspaceID: "ws1", sessionIDs: ["origin-1"]),
                                     window: "w1", complete: true)
        let listed = tree(sessions: session("origin-1"))
        let runner = ScriptedRunner([ok(ControlResult(closed: ["origin-1"], recentID: "r1")), tree(sessions: ""),
                                     ok(ControlResult(recentOpen: open)), listed, listed])
        let (server, store) = try makeServer(runner)
        try await terminate(try attachedRow(in: store), server)
        let entry = try XCTUnwrap(library.remoteRecentClosedItems.first)

        let reply = await server.reopenAttached(entry.id, window: nil)

        XCTAssertTrue(reply.ok, reply.error ?? "")
        XCTAssertTrue(line(runner, 2).contains("recent open --attach-pending"), line(runner, 2))
    }

    func testAnUndoableTerminateIsUndoneOnItsOriginAndItsRowAttachedAgainInItsWindow() async throws {
        let listed = tree(sessions: session("origin-1"))
        let runner = ScriptedRunner([ok(ControlResult(undoable: true, closed: ["origin-1"], undoID: "u1")),
                                     ok(ControlResult(id: "u1")), listed, listed])
        let (server, store) = try makeServer(runner)
        try await terminate(try attachedRow(in: store), server, undoable: true)
        let window = try XCTUnwrap(library.windowID(for: store))
        library.frontmostWindowID = library.newWindow().id
        let undo = try XCTUnwrap(library.takeAttachedUndo(window: window))
        XCTAssertEqual(undo.undoID, "u1")
        XCTAssertEqual(undo.sessions, ["origin-1"])

        let reply = await server.undoOriginClose(undo, window: window.uuidString)

        XCTAssertTrue(reply.ok, reply.error ?? "")
        XCTAssertTrue(line(runner, 1).contains("session undo --target u1"), line(runner, 1))
        XCTAssertNotNil(shownRow("origin-1", in: store))
        XCTAssertNil(library.attachedUndos[window])
        XCTAssertTrue(library.remoteRecentClosedItems.isEmpty)
    }

    private func makeServer(_ runner: ScriptedRunner) throws -> (ControlServer, AppStore) {
        let server = ControlServer(library: library, actions: AppActions(library: library), settingsModel: settings,
                                   identity: AppIdentity(version: "9.9.9", commit: "testsha"), remoteRunner: runner,
                                   socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
        server.remoteCompanionPause = {}
        server.remoteTransport = StreamTransport()
        servers.append(server)
        return (server, try XCTUnwrap(library.activeStore))
    }

    private func attachedRow(in store: AppStore, workspace: UUID? = nil, origin: String = "origin-1") throws -> Session {
        let workspace = try XCTUnwrap(workspace ?? store.currentWorkspaceID)
        let row = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(), remoteHost: "buildbox"))
        store.bindRemote(RemoteBinding(remoteSessionID: origin, daemonsByLocalPane: [row.paneIdentity: ZmxSupport.daemonName(for: UUID())],
                                       presentationVersion: 1,
                                       origin: RemoteBinding.Origin(host: "buildbox", endpoint: Self.endpoint, sessionName: "c")),
                         forSession: row.id)
        return row
    }

    private func terminate(_ row: Session, _ server: ControlServer, undoable: Bool = false) async throws {
        let request = ControlRequest(cmd: .sessionTerminate, target: row.id.uuidString, args: ControlArgs(undoable: undoable ? true : nil))
        let reply = await server.runRemoteRoute(try XCTUnwrap(server.attachedRoute(request)))
        XCTAssertTrue(reply.ok, reply.error ?? "")
    }

    private func shownRow(_ session: String, in store: AppStore) -> Session? {
        store.workspaces.flatMap(\.sessions).first { AttachedOrigin($0)?.session == session }
    }

    private func line(_ runner: ScriptedRunner, _ index: Int) -> String {
        guard runner.invocations.indices.contains(index) else { return "" }
        return (runner.invocations[index].last ?? "").replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\\", with: "")
    }

    private func ok(_ result: ControlResult = ControlResult()) -> RemoteCommandResult {
        let data = (try? JSONEncoder().encode(ControlResponse(ok: true, result: result))) ?? Data()
        return RemoteCommandResult(status: 0, stdout: String(decoding: data, as: UTF8.self), stderr: "")
    }

    private func session(_ id: String) -> String {
        #"{"id":"\#(id)","name":"c","windowID":"w1","windowName":"main","workspaceID":"ws1","workspaceName":"work","#
            + #""cwd":"/repo","panes":[{"pane":"left","daemon":"agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa3"}]}"#
    }

    private func tree(sessions: String) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"remote":{"#
            + #""endpoint":{"executable":"/Applications/agterm.app/zmx","socketDirectory":"/tmp/agterm-zmx-abc"},"#
            + #""sessions":[\#(sessions)]}}}"#, stderr: "")
    }
}
