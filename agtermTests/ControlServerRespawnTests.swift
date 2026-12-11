import Darwin
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerRespawnTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private var savedReconnect: ((GhosttySurfaceView, Bool, String?) -> Bool)?
    private var reconnects: [GhosttySurfaceView] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-respawn-\(UUID().uuidString)")
        library = WindowLibrary(directory: stateDir)
        settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        savedReconnect = PaneLead.reconnect
        PaneLead.reconnect = { [weak self] old, _, _ in
            self?.reconnects.append(old)
            if let session = old.session { RemoteRespawnBook.shared.attachStarted(pane: session.paneIdentity, session: session.id) }
            return true
        }
    }

    override func tearDown() async throws {
        PaneLead.reconnect = savedReconnect
        settings = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    func testAHeldViewerPaneReattachesOnlyAfterTheOriginRespawnedIt() throws {
        let server = makeServer()
        let (row, view, daemon) = try remoteRow()

        server.applyRemoteRespawns(PresentationRespawns(epoch: "e1", generations: [:]), seed: true, forSession: row.id)
        server.remotePaneHeld(view)
        XCTAssertTrue(reconnects.isEmpty, "a clean exit with no respawn keeps the exit prompt")

        server.applyRemoteRespawns(PresentationRespawns(epoch: "e1", generations: [daemon: 1]), seed: false, forSession: row.id)
        XCTAssertEqual(reconnects.map(ObjectIdentifier.init), [ObjectIdentifier(view)])
    }

    func testARespawnKnownBeforeTheHeldExitReattachesAtTheExit() throws {
        let server = makeServer()
        let (row, view, daemon) = try remoteRow()

        server.applyRemoteRespawns(PresentationRespawns(epoch: "e1", generations: [daemon: 2]), seed: true, forSession: row.id)
        server.applyRemoteRespawns(PresentationRespawns(epoch: "e1", generations: [daemon: 3]), seed: false, forSession: row.id)
        XCTAssertTrue(reconnects.isEmpty, "a live pane is not reattached")
        server.remotePaneHeld(view)

        XCTAssertEqual(reconnects.count, 1)
    }

    private func makeServer(leaders: [String: pid_t] = [:]) -> ControlServer {
        ControlServer(library: library, actions: AppActions(library: library), settingsModel: settings,
                      identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                      zmxClient: ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir", runner: { _ in "" },
                                           leaders: { leaders }),
                      socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
    }

    private func remoteRow() throws -> (Session, GhosttySurfaceView, String) {
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let row = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(), remoteHost: "buildbox"))
        let daemon = ZmxSupport.daemonName(for: UUID())
        store.bindRemote(RemoteBinding(remoteSessionID: "origin-1", daemonsByLocalPane: [row.paneIdentity: daemon],
                                       presentationVersion: PresentationCodec.version), forSession: row.id)
        let view = GhosttySurfaceView(workingDirectory: "/tmp", backedByZmx: false)
        view.session = row
        row.surface = view
        return (row, view, daemon)
    }
}
