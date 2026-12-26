import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerAttachedForwardTests: XCTestCase {
    private static let endpoint = ControlZmxEndpoint(executable: "/Applications/agterm.app/zmx", socketDirectory: "/tmp/agterm-zmx-abc")
    private let originLeft = UUID()
    private let originRight = UUID()
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private var servers: [ControlServer] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-attached-forward-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
    }

    override func tearDown() async throws {
        for server in servers { server.stopRemotePresentations() }
        servers = []
        library.finalizeAllPendingCloses()
        settings = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        stateDir = nil
        try await super.tearDown()
    }

    func testATerminateWithNoAnswerIsUnknownClosesNothingAndIsNotSentAgain() async throws {
        let runner = ScriptedRunner([RemoteCommandResult(status: -1, stdout: "", stderr: "the remote did not answer in time")])
        let (server, store) = try makeServer(runner)
        let row = try attachedRow(in: store)

        let reply = try await run(server, ControlRequest(cmd: .sessionTerminate, target: row.id.uuidString))

        XCTAssertFalse(reply.ok)
        XCTAssertTrue(reply.error?.contains("unknown") == true, reply.error ?? "")
        XCTAssertTrue(store.session(withID: row.id) === row)
        XCTAssertEqual(runner.invocations.count, 1)
    }

    func testABatchTerminateSendsOneClosePerOriginAndNamesWhatFailedAndWhatClosed() async throws {
        let runner = ScriptedRunner([ok(ControlResult(closed: ["origin-1"])),
                                     RemoteCommandResult(status: -1, stdout: "", stderr: "no route to host")])
        let (server, store) = try makeServer(runner)
        let first = try attachedRow(in: store)
        let local = try XCTUnwrap(store.addSession(toWorkspace: try XCTUnwrap(store.currentWorkspaceID), cwd: NSHomeDirectory()))
        let other = try attachedRow(in: store, host: "otherbox", origin: "origin-2")

        let reply = try await run(server, ControlRequest(cmd: .sessionTerminate, target: first.id.uuidString,
                                                         args: ControlArgs(targets: [first, local, other].map(\.id.uuidString))))

        XCTAssertFalse(reply.ok)
        XCTAssertEqual(runner.invocations.count, 2)
        XCTAssertTrue(runner.invocations[0].contains("buildbox"))
        XCTAssertTrue(runner.invocations[1].contains("otherbox"))
        XCTAssertTrue(reply.error?.contains("otherbox") == true, reply.error ?? "")
        XCTAssertTrue(reply.error?.contains("closed") == true, reply.error ?? "")
        XCTAssertNil(store.session(withID: first.id))
        XCTAssertNil(store.session(withID: local.id))
        XCTAssertTrue(store.session(withID: other.id) === other)
        XCTAssertEqual(Set(reply.result?.closed ?? []), [first.id.uuidString, local.id.uuidString])
    }

    // a server scratch lost in a reboot never starts again, so a wait for it never ends
    func testOnlyAMacOriginsScratchIsWaitedFor() throws {
        let (server, _) = try makeServer(ScriptedRunner([]))
        let origin = RemoteBinding.Origin(host: "buildbox", endpoint: ControlZmxEndpoint(executable: "/a/zmx", socketDirectory: "/tmp/z"),
                                          sessionName: "c")
        for (daemon, waits) in [(ZmxSupport.daemonName(for: UUID()), true), (ZmxSupport.scratchDaemonName(for: UUID()), false)] {
            let client = UUID()
            defer { ZmxLeadBook.shared.forget(pane: client) }
            XCTAssertEqual(server.scratchAttach(origin, daemon: daemon, local: client).contains("until [ -e"), waits)
        }
    }

    // regression: two rows of one origin session gave their scratch surfaces the origin's scratch UUID as token and lead key
    func testTwoRowsOfOneOriginSessionGiveTheirScratchSurfacesTheirOwnKeys() throws {
        let (server, store) = try makeServer(ScriptedRunner([]))
        let rows = try [attachedRow(in: store), attachedRow(in: store)]
        let scratch = UUID()

        let views = rows.map { row in
            store.applyRemoteLayout(PresentationLayout(panes: [originLeft], primary: originLeft, shown: false, scratch: scratch,
                                                       scratchShown: true), forSession: row.id, attach: server)
            let view = agtermApp.makeScratchSurface(for: row, store: store, env: [:], suppressAutoFocus: true,
                                                    actions: AppActions(library: library))
            row.scratchSurface = view
            return view
        }
        let clients = try rows.map { try XCTUnwrap($0.scratchClientIdentity) }
        defer { clients.forEach { ZmxLeadBook.shared.forget(pane: $0) } }

        XCTAssertEqual(Set(clients).count, 2)
        XCTAssertEqual(views.map(\.paneToken), clients.map(\.uuidString))
        XCTAssertTrue(clients.allSatisfy { ZmxLeadBook.shared.states[$0] != nil })
        XCTAssertNil(ZmxLeadBook.shared.states[scratch])
        XCTAssertEqual(views.map(\.linkClickPane), [scratch, scratch])
        XCTAssertEqual(rows.map(\.originScratch), [scratch, scratch])
    }

    func testAKillAfterASwapHereSendsTheRoleThePaneHoldsOnTheOrigin() async throws {
        let runner = ScriptedRunner([ok()])
        let (server, store) = try makeServer(runner)
        let row = try attachedRow(in: store, split: true)
        store.applyRemoteLayout(PresentationLayout(panes: [originLeft, originRight], primary: originLeft, axis: "vertical", shown: true),
                                forSession: row.id, attach: server)
        XCTAssertNil(store.swapPanes(row.id, allowingUnrealized: true))

        let reply = try await run(server, ControlRequest(cmd: .zmxKill, target: row.id.uuidString, args: ControlArgs(force: true, pane: "left")))

        XCTAssertTrue(reply.ok, reply.error ?? "")
        XCTAssertTrue(line(runner, 0).lowercased().contains(
            "--pane right --pane-id \(originRight.uuidString.lowercased())"), line(runner, 0))
    }

    func testCloseSplitAfterASwapHereNamesThePaneShownOnTheRight() async throws {
        let runner = ScriptedRunner([ok()])
        let (server, store) = try makeServer(runner)
        let row = try attachedRow(in: store, split: true)
        store.applyRemoteLayout(PresentationLayout(panes: [originLeft, originRight], primary: originLeft, axis: "vertical", shown: true),
                                forSession: row.id, attach: server)
        XCTAssertNil(store.swapPanes(row.id, allowingUnrealized: true))

        let reply = try await run(server, ControlRequest(cmd: .sessionSplitClose, target: row.id.uuidString))

        XCTAssertTrue(reply.ok, reply.error ?? "")
        XCTAssertTrue(line(runner, 0).lowercased().contains("split close --target origin-1 --pane-id \(originLeft.uuidString.lowercased())"),
                      line(runner, 0))
    }

    func testABareToggleBringsBackAPaneClosedHereAndFailsWithoutTheStream() async throws {
        let runner = ScriptedRunner([ok(), ok()])
        let (server, store) = try makeServer(runner)
        let row = try attachedRow(in: store, split: true)
        store.setRemoteConnection(.connected, forSession: row.id)
        store.applyRemoteLayout(PresentationLayout(panes: [originLeft, originRight], primary: originLeft, axis: "vertical", shown: true),
                                forSession: row.id, attach: server)
        store.closeSplit(row.id)
        let toggle = ControlRequest(cmd: .sessionSplit, target: row.id.uuidString)

        store.setRemoteConnection(.failed("gone"), forSession: row.id)
        guard case .refused(let refusal)? = server.attachedRoute(toggle) else { return XCTFail("sent without the stream") }
        XCTAssertFalse(refusal.ok)

        store.setRemoteConnection(.connected, forSession: row.id)
        let id = row.id
        runner.beforeCall = { _ in
            await MainActor.run {
                store.setRemoteConnection(.failed("gone"), forSession: id)
                store.setRemoteConnection(.connected, forSession: id)
            }
        }
        let dropped = try await run(server, toggle)
        XCTAssertFalse(dropped.ok)
        XCTAssertFalse(row.hasSplit)

        runner.beforeCall = nil
        let reply = try await run(server, toggle)

        XCTAssertTrue(reply.ok, reply.error ?? "")
        XCTAssertTrue(line(runner, 0).contains("split visibility on"), line(runner, 0))
        XCTAssertTrue(row.isSplit)
        XCTAssertTrue(row.splitInitialCommand?.contains(ZmxSupport.daemonName(for: originRight)) == true, row.splitInitialCommand ?? "")
    }

    // regression: a split the origin opened while the stream was down was hidden there by a toggle meant to show one here
    func testABareToggleOnARowShowingNoSplitAsksToShowIt() async throws {
        let runner = ScriptedRunner([ok()])
        let (server, store) = try makeServer(runner)
        let row = try attachedRow(in: store)

        _ = try await run(server, ControlRequest(cmd: .sessionSplit, target: row.id.uuidString))

        XCTAssertTrue(line(runner, 0).contains("split visibility on"), line(runner, 0))
    }

    func testACompanionTheOriginDidNotEndOutlivesItsTerminatedParentHere() async throws {
        let runner = ScriptedRunner([ok(ControlResult(closed: ["origin-1"]))])
        let (server, store) = try makeServer(runner)
        let parent = try attachedRow(in: store)
        let companion = try attachedRow(in: store, origin: "origin-2")
        store.nest(companion.id, under: parent.id)

        let reply = try await run(server, ControlRequest(cmd: .sessionTerminate, target: parent.id.uuidString))

        XCTAssertTrue(reply.ok, reply.error ?? "")
        XCTAssertTrue(line(runner, 0).contains("session close --target origin-1"), line(runner, 0))
        XCTAssertFalse(line(runner, 0).contains("origin-2"), line(runner, 0))
        XCTAssertNil(store.session(withID: parent.id))
        XCTAssertTrue(store.session(withID: companion.id) === companion)
        XCTAssertNil(companion.parentID)
        XCTAssertEqual(reply.result?.closed, [parent.id.uuidString])
    }

    func testCheckedCloseLeavesAnAttachedSessionOpenWithoutContactingItsOrigin() async throws {
        let runner = ScriptedRunner([])
        let (server, store) = try makeServer(runner)
        let row = try attachedRow(in: store)

        let window = try XCTUnwrap(server.library.activeWindowID)
        let reply = await server.dispatch(ControlRequest(
            cmd: .sessionCloseChecked, target: row.id.uuidString, args: ControlArgs(window: window.uuidString, expectCompanions: [])))

        XCTAssertEqual(reply.error, "session.close.checked requires a local session and local companions")
        XCTAssertTrue(store.session(withID: row.id) === row)
        XCTAssertTrue(runner.invocations.isEmpty)
    }

    private func makeServer(_ runner: ScriptedRunner) throws -> (ControlServer, AppStore) {
        let server = ControlServer(library: library, actions: AppActions(library: library), settingsModel: settings,
                                   identity: AppIdentity(version: "9.9.9", commit: "testsha"), remoteRunner: runner,
                                   socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
        server.remoteCompanionPause = {}
        servers.append(server)
        return (server, try XCTUnwrap(library.activeStore))
    }

    private func attachedRow(in store: AppStore, host: String = "buildbox", origin: String = "origin-1",
                             headless: Bool = false, split: Bool = false) throws -> Session {
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let row = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(), remoteHost: host))
        var daemons = [row.paneIdentity: ZmxSupport.daemonName(for: originLeft)]
        if split {
            store.toggleSplit(row.id)
            daemons[try XCTUnwrap(row.splitPaneIdentity)] = ZmxSupport.daemonName(for: originRight)
        }
        store.bindRemote(RemoteBinding(remoteSessionID: origin, daemonsByLocalPane: daemons, presentationVersion: 1,
                                       origin: RemoteBinding.Origin(host: host, endpoint: Self.endpoint, sessionName: "c"),
                                       originHeadless: headless), forSession: row.id)
        return row
    }

    private func run(_ server: ControlServer, _ request: ControlRequest) async throws -> ControlResponse {
        let route = try XCTUnwrap(server.attachedRoute(request))
        return await server.runRemoteRoute(route)
    }

    private func line(_ runner: ScriptedRunner, _ index: Int) -> String {
        guard runner.invocations.indices.contains(index) else { return "" }
        return (runner.invocations[index].last ?? "").replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\\", with: "")
    }

    private func ok(_ result: ControlResult = ControlResult()) -> RemoteCommandResult {
        let data = (try? JSONEncoder().encode(ControlResponse(ok: true, result: result))) ?? Data()
        return RemoteCommandResult(status: 0, stdout: String(decoding: data, as: UTF8.self), stderr: "")
    }

    private func session(_ id: String) -> String {
        #"{"id":"\#(id)","name":"c","windowID":"w1","windowName":"main","workspaceID":"ws1","workspaceName":"work","#
            + #""cwd":"/repo","panes":[{"pane":"left","daemon":"agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa3"}]}"#
    }
}
