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

    func testRetryingRemoteLinksProbesAWaitingPaneBeforeItsBackoff() async throws {
        let (session, view) = try replica()
        let probe = Probe(status: 255)
        let server = server(runner: probe)
        let frozen = Date()
        server.hudClock = { frozen }
        let book = RemoteReconnectBook.shared

        server.waitToReconnect(view, cover: false, reclaim: nil)
        server.tickReconnects()
        for _ in 0..<200 where book.entries[session.paneIdentity]?.probing != false {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(probe.argvs.count, 1)
        server.tickReconnects()
        XCTAssertEqual(book.entries[session.paneIdentity]?.probing, false, "the next probe waits for its backoff")

        server.retryRemoteLinksNow()
        for _ in 0..<200 where probe.argvs.count < 2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(probe.argvs.count, 2)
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

    func testAReattachNamesTheAttachItTakesTheLeadBackFrom() throws {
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

        XCTAssertTrue(agtermApp.reattachPane(view, claim: false, reclaim: "n1", services: services))

        XCTAssertEqual(ZmxLeadBook.shared.states[session.paneIdentity]?.attachment.reclaim, "n1")
    }

    func testAnAttachThatDidNotStartKeepsThePaneWaitingAndHeld() async throws {
        let (session, view) = try replica()
        let server = server(probe: 0)
        let attempted = expectation(description: "attempted")
        PaneLead.reconnect = { _, _, _ in
            attempted.fulfill()
            return false
        }
        store.remotePaneHeld(session.paneIdentity, forSession: session.id)

        server.waitToReconnect(view, cover: false, reclaim: "n1")
        server.tickReconnects()
        await fulfillment(of: [attempted], timeout: 2)

        XCTAssertTrue(RemoteReconnectBook.shared.waiting(pane: session.paneIdentity))
        XCTAssertEqual(RemoteReconnectBook.shared.entries[session.paneIdentity]?.reclaim, "n1")
        XCTAssertTrue(store.remotePaneIsHeld(session.paneIdentity, forSession: session.id))
        XCTAssertEqual(RemoteReconnectBook.shared.entries[session.paneIdentity]?.failures, 1)
    }

    func testARowClosedForUndoKeepsWaitingAndAttachesOnceRestored() async throws {
        let (session, view) = try replica()
        let server = server(probe: 0)
        var attached: [GhosttySurfaceView] = []
        PaneLead.reconnect = { old, _, _ in
            attached.append(old)
            return true
        }
        let book = RemoteReconnectBook.shared
        XCTAssertTrue(store.softCloseSession(session.id, grace: 60))

        server.waitToReconnect(view, cover: false, reclaim: nil)
        server.tickReconnects()
        try await settleProbe(session.paneIdentity)
        XCTAssertTrue(book.waiting(pane: session.paneIdentity))
        XCTAssertTrue(attached.isEmpty)

        XCTAssertTrue(store.undoPendingClose())
        book.retryNow(pane: session.paneIdentity, now: Date())
        server.tickReconnects()
        try await settleProbe(session.paneIdentity)

        XCTAssertEqual(attached, [view])
        XCTAssertFalse(book.waiting(pane: session.paneIdentity))
    }

    private func settleProbe(_ pane: UUID) async throws {
        for _ in 0..<100 where RemoteReconnectBook.shared.entries[pane]?.probing == true {
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    func testAFailedProbesReasonIsOnThePanesTreeNodeUntilTheWaitEnds() async throws {
        let (session, view) = try replica()
        let server = server(runner: Probe(status: 255, stderr: "Host key verification failed.\r\n"))
        PaneLead.reconnect = { _, _, _ in true }
        func leftNode() -> ControlSurfaceNode? {
            store.controlTree(paneForeground: { _ in nil }).workspaces.flatMap(\.sessions)
                .first { $0.id == session.id.uuidString }?.surfaces?.first { $0.kind == "left" }
        }
        XCTAssertNil(leftNode()?.reconnect)

        server.waitToReconnect(view, cover: false, reclaim: nil)
        server.tickReconnects()
        try await settleProbe(session.paneIdentity)

        XCTAssertEqual(leftNode()?.reconnect, ControlReconnect(failures: 1, reason: "Host key verification failed."))

        RemoteReconnectBook.shared.cancel(pane: session.paneIdentity)
        XCTAssertNotNil(leftNode())
        XCTAssertNil(leftNode()?.reconnect)
    }

    func testAHostThatDoesNotAnswerKeepsThePaneWaiting() async throws {
        let (session, view) = try replica()
        let server = server(probe: 255)
        PaneLead.reconnect = { _, _, _ in
            XCTFail("no attach before the host answers")
            return true
        }

        server.waitToReconnect(view, cover: false, reclaim: nil)
        server.tickReconnects()
        let book = RemoteReconnectBook.shared
        for _ in 0..<100 where book.entries[session.paneIdentity]?.probing == true {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(book.entries[session.paneIdentity]?.failures, 1)
        XCTAssertTrue(book.waiting(pane: session.paneIdentity))
    }

    func testAPaneThatClosedWhileWaitingIsDropped() throws {
        let (session, view) = try replica()
        let server = server(probe: 0)
        PaneLead.reconnect = { _, _, _ in
            XCTFail("a closed pane is never attached")
            return true
        }
        server.waitToReconnect(view, cover: false, reclaim: nil)

        session.surface = nil
        server.tickReconnects()

        XCTAssertFalse(RemoteReconnectBook.shared.waiting(pane: session.paneIdentity))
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

    private func heldPane(_ identity: UUID) -> CatalogPane {
        CatalogPane(identity: identity, daemon: ZmxSupport.daemonName(for: identity),
                    endpoint: ControlZmxEndpoint(executable: "/zmx", socketDirectory: "/run/zmx"), held: true)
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
        session.splitPaneIdentity = split
        session.splitSurface = splitView
        session.hasSplit = true
        return (session, view, splitView)
    }

    // regression: an ended catalog row's waiting pane reconnected, and the replace tore down its last screen
    func testAnEndedRowsPanesStopWaitingAndKeepTheirScreens() async throws {
        let (session, view, splitView) = try catalogRow()
        let server = server(probe: 0)
        PaneLead.reconnect = { _, _, _ in
            XCTFail("an ended row's pane is never attached again")
            return true
        }
        let book = RemoteReconnectBook.shared
        let split = try XCTUnwrap(session.splitPaneIdentity)
        defer { book.cancel(pane: split) }
        server.waitToReconnect(view, cover: false, reclaim: nil)
        server.waitToReconnect(splitView, cover: false, reclaim: nil)
        XCTAssertTrue(book.waiting(pane: split))

        session.ended = true
        server.tickReconnects()

        XCTAssertFalse(book.waiting(pane: session.paneIdentity))
        XCTAssertFalse(book.waiting(pane: split))
        XCTAssertTrue(session.surface === view)
        XCTAssertTrue(session.splitSurface === splitView)
    }

    func testAnExitAttachesTheRunningPaneAgainButNotOneItsOriginHoldsStopped() throws {
        let (session, view, splitView) = try catalogRow()
        splitView.isSplitPane = true
        var reattached: [GhosttySurfaceView] = []
        PaneLead.reattach = { view, _ in reattached.append(view) }
        defer { PaneLead.reattach = nil }
        let split = try XCTUnwrap(session.splitPaneIdentity)
        session.catalogPanes = [split: heldPane(split)]

        agtermApp.handlePaneExit(splitView, store: store, sessionID: session.id, library: library)
        agtermApp.handlePaneExit(view, store: store, sessionID: session.id, library: library)

        XCTAssertEqual(reattached.count, 1)
        XCTAssertTrue(reattached.first === view)
        XCTAssertTrue(session.hasSplit && session.splitSurface === splitView)
    }

    func testAPaneItsOriginHoldsStoppedStopsWaitingWhileItsSiblingReconnects() async throws {
        let (session, view, splitView) = try catalogRow()
        let server = server(probe: 0)
        var reconnected: [GhosttySurfaceView] = []
        PaneLead.reconnect = { view, _, _ in
            reconnected.append(view)
            return true
        }
        let book = RemoteReconnectBook.shared
        let split = try XCTUnwrap(session.splitPaneIdentity)
        defer { book.cancel(pane: split); book.cancel(pane: session.paneIdentity) }
        server.waitToReconnect(view, cover: false, reclaim: nil)
        server.waitToReconnect(splitView, cover: false, reclaim: nil)

        session.catalogPanes = [split: heldPane(split)]
        server.tickReconnects()
        for _ in 0..<50 where reconnected.isEmpty { await Task.yield() }

        XCTAssertFalse(book.waiting(pane: split))
        XCTAssertTrue(reconnected.allSatisfy { $0 === view })
        XCTAssertTrue(session.splitSurface === splitView)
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

    func testAnEndedRowsLiveScratchKeepsWaitingForItsHost() async throws {
        let (session, _, _) = try catalogRow()
        let scratch = UUID()
        session.scratchDaemon = Session.ScratchDaemon(identity: scratch, shown: true)
        let scratchView = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), backedByZmx: false)
        session.scratchSurface = scratchView
        session.ended = true
        let probe = Probe(status: 255)
        let server = server(runner: probe)
        let book = RemoteReconnectBook.shared
        defer { book.cancel(pane: scratch) }

        book.wait(pane: scratch, session: session.id, host: "mini", cover: false, now: server.hudClock())
        server.tickReconnects()
        try await settleProbe(scratch)

        XCTAssertEqual(probe.argvs.count, 1)
        XCTAssertTrue(book.waiting(pane: scratch))
    }

    // regression: a probe answering before the fresh catalog arrived replaced the held screen of a row that had ended
    func testACatalogRowWaitsForAFreshCatalogBeforeAttachingAgain() async throws {
        let (session, view, _) = try catalogRow()
        let server = server(probe: 0)
        var attached: [GhosttySurfaceView] = []
        PaneLead.reconnect = { old, _, _ in
            attached.append(old)
            return true
        }
        let book = RemoteReconnectBook.shared
        server.waitToReconnect(view, cover: false, reclaim: nil)

        for state in [RemoteCatalogMirror.State.connecting, .disconnected("lost")] {
            store.catalogState = state
            book.retryNow(pane: session.paneIdentity, now: Date())
            server.tickReconnects()
            try await settleProbe(session.paneIdentity)
            XCTAssertTrue(attached.isEmpty, "\(state)")
            XCTAssertTrue(book.waiting(pane: session.paneIdentity), "\(state)")
            XCTAssertTrue(session.surface === view, "\(state)")
        }

        store.catalogState = .connected
        book.retryNow(pane: session.paneIdentity, now: Date())
        server.tickReconnects()
        try await settleProbe(session.paneIdentity)

        XCTAssertEqual(attached, [view])
        XCTAssertFalse(book.waiting(pane: session.paneIdentity))
    }

    func testAProbeThatReturnsAfterTheCatalogDroppedKeepsThePaneWaiting() async throws {
        let (session, view, _) = try catalogRow()
        store.catalogState = .connected
        let probe = GatedProbe()
        let server = server(runner: probe)
        PaneLead.reconnect = { _, _, _ in
            XCTFail("a pane whose catalog dropped during its probe is never attached")
            return true
        }
        let book = RemoteReconnectBook.shared
        server.waitToReconnect(view, cover: false, reclaim: nil)
        server.tickReconnects()
        for _ in 0..<200 where !probe.inFlight {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(probe.inFlight)

        store.catalogState = .disconnected("lost")
        probe.release()
        try await settleProbe(session.paneIdentity)

        XCTAssertTrue(book.waiting(pane: session.paneIdentity))
        XCTAssertTrue(session.surface === view)
    }

    func testACatalogScratchIsProbedAndLeavesTheBookWhileTheCatalogIsDown() async throws {
        let (session, _, _) = try catalogRow()
        let scratch = UUID()
        session.scratchDaemon = Session.ScratchDaemon(identity: scratch, shown: true)
        session.scratchSurface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), backedByZmx: false)
        store.catalogState = .disconnected("lost")
        let probe = Probe(status: 0)
        let server = server(runner: probe)
        PaneLead.reconnect = { _, _, _ in
            XCTFail("a scratch reattaches through the mirror")
            return true
        }
        let book = RemoteReconnectBook.shared
        defer { book.cancel(pane: scratch) }

        book.wait(pane: scratch, session: session.id, host: "mini", cover: false, now: server.hudClock())
        server.tickReconnects()
        try await settleProbe(scratch)

        XCTAssertEqual(probe.argvs.count, 1)
        XCTAssertFalse(book.waiting(pane: scratch))
    }

    func testAnAttachedRowsOriginScratchParksAndAttachesAgainOnceItsOriginAnswers() async throws {
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp", remoteHost: "mini"))
        let primary = UUID()
        let scratch = UUID()
        store.bindRemote(RemoteBinding(remoteSessionID: "origin", daemonsByLocalPane: [session.paneIdentity: ZmxSupport.daemonName(for: primary)],
                                       presentationVersion: 1,
                                       origin: RemoteBinding.Origin(host: "mini", endpoint: ControlZmxEndpoint(executable: "/a/zmx",
                                                                                                               socketDirectory: "/tmp/z"),
                                                                    sessionName: "c")),
                         forSession: session.id)
        let server = server(probe: 0)
        store.applyRemoteLayout(PresentationLayout(panes: [primary], primary: primary, shown: false, scratch: scratch, scratchShown: true),
                                forSession: session.id, attach: server)
        let client = try XCTUnwrap(session.scratchClientIdentity)
        pane = client
        defer { ZmxLeadBook.shared.forget(pane: client) }
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), env: ["AGTERM_PANE_ID": client.uuidString],
                                      backedByZmx: false)
        view.watermarkSession = session
        session.scratchSurface = view
        session.scratchCommand = nil
        let generation = session.scratchGeneration
        let local = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        let localView = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), backedByZmx: false)
        localView.watermarkSession = local
        local.scratchSurface = localView

        var reasons: [String?] = []
        library.onControlEvent = { if $0.kind == .progress { reasons.append($0.payload.reason) } }
        store.reportProgress(.update(PaneProgress(state: .set, percent: 42)), token: view.paneToken, session: session)

        XCTAssertFalse(server.remoteScratchStopped(localView, reason: .exited))
        XCTAssertTrue(server.remoteScratchStopped(view, reason: .exited))
        XCTAssertEqual(reasons, [nil, "exited"])
        XCTAssertTrue(RemoteReconnectBook.shared.waiting(pane: client))
        server.tickReconnects()
        for _ in 0..<200 where session.scratchGeneration == generation {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertEqual(session.scratchGeneration, generation + 1)
        XCTAssertNil(session.scratchSurface)
        XCTAssertTrue(session.scratchCommand?.contains(ZmxSupport.daemonName(for: scratch)) == true, session.scratchCommand ?? "")
        XCTAssertTrue(session.scratchActive)
    }

    func testAnOriginScratchThatLedTakesItsLeadBackOnReconnect() async throws {
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp", remoteHost: "mini"))
        let primary = UUID()
        let origin = RemoteBinding.Origin(host: "mini", endpoint: ControlZmxEndpoint(executable: "/a/zmx", socketDirectory: "/tmp/z"),
                                          sessionName: "c")
        store.bindRemote(RemoteBinding(remoteSessionID: "origin", daemonsByLocalPane: [session.paneIdentity: ZmxSupport.daemonName(for: primary)],
                                       presentationVersion: 1, origin: origin), forSession: session.id)
        let server = server(probe: 0)
        store.applyRemoteLayout(PresentationLayout(panes: [primary], primary: primary, shown: false, scratch: UUID(), scratchShown: true),
                                forSession: session.id, attach: server)
        let client = try XCTUnwrap(session.scratchClientIdentity)
        pane = client
        defer { ZmxLeadBook.shared.forget(pane: client) }
        let nonce = try XCTUnwrap(ZmxLeadBook.shared.states[client]?.attachment.nonce)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;\(nonce):leader:1")), pane: client)
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), env: ["AGTERM_PANE_ID": client.uuidString],
                                      backedByZmx: false)
        view.watermarkSession = session
        session.scratchSurface = view
        session.scratchCommand = nil
        let generation = session.scratchGeneration
        var reasons: [String?] = []
        library.onControlEvent = { if $0.kind == .progress { reasons.append($0.payload.reason) } }
        store.reportProgress(.update(PaneProgress(state: .set, percent: 42)), token: view.paneToken, session: session)

        XCTAssertTrue(server.remoteScratchStopped(view, reason: .linkLost))
        XCTAssertEqual(reasons, [nil, "link-lost"])
        server.tickReconnects()
        for _ in 0..<200 where session.scratchGeneration == generation {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertTrue(session.scratchCommand?.contains("ZMX_MANAGED_RECLAIM=\(nonce)") == true, session.scratchCommand ?? "")
    }

    func testAnEndedRowClosesItsOriginScratchWhetherParkedOrRunning() throws {
        for parked in [true, false] {
            let workspace = try XCTUnwrap(store.currentWorkspaceID)
            let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp", remoteHost: "mini"))
            let primary = UUID()
            let origin = RemoteBinding.Origin(host: "mini", endpoint: ControlZmxEndpoint(executable: "/a/zmx", socketDirectory: "/tmp/z"),
                                              sessionName: "c")
            store.bindRemote(RemoteBinding(remoteSessionID: "origin", daemonsByLocalPane: [session.paneIdentity: ZmxSupport.daemonName(for: primary)],
                                           presentationVersion: 1, origin: origin), forSession: session.id)
            let server = server(probe: 0)
            store.applyRemoteLayout(PresentationLayout(panes: [primary], primary: primary, shown: false, scratch: UUID(), scratchShown: true),
                                    forSession: session.id, attach: server)
            let client = try XCTUnwrap(session.scratchClientIdentity)
            defer { ZmxLeadBook.shared.forget(pane: client) }
            let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), env: ["AGTERM_PANE_ID": client.uuidString],
                                          backedByZmx: false)
            view.watermarkSession = session
            session.scratchSurface = view
            if parked { XCTAssertTrue(server.remoteScratchStopped(view, reason: .linkLost)) }

            _ = store.remoteSessionEnded(forSession: session.id)

            XCTAssertNil(session.scratchSurface, "parked: \(parked)")
            XCTAssertTrue(view.isDestroyed, "parked: \(parked)")
            XCTAssertFalse(session.scratchActive, "parked: \(parked)")
            XCTAssertNil(session.scratchDaemon, "parked: \(parked)")
            XCTAssertFalse(RemoteReconnectBook.shared.waiting(pane: client), "parked: \(parked)")
        }
    }

    func testAPaneAlreadyClosedWhenParkedIsNeverRegistered() throws {
        let (session, view) = try replica()
        let server = server(probe: 0)
        PaneLead.reconnect = { _, _, _ in
            XCTFail("a pane already closed is never attached")
            return true
        }
        session.surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), backedByZmx: false)

        server.waitToReconnect(view, cover: false, reclaim: nil)

        XCTAssertFalse(RemoteReconnectBook.shared.waiting(pane: session.paneIdentity))
    }
}
