import AppKit
import XCTest
@testable import agterm
import agtermCore
import AgtermResponsibility
import os

/// Hosted coverage for the zmx group's app arms: the join against the live claim walk, and the refusals
/// that must not read as an empty inventory.
@MainActor
final class ControlServerZmxTests: XCTestCase {
    func testPublishedHostTakesAPidStartedBeforeThePidfileWasWritten() throws {
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        let pidfile = stateDir.appendingPathComponent("pid").path
        try "\(getpid())\n".write(toFile: pidfile, atomically: false, encoding: .utf8)
        XCTAssertEqual(LiveAttributionProbe.publishedHost(pidfile: pidfile), getpid())
        var written = [timeval(tv_sec: 1000, tv_usec: 0), timeval(tv_sec: 1000, tv_usec: 0)]
        XCTAssertEqual(utimes(pidfile, &written), 0)
        XCTAssertNil(LiveAttributionProbe.publishedHost(pidfile: pidfile))
        for content in ["", "garbage", "0", "-5", "2147483647"] {
            try content.write(toFile: pidfile, atomically: false, encoding: .utf8)
            XCTAssertNil(LiveAttributionProbe.publishedHost(pidfile: pidfile), content)
        }
        XCTAssertNil(LiveAttributionProbe.publishedHost(pidfile: stateDir.appendingPathComponent("absent").path))
    }

    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settingsModel: SettingsModel!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-zmx-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            settingsModel = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            settingsModel = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
        }
        try await super.tearDown()
    }

    func testRemoteTreeRejectsAHostileHostWithoutRunningAnything() async {
        let runner = FakeRemoteRunner(result: RemoteCommandResult(status: 0, stdout: "", stderr: ""))
        let server = makeServer(list: "", remoteRunner: runner)

        let response = await server.remoteTree(host: "-oProxyCommand=touch /tmp/pwned")

        XCTAssertFalse(response.ok)
        XCTAssertTrue(runner.invocations.isEmpty, "a refused host must never reach a process")
    }

    func testAnAttachIntoABackgroundWindowIsOnDiskWhenItReturns() async throws {
        let front = try XCTUnwrap(library.activeWindowID)
        let destination = library.newWindow(name: "other").id
        _ = try XCTUnwrap(library.loadStore(for: destination))
        library.frontmostWindowID = front
        let runner = FakeRemoteRunner(result: RemoteCommandResult(status: 0, stdout: Self.splitProjection, stderr: ""))
        let server = makeServer(list: "", remoteRunner: runner)

        let dispatched = await ControlDispatcher(actions: server).dispatch(ControlRequest(cmd: .zmxAttach, target: "s1",
            args: ControlArgs(host: "buildbox", window: destination.uuidString)))

        let id = try XCTUnwrap(dispatched?.result?.id)
        let saved = PersistenceStore(directory: stateDir.appendingPathComponent("windows"), fileName: "\(destination.uuidString).json").load()
        let attached = try XCTUnwrap(saved.workspaces.flatMap { $0.attached ?? [] }.first)
        XCTAssertEqual(attached.session.id.uuidString, id)
        XCTAssertEqual(attached.origin.host, "buildbox")
        XCTAssertEqual(attached.origin.panes.count, 2)
    }

    func testAttachResolvesTheRemoteAgainRatherThanTrustingTheCaller() async {
        // the daemon has gone since the picker listed it, so the far side's own eligibility walk no longer
        // offers the session at all; attaching would CREATE the daemon and hand back a fresh shell
        // wearing the session's name
        let vanished = """
        {"ok":true,"result":{"remote":{\
        "endpoint":{"executable":"/Applications/agterm.app/zmx","socketDirectory":"/tmp/agterm-zmx-abc"},\
        "sessions":[]}}}
        """
        let runner = FakeRemoteRunner(result: RemoteCommandResult(status: 0, stdout: vanished, stderr: ""))
        let server = makeServer(list: "", remoteRunner: runner)
        let store = library.activeStore

        let response = await server.attachRemoteSession(host: "buildbox", session: "s1")

        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error, "no attachable session s1 on buildbox")
        XCTAssertEqual(runner.invocations.count, 1, "it re-reads before touching the model")
        XCTAssertNil(store?.workspaces.flatMap(\.sessions).first { $0.remoteHost != nil },
                     "a refused attach must leave no half-built row")
    }

    func testAttachRecordsWhichLocalPaneStandsForEachOfTheOriginsPanes() async throws {
        let advertising = Self.splitProjection.replacingOccurrences(of: #"{"remote":{"#,
                                                                    with: #"{"remote":{"presentation":1,"#)
        let runner = FakeRemoteRunner(result: RemoteCommandResult(status: 0, stdout: advertising, stderr: ""))
        let server = makeServer(list: "", remoteRunner: runner)
        let transport = RecordingTransport()
        server.remoteTransport = transport
        let store = try XCTUnwrap(library.activeStore)

        let response = await server.attachRemoteSession(host: "buildbox", session: "s1")

        XCTAssertTrue(response.ok)
        let created = try XCTUnwrap(store.workspaces.flatMap(\.sessions).first { $0.remoteHost != nil })
        XCTAssertEqual(transport.launches.count, 1, "the attach opens the presentation stream itself")
        XCTAssertEqual(transport.launches.first?.prefix(2), ["ssh", "-T"])
        let state = try XCTUnwrap(created.remotePresentation)
        let remoteLeft = try XCTUnwrap(UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa1"))
        let remoteRight = try XCTUnwrap(UUID(uuidString: "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaa2"))
        XCTAssertEqual(state.binding.remoteSessionID, "s1")
        XCTAssertEqual(state.binding.localPane(forRemote: remoteLeft), created.paneIdentity)
        XCTAssertEqual(state.binding.localPane(forRemote: remoteRight), created.splitPaneIdentity)
        XCTAssertNotNil(created.splitPaneIdentity)
        XCTAssertEqual(state.connection, .connecting)
        XCTAssertFalse(state.binding.originHeadless)
    }

    func testACandidateThatGainsAClientBeforeTheKillIsDropped() throws {
        let orphan = "agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        var listings = 0
        let server = makeServer(runner: { invocation in
            guard invocation.arguments.first == "list" else {
                XCTFail("a revalidated-away candidate must never be killed")
                return ""
            }
            listings += 1
            // someone attached between the two listings, which is the window zmx cannot close for us
            return "name=\(orphan)\tpid=2\tclients=\(listings == 1 ? 0 : 1)\tcreated=1"
        })

        let response = server.pruneZmxDaemons()

        XCTAssertTrue(response.ok)
        XCTAssertEqual(response.result?.affected, 0)
        XCTAssertEqual(response.result?.text, "no orphan daemons left to prune")
    }

    func testPruneSpareASoftClosedPaneAndAnUnreadableRowWhileTakingTheOrphan() throws {
        let store = try XCTUnwrap(library.store(for: library.windows[0].id))
        let pending = try XCTUnwrap(store.workspaces.first?.sessions.first)
        XCTAssertTrue(store.softCloseSession(pending.id), "precondition: a live undo window")

        let orphan = "agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        let unreadable = "agterm-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        var killed: [String] = []
        let server = makeServer(runner: { invocation in
            guard invocation.arguments.first == "list" else {
                killed.append(invocation.arguments[1])
                return "killed session \(invocation.arguments[1])\n"
            }
            return """
            name=\(ZmxSupport.daemonName(for: pending.paneIdentity))\tpid=1\tclients=0\tcreated=1
            name=\(orphan)\tpid=2\tclients=0\tcreated=1
            name=\(unreadable)\terr=Timeout\tstatus=unreachable
            """
        })

        let response = server.pruneZmxDaemons()

        XCTAssertTrue(response.ok)
        XCTAssertEqual(killed, [orphan],
                       "a soft-closed pane still owns its daemon, and an unreadable row is not an orphan")
        XCTAssertEqual(response.result?.affected, 1)
    }

    func testKillingAnAttachedPrimaryPromotesItsSplitAndSuppressesTheQueuedCallback() throws {
        let store = try XCTUnwrap(library.store(for: library.windows[0].id))
        let session = try XCTUnwrap(store.workspaces.first?.sessions.first)
        store.setSplitVisibility(session.id, shown: true)
        let splitIdentity = try XCTUnwrap(session.splitPaneIdentity)
        // reconcile cannot tell a promotion from a split's own exit, so only this path rewrites the cell
        let dashboard = DashboardController()
        dashboard.open(members: [DashboardMember(session: session.id, surface: .split)])
        DashboardControllerRegistry.shared.register(library.windows[0].id, controller: dashboard)
        defer { DashboardControllerRegistry.shared.unregister(library.windows[0].id) }
        let primary = attachSurface(to: session, pane: .left)
        let survivor = GhosttySurfaceView(workingDirectory: "/tmp", backedByZmx: true)
        var fontSizes: [Double] = []
        survivor.onFontSizeChange = { fontSizes.append($0) }
        session.splitSurface = survivor

        var killed: [[String]] = []
        let server = makeServer(runner: { invocation in
            guard invocation.arguments.first == "list" else {
                killed.append(invocation.arguments)
                return "killed session \(invocation.arguments[1])\n"
            }
            return "name=\(ZmxSupport.daemonName(for: session.paneIdentity))\tpid=1\tclients=1\tcreated=1"
        })

        let response = server.killZmxDaemon(target: session.id.uuidString, window: nil, pane: .left)

        XCTAssertTrue(response.ok, response.error ?? "")
        XCTAssertEqual(response.result?.pane, "left")
        XCTAssertFalse(session.hasSplit, "the survivor is promoted into the primary slot")
        XCTAssertEqual(session.paneIdentity, splitIdentity, "the survivor's identity moves up with it")
        XCTAssertEqual(killed.count, 1, "the promoted survivor's daemon must not be finalized too")
        // the follow-ups a store-only transition would have skipped
        let promoted = try XCTUnwrap(session.surface as? GhosttySurfaceView)
        promoted.onFontSizeChange?(17)
        XCTAssertEqual(fontSizes, [17], "promotion keeps the callback that saves only a primary's font size")
        XCTAssertFalse(promoted.isSplitPane, "promoteToPrimaryPane clears its split role")
        XCTAssertEqual(dashboard.members, [DashboardMember(session: session.id, surface: .primary)],
                       "the dashboard cell watching :right follows the survivor into the primary slot")

        primary.handleProcessExit()
        XCTAssertEqual(store.workspaces.first?.sessions.count, 1,
                       "the queued callback must be a no-op after the kill already ran the transition")
    }

    func testAFallbackPaneIsNeverClosedByKillingThePreservedDaemon() throws {
        let store = try XCTUnwrap(library.store(for: library.windows[0].id))
        let session = try XCTUnwrap(store.workspaces.first?.sessions.first)
        // requested-live that fell back: the launch reap PRESERVES the claimed daemon while the pane comes
        // up as a plain shell, so this surface never attached to the daemon the command destroys
        let fresh = GhosttySurfaceView(workingDirectory: "/tmp", backedByZmx: false)
        session.surface = fresh

        let server = makeServer(runner: { invocation in
            invocation.arguments.first == "list"
                ? "name=\(ZmxSupport.daemonName(for: session.paneIdentity))\tpid=1\tclients=0\tcreated=1"
                : "killed session \(invocation.arguments[1])\n"
        })

        XCTAssertTrue(server.killZmxDaemon(target: session.id.uuidString, window: nil, pane: .left).ok)

        XCTAssertEqual(store.workspaces.first?.sessions.count, 1, "a pane that never attached must survive")
        XCTAssertTrue(session.surface === fresh, "and keep the shell it actually has")
    }

    func testAnExplicitWindowScopesTheTargetToThatWindow() throws {
        let first = try XCTUnwrap(library.store(for: library.windows[0].id))
        let firstSession = try XCTUnwrap(first.workspaces.first?.sessions.first)
        let other = library.newWindow(name: "second")
        let second = try XCTUnwrap(library.store(for: other.id))
        let secondSession = try XCTUnwrap(second.workspaces.first?.sessions.first)

        let server = makeServer(runner: { invocation in
            invocation.arguments.first == "list"
                ? """
                  name=\(ZmxSupport.daemonName(for: firstSession.paneIdentity))\tpid=1\tclients=0\tcreated=1
                  name=\(ZmxSupport.daemonName(for: secondSession.paneIdentity))\tpid=2\tclients=0\tcreated=1
                  """
                : "killed session \(invocation.arguments[1])\n"
        })

        let wrongWindow = server.killZmxDaemon(target: secondSession.id.uuidString,
                                               window: library.windows[0].id.uuidString, pane: .left)
        XCTAssertFalse(wrongWindow.ok, "an explicit window must not be ignored for an exact id elsewhere")

        let unknown = server.killZmxDaemon(target: firstSession.id.uuidString, window: "nope", pane: .left)
        XCTAssertFalse(unknown.ok)
        XCTAssertEqual(unknown.error, "no such window: nope")

        XCTAssertTrue(server.killZmxDaemon(target: secondSession.id.uuidString,
                                           window: other.id.uuidString, pane: .left).ok)
    }

    func testKillRefusesToCloseAPaneZmxDidNotConfirmKilling() throws {
        let store = try XCTUnwrap(library.store(for: library.windows[0].id))
        let session = try XCTUnwrap(store.workspaces.first?.sessions.first)
        let daemon = ZmxSupport.daemonName(for: session.paneIdentity)
        let view = attachSurface(to: session, pane: .left)

        // zmx exits ZERO here: it could not reach the daemon and only unlinked the socket, so the process
        // may still be running. Closing the pane on that would strand it unreachable by name.
        let server = makeServer(runner: { invocation in
            invocation.arguments.first == "list"
                ? "name=\(daemon)\tpid=1\tclients=1\tcreated=1"
                : "cleaned up stale session \(daemon)\n"
        })

        let response = server.killZmxDaemon(target: session.id.uuidString, window: nil, pane: .left)

        XCTAssertFalse(response.ok, "an unconfirmed kill must not report success")
        XCTAssertEqual(response.error, "\(daemon) did not confirm the kill; zmx cleaned up a stale socket "
            + "and the daemon may still be running")
        XCTAssertEqual(store.workspaces.first?.sessions.count, 1, "the pane stays until the kill is confirmed")

        view.handleProcessExit()
        XCTAssertTrue(store.workspaces.first?.sessions.isEmpty ?? false,
                      "and its own exit path is still armed")
    }

    /// A zmx-backed surface for a pane, so the kill path sees a client of the daemon it destroys.
    @discardableResult
    private func attachSurface(to session: Session, pane: ZmxPaneRole) -> GhosttySurfaceView {
        let view = GhosttySurfaceView(workingDirectory: "/tmp", backedByZmx: true)
        view.session = session
        let sessionID = session.id
        let store = library.store(forSession: sessionID)
        view.onExit = { [weak view] in
            guard let view, let store else { return }
            agtermApp.handlePaneExit(view, store: store, sessionID: sessionID, library: self.library)
        }
        if pane == .left { session.surface = view } else { session.splitSurface = view }
        return view
    }

    /// A client whose runner returns `list` output, or throws when it is nil.
    private func makeServer(list output: String?,
                            remoteRunner: (any RemoteCommandRunner)? = nil) -> ControlServer {
        makeServer(runner: { _ in
            guard let output else { throw ZmxClient.CommandError.timedOut }
            return output
        }, remoteRunner: remoteRunner)
    }

    private func makeServer(runner: @escaping ZmxClient.Runner,
                            remoteRunner: (any RemoteCommandRunner)? = nil) -> ControlServer {
        ControlServer(
            library: library, actions: AppActions(library: library), settingsModel: settingsModel,
            identity: AppIdentity(version: "9.9.9", commit: "testsha"),
            zmxClient: ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir", runner: runner),
            remoteRunner: remoteRunner,
            socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
    }

    /// The same remote, whose session has a top/bottom split with both daemons live.
    private static let splitProjection = """
    {"ok":true,"result":{"remote":{\
    "endpoint":{"executable":"/Applications/agterm.app/zmx","socketDirectory":"/tmp/agterm-zmx-abc"},\
    "sessions":[{"id":"s1","name":"build","windowID":"w1","windowName":"main","workspaceID":"ws1",\
    "workspaceName":"work","cwd":"/repo","splitAxis":"horizontal",\
    "panes":[{"pane":"left","daemon":"agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1"},\
    {"pane":"right","daemon":"agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa2"}]}]}}}
    """
}

/// Records what it was asked to run and answers with a canned result, so the remote commands are covered
/// without a second Mac.
private final class FakeRemoteRunner: RemoteCommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    private let result: RemoteCommandResult
    private let beforeReturn: (@MainActor @Sendable () -> Void)?

    var invocations: [[String]] { lock.withLock { recorded } }

    init(result: RemoteCommandResult, beforeReturn: (@MainActor @Sendable () -> Void)? = nil) {
        self.beforeReturn = beforeReturn
        self.result = result
    }

    func run(_ argv: [String], deadline _: TimeInterval) async -> RemoteCommandResult {
        lock.withLock { recorded.append(argv) }
        await beforeReturn?()
        return result
    }
}

@MainActor
private final class RecordingTransport: RemotePresentationTransport {
    final class Link: RemotePresentationLink {
        func send(_ line: Data) {}
        func stop() {}
    }

    var launches: [[String]] = []

    func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
              onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
        launches.append(argv)
        return Link()
    }
}

extension LiveAttributionProbe.Hosts {
    static func current(_ pid: pid_t) -> Self { .init(pids: ["current": pid], current: "current") }
}
