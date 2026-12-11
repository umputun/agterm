import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerRemoteGroupTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private let pageID = "5A1E7C2B-3D4F-4E5A-8B6C-7D8E9F0A1B2C"

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-remote-group-tests-\(UUID().uuidString)", isDirectory: true)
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

    func testAGroupArrivesUnderItsParentInTheOriginsOrderWithOnlyTheParentSelected() async throws {
        let listing = tree([parent(members: ["c1", "pg", "c2"]), terminal("c1", parent: "P"), terminal("c2", parent: "P"),
                            page("pg")])
        let runner = ScriptedRunner([listing, pageAttach()])
        let (server, store) = makeServer(runner)

        let reply = await server.attachRemoteGroup(host: "buildbox", session: "P", window: nil)

        XCTAssertTrue(reply.ok, reply.error ?? "")
        let row = try XCTUnwrap(reply.result?.id.flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(store.companions(of: row).map { $0.remotePresentation?.binding.remoteSessionID }, ["c1", "pg", "c2"])
        XCTAssertEqual(store.selectedSessionID, row)
        XCTAssertEqual(reply.result?.remoteGroup?.membershipKnown, true)
        XCTAssertEqual(reply.result?.remoteGroup?.companions.map(\.origin), ["c1", "pg", "c2"])
        XCTAssertEqual(reply.result?.remoteGroup?.companions.compactMap(\.id).count, 3)
        XCTAssertEqual(runner.invocations.count, 2)
        XCTAssertEqual(runner.invocations.filter { $0.last?.contains("zmx tree") == true }.count, 1,
                       "the whole group comes from one discovery read")
        XCTAssertTrue(try XCTUnwrap(runner.invocations.last?.last).contains("page-attach"))
    }

    func testAParentClosedDuringAPageWaitStopsTheGroupWithAMemberAfterIt() async throws {
        let runner = ScriptedRunner([tree([parent(members: ["pg", "c1"]), page("pg"), terminal("c1", parent: "P")]), pageAttach()])
        let (server, store) = makeServer(runner)
        runner.beforeCall = { index in
            guard index == 1 else { return }
            await MainActor.run { if let row = Self.attachedParent(in: store) { store.closeSession(row.id) } }
        }

        let reply = await server.attachRemoteGroup(host: "buildbox", session: "P", window: nil)

        let row = try XCTUnwrap(reply.result?.id)
        XCTAssertFalse(reply.ok)
        XCTAssertEqual(reply.error, "parent row \(row) was closed; not attached: report, c1-name")
        XCTAssertTrue(store.workspaces.flatMap(\.sessions).filter { $0.remoteHost != nil }.isEmpty, "no orphan rows")
    }

    private static func attachedParent(in store: AppStore) -> Session? {
        store.workspaces.flatMap(\.sessions).first { $0.remoteHost == "buildbox" && $0.parentID == nil }
    }

    private func makeServer(_ runner: ScriptedRunner) -> (ControlServer, AppStore) {
        let actions = AppActions(library: library)
        let server = ControlServer(library: library, actions: actions, settingsModel: settings,
                                   identity: AppIdentity(version: "9.9.9", commit: "testsha"), remoteRunner: runner,
                                   socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
        server.pageLauncher = FakePageLauncher()
        server.remoteTransport = StreamTransport()
        return (server, library.activeStore!) // swiftlint:disable:this force_unwrapping
    }

    private let daemon = "agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa3"

    private func parent(members: [String]?) -> String {
        let list = members.map { ids in
            #","companions":["# + ids.map { #"{"id":"\#($0)","name":"\#(name(of: $0))"}"# }.joined(separator: ",") + "]"
        } ?? ""
        return #"{"id":"P","name":"build","windowID":"w1","windowName":"main","workspaceID":"ws1","workspaceName":"work","#
            + #""cwd":"/repo","panes":[{"pane":"left","daemon":"\#(daemon)"}]\#(list)}"#
    }

    private func terminal(_ id: String, parent: String) -> String {
        #"{"id":"\#(id)","name":"\#(name(of: id))","windowID":"w1","windowName":"main","workspaceID":"ws1","#
            + #""workspaceName":"work","cwd":"/repo","parent":"\#(parent)","panes":[{"pane":"left","daemon":"\#(daemon)"}]}"#
    }

    private func page(_ id: String, parent: String = "P") -> String {
        #"{"id":"\#(id)","name":"report","windowID":"w1","windowName":"main","workspaceID":"ws1","workspaceName":"work","#
            + #""cwd":"/srv","parent":"\#(parent)","content":"page","panes":[]}"#
    }

    private let endpoint = ControlZmxEndpoint(executable: "/Applications/agterm.app/zmx", socketDirectory: "/tmp/agterm-zmx-abc")

    private func name(of id: String) -> String { id == "pg" ? "report" : "\(id)-name" }

    private func tree(_ sessions: [String]) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"remote":{"#
            + #""endpoint":{"executable":"/Applications/agterm.app/zmx","socketDirectory":"/tmp/agterm-zmx-abc"},"#
            + #""sessions":[\#(sessions.joined(separator: ","))]}}}"#, stderr: "")
    }

    private func pageAttach(id: String = "pg", parent: String = "P", page: String? = nil) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"id":"\#(id)","parent":"\#(parent)","companionPage":{"#
            + #""page":"\#(page ?? pageID)","token":"tok-1","source":{"file":{"path":"/srv/report.html","grantRoot":"/srv"}},"#
            + #""identity":"report.html","chromeless":false,"javascript":true,"navigation":false,"browse":false,"#
            + #""persistent":false,"follow":false}}}"#, stderr: "")
    }
}
