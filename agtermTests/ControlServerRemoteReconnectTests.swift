import XCTest
@testable import agterm
@testable import agtermCore

@MainActor
final class ControlServerRemoteReconnectTests: XCTestCase {
    private final class Probe: RemoteCommandRunner, @unchecked Sendable {
        private let lock = NSLock()
        private var seen: [[String]] = []
        let status: Int32
        let stderr: String
        var argvs: [[String]] { lock.withLock { seen } }

        init(status: Int32, stderr: String = "") {
            self.status = status
            self.stderr = stderr
        }

        func run(_ argv: [String], deadline: TimeInterval) async -> RemoteCommandResult {
            lock.withLock { seen.append(argv) }
            return RemoteCommandResult(status: status, stdout: "", stderr: stderr)
        }
    }

    private var directory: URL!
    private var library: WindowLibrary!
    private var store: AppStore!
    private var pane: UUID?

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-reconnect-\(UUID().uuidString)")
        library = WindowLibrary(directory: directory)
        store = try XCTUnwrap(library.activeStore)
    }

    override func tearDown() async throws {
        if let pane { RemoteReconnectBook.shared.cancel(pane: pane) }
        PaneLead.reconnect = nil
        store = nil
        library = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func server(probe status: Int32) -> ControlServer {
        server(runner: Probe(status: status))
    }

    private func server(runner: any RemoteCommandRunner) -> ControlServer {
        ControlServer(library: library, actions: AppActions(library: library),
                      settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: directory)),
                      identity: AppIdentity(version: "test", commit: "test"), remoteRunner: runner,
                      socketPath: directory.appendingPathComponent("control.sock").path)
    }

    private func replica() throws -> (Session, GhosttySurfaceView) {
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp", command: "ssh mini",
                                                     wait: true, remoteHost: "mini"))
        store.bindRemote(RemoteBinding(remoteSessionID: "origin", daemonsByLocalPane: [
            session.paneIdentity: ZmxSupport.daemonName(for: UUID()),
        ], presentationVersion: 1), forSession: session.id)
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                      env: ["AGTERM_PANE_ID": session.paneIdentity.uuidString], backedByZmx: false)
        view.session = session
        session.surface = view
        pane = session.paneIdentity
        return (session, view)
    }

    func testAHostThatAnswersGetsThePaneAttachedAgainUnheld() async throws {
        let (session, view) = try replica()
        let probe = Probe(status: 0)
        let server = server(runner: probe)
        let reconnected = expectation(description: "reconnected")
        PaneLead.reconnect = { old, cover, _ in
            XCTAssertTrue(old === view)
            XCTAssertTrue(cover)
            reconnected.fulfill()
            return true
        }
        store.remotePaneHeld(session.paneIdentity, forSession: session.id)
        XCTAssertTrue(store.remotePaneIsHeld(session.paneIdentity, forSession: session.id))

        server.waitToReconnect(view, cover: true, reclaim: nil)
        server.tickReconnects()
        await fulfillment(of: [reconnected], timeout: 2)

        XCTAssertFalse(store.remotePaneIsHeld(session.paneIdentity, forSession: session.id))
        XCTAssertFalse(RemoteReconnectBook.shared.waiting(pane: session.paneIdentity))
        XCTAssertEqual(probe.argvs, [try RemoteSession.probeCommand(host: "mini")])
    }

    func testAReconnectTakesBackTheLeadOfTheAttachThatLedAtTheDrop() async throws {
        let (_, view) = try replica()
        let server = server(runner: Probe(status: 0))
        let reconnected = expectation(description: "reconnected")
        PaneLead.reconnect = { _, _, reclaim in
            XCTAssertEqual(reclaim, "n1")
            reconnected.fulfill()
            return true
        }

        server.waitToReconnect(view, cover: true, reclaim: "n1")
        server.tickReconnects()
        await fulfillment(of: [reconnected], timeout: 2)
    }

    func testAnUncoveredReconnectLeavesThePaneUncovered() throws {
        let (session, view) = try replica()
        let endpoint = ControlZmxEndpoint(executable: "/Applications/agterm.app/zmx", socketDirectory: "/tmp/agterm-zmx-t")
        store.bindRemote(RemoteBinding(remoteSessionID: "origin", daemonsByLocalPane: [
            session.paneIdentity: ZmxSupport.daemonName(for: UUID()),
        ], presentationVersion: 1, origin: RemoteBinding.Origin(host: "mini", endpoint: endpoint, sessionName: "build")),
                         forSession: session.id)
        defer { ZmxLeadBook.shared.forget(pane: session.paneIdentity) }
        let services = agtermApp.SurfaceServices(library: library, actions: AppActions(library: library),
                                                 zmxForegroundResolver: nil, spawnRegistry: nil,
                                                 launchContext: agtermApp.LaunchSpawnContext())

        XCTAssertTrue(agtermApp.reattachPane(view, claim: false, cover: false, services: services))

        XCTAssertFalse(ZmxLeadBook.shared.covered(pane: session.paneIdentity),
                       "an origin that never reports a role would leave it covered for good")
    }

    private final class GatedProbe: RemoteCommandRunner, @unchecked Sendable {
        private let lock = NSLock()
        private var started = false
        private var waiter: CheckedContinuation<Void, Never>?
        var inFlight: Bool { lock.withLock { started } }

        func run(_ argv: [String], deadline: TimeInterval) async -> RemoteCommandResult {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    started = true
                    waiter = continuation
                }
            }
            return RemoteCommandResult(status: 0, stdout: "", stderr: "")
        }

        func release() { lock.withLock { waiter }?.resume() }
    }

    private func catalogRow() throws -> (Session, GhosttySurfaceView, GhosttySurfaceView) {
        let (session, view) = try replica()
        let split = UUID()
        store.bindRemote(RemoteBinding(remoteSessionID: "origin", daemonsByLocalPane: [
            session.paneIdentity: ZmxSupport.daemonName(for: UUID()), split: ZmxSupport.daemonName(for: UUID()),
        ], presentationVersion: 1, catalogOwned: true), forSession: session.id)
        let splitView = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                           env: ["AGTERM_PANE_ID": split.uuidString], backedByZmx: false)
        splitView.session = session
        session.createSplitTerminal(id: split)
        session.splitSurface = splitView
        session.hasSplit = true
        return (session, view, splitView)
    }

    func testARowThatEndsDuringItsProbeIsNotAttachedAgain() async throws {
        let (session, view, _) = try catalogRow()
        let probe = GatedProbe()
        let server = server(runner: probe)
        PaneLead.reconnect = { _, _, _ in
            XCTFail("a row that ended while its probe ran is never attached again")
            return true
        }
        let book = RemoteReconnectBook.shared
        server.waitToReconnect(view, cover: false, reclaim: nil)
        server.tickReconnects()
        for _ in 0..<200 where !probe.inFlight {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(probe.inFlight)

        session.ended = true
        probe.release()
        for _ in 0..<200 where book.waiting(pane: session.paneIdentity) {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertFalse(book.waiting(pane: session.paneIdentity))
        XCTAssertTrue(session.surface === view)
    }
}
