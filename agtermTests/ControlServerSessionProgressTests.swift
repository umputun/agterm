import XCTest
@testable import agterm
@testable import agtermCore

@MainActor
final class ControlServerSessionProgressTests: XCTestCase {
    private final class RealizedSurface: TerminalSurface {
        let paneToken: String
        let isRealized = true
        init(_ pane: UUID) { paneToken = pane.uuidString }
        func teardown() {}
        func promoteToPrimaryPane() {}
    }

    private var stateDir: URL!
    private var servers: [ControlServer] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-session-progress-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        for server in servers { server.stop() }
        servers.removeAll()
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    func testASetReadsBackThroughTheTreeAndTheProgressEvent() async throws {
        let fix = try fixture()
        let bootstrap = await fix.dispatcher.dispatch(ControlRequest(cmd: .eventsRead))
        let anchor = try XCTUnwrap(bootstrap?.result?.events)

        let response = await progress(fix, "set", 42)

        XCTAssertEqual(response?.ok, true, response?.error ?? "")
        XCTAssertEqual(response?.result?.pane, "left")
        XCTAssertEqual(try bar(fix), [ControlPaneProgress(pane: "left", state: "set", percent: 42)])
        let read = await fix.dispatcher.dispatch(ControlRequest(cmd: .eventsRead, args: ControlArgs(
            after: String(anchor.next), run: anchor.run.uuidString, kinds: ["progress"])))
        let event = try XCTUnwrap(read?.result?.events?.items.first)
        XCTAssertEqual(event.session, fix.session.id.uuidString)
        XCTAssertEqual(event.payload.transition, "started")
        XCTAssertEqual(event.payload.percent, 42)
    }

    func testARefreshUpdatesTheBarAndAClearRemovesIt() async throws {
        let fix = try fixture()
        _ = await progress(fix, "set", 42)

        _ = await progress(fix, "set", 60)
        let refreshed = [ControlPaneProgress(pane: "left", state: "set", percent: 60)]
        try await waitUntil { (try? bar(fix)) == refreshed }
        XCTAssertEqual(try bar(fix), refreshed)

        let cleared = await progress(fix, "clear")
        XCTAssertEqual(cleared?.ok, true, cleared?.error ?? "")
        XCTAssertNil(try bar(fix))
    }

    func testTheProgramsReportAndTheCommandShareOneBar() async throws {
        let fix = try fixture()
        fix.store.reportProgress(.update(PaneProgress(state: .set, percent: 42)), token: fix.session.paneIdentity.uuidString,
                                 session: fix.session)

        _ = await progress(fix, "pause")

        XCTAssertEqual(try bar(fix), [ControlPaneProgress(pane: "left", state: "pause", percent: nil)])
    }

    func testAWriteIsRefusedWhileProgressBarsAreOff() async throws {
        let fix = try fixture()
        fix.server.progressBarsOn = { false }

        let response = await progress(fix, "set", 42)

        XCTAssertEqual(response, ControlResponse(ok: false, error: "progress bars are off (progress-style = false)"))
        XCTAssertNil(try bar(fix))
    }

    func testAnUnknownPaneIDIsRefused() async throws {
        let fix = try fixture()

        let response = await progress(fix, "set", 42, paneID: "stale")

        XCTAssertEqual(response, ControlResponse(ok: false, error: "unknown pane id: stale"))
    }

    func testAMirroredReportReachesAnAttachedRowOnlyWhileProgressBarsAreOn() throws {
        let fix = try fixture()
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let row = try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(), remoteHost: "buildbox"))
        let originPane = UUID()
        fix.store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [row.paneIdentity: ZmxSupport.daemonName(for: originPane)],
                                           presentationVersion: 1),
                             forSession: row.id)
        let report = PresentationProgress(pane: originPane, state: "set", percent: 42, remaining: 15)
        let rowBar = { fix.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == row.id.uuidString }?.progress }

        fix.server.progressBarsOn = { false }
        fix.server.applyRemoteProgress(report, forSession: row.id)
        XCTAssertNil(rowBar())

        fix.server.progressBarsOn = { true }
        fix.server.applyRemoteProgress(report, forSession: row.id)
        XCTAssertEqual(rowBar(), [ControlPaneProgress(pane: "left", state: "set", percent: 42)])
    }

    func testAJobWriteReachesThePresentedOverlayOnlyWhileProgressBarsAreOn() throws {
        let fix = try fixture()
        let overlay = UUID()
        XCTAssertTrue(fix.store.openOverlay(fix.session.id, command: "ssh buildbox run-job j"))
        fix.session.overlaySurface = RealizedSurface(overlay)
        fix.session.setOverlayReplica(OverlayReplica(job: "j"), pane: nil)
        let write = PresentationJobProgress(job: "j", state: "set", percent: 42, remaining: 15)

        fix.server.progressBarsOn = { false }
        fix.server.applyRemoteJobProgress(write, forSession: fix.session.id)
        XCTAssertNil(fix.store.progressBook.current(overlay.uuidString))

        fix.server.progressBarsOn = { true }
        fix.server.applyRemoteJobProgress(write, forSession: fix.session.id)
        XCTAssertEqual(fix.store.progressBook.current(overlay.uuidString)?.progress, PaneProgress(state: .set, percent: 42))
    }

    private struct Fixture {
        let server: ControlServer
        let store: AppStore
        let session: Session
        let dispatcher: ControlDispatcher
    }

    private func progress(_ fix: Fixture, _ mode: String, _ percent: Int? = nil, paneID: String? = nil) async -> ControlResponse? {
        var args = ControlArgs(mode: mode, paneID: paneID)
        args.percent = percent
        return await fix.dispatcher.dispatch(ControlRequest(cmd: .sessionProgress, target: fix.session.id.uuidString, args: args))
    }

    // a percent change inside `ProgressBook.publishInterval` is queued and published by the store's ticker
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    private func bar(_ fix: Fixture) throws -> [ControlPaneProgress]? {
        let tree = try XCTUnwrap(fix.server.controlTree(window: nil).result?.tree)
        let node = tree.workspaces.flatMap(\.sessions).first { $0.id == fix.session.id.uuidString }
        return try XCTUnwrap(node).progress
    }

    private func fixture() throws -> Fixture {
        let library = WindowLibrary(directory: stateDir)
        let server = ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
            identity: AppIdentity(version: "9.9.9"),
            socketPath: "/tmp/agterm-progress-\(UUID().uuidString.prefix(8)).sock"
        )
        server.progressBarsOn = { true }
        servers.append(server)
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory()))
        session.surface = RealizedSurface(session.paneIdentity)
        return Fixture(server: server, store: store, session: session, dispatcher: ControlDispatcher(actions: server))
    }
}
