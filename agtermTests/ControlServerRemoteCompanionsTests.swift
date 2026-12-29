import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerRemoteCompanionsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private let created = "0E2B7C1A-5D4F-4E3B-9A61-7C2D8F0B1A23"

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-remote-companion-tests-\(UUID().uuidString)", isDirectory: true)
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

    // a dash-leading value sent as its own word made the origin exit 64, which read as a too-old agterm
    func testCompanionValuesReachTheOriginJoinedToTheirFlagsAndAnEmptyOneAsItsOwnWord() {
        let options = CompanionOptions(cwd: "/srv/-build", command: "-v", name: "-label", wait: true)
        XCTAssertEqual(RemoteCompanionRequest.terminal(options).arguments(originSession: "origin-1"),
                       ["session", "new", "--parent", "origin-1", "--no-select", "--cwd=/srv/-build", "--command=-v", "--wait", "--name=-label"])
        XCTAssertEqual(RemoteCompanionRequest.terminal(CompanionOptions(name: "")).arguments(originSession: "origin-1"),
                       ["session", "new", "--parent", "origin-1", "--no-select", "--name", ""])
    }

    // an older CLI refuses the new flag before sending anything, which read as an unknown outcome
    func testAnOlderOriginCLIRefusingTheArgumentsIsTooOldNotUnknown() async throws {
        let usage = RemoteCommandResult(status: 64, stdout: "", stderr: "Error: Unknown option '--parent'\nUsage: agtermctl session new")
        let runner = ScriptedRunner([origin, usage, usage])
        let (server, store, row) = try makeServer(runner)

        let reply = await server.createCompanion(row.id.uuidString, options: CompanionOptions(command: "codex"), window: nil)

        XCTAssertEqual(reply.error, "the agterm on buildbox is too old for companions")
        XCTAssertTrue(store.companions(of: row.id).isEmpty)
        XCTAssertEqual(runner.invocations.count, 3, "asked once with the hold and once without")

        let pageUsage = RemoteCommandResult(status: 64, stdout: "", stderr: "Error: Unexpected argument 'page-attach'")
        let pages = ScriptedRunner([pageUsage, pageUsage])
        let (pageServer, _, _) = try makeServer(pages, store: store, row: row)
        let endpoint = ControlZmxEndpoint(executable: "/Applications/agterm.app/zmx", socketDirectory: "/tmp/agterm-zmx-abc")
        let page = await pageServer.attachRemotePage(created, origin: RemoteBinding.Origin(host: "buildbox", endpoint: endpoint, sessionName: "c"),
                                                     presentation: .init(version: nil, headless: false),
                                                     at: .companion(of: row.id), select: false)
        XCTAssertEqual(page.error, "the agterm on buildbox is too old for page companions")
        XCTAssertEqual(pages.invocations.compactMap(\.last).map { $0.contains("--accept-files") }, [true, false])
    }

    func testACompanionThatNeverBecomesAttachableWithinTheBudgetIsNamedAndNotCreatedAgain() async throws {
        let runner = ScriptedRunner([origin, reply(id: created)] + Array(repeating: tree(sessions: ""), count: 50))
        let (server, store, row) = try makeServer(runner)
        var now = Date()
        server.hudClock = {
            now = now.addingTimeInterval(3)
            return now
        }

        let reply = await server.createCompanion(row.id.uuidString, options: CompanionOptions(), window: nil)

        XCTAssertEqual(reply.error, "created companion \(created) on buildbox but could not attach it: it did not become attachable; "
                       + "`agtermctl zmx attach buildbox \(created)` attaches it")
        let creates = runner.invocations.filter { $0.last?.contains("--parent") == true }
        XCTAssertEqual(creates.count, 1)
        XCTAssertLessThan(runner.invocations.count, 12, "the wall-clock budget ends the polling")
        XCTAssertTrue(store.companions(of: row.id).isEmpty)
    }

    func testClosingARemoteCompanionHereOnlyDetachesIt() async throws {
        let runner = ScriptedRunner([origin, reply(id: created), tree(sessions: session(created))])
        let (server, store, row) = try makeServer(runner)
        let reply = await server.createCompanion(row.id.uuidString, options: CompanionOptions(), window: nil)
        let companion = try XCTUnwrap(reply.result?.id)

        let closed = server.closeSession(companion, window: nil)

        XCTAssertTrue(closed.ok, closed.error ?? "")
        XCTAssertTrue(store.companions(of: row.id).isEmpty)
        XCTAssertNotNil(store.session(withID: row.id))
        XCTAssertEqual(runner.invocations.count, 3, "the origin is never asked to end anything")
    }

    // a --block caller on a remote page companion had no outcome to read once the page ended there
    func testThePagesOutcomeThereBecomesTheViewsOutcomeWhenThatMacEndsIt() async throws {
        let submitted = RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"pageOutcome":{"pageID":"\#(pageID)","#
                                            + #""outcome":"submitted","value":"yes"}}}"#, stderr: "")
        let runner = ScriptedRunner([origin, reply(id: created), pageAttach(created), submitted])
        let (server, store, row) = try makeServer(runner)
        let launcher = FakePageLauncher()
        server.pageLauncher = launcher
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       page: .file(path: "/srv/report.html", grantRoot: "/srv"))
        let reply = await server.createPageCompanion(row.id.uuidString, window: nil, options: options)
        let local = try XCTUnwrap(reply.result?.pageID.flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(reply.result?.originPageID, pageID)
        XCTAssertNotEqual(local.uuidString, pageID)

        launcher.helpers.last?.exit()
        let deadline = Date().addingTimeInterval(5)
        while !store.companions(of: row.id).isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }

        XCTAssertTrue(store.companions(of: row.id).isEmpty, "the page ending there closes the view")
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: local), ControlHtmlPageOutcome(pageID: local.uuidString, outcome: .submitted, value: "yes"))
        XCTAssertTrue(try XCTUnwrap(runner.invocations.last?.last).contains("result"))
    }

    private func makeServer(_ runner: ScriptedRunner, store: AppStore? = nil,
                            row: Session? = nil) throws -> (ControlServer, AppStore, Session) {
        let actions = AppActions(library: library)
        let server = ControlServer(library: library, actions: actions, settingsModel: settings,
                                   identity: AppIdentity(version: "9.9.9", commit: "testsha"), remoteRunner: runner,
                                   socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
        server.remoteCompanionPause = {}
        server.remoteTransport = StreamTransport()
        if let store, let row { return (server, store, row) }
        let active = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(active.currentWorkspaceID)
        let attached = try XCTUnwrap(active.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(), remoteHost: "buildbox"))
        active.bindRemote(RemoteBinding(remoteSessionID: "origin-1", daemonsByLocalPane: [:], presentationVersion: nil),
                          forSession: attached.id)
        return (server, active, attached)
    }

    private var origin: RemoteCommandResult { tree(sessions: session("origin-1")) }
    private let pageID = "5A1E7C2B-3D4F-4E5A-8B6C-7D8E9F0A1B2C"

    private func pageAttach(_ id: String) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"id":"\#(id)","parent":"origin-1","companionPage":{"#
            + #""page":"\#(pageID)","token":"tok-1","source":{"file":{"path":"/srv/report.html","grantRoot":"/srv"}},"#
            + #""identity":"report.html","chromeless":false,"javascript":true,"navigation":false,"browse":false,"#
            + #""persistent":false,"follow":false}}}"#, stderr: "")
    }

    private func reply(id: String) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"id":"\#(id)","parent":"origin-1"}}"#, stderr: "")
    }

    private func session(_ id: String) -> String {
        #"{"id":"\#(id)","name":"c","windowID":"w1","windowName":"main","workspaceID":"ws1","workspaceName":"work","#
            + #""cwd":"/repo","panes":[{"pane":"left","daemon":"agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa3"}]}"#
    }

    private func tree(sessions: String, headless: Bool = false) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"remote":{"#
            + #""endpoint":{"executable":"/Applications/agterm.app/zmx","socketDirectory":"/tmp/agterm-zmx-abc"},"#
            + (headless ? #""presentation":1,"headless":true,"# : "")
            + #""sessions":[\#(sessions)]}}}"#, stderr: "")
    }
}
