import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerRemoteLinkClickTests: XCTestCase {
    private static let remoteLeft = UUID(uuidString: "AAAAAAAA-0000-0000-0000-000000000001")!
    private var stateDir: URL!
    private var servers: [ControlServer] = []

    private final class Alerts: @unchecked Sendable {
        private let lock = NSLock()
        private var played = 0
        var count: Int { lock.withLock { played } }
        func add() { lock.withLock { played += 1 } }
    }

    private struct Fixture {
        let server: ControlServer
        let store: AppStore
        let session: Session
        let transport: FakePresentationTransport
        let alerts: Alerts
    }

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-remote-link-click-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        for server in servers { server.stop() }
        servers.removeAll()
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    // regression: the installed hook turned every sent click into notOpened, which flashed an empty refusal panel
    func testAClickSentThroughTheInstalledHookIsNotRefused() throws {
        let fix = try connected()
        let (forward, refuse) = (LinkOpener.shared.forward, LinkOpener.shared.refuse)
        defer { (LinkOpener.shared.forward, LinkOpener.shared.refuse) = (forward, refuse) }
        fix.server.installRemoteLinkClicks()

        let refusal = LinkOpener.shared.forward(click(fix.session, pane: fix.session.paneIdentity), nil)

        XCTAssertNil(refusal)
        XCTAssertEqual(fix.transport.clicks.count, 1)
        XCTAssertFalse(fix.session.hudActive)
    }

    func testAClickThatCannotTravelSendsNothing() throws {
        let old = try connected(kinds: [])
        XCTAssertEqual(old.server.forwardRemoteLinkClick(click(old.session, pane: old.session.paneIdentity)), .originTooOld)
        XCTAssertTrue(old.transport.clicks.isEmpty)

        let mirror = try connected(presenter: false)
        XCTAssertEqual(mirror.server.forwardRemoteLinkClick(click(mirror.session, pane: mirror.session.paneIdentity)),
                       .notPresenter)

        let fix = try connected()
        XCTAssertEqual(fix.server.forwardRemoteLinkClick(click(fix.session, pane: UUID())), .paneNotAttached)
        XCTAssertTrue(fix.server.openHud(fix.session.id.uuidString, window: nil, spec: HudSpec(message: "agent")).ok)
        XCTAssertEqual(fix.server.forwardRemoteLinkClick(click(fix.session, pane: fix.session.paneIdentity)), .hidden)
        XCTAssertTrue(fix.transport.clicks.isEmpty)
    }

    private func connected(kinds: [String] = [PresentationHub.linkClickKind], presenter: Bool = true) throws -> Fixture {
        let library = WindowLibrary(directory: stateDir.appendingPathComponent(UUID().uuidString, isDirectory: true))
        let alerts = Alerts()
        let server = ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
            identity: AppIdentity(version: "9.9.9"),
            statusSoundPlayer: StatusSoundPlayer(alert: { alerts.add() }),
            socketPath: "/tmp/agterm-rl-\(UUID().uuidString.prefix(8)).sock"
        )
        servers.append(server)
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(), remoteHost: "buildbox"))
        store.bindRemote(RemoteBinding(remoteSessionID: "s1",
                                       daemonsByLocalPane: [session.paneIdentity: ZmxSupport.daemonName(for: Self.remoteLeft)],
                                       presentationVersion: 1), forSession: session.id)
        let transport = FakePresentationTransport()
        server.remoteTransport = transport
        server.startRemotePresentation(for: session)
        try transport.feed(.hello(PresentationHello(version: 1, kinds: kinds, mode: presenter ? .presenter : .mirror)))
        if presenter { try transport.feed(.presenterGranted) }
        return Fixture(server: server, store: store, session: session, transport: transport, alerts: alerts)
    }

    private func click(_ session: Session, pane: UUID?, raw: String = "src/a.py:3") -> RemoteLinkClick {
        RemoteLinkClick(raw: raw, session: session.id, pane: pane, mode: .overlay75)
    }
}
