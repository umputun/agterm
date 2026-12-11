import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerRemoteOpenerTests: XCTestCase {
    private static let remoteLeft = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000002")!
    private var stateDir: URL!
    private var servers: [ControlServer] = []

    private final class Clock { var now = Date(timeIntervalSince1970: 1_789_000_000) }

    private struct Run {
        let rule: String
        let path: String
        let line: Int?
        let surface: GhosttySurfaceView
        let host: String
    }

    private final class Launches {
        var runs: [Run] = []
        var refusal: String?
    }

    private struct Fixture {
        let server: ControlServer
        let session: Session
        let transport: FakePresentationTransport
        let launcher: FakePageLauncher
        let launches: Launches
        let surface: GhosttySurfaceView
        let staging: URL
        let clock: Clock
    }

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-remote-opener-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        for server in servers { server.stop() }
        servers.removeAll()
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    func testAnOfferedFileIsCopiedHereAndItsRuleRunsOnTheCopyWithTheOriginsHost() async throws {
        let body = Data(String(repeating: "# notes\n", count: 40).utf8)
        let fix = try connected(files: ["notes.md": body], chunkSize: 64)
        let click = try book(fix, "./notes.md:12")

        try offer(fix, click: click, name: "notes.md", size: body.count)
        try await waitUntil { !fix.launches.runs.isEmpty }

        let run = try XCTUnwrap(fix.launches.runs.first)
        XCTAssertEqual(run.rule, "*.md")
        XCTAssertEqual(run.line, 12)
        XCTAssertEqual(run.host, "buildbox")
        XCTAssertTrue(run.surface === fix.surface)
        XCTAssertTrue(run.path.hasPrefix(fix.staging.path + "/"))
        XCTAssertEqual((run.path as NSString).lastPathComponent, "notes.md")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: run.path)), body)
        XCTAssertEqual(fix.launcher.launches.count, 1)
        XCTAssertTrue(fix.server.remoteOpeners.isIdle)
        XCTAssertFalse(fix.session.hudActive)
    }

    func testAnOfferForAnotherClickNameOrPastItsPagesCapOpensNoConnection() async throws {
        let fix = try connected(files: ["notes.md": Data("# notes\n".utf8)])
        let click = try book(fix, "./notes.md")

        try offer(fix, click: UUID(), name: "notes.md", size: 8)
        try offer(fix, click: click, name: "other.md", size: 8)
        try offer(fix, click: click, name: "notes.md", size: MarkdownPage.maxBytes + 1)
        try offer(fix, click: click, name: "../notes.md", size: 8)

        XCTAssertTrue(fix.launcher.launches.isEmpty)
        XCTAssertTrue(fix.launches.runs.isEmpty)
        XCTAssertFalse(fix.server.remoteOpeners.isIdle)
    }

    private func connected(files: [String: Data], chunkSize: Int = 1024, held: Set<String> = []) throws -> Fixture {
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let library = WindowLibrary(directory: stateDir.appendingPathComponent(UUID().uuidString, isDirectory: true))
        let server = ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
            identity: AppIdentity(version: "9.9.9"),
            socketPath: "/tmp/agterm-ro-\(UUID().uuidString.prefix(8)).sock"
        )
        servers.append(server)
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(), remoteHost: "buildbox"))
        store.bindRemote(RemoteBinding(remoteSessionID: "s1",
                                       daemonsByLocalPane: [session.paneIdentity: ZmxSupport.daemonName(for: Self.remoteLeft)],
                                       presentationVersion: 1), forSession: session.id)
        let launcher = FakePageLauncher(files: files.mapValues { ("application/octet-stream", $0) })
        launcher.chunkSize = chunkSize
        launcher.held = held
        server.pageLauncher = launcher
        let clock = Clock()
        let staging = stateDir.appendingPathComponent("open-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let launches = Launches()
        let openers = server.remoteOpeners
        openers.now = { clock.now }
        openers.rules = { parseKeymap("open *.md mdview").0.openers }
        openers.staging = OpenerStaging(root: staging, now: { Date() })
        openers.launch = { rule, location, surface, host in
            launches.runs.append(Run(rule: rule.command.name, path: location.path, line: location.line, surface: surface, host: host))
            return launches.refusal
        }
        let transport = FakePresentationTransport()
        server.remoteTransport = transport
        server.startRemotePresentation(for: session)
        try transport.feed(.hello(PresentationHello(version: 1, kinds: [PresentationHub.linkClickKind,
                                                                         PresentationHub.linkSnapshotKind], mode: .presenter)))
        try transport.feed(.presenterGranted)
        let surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        return Fixture(server: server, session: session, transport: transport, launcher: launcher, launches: launches,
                       surface: surface, staging: staging, clock: clock)
    }

    private func book(_ fix: Fixture, _ raw: String) throws -> UUID {
        let click = RemoteLinkClick(raw: raw, session: fix.session.id, pane: fix.session.paneIdentity, mode: .overlay)
        XCTAssertNil(fix.server.forwardRemoteLinkClick(click, surface: fix.surface))
        return try XCTUnwrap(fix.transport.clicks.last?.click)
    }

    private func offer(_ fix: Fixture, click: UUID, name: String, size: Int) throws {
        try fix.transport.feed(.linkSnapshot(PresentationLinkSnapshot(click: click, token: "tok-\(name)", name: name, size: size)))
    }

    private func waitUntil(_ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition() {
            guard Date() < deadline else { return XCTFail("condition not reached") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
