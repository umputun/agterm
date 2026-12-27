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

    func testASavedFileGoesWhereTheUserPicksAndACancelKeepsNoCopy() async throws {
        let body = Data("# notes\n".utf8)
        let fix = try connected(files: ["notes.md": body])
        let target = stateDir.appendingPathComponent("picked.md")
        var asked: [String] = []
        var answers: [URL?] = [target, nil]
        fix.server.remoteOpeners.choose = { save, name in
            asked.append("\(name): \(save.source)")
            return answers.removeFirst()
        }

        for round in 1...2 {
            let click = try save(fix, "./notes.md")
            XCTAssertEqual(fix.transport.clicks.last?.save, true)
            try offer(fix, click: click, name: "notes.md", size: body.count)
            try await waitUntil { asked.count == round }
            try await waitUntil { (try? FileManager.default.contentsOfDirectory(atPath: fix.staging.path))?.isEmpty == true }
        }

        XCTAssertEqual(asked, Array(repeating: "notes.md: ./notes.md on buildbox", count: 2))
        XCTAssertEqual(try Data(contentsOf: target), body)
        XCTAssertGreaterThan(getxattr(target.path, "com.apple.quarantine", nil, 0, 0, 0), 0)
        XCTAssertTrue(fix.launches.runs.isEmpty)
        XCTAssertTrue(fix.server.remoteOpeners.isIdle)
        XCTAssertFalse(fix.session.hudActive)
    }

    func testAFailedSaveSaysWhy() async throws {
        let fix = try connected(files: ["notes.md": Data("# notes\n".utf8)], held: ["notes.md"])
        fix.server.remoteOpeners.choose = { _, _ in XCTFail("nothing to save"); return nil }
        let shown = { fix.session.hudSpec?.message ?? "" }

        let refused = try save(fix, "./huge.zip")
        try fix.transport.feed(.linkRefused(PresentationLinkRefusal(reason: .tooLarge, click: refused)))
        XCTAssertTrue(shown().hasSuffix(RemoteLinkRefusal.tooLarge.message(host: "buildbox")), shown())

        _ = try save(fix, "./notes.md")
        fix.clock.now += PendingOpenerClicks.window + 1
        fix.server.tickRemoteOpeners()
        XCTAssertTrue(shown().hasSuffix(RemoteLinkRefusal.noAnswer.message(host: "buildbox")), shown())

        try offer(fix, click: try save(fix, "./notes.md"), name: "notes.md", size: 8)
        XCTAssertTrue(shown().contains("copying notes.md"), shown())
        fix.server.renewOpenerConnection(fix.session.id)
        XCTAssertTrue(shown().hasSuffix(RemoteLinkRefusal.connectionLost.message(host: "buildbox")), shown())
        XCTAssertTrue(fix.server.showsRemoteLinkRefusal(fix.session.id))
        XCTAssertTrue(fix.server.remoteOpeners.isIdle)

        fix.server.refuseRemoteLinkClick(.notFound, session: fix.session.id)
        try offer(fix, click: try save(fix, "./notes.md"), name: "notes.md", size: 8)
        XCTAssertTrue(shown().contains("copying notes.md"), shown())
        try await waitUntil { fix.launcher.origins.count == 2 }
        fix.launcher.origins.last?.close()
        try await waitUntil { shown().hasSuffix(RemoteLinkRefusal.connectionLost.message(host: "buildbox")) }
    }

    func testAFailedSaveOfASessionOffScreenIsToldInASheetAndOfAClosedOneInNeither() throws {
        let fix = try connected(files: [:])
        var told: [String] = []
        fix.server.remoteOpeners.alert = { _, text in told.append(text); return true }
        let store = try XCTUnwrap(fix.server.library.store(forSession: fix.session.id))
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let click = try save(fix, "./huge.zip")
        XCTAssertNotNil(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory()))

        try fix.transport.feed(.linkRefused(PresentationLinkRefusal(reason: .tooLarge, click: click)))
        XCTAssertEqual(told, [RemoteLinkRefusal.tooLarge.message(host: "buildbox")])

        store.selectSession(fix.session.id)
        _ = try save(fix, "./notes.md")
        fix.server.stopRemotePresentation(fix.session.id)
        XCTAssertEqual(told.count, 1)
        XCTAssertFalse(fix.session.hudActive)
        XCTAssertTrue(fix.server.remoteOpeners.isIdle)
    }

    // the panel closed by itself in a minimized or hidden window or under a dialog, so the failure was never seen
    func testAFailedSaveSkipsAPanelNobodyWouldSee() throws {
        let fix = try connected(files: [:])
        var told: [String] = []
        fix.server.remoteOpeners.alert = { _, text in told.append(text); return true }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(fix.surface)
        defer { fix.surface.removeFromSuperview() }

        let click = try save(fix, "./huge.zip")
        try fix.transport.feed(.linkRefused(PresentationLinkRefusal(reason: .tooLarge, click: click)))

        XCTAssertEqual(told, [RemoteLinkRefusal.tooLarge.message(host: "buildbox")])
        XCTAssertFalse(fix.session.hudActive)

        fix.surface.removeFromSuperview()
        let covered = try save(fix, "./huge.zip")
        XCTAssertTrue(fix.session.openAsk(PendingAsk(id: UUID().uuidString, title: "Deploy?", buttons: [ControlAskButton(id: "go", label: "Go")])))
        try fix.transport.feed(.linkRefused(PresentationLinkRefusal(reason: .tooLarge, click: covered)))
        XCTAssertEqual(told.count, 2)
        XCTAssertFalse(fix.session.hudActive)
    }

    func testAHostTooOldToSaveIsNamedAndSentNothing() throws {
        let fix = try connected(files: [:], saves: false)

        fix.server.saveRemoteLinkClick(remoteClick(fix, "./notes.md"), surface: fix.surface)

        XCTAssertTrue(fix.transport.clicks.isEmpty)
        XCTAssertEqual(fix.session.hudSpec?.message.hasSuffix(RemoteLinkRefusal.saveUnsupported.message(host: "buildbox")), true)
    }

    private func connected(files: [String: Data], chunkSize: Int = 1024, held: Set<String> = [], saves: Bool = true) throws -> Fixture {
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
                                                                         PresentationHub.linkSnapshotKind]
            + (saves ? [PresentationHub.linkSaveKind] : []), mode: .presenter)))
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)))
        try transport.feed(.presenterGranted)
        let surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        return Fixture(server: server, session: session, transport: transport, launcher: launcher, launches: launches,
                       surface: surface, staging: staging, clock: clock)
    }

    private func book(_ fix: Fixture, _ raw: String) throws -> UUID {
        XCTAssertNil(fix.server.forwardRemoteLinkClick(remoteClick(fix, raw), surface: fix.surface))
        return try XCTUnwrap(fix.transport.clicks.last?.click)
    }

    private func save(_ fix: Fixture, _ raw: String) throws -> UUID {
        fix.server.saveRemoteLinkClick(remoteClick(fix, raw), surface: fix.surface)
        return try XCTUnwrap(fix.transport.clicks.last?.click)
    }

    private func remoteClick(_ fix: Fixture, _ raw: String) -> RemoteLinkClick {
        RemoteLinkClick(raw: raw, session: fix.session.id, pane: fix.session.paneIdentity, mode: .overlay)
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
