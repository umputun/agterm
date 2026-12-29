import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerAttachedRestoreTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private var transport: StreamTransport!
    private let originSession = "0E2B7C1A-5D4F-4E3B-9A61-7C2D8F0B1A23"
    private let pageID = "5A1E7C2B-3D4F-4E5A-8B6C-7D8E9F0A1B2C"
    private let endpoint = ControlZmxEndpoint(executable: "/Applications/agterm.app/zmx", socketDirectory: "/tmp/agterm-zmx-abc")

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-attached-restore-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
    }

    override func tearDown() async throws {
        settings = nil
        transport = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        stateDir = nil
        try await super.tearDown()
    }

    func testARowItsOriginLeavesOutButStillClaimsIsNotEnded() async throws {
        let runner = ScriptedRunner([tree(sessions: ""), inventory(complete: true, claimedBy: originSession.lowercased())])
        let (server, _, row) = try makeServer(runner)

        await server.checkRestoredOrigin("buildbox")

        XCTAssertFalse(row.ended, "a closed window's session is still claimed there")
        XCTAssertFalse(row.awaitsOriginCheck)
        XCTAssertTrue(try XCTUnwrap(runner.invocations.last?.last).contains("list"))
    }

    func testAnIncompleteInventoryEndsNothing() async throws {
        let runner = ScriptedRunner([tree(sessions: ""), inventory(complete: false, claimedBy: nil)])
        let (server, _, row) = try makeServer(runner)

        await server.checkRestoredOrigin("buildbox")

        XCTAssertFalse(row.ended)
        XCTAssertNil(server.restoredOriginChecks["buildbox"])
    }

    func testARowWhoseSessionIsGoneFromTheOriginCloses() async throws {
        let runner = ScriptedRunner([tree(sessions: ""), inventory(complete: true, claimedBy: "another")])
        let (server, store, row) = try makeServer(runner)

        await server.checkRestoredOrigin("buildbox")

        XCTAssertNil(store.session(withID: row.id))
        XCTAssertTrue(row.remotePresentation?.originEnded == true)
        XCTAssertNil(server.remoteClients[row.id])
    }

    func testARestoredSessionAServerLostStaysAndReadsEnded() async throws {
        let runner = ScriptedRunner([tree(sessions: ""), inventory(complete: true, claimedBy: "another")])
        let (server, store, row) = try makeServer(runner, headless: true)
        RemoteEndBook.shared.settle(pane: row.paneIdentity, session: row.id, host: "buildbox", name: "c")
        addTeardownBlock { @MainActor in RemoteEndBook.shared.clear(session: row.id) }

        await server.checkRestoredOrigin("buildbox")

        XCTAssertNotNil(store.session(withID: row.id))
        XCTAssertFalse(row.awaitsOriginCheck)
        XCTAssertNotNil(RemoteEndBook.shared.notice(pane: row.paneIdentity))
        XCTAssertEqual(runner.invocations.count, 1, "the second question is another login")
    }

    func testAnUnreachableHostLeavesATerminalRowAttachingAndTriesAgain() async throws {
        let (server, store, row) = try makeServer(ScriptedRunner([]))

        await server.checkRestoredOrigin("buildbox")

        XCTAssertFalse(row.ended)
        XCTAssertTrue(row.awaitsOriginCheck)
        XCTAssertEqual(server.restoredOriginChecks["buildbox"], 1)
        store.closeSession(row.id)
    }

    func testARowRestoredWhileAPageIsFetchedIsCheckedToo() async throws {
        let runner = ScriptedRunner([tree(sessions: ""), pageAttach, tree(sessions: ""), inventory(complete: true, claimedBy: "another")])
        let (server, store, _) = try makeServer(runner, page: true)
        let late = LateRow { [unowned self] in try? addRow(to: store, remoteSession: UUID().uuidString) }
        runner.beforeCall = { call in
            if call == 1 { await late.arrive() }
        }

        await server.checkRestoredOrigin("buildbox")

        let row = try XCTUnwrap(late.row)
        XCTAssertNil(store.session(withID: row.id))
        XCTAssertNil(server.restoredOriginChecks["buildbox"])
    }

    func testAPageClosedWhileItIsFetchedIsCheckedAgainOnUndo() async throws {
        let runner = ScriptedRunner([tree(sessions: ""), pageAttach])
        let (server, store, row) = try makeServer(runner, page: true)
        let closing = LateRow { store.softCloseSession(row.id) ? row : nil }
        runner.beforeCall = { call in
            if call == 1 { await closing.arrive() }
        }

        await server.checkRestoredOrigin("buildbox")
        XCTAssertNil(server.restoredOriginChecks["buildbox"])
        XCTAssertTrue(store.undoPendingClose())
        server.remoteRowVisibilityChanged(row, shown: true)

        XCTAssertEqual(server.restoredOriginChecks["buildbox"], 0)
        XCTAssertNil(server.remoteClients[row.id], "its stream starts once the page is back")
        store.closeSession(row.id)
    }

    // the reply was credited to the closed window's row, so the reopened one read as failed over a working page
    func testAPageWhoseWindowIsReopenedWhileItIsFetchedIsNotMarkedFailed() async throws {
        let runner = ScriptedRunner([tree(sessions: ""), pageAttach, tree(sessions: ""), pageAttach])
        let (server, store, row) = try makeServer(runner, page: true)
        let window = try XCTUnwrap(library.windowID(for: store))
        let reopened = LateRow { [unowned self] in
            store.save()
            library.closeWindow(window)
            return library.loadStore(for: window)?.session(withID: row.id)
        }
        runner.beforeCall = { call in
            if call == 1 { await reopened.arrive() }
        }

        await server.checkRestoredOrigin("buildbox")

        let shown = try XCTUnwrap(reopened.row)
        XCTAssertFalse(shown === row)
        XCTAssertNotNil(shown.htmlOverlay)
        XCTAssertFalse(shown.awaitsOriginCheck)
        if case .failed(let reason) = shown.remotePresentation?.connection { XCTFail("a working page reads failed: \(reason)") }
        library.store(for: window)?.closeSession(shown.id)
    }

    // the relaunched origin refuses the stream and never says the session ended
    func testAPaneWaitingForASessionItsOriginLostClosesTheRow() async throws {
        for (claimant, closes) in [(originSession.lowercased(), false), ("another", true)] {
            let runner = ScriptedRunner([tree(sessions: ""), inventory(complete: true, claimedBy: claimant)])
            let (server, store, row) = try makeServer(runner)
            row.awaitsOriginCheck = false
            server.startRemotePresentation(for: row)
            try startWaiting(row, in: store)
            XCTAssertEqual(server.waitingOriginChecks, [])
            transport.closes.last?("no such session")
            XCTAssertEqual(server.waitingOriginChecks, [row.id])

            for _ in 0..<1000 where !server.waitingOriginChecks.isEmpty { await Task.yield() }

            XCTAssertEqual(server.waitingOriginChecks, [])
            XCTAssertEqual(store.session(withID: row.id) == nil, closes)
        }
    }

    // the closed window refuses the stream, so no layout says that its split went first
    func testAWaitingSplitItsClosedWindowNoLongerClaimsClosesAlone() async throws {
        let split = UUID(), splitDaemon = "agterm-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb3"
        for stillClaimed in [true, false] {
            let claims = ["agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa3"] + (stillClaimed ? [splitDaemon] : [])
            let runner = ScriptedRunner([tree(sessions: ""), inventory(complete: true, claimedBy: originSession, daemons: claims)])
            let (server, store, row) = try makeServer(runner, split: (split, splitDaemon))
            row.awaitsOriginCheck = false
            server.startRemotePresentation(for: row)
            try startWaiting(row, in: store)
            let view = try startWaiting(row, in: store, split: true)
            transport.closes.last?("no such session")

            for _ in 0..<1000 where !server.waitingOriginChecks.isEmpty { await Task.yield() }

            XCTAssertEqual(view.isDestroyed, !stillClaimed)
            XCTAssertEqual(row.hasSplit, stillClaimed)
            XCTAssertNotNil(store.session(withID: row.id))
        }
    }

    // agterm-server keeps a session it lost in a reboot, with no claim for it
    func testAPaneWaitingForASessionAServerLostAttachesWithoutTheWait() async throws {
        let runner = ScriptedRunner([tree(sessions: ""), inventory(complete: true, claimedBy: "another")])
        let (server, store, row) = try makeServer(runner, headless: true)
        row.awaitsOriginCheck = false
        let view = try startWaiting(row, in: store)
        var attached: [GhosttySurfaceView] = []
        PaneLead.reconnect = { old, _, _ in
            attached.append(old)
            return true
        }
        addTeardownBlock { @MainActor in PaneLead.reconnect = nil }

        await server.checkWaitingOrigin(row.id)

        XCTAssertNotNil(store.session(withID: row.id))
        XCTAssertEqual(attached, [view])
    }

    // each check is up to two logins, and each login is a prompt from a confirming agent
    func testARefusedLoginStartsNoOtherLogin() async throws {
        for refusedDuringCheck in [false, true] {
            let runner = ScriptedRunner([tree(sessions: ""), inventory(complete: true, claimedBy: "another")])
            let (server, store, row) = try makeServer(runner)
            row.awaitsOriginCheck = false
            try startWaiting(row, in: store)
            let id = row.id
            let refuse: @MainActor @Sendable () -> Void = {
                store.setRemoteConnection(.failed(RemotePresentationConnection.agentRefusedReason), forSession: id)
            }
            if refusedDuringCheck {
                runner.beforeCall = { call in
                    if call == 0 { await refuse() }
                }
            } else {
                refuse()
            }

            server.settleWaitingPanes(of: id)
            for _ in 0..<1000 where !server.waitingOriginChecks.isEmpty { await Task.yield() }

            XCTAssertEqual(server.waitingOriginChecks, [])
            XCTAssertEqual(runner.invocations.count, refusedDuringCheck ? 1 : 0)
        }
    }

    func testAnOriginThatSendsNoLayoutsGetsAWaitingPaneAttachedWithoutTheWait() throws {
        for waitsFirst in [true, false] {
            let (server, store, row) = try makeServer(ScriptedRunner([]))
            let view = waitsFirst ? try startWaiting(row, in: store) : nil
            var attached: [GhosttySurfaceView] = []
            PaneLead.reconnect = { old, _, _ in
                attached.append(old)
                return true
            }
            addTeardownBlock { @MainActor in PaneLead.reconnect = nil }
            server.startRemotePresentation(for: row)
            for (rev, body) in [PresentationFrame.Body.hello(PresentationHello(version: 1, kinds: ["status"], mode: .mirror)),
                                .snapshot(PresentationSnapshot(status: nil, hud: nil))].enumerated() {
                transport.lines.last?(Data(try PresentationCodec.encode(PresentationFrame(gen: 1, rev: rev, body: body)).dropLast()))
            }
            let late = waitsFirst ? nil : try startWaiting(row, in: store)
            if !waitsFirst { server.settleWaitingPanes(of: row.id) }

            XCTAssertEqual(attached, [try XCTUnwrap(view ?? late)])
            XCTAssertFalse(row.remotePresentation?.originMayStart(local: row.paneIdentity) == true)
        }
    }

    @discardableResult
    private func startWaiting(_ row: Session, in store: AppStore, split: Bool = false) throws -> GhosttySurfaceView {
        let pane = split ? try XCTUnwrap(row.splitPaneIdentity) : row.paneIdentity
        let services = agtermApp.SurfaceServices(library: library, actions: AppActions(library: library),
                                                 zmxForegroundResolver: nil, spawnRegistry: nil,
                                                 launchContext: agtermApp.LaunchSpawnContext())
        let env = ["AGTERM_PANE_ID": pane.uuidString]
        let view = split ? agtermApp.makeSplitSurface(for: row, store: store, env: env, services: services)
            : agtermApp.makeSurface(for: row, store: store, env: env, services: services)
        if split { row.splitSurface = view } else { row.surface = view }
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n1", claim: false), pane: pane)
        XCTAssertTrue(ZmxLeadBook.shared.setAwaitsDaemon(true, nonce: "n1", pane: pane))
        store.remotePaneHeld(pane, forSession: row.id)
        addTeardownBlock { @MainActor in ZmxLeadBook.shared.forget(pane: pane) }
        return view
    }

    private func makeServer(_ runner: ScriptedRunner, page: Bool = false, headless: Bool = false,
                            split: (pane: UUID, daemon: String)? = nil) throws -> (ControlServer, AppStore, Session) {
        let server = ControlServer(library: library, actions: AppActions(library: library), settingsModel: settings,
                                   identity: AppIdentity(version: "9.9.9", commit: "testsha"), remoteRunner: runner,
                                   socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
        transport = StreamTransport()
        server.remoteTransport = transport
        addTeardownBlock { @MainActor in server.stopRemotePresentations() }
        let store = try XCTUnwrap(library.activeStore)
        let row = try addRow(to: store, remoteSession: originSession, page: page, headless: headless, split: split)
        return (server, store, row)
    }

    private func addRow(to store: AppStore, remoteSession: String, page: Bool = false, headless: Bool = false,
                        split: (pane: UUID, daemon: String)? = nil) throws -> Session {
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let row = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(), remoteHost: "buildbox",
                                                 remoteSessionID: remoteSession, content: page ? .page : .terminal))
        var daemons = page ? [:] : [row.paneIdentity: "agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa3"]
        if let split {
            row.createSplitTerminal(id: split.pane)
            (row.hasSplit, row.isSplit) = (true, true)
            daemons[split.pane] = split.daemon
        }
        store.bindRemote(RemoteBinding(remoteSessionID: remoteSession, daemonsByLocalPane: daemons, presentationVersion: 1,
                                       origin: RemoteBinding.Origin(host: "buildbox", endpoint: endpoint, sessionName: "c"),
                                       originHeadless: headless),
                         forSession: row.id)
        row.awaitsOriginCheck = true
        return row
    }

    private var pageAttach: RemoteCommandResult { pageAttach(source: #"{"file":{"path":"/srv/report.html","grantRoot":"/srv"}}"#) }

    private func pageAttach(source: String) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"id":"\#(originSession)","companionPage":{"#
            + #""page":"\#(pageID)","token":"tok-1","source":\#(source),"#
            + #""identity":"report.html","chromeless":false,"javascript":true,"navigation":false,"browse":false,"#
            + #""persistent":false,"follow":false}}}"#, stderr: "")
    }

    private func session(_ id: String, panes: String = #"{"pane":"left","daemon":"agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa3"}"#) -> String {
        #"{"id":"\#(id)","name":"c","windowID":"w1","windowName":"main","workspaceID":"ws1","workspaceName":"work","#
            + #""cwd":"/repo","panes":[\#(panes)]}"#
    }

    private func tree(sessions: String) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"remote":{"#
            + #""endpoint":{"executable":"/Applications/agterm.app/zmx","socketDirectory":"/tmp/agterm-zmx-abc"},"#
            + #""sessions":[\#(sessions)]}}}"#, stderr: "")
    }

    private func inventory(complete: Bool, claimedBy sessionID: String?, daemons: [String] = ["agterm-x"]) -> RemoteCommandResult {
        let claim = sessionID.map { #","sessionID":"\#($0)""# } ?? ""
        let entries = daemons.map { #"{"daemon":"\#($0)","state":"running","observation":"running""# + claim + "}" }.joined(separator: ",")
        return RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"zmx":{"#
            + #""restore":{"configured":"live","requestedAtLaunch":"live","active":"live","restartRequired":false},"#
            + #""inventoryComplete":\#(complete),"entries":["# + entries + "]}}}", stderr: "")
    }
}

@MainActor
private final class LateRow {
    private(set) var row: Session?
    private let add: () -> Session?

    init(add: @escaping () -> Session?) { self.add = add }

    func arrive() { row = add() }
}
