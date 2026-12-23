import XCTest
@testable import agterm
import agtermCore

private final class LeaderStub: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: pid_t?

    var pid: pid_t? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

@MainActor
private final class RealizedReplacement {
    private let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                                  backing: .buffered, defer: false)
    private let replace = PaneLead.replace
    private var made: [GhosttySurfaceView] = []

    init() {
        window.isReleasedWhenClosed = false
        PaneLead.replace = { [weak self] old, _, _ in
            guard let self else { return nil }
            let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "cat", env: old.env, backedByZmx: true)
            view.frame = CGRect(x: 0, y: 0, width: 400, height: 300)
            window.contentView?.addSubview(view)
            view.createSurface()
            view.session = old.session
            if old.session?.surface === old { old.session?.surface = view }
            made.append(view)
            return view
        }
    }

    func restore() {
        PaneLead.replace = replace
        made.forEach { $0.destroySurface() }
        window.orderOut(nil)
    }
}

@MainActor
final class ControlServerRestartTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settingsModel: SettingsModel!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-restart-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        settingsModel = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
    }

    override func tearDown() async throws {
        settingsModel = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    func testARestartThatCannotRebuildThePaneClosesItInsteadOfLeavingItWithoutAShell() async throws {
        let (session, view) = try livePane()
        let daemon = ZmxSupport.daemonName(for: session.paneIdentity)
        var killed: [String] = []
        let server = makeServer(daemon: daemon) { killed.append($0) }

        let response = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: "cld", pane: nil, paneID: view.paneToken))

        XCTAssertEqual(response.error, "the old shell ended (pid 4242) and the pane could not be rebuilt; it was closed")
        XCTAssertEqual(killed, [daemon], "the identity the restart killed must not be finalized again")
        XCTAssertNil(library.store(forSession: session.id), "a pane left without a shell closes like any other")
    }

    func testASessionSoftClosedDuringTheRestartIsNotLeftForUndoToRestore() async throws {
        let (session, view) = try livePane()
        let store = try XCTUnwrap(library.store(forSession: session.id))
        let workspace = try XCTUnwrap(store.workspaces.first)
        let other = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        XCTAssertTrue(store.softCloseSession(other.id, grace: 60))
        var sweeper = ProcessSweeper()
        sweeper.table = { _ in
            [ProcessRecord(pid: 4242, started: 1, group: 4242, foreground: 4300),
             ProcessRecord(pid: 4300, started: 2, group: 4300, foreground: 4300)]
        }
        var closed = false
        sweeper.signal = { _, _ in
            guard !closed else { return }
            closed = true
            XCTAssertTrue(store.softCloseSession(session.id))
        }
        let server = makeServer(daemon: ZmxSupport.daemonName(for: session.paneIdentity), sweeper: sweeper) { _ in }

        let response = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: "cld", pane: nil, paneID: view.paneToken))

        XCTAssertEqual(response.ok, false)
        XCTAssertNil(store.pendingCloseSession(withID: session.id), "undo must not be able to restore the dead pane")
        XCTAssertNotNil(store.pendingCloseSession(withID: other.id), "an unrelated pending close keeps its undo")
        XCTAssertTrue(store.undoPendingClose())
        XCTAssertNotNil(store.session(withID: other.id))
    }

    func testAnUnreadableProcessTableRefusesTheRestartBeforeAnythingIsKilled() async throws {
        let (session, view) = try livePane()
        var sweeper = ProcessSweeper()
        sweeper.table = { _ in nil }
        var killed: [String] = []
        let server = makeServer(daemon: ZmxSupport.daemonName(for: session.paneIdentity), sweeper: sweeper) { killed.append($0) }

        let response = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: "cld", pane: nil, paneID: view.paneToken))

        XCTAssertEqual(response.error, "the process table cannot be read, so the old program could not be tracked; "
            + "nothing was changed")
        XCTAssertEqual(killed, [])
        XCTAssertNotNil(library.store(forSession: session.id))
    }

    func testAnUnknownPaneIDIsRefusedBeforeAnythingIsKilled() async throws {
        let (session, _) = try livePane()
        var killed: [String] = []
        let server = makeServer(daemon: ZmxSupport.daemonName(for: session.paneIdentity)) { killed.append($0) }
        let unknown = UUID().uuidString

        let response = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: "cld", pane: .left, paneID: unknown))

        XCTAssertEqual(response.error, "unknown pane id: \(unknown)")
        XCTAssertEqual(killed, [])
        XCTAssertNotNil(library.store(forSession: session.id))
    }

    func testAReplayLaunchesTheProgramsArgvInTheDirectoryItRunsIn() async throws {
        let (session, view) = try livePane()
        let daemon = ZmxSupport.daemonName(for: session.paneIdentity)
        let directory = try programDirectory()
        let program = try spawn("/bin/sleep", ["300"], in: directory)
        defer { program.terminate() }
        var killed: [String] = []
        let server = makeServer(daemon: daemon, foreground: program.processIdentifier) { killed.append($0) }
        var launched: PaneReattach?
        let replace = PaneLead.replace
        PaneLead.replace = { _, launch, _ in
            launched = launch
            return nil
        }
        defer { PaneLead.replace = replace }

        _ = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: nil, pane: nil, paneID: view.paneToken))

        XCTAssertEqual(killed, [daemon])
        XCTAssertEqual(launched?.workingDirectory, directory.path)
        XCTAssertNotEqual(directory.path, session.cwd(for: .left))
        let zshReplay = #"'\''/bin/sleep'\'' '\''300'\''"#
        let fishReplay = #"\'\''/bin/sleep\'\'' \'\''300\'\''"#
        let command = launched?.command ?? "no launch"
        XCTAssertTrue(command.contains(zshReplay) || command.contains(fishReplay), command)
    }

    func testARestartCommandStillReturnsToTheLoginShell() async throws {
        let (session, view) = try livePane()
        let daemon = ZmxSupport.daemonName(for: session.paneIdentity)
        let program = try spawn("/bin/sleep", ["300"])
        defer { program.terminate() }
        let server = makeServer(daemon: daemon, foreground: program.processIdentifier) { _ in }
        var launched: PaneReattach?
        var oldRetired = false
        let replace = PaneLead.replace
        PaneLead.replace = { old, launch, _ in
            launched = launch
            oldRetired = old.isDestroyed
            return nil
        }
        defer { PaneLead.replace = replace }

        _ = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: "echo restarted", pane: nil, paneID: view.paneToken))

        XCTAssertTrue(oldRetired, "an unspawned old pane must not be able to start its launcher after the kill")

        let command = launched?.command ?? "no launch"
        XCTAssertTrue(command.contains("echo restarted"), command)
        XCTAssertTrue(command.contains(" -il"), "a restart command must hand the pane back to a login shell: \(command)")
    }

    func testMailSentWhileTheOldProgramEndsDoesNotReachTheNewOne() async throws {
        let (session, view) = try livePane()
        defer { MessageBus.shared.dispose(pane: session.paneIdentity) }
        let recipient = MessageRecipient(pane: session.paneIdentity, address: "old")
        let shell = ProcessRecord(pid: 4242, started: 1, group: 4242, foreground: 4300)
        let program = ProcessRecord(pid: 4300, started: 2, group: 4300, foreground: 4300)
        var hungUp = false, sentDuringWait = false
        var sweeper = ProcessSweeper()
        sweeper.signal = { signal, _ in if signal == SIGHUP { hungUp = true } }
        sweeper.table = { _ in
            guard hungUp else { return [shell, program] }
            if !sentDuringWait {
                sentDuringWait = (try? MessageBus.shared.send("sent while the old program ends", from: nil,
                                                              to: [recipient], now: 1)) != nil
            }
            return [shell]
        }
        let server = makeServer(daemon: ZmxSupport.daemonName(for: session.paneIdentity), sweeper: sweeper) { _ in }
        var pendingAtLaunch: Int?
        let replace = PaneLead.replace
        PaneLead.replace = { _, _, _ in
            pendingAtLaunch = MessageBus.shared.pending(for: session.paneIdentity)
            return nil
        }
        defer { PaneLead.replace = replace }

        _ = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: "echo restarted", pane: nil, paneID: view.paneToken))

        XCTAssertTrue(sentDuringWait)
        XCTAssertEqual(pendingAtLaunch, 0)
    }

    func testAReplayIsRefusedBeforeAnythingIsKilledWhenTheForegroundCannotBeRead() async throws {
        try await assertReplayRefused(foreground: nil, RestartReplay.Refusal.unreadable)
    }

    func testAShellConfirmedAfterTheReplyDeadlineIsStillPublishedAndListedRunning() async throws {
        let (session, view) = try livePane()
        let daemon = ZmxSupport.daemonName(for: session.paneIdentity)
        let server = makeServer(daemon: daemon) { _ in }
        let leader = LeaderStub()
        server.restartLeader = { _ in leader.pid }
        server.restartWaits.shell = .milliseconds(50)
        server.originEvidence = CatalogPaneEvidence()
        let replacement = RealizedReplacement()
        defer { replacement.restore() }

        let response = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: "echo restarted", pane: nil, paneID: view.paneToken))

        XCTAssertEqual(response.error, "the old shell ended (pid 4242) and the replacement was requested but could not be verified in time")
        XCTAssertNil(server.respawnGenerations[session.id]?[daemon])
        XCTAssertEqual(server.restartHolds[session.paneIdentity], 1, "the pane stays listed running while its shell is awaited")
        leader.pid = 4343
        try await waitUntil { server.respawnGenerations[session.id]?[daemon] == 1 }
        XCTAssertNil(server.restartHolds[session.paneIdentity])
        XCTAssertEqual(server.originEvidence?.running, [session.paneIdentity])
    }

    // a late first attach could recreate a bare daemon and lose the restart command
    func testTheOldPaneIsKilledOnlyOnceItsLauncherHasAttached() async throws {
        let (session, view) = try livePane()
        let (pane, window) = spawnablePane(replacing: view, in: session)
        defer {
            pane.destroySurface()
            window.orderOut(nil)
        }
        let identity = session.paneIdentity
        let daemon = ZmxSupport.daemonName(for: identity)
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: identity)
        defer { ZmxLeadBook.shared.forget(pane: identity) }
        let notice = try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):leader:1"))
        var scans = 0
        var rolesAtKill: [ZmxLeadRole?] = []
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir", runner: { invocation in
            rolesAtKill.append(ZmxLeadBook.shared.role(pane: identity))
            return "killed session \(invocation.arguments[1])\n"
        }, leaders: {
            scans += 1
            if scans == 1 {
                Self.spawn(pane, in: window)
                return [:]
            }
            if scans == 2 { Task { @MainActor in _ = ZmxLeadBook.shared.apply(notice, pane: identity) } }
            return [daemon: 4242]
        })
        let server = makeServer(client: client, leader: 4242, daemon: daemon)
        server.restartWaits.poll = .milliseconds(1)
        let replace = PaneLead.replace
        PaneLead.replace = { _, _, _ in nil }
        defer { PaneLead.replace = replace }

        _ = await server.restartSessionPane(session.id.uuidString, window: nil,
                                            options: ControlSessionRestartOptions(command: "cld", pane: nil, paneID: pane.paneToken))

        XCTAssertEqual(rolesAtKill, [.leader])
    }

    func testAStartedPaneThatNeverReportsItsAttachIsNotKilled() async throws {
        let (session, view) = try livePane()
        let (pane, window) = spawnablePane(replacing: view, in: session)
        Self.spawn(pane, in: window)
        defer {
            pane.destroySurface()
            window.orderOut(nil)
        }
        var killed: [String] = []
        let server = makeServer(daemon: ZmxSupport.daemonName(for: session.paneIdentity)) { killed.append($0) }
        server.restartWaits.attach = .zero

        let response = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: "cld", pane: nil, paneID: pane.paneToken))

        XCTAssertEqual(response.ok, false)
        XCTAssertEqual(killed, [])
        XCTAssertTrue(session.surface === pane)
    }

    // a session reopened from Recent Closed keeps the ids and daemon name, so a waiting restart killed its new shell
    func testASessionReopenedDuringTheWaitKeepsItsShell() async throws {
        let (session, view) = try livePane()
        let store = try XCTUnwrap(library.store(forSession: session.id))
        let daemon = ZmxSupport.daemonName(for: session.paneIdentity)
        var scans = 0
        var killed: [String] = []
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir", runner: { invocation in
            killed.append(invocation.arguments[1])
            return "killed session \(invocation.arguments[1])\n"
        }, leaders: { [library] in
            scans += 1
            guard scans == 2, let entry = store.closeSession(session.id) else { return scans == 1 ? [:] : [daemon: 4242] }
            library?.reopenRecentClosed(entry)
            return [daemon: 4242]
        })
        let server = makeServer(client: client, leader: 4242, daemon: daemon)
        server.restartWaits.poll = .milliseconds(1)

        let response = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: "cld", pane: nil, paneID: view.paneToken))

        let reopened = try XCTUnwrap(library.store(forSession: session.id)?.session(withID: session.id))
        XCTAssertFalse(reopened === session)
        XCTAssertEqual(reopened.paneIdentity, session.paneIdentity)
        XCTAssertEqual(response.ok, false)
        XCTAssertEqual(killed, [])
    }

    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), file: file, line: line)
    }

    private func assertReplayRefused(foreground: pid_t?, leader: pid_t = 4242, _ refusal: RestartReplay.Refusal,
                                     file: StaticString = #filePath, line: UInt = #line) async throws {
        let (session, view) = try livePane()
        var killed: [String] = []
        let server = makeServer(daemon: ZmxSupport.daemonName(for: session.paneIdentity), foreground: foreground,
                                leader: leader) { killed.append($0) }

        let response = await server.restartSessionPane(
            session.id.uuidString, window: nil,
            options: ControlSessionRestartOptions(command: nil, pane: nil, paneID: view.paneToken))

        XCTAssertEqual(response.error, refusal.message, file: file, line: line)
        XCTAssertEqual(killed, [], file: file, line: line)
        XCTAssertTrue(session.surface === view, file: file, line: line)
        XCTAssertNotNil(library.store(forSession: session.id), file: file, line: line)
    }

    private func programDirectory() throws -> URL {
        let directory = stateDir.appendingPathComponent("program-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return URL(fileURLWithPath: try XCTUnwrap(directory.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath))
    }

    private func spawn(_ path: String, _ arguments: [String], in directory: URL? = nil) throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.standardInput = Pipe()
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        // /bin/sh re-execs the selected shell after run returns, and an argv read across that exec is unreadable
        if path == "/bin/sh" {
            let deadline = Date().addingTimeInterval(5)
            var image = ForegroundProcess.executablePath(of: process.processIdentifier)
            while image == nil || image == path, Date() < deadline {
                usleep(1000)
                image = ForegroundProcess.executablePath(of: process.processIdentifier)
            }
            XCTAssertNotNil(image, "sh image never became readable")
            XCTAssertNotEqual(image, path, "sh never re-executed")
        }
        return process
    }

    private func spawnablePane(replacing view: GhosttySurfaceView, in session: Session) -> (GhosttySurfaceView, NSWindow) {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let pane = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "cat", env: view.env, backedByZmx: true)
        pane.frame = window.contentLayoutRect
        pane.session = session
        session.surface = pane
        return (pane, window)
    }

    private static func spawn(_ pane: GhosttySurfaceView, in window: NSWindow) {
        window.contentView?.addSubview(pane)
        pane.createSurface()
    }

    private func livePane() throws -> (Session, GhosttySurfaceView) {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.workspaces.first?.sessions.first)
        let view = GhosttySurfaceView(workingDirectory: "/tmp", env: ["AGTERM_PANE_ID": session.paneIdentity.uuidString],
                                      backedByZmx: true)
        view.session = session
        session.surface = view
        return (session, view)
    }

    private func makeServer(daemon: String, sweeper: ProcessSweeper? = nil, foreground: pid_t? = nil,
                            leader: pid_t = 4242, onKill: @escaping (String) -> Void) -> ControlServer {
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir", sweeper: sweeper, runner: { invocation in
            onKill(invocation.arguments[1])
            return "killed session \(invocation.arguments[1])\n"
        }, leaders: { [daemon: leader] })
        return makeServer(client: client, leader: leader, daemon: daemon, foreground: foreground)
    }

    private func makeServer(client: ZmxClient, leader: pid_t, daemon: String, foreground: pid_t? = nil) -> ControlServer {
        let resolver = ZmxForegroundResolver(
            leaderProvider: { [daemon: leader] },
            leaderProbe: { _ in foreground.map { .foreground($0) } ?? .noForeground })
        return ControlServer(
            library: library, actions: AppActions(library: library), settingsModel: settingsModel,
            identity: AppIdentity(version: "9.9.9", commit: "testsha"), zmxForegroundResolver: resolver, zmxClient: client,
            socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
    }
}
