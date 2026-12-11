import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerRemoteSessionNewTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private let created = "0E2B7C1A-5D4F-4E3B-9A61-7C2D8F0B1A23"
    private let build = ControlWindowNode(id: "6F1C0D2E-0000-4000-8000-000000000001", name: "build", open: true, active: true)
    private let notes = ControlWindowNode(id: "9A2B3C4D-0000-4000-8000-000000000002", name: "notes", open: true, active: false)

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-remote-session-new-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
    }

    override func tearDown() async throws {
        settings = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        stateDir = nil
        try await super.tearDown()
    }

    func testTheCreateAsksTheOriginToHoldItsCommandAndAnOlderCliCreatesWithoutIt() async throws {
        let refused = RemoteCommandResult(status: 64, stdout: "", stderr: "Error: Unknown option '--attach-pending'")
        let runner = ScriptedRunner([server(), refused, reply(id: created), tree(session(created))])

        let reply = await makeServer(runner).newRemoteSession(RemoteSessionCreate(host: "srv", command: "codex"))

        XCTAssertTrue(reply.ok, reply.error ?? "")
        let sent = creates(runner)
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(sent[0].contains("--attach-pending"), sent[0])
        XCTAssertFalse(sent[1].contains("--attach-pending"), sent[1])
        XCTAssertTrue(sent[1].contains("--command=codex"), sent[1])
    }

    func testAnUnknownOutcomeIsReportedAndNeverResent() async throws {
        let runner = ScriptedRunner([server(), RemoteCommandResult(status: -1, stdout: "", stderr: "the remote did not answer in time")])
        let server = makeServer(runner)

        let reply = await server.newRemoteSession(RemoteSessionCreate(host: "srv"))

        XCTAssertEqual(reply.error, "srv gave no answer (the remote did not answer in time); whether the session was created there is unknown")
        XCTAssertEqual(runner.invocations.count, 2)
    }

    private func makeServer(_ runner: ScriptedRunner) -> ControlServer {
        let server = ControlServer(library: library, actions: AppActions(library: library), settingsModel: settings,
                                   identity: AppIdentity(version: "9.9.9", commit: "testsha"), remoteRunner: runner,
                                   socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
        server.remoteCompanionPause = {}
        return server
    }

    private func creates(_ runner: ScriptedRunner) -> [String] {
        runner.invocations.compactMap(\.last)
            .map { $0.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\\", with: "") }
            .filter { $0.contains("agtermctl session new") }
    }

    private func result(_ result: ControlResult) -> RemoteCommandResult {
        let json = (try? JSONEncoder().encode(ControlResponse(ok: true, result: result))) ?? Data()
        return RemoteCommandResult(status: 0, stdout: String(decoding: json, as: UTF8.self), stderr: "")
    }

    private func server() -> RemoteCommandResult {
        var version = ControlResult()
        version.headless = true
        return result(version)
    }

    private func windows(_ nodes: [ControlWindowNode]) -> RemoteCommandResult {
        var listing = ControlResult()
        listing.windows = nodes
        return result(listing)
    }

    private func reply(id: String) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"id":"\#(id)"}}"#, stderr: "")
    }

    private func session(_ id: String) -> String {
        #"{"id":"\#(id)","name":"c","windowID":"w1","windowName":"main","workspaceID":"ws1","workspaceName":"dev","#
            + #""cwd":"/repo","panes":[{"pane":"left","daemon":"agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa3"}]}"#
    }

    private func tree(_ sessions: String) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"remote":{"#
            + #""endpoint":{"executable":"/Applications/agterm.app/zmx","socketDirectory":"/tmp/agterm-zmx-abc"},"#
            + #""sessions":[\#(sessions)]}}}"#, stderr: "")
    }
}
