import XCTest
@testable import agterm
import agtermCore

@MainActor
final class RemoteLayoutCloseTests: XCTestCase {
    private final class LiveSurface: PaneRoleMutableSurface {
        let isRealized = true
        let paneToken = "survivor"
        var teardownCount = 0
        func teardown() { teardownCount += 1 }
        func promoteToPrimaryPane() {}
        func setPaneRole(_ role: SwappablePaneRole) {}
    }
    private final class NoAttachLines: RemoteAttachLines {
        func paneAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID) -> String { "attach \(daemon)" }
        func scratchAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID) -> String { "" }
    }
    private let lines = NoAttachLines()
    private var directory: URL!
    private var library: WindowLibrary!
    private var store: AppStore!
    private let origin = UUID()

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-layout-\(UUID().uuidString)")
        library = WindowLibrary(directory: directory)
        store = try XCTUnwrap(library.activeStore)
    }

    override func tearDown() async throws {
        store = nil
        library = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func replica(withPaneToken: Bool = false, reachable: Bool = false) throws -> (Session, GhosttySurfaceView) {
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp",
                                                     command: "ssh origin", wait: true, remoteHost: "origin"))
        let endpoint = ControlZmxEndpoint(executable: "/a/zmx", socketDirectory: "/tmp/z")
        store.bindRemote(RemoteBinding(remoteSessionID: "origin", daemonsByLocalPane: [
            session.paneIdentity: ZmxSupport.daemonName(for: origin),
        ], presentationVersion: 1, origin: reachable ? RemoteBinding.Origin(host: "origin", endpoint: endpoint, sessionName: "c") : nil),
                         forSession: session.id)
        let services = agtermApp.SurfaceServices(library: library, actions: AppActions(library: library),
                                                 zmxForegroundResolver: nil, spawnRegistry: nil,
                                                 launchContext: agtermApp.LaunchSpawnContext())
        let env = withPaneToken ? ["AGTERM_PANE_ID": session.paneIdentity.uuidString] : [:]
        let view = agtermApp.makeSurface(for: session, store: store, env: env, services: services)
        session.surface = view
        return (session, view)
    }

    private func removeOriginPane(from session: Session) {
        let replacement = UUID()
        agtermApp.applyRemoteLayout(PresentationLayout(panes: [replacement], primary: replacement, shown: false),
                                   store: store, sessionID: session.id, attach: lines)
    }

    func testOrdinaryDisconnectAndPresentationLossKeepTheReplica() throws {
        let (session, view) = try replica()
        store.setRemoteConnection(.connected, forSession: session.id)
        store.setRemoteConnection(.failed("lost"), forSession: session.id)
        XCTAssertFalse(view.isDestroyed)
        try XCTUnwrap(view.onExitHeld)()
        XCTAssertNotNil(store.session(withID: session.id))
        XCTAssertFalse(view.isDestroyed)
        XCTAssertTrue(session.commandWait)
    }

    func testAPaneItsOriginRemovesBeforeStartingItClosesInsteadOfWaiting() throws {
        let (session, view) = try replica(withPaneToken: true, reachable: true)
        let pane = session.paneIdentity
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n1", claim: false), pane: pane)
        let installed = PaneLead.awaitsDaemon
        PaneLead.awaitsDaemon = { [library, lines] view, waits in
            agtermApp.remotePaneAwaitsDaemon(view, waits: waits, library: library!, attach: lines)
        }
        defer {
            PaneLead.awaitsDaemon = installed
            ZmxLeadBook.shared.forget(pane: pane)
        }
        PaneLead.linkReport(try XCTUnwrap(RemoteLinkNotice(title: "agterm-remote;n1:waiting")), from: view)
        XCTAssertTrue(ZmxLeadBook.shared.awaitsDaemon(pane: pane))
        XCTAssertNotNil(store.session(withID: session.id))

        removeOriginPane(from: session)

        XCTAssertTrue(view.isDestroyed)
    }

    func testAWaitReportedWhileTheRowWasClosedForUndoStillLetsARemovalCloseIt() throws {
        let (session, view) = try replica(withPaneToken: true, reachable: true)
        let pane = session.paneIdentity
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n1", claim: false), pane: pane)
        defer { ZmxLeadBook.shared.forget(pane: pane) }
        XCTAssertTrue(store.softCloseSession(session.id))
        XCTAssertTrue(ZmxLeadBook.shared.setAwaitsDaemon(true, nonce: "n1", pane: pane))
        agtermApp.remotePaneAwaitsDaemon(view, waits: true, library: library, attach: lines)
        XCTAssertTrue(store.undoPendingClose())

        removeOriginPane(from: session)

        XCTAssertTrue(view.isDestroyed)
    }

    // a retry that attached at once could still create the daemon its origin was starting
    func testAReattachWaitsOnlyForAPaneItsOriginCanStillStart() throws {
        let (session, view) = try replica(withPaneToken: true, reachable: true)
        func waits() throws -> Bool {
            let launch = try XCTUnwrap(PaneReattach.launch(replacing: view, session: session, identity: session.paneIdentity,
                                                           lead: ZmxLeadAttachment(claim: false)))
            return launch.command.contains("until [ -e")
        }
        XCTAssertTrue(try waits(), "a drop before the first layout can still beat the daemon")
        store.setRemoteConnection(.connected, forSession: session.id)
        XCTAssertFalse(try waits(), "an origin that sends no layout says nothing about the pane")
        _ = store.applyRemoteLayout(PresentationLayout(panes: [origin], primary: origin, shown: false),
                                    forSession: session.id, attach: lines)
        XCTAssertTrue(try waits())
        _ = store.remoteSessionEnded(forSession: session.id)
        XCTAssertFalse(try waits())
    }

    func testAQueuedHeldCallbackCannotCloseALocalReplacement() throws {
        let (session, view) = try replica()
        let callback = try XCTUnwrap(view.onExitHeld)
        store.toggleSplit(session.id)
        let local = try XCTUnwrap(session.splitPaneIdentity)
        let survivor = LiveSurface()
        session.splitSurface = survivor
        removeOriginPane(from: session)

        callback()
        view.handleProcessExit()

        XCTAssertTrue(session.surface === survivor)
        XCTAssertEqual(session.paneIdentity, local)
        XCTAssertEqual(survivor.teardownCount, 0)
        XCTAssertNotNil(store.session(withID: session.id))
    }

    func testAHideThatBeatTheNewPaneAppliesOnceItRuns() async throws {
        let (session, _) = try replica(reachable: true)
        session.surface = LiveSurface()
        let added = UUID()
        for shown in [true, false] {
            _ = store.applyRemoteLayout(PresentationLayout(panes: [origin, added], primary: origin, axis: "vertical", shown: shown),
                                        forSession: session.id, attach: lines)
        }
        XCTAssertTrue(session.isSplit)
        let services = agtermApp.SurfaceServices(library: library, actions: AppActions(library: library),
                                                 zmxForegroundResolver: nil, spawnRegistry: nil,
                                                 launchContext: agtermApp.LaunchSpawnContext())
        let view = agtermApp.makeSplitSurface(for: session, store: store, env: [:], services: services)
        session.splitSurface = view
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 320), styleMask: [], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        addTeardownBlock { window.orderOut(nil) }
        XCTAssertTrue(view.isRealized)

        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }

        XCTAssertFalse(session.isSplit)
    }
}
