import AppKit
import Darwin
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class AppDelegateCaptureTests: XCTestCase {
    func testLivePrimaryAndHiddenSplitResolveThroughTheDaemonLookup() throws {
        let primaryID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let splitID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let session = Session(initialCwd: "/tmp", paneIdentity: primaryID, splitPaneIdentity: splitID)
        session.surface = GhosttySurfaceView(
            workingDirectory: "/tmp", env: ["AGTERM_PANE_ID": primaryID.uuidString], backedByZmx: true)
        let split = GhosttySurfaceView(
            workingDirectory: "/tmp", env: ["AGTERM_PANE_ID": splitID.uuidString], backedByZmx: true)
        split.setPaneRole(.split)
        session.splitSurface = split
        session.hasSplit = true
        session.isSplit = false
        let leaders = [ZmxSupport.daemonName(for: primaryID): pid_t(11), ZmxSupport.daemonName(for: splitID): 21]

        let count = AppDelegate.captureForegroundCommands(
            sessions: [session], zmxForeground: ZmxDaemonForeground { leaders[$0] },
            commandReader: { view, _, zmxForeground in
                let name = try? XCTUnwrap(view.zmxSessionName)
                let pid = name.flatMap { zmxForeground?.foregroundPID($0) }
                return pid.map { ["worker", String($0)] }
            })

        XCTAssertEqual(count, 2)
        XCTAssertEqual(session.foregroundCommand, ["worker", "11"])
        XCTAssertEqual(session.splitForegroundCommand, ["worker", "21"])
    }

    // #1042: one daemon too busy to answer zmx's listing cost every pane its command at quit
    func testExitCaptureReadsAStoppedDaemonsPaneAndItsHealthyNeighbour() throws {
        let state = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-stopped-daemon-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let daemons = LiveDaemons(stateDirectory: state)
        defer {
            daemons.stop()
            try? FileManager.default.removeItem(at: state)
        }
        let stopped = liveSession(paneID: UUID())
        let healthy = liveSession(paneID: UUID())
        try daemons.start(paneID: stopped.paneIdentity, command: ["/bin/sleep", "601"])
        try daemons.start(paneID: healthy.paneIdentity, command: ["/bin/sleep", "602"])
        let lookup = ZmxDaemonForeground.socket(directory: daemons.socketDirectory)
        try daemons.waitForCommands(of: [stopped, healthy], lookup: lookup)
        try daemons.suspend(paneID: stopped.paneIdentity)

        let count = AppDelegate.captureForegroundCommands(
            sessions: [stopped, healthy], zmxForeground: lookup, preserveUnconsumedPending: true)

        XCTAssertEqual(count, 2)
        XCTAssertEqual(stopped.foregroundCommand, ["/bin/sleep", "601"])
        XCTAssertEqual(healthy.foregroundCommand, ["/bin/sleep", "602"])
    }

    func testAutosaveKeepsACommandThroughAFailedLookupAndDropsItOutsideThePanesDirectory() async throws {
        let state = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-autosave-\(UUID().uuidString)", isDirectory: true)
        let library = WindowLibrary(directory: state)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let daemons = LiveDaemons(stateDirectory: state)
        defer {
            daemons.stop()
            try? FileManager.default.removeItem(at: state)
        }
        session.currentCwd = state.path
        session.surface = GhosttySurfaceView(
            workingDirectory: state.path, env: ["AGTERM_PANE_ID": session.paneIdentity.uuidString], backedByZmx: true)
        let splitIdentity = UUID()
        session.createSplitTerminal(id: splitIdentity, initialCwd: state.path)
        session.hasSplit = true
        try daemons.start(paneID: session.paneIdentity, command: ["/bin/sleep", "603"])
        try daemons.start(paneID: splitIdentity, command: ["/bin/sleep", "604"])
        let lookup = ZmxDaemonForeground.socket(directory: daemons.socketDirectory)
        let split = Session(initialCwd: state.path)
        split.surface = GhosttySurfaceView(
            workingDirectory: state.path, env: ["AGTERM_PANE_ID": splitIdentity.uuidString], backedByZmx: true)
        try daemons.waitForCommands(of: [session, split], lookup: lookup)
        var answers = true
        let autosave = ForegroundAutosave(
            library: library, zmxForeground: ZmxDaemonForeground { answers ? lookup.foregroundPID($0) : nil }, restoreMode: { .live })
        let saved = {
            PersistenceStore(directory: state.appendingPathComponent("windows"), fileName: "\(windowID.uuidString).json")
                .load().workspaces.first?.sessions.first
        }

        await autosave.saveRunningCommands()
        XCTAssertEqual(saved()?.foregroundCommand, ["/bin/sleep", "603"])

        answers = false
        await autosave.saveRunningCommands()
        library.saveAllOpen()
        XCTAssertEqual(saved()?.foregroundCommand, ["/bin/sleep", "603"])

        answers = true
        session.currentCwd = "/"
        await autosave.saveRunningCommands()
        XCTAssertNil(saved()?.foregroundCommand)
        XCTAssertEqual(saved()?.splitForegroundCommand, ["/bin/sleep", "604"], "a split with no view yet")

        session.pendingSplitForegroundCommand = ["previous", "run"]
        let quit = { _ = AppDelegate.captureForegroundCommands(sessions: [session], zmxForeground: lookup, preserveUnconsumedPending: true) }
        quit()
        XCTAssertEqual(session.splitForegroundCommand, ["/bin/sleep", "604"])
        session.splitCwd = "/"
        quit()
        XCTAssertNil(session.splitForegroundCommand, "what the daemon runs now outranks the previous run's command")

        session.surface = nil
        session.pendingForegroundCommand = ["previous", "run"]
        quit()
        XCTAssertNil(session.foregroundCommand, "the same for a main pane whose window never mounted")
        session.currentCwd = state.path
        quit()
        XCTAssertEqual(session.foregroundCommand, ["/bin/sleep", "603"])
    }

    func testHiddenNonLiveSplitStaysNilWhileShownNonLivePanesKeepTheOldPath() {
        let hidden = Session(initialCwd: "/tmp")
        hidden.createSplitTerminal()
        hidden.splitSurface = GhosttySurfaceView(workingDirectory: "/tmp")
        hidden.hasSplit = true
        hidden.isSplit = false
        hidden.splitForegroundCommand = ["stale"]
        var hiddenReads = 0

        _ = AppDelegate.captureForegroundCommands(
            sessions: [hidden], commandReader: { _, _, _ in
                hiddenReads += 1
                return ["wrong"]
            })

        XCTAssertEqual(hiddenReads, 0)
        XCTAssertNil(hidden.splitForegroundCommand)

        let shown = Session(initialCwd: "/tmp")
        shown.surface = GhosttySurfaceView(workingDirectory: "/tmp")
        let split = GhosttySurfaceView(workingDirectory: "/tmp")
        split.setPaneRole(.split)
        shown.createSplitTerminal()
        shown.splitSurface = split
        shown.hasSplit = true
        shown.isSplit = true
        _ = AppDelegate.captureForegroundCommands(
            sessions: [shown], commandReader: { view, _, zmxForeground in
                XCTAssertNil(zmxForeground)
                return [view.isSplitPane ? "split" : "primary"]
            })

        XCTAssertEqual(shown.foregroundCommand, ["primary"])
        XCTAssertEqual(shown.splitForegroundCommand, ["split"])
    }

    func testLastWindowClosePersistsInjectedCaptureBeforeTeardown() throws {
        let state = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-exit-capture-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: state) }
        let library = WindowLibrary(directory: state)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let store = try XCTUnwrap(library.activeStore)
        _ = try XCTUnwrap(store.activeSession)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = WindowAccessor.TitleProbeView(
            windowID: windowID, library: library, store: store,
            captureOnExit: { sessions in
                sessions.first?.foregroundCommand = ["worker", "--live"]
                return 1
            })

        window.close()

        let persisted = PersistenceStore(
            directory: state.appendingPathComponent("windows"), fileName: "\(windowID.uuidString).json").load()
        XCTAssertEqual(persisted.workspaces.first?.sessions.first?.foregroundCommand, ["worker", "--live"])
    }

    func testFreshLaunchChangedToRerunCapturesAtFirstExit() throws {
        let state = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-dynamic-exit-capture-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: state) }
        let library = WindowLibrary(directory: state)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: state))
        XCTAssertEqual(settings.settings.effectiveRestoreMode, .none)
        let capture = AppDelegate.makeExitCapture(settingsModel: settings, zmxForeground: nil)
        session.pendingForegroundCommand = ["worker", "--first-rerun"]
        XCTAssertTrue(settings.setRestoreMode(.rerun))
        let delegate = AppDelegate()
        delegate.library = library
        delegate.captureOnExit = capture

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        let persisted = PersistenceStore(
            directory: state.appendingPathComponent("windows"), fileName: "\(windowID.uuidString).json").load()
        XCTAssertEqual(persisted.workspaces.first?.sessions.first?.foregroundCommand,
                       ["worker", "--first-rerun"])
    }

    // #1352: a launch takes the saved commands out of the file, and quitting it before its window mounted lost them
    func testQuitBeforeTheSceneMountsKeepsWaitingCommandsAndAnUnreadableWindowFile() throws {
        let state = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-unmounted-quit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: state) }
        let previous = WindowLibrary(directory: state)
        let windowID = try XCTUnwrap(previous.activeWindowID)
        try XCTUnwrap(previous.activeStore?.activeSession).foregroundCommand = ["worker", "--waiting"]
        let unreadable = state.appendingPathComponent("windows/\(previous.newWindow().id.uuidString).json")
        XCTAssertTrue(previous.saveAllChecked())
        try Data("{".utf8).write(to: unreadable)
        let saved = {
            PersistenceStore(directory: state.appendingPathComponent("windows"), fileName: "\(windowID.uuidString).json")
                .load().workspaces.flatMap(\.sessions).first?.foregroundCommand
        }
        let delegate = AppDelegate()
        delegate.launchLibrary = WindowLibrary(directory: state)
        delegate.captureOnExit = { AppDelegate.captureForegroundCommands(sessions: $0, preserveUnconsumedPending: true) }
        XCTAssertNil(saved())

        delegate.applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))

        XCTAssertEqual(saved(), ["worker", "--waiting"])
        XCTAssertEqual(try Data(contentsOf: unreadable), Data("{".utf8))
    }

    func testConfiguredNoneClearsCapturedAndPendingSlotsOnLastWindowClose() throws {
        let state = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-disabled-exit-capture-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: state) }
        let library = WindowLibrary(directory: state)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: state))
        XCTAssertEqual(settings.settings.effectiveRestoreMode, .none)
        session.createSplitTerminal()
        session.foregroundCommand = ["stale-primary"]
        session.splitForegroundCommand = ["stale-split"]
        session.pendingForegroundCommand = ["pending-primary"]
        session.pendingSplitForegroundCommand = ["pending-split"]
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = WindowAccessor.TitleProbeView(
            windowID: windowID, library: library, store: store,
            captureOnExit: AppDelegate.makeExitCapture(settingsModel: settings, zmxForeground: nil))

        window.close()

        XCTAssertNil(session.foregroundCommand)
        XCTAssertNil(session.splitForegroundCommand)
        XCTAssertNil(session.pendingForegroundCommand)
        XCTAssertNil(session.pendingSplitForegroundCommand)
        let persisted = PersistenceStore(
            directory: state.appendingPathComponent("windows"), fileName: "\(windowID.uuidString).json").load()
        XCTAssertNil(persisted.workspaces.first?.sessions.first?.foregroundCommand)
        XCTAssertNil(persisted.workspaces.first?.sessions.first?.splitForegroundCommand)
    }

    private func liveSession(paneID: UUID) -> Session {
        let session = Session(initialCwd: "/tmp", paneIdentity: paneID)
        session.surface = GhosttySurfaceView(
            workingDirectory: "/tmp", env: ["AGTERM_PANE_ID": paneID.uuidString], backedByZmx: true)
        return session
    }

    func testExitCapturePreservesAHiddenSplitArgvWhenNoRightSurfaceWasBuilt() {
        let session = Session(initialCwd: "/tmp")
        session.surface = GhosttySurfaceView(workingDirectory: "/tmp")
        session.hasSplit = true
        session.isSplit = false
        session.pendingSplitForegroundCommand = ["tail", "-f", "log"]

        _ = AppDelegate.captureForegroundCommands(
            sessions: [session], zmxForeground: nil, preserveUnconsumedPending: true,
            commandReader: { _, _, _ in nil })

        XCTAssertNil(session.splitSurface)
        XCTAssertEqual(session.splitForegroundCommand, ["tail", "-f", "log"])
    }

    func testExitCaptureDoesNotResurrectAnArgvTheFactoryAlreadyConsumed() {
        let session = Session(initialCwd: "/tmp")
        session.surface = GhosttySurfaceView(workingDirectory: "/tmp")
        session.pendingForegroundCommand = ["npm", "run", "dev"]
        XCTAssertEqual(session.takePendingForegroundCommand(pane: .left), ["npm", "run", "dev"])

        _ = AppDelegate.captureForegroundCommands(
            sessions: [session], zmxForeground: nil, preserveUnconsumedPending: true,
            commandReader: { _, _, _ in nil })

        XCTAssertNil(session.foregroundCommand)
    }

    // a paced pane mounts its surface seconds before it spawns; the argv must survive a quit landing in that
    // window, in both replaying modes.
    func testCleanQuitKeepsTheArgvOfAMountedButUnspawnedPane() throws {
        let rerun = Session(initialCwd: "/tmp")
        rerun.surface = GhosttySurfaceView(workingDirectory: "/tmp")
        rerun.pendingForegroundCommand = ["npm", "run", "dev"]

        _ = AppDelegate.captureForegroundCommands(sessions: [rerun], preserveUnconsumedPending: true)

        XCTAssertFalse(try XCTUnwrap(rerun.surface).isRealized)
        XCTAssertEqual(rerun.foregroundCommand, ["npm", "run", "dev"])

        let paneID = UUID()
        let live = Session(initialCwd: "/tmp", paneIdentity: paneID)
        live.surface = GhosttySurfaceView(
            workingDirectory: "/tmp", env: ["AGTERM_PANE_ID": paneID.uuidString], backedByZmx: true)
        live.pendingForegroundCommand = ["npm", "run", "dev"]
        // the daemon this pane would attach to does not exist yet, which is why the pane is paced at all.
        _ = AppDelegate.captureForegroundCommands(
            sessions: [live], zmxForeground: ZmxDaemonForeground { _ in nil }, preserveUnconsumedPending: true)

        XCTAssertEqual(live.foregroundCommand, ["npm", "run", "dev"])
    }

    func testColdLaunchFoldersWaitForEveryWindowThenLandInTheLaunchWindowAsOneBackStep() throws {
        let fixture = try LinkFixture()
        defer { fixture.tearDown() }
        let folders = try ["one", "two"].map { name in
            let url = fixture.state.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url.path
        }
        let frontCount = fixture.front.workspaces[0].sessions.count
        let origin = try XCTUnwrap(fixture.front.workspaces[0].sessions.first).id
        fixture.front.selectSession(origin, recordsHistory: false)
        let reopened = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable],
                                backing: .buffered, defer: false)
        reopened.isReleasedWhenClosed = false
        defer { reopened.orderOut(nil) }
        WindowRegistry.shared.retire(fixture.frontID, window: fixture.hostFront)
        WindowRegistry.shared.register(fixture.frontID, window: reopened)

        fixture.delegate.queueOpenDirectories(folders, cold: true)
        XCTAssertEqual(fixture.front.workspaces[0].sessions.count, frontCount)
        fixture.library.frontmostWindowID = fixture.backID
        WindowRegistry.shared.markPresented(fixture.frontID, window: reopened)
        WindowRegistry.shared.markPresented(fixture.backID, window: fixture.hostBack)

        let deadline = Date(timeIntervalSinceNow: 10)
        while fixture.front.workspaces[0].sessions.count == frontCount, Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        let last = try XCTUnwrap(fixture.front.workspaces[0].sessions.last)
        XCTAssertEqual(last.effectiveCwd, folders[1])
        XCTAssertEqual(fixture.library.frontmostWindowID, fixture.frontID)
        XCTAssertEqual(fixture.front.navigationHistory.entries, [origin, last.id])
        XCTAssertTrue(fixture.back.navigationHistory.entries.isEmpty)
    }

    func testSessionLinkOpenedBeforeItsWindowRegistersSelectsOnceItDoes() throws {
        let fixture = try LinkFixture()
        defer { fixture.tearDown() }
        let linked = try XCTUnwrap(fixture.back.addSession(toWorkspace: fixture.back.workspaces[0].id,
                                                           cwd: NSTemporaryDirectory(), select: false))
        WindowRegistry.shared.unregister(fixture.backID)

        fixture.delegate.application(NSApp, open: [try XCTUnwrap(URL(string: "agterm://session/\(linked.id.uuidString)"))])
        XCTAssertNotEqual(fixture.back.selectedSessionID, linked.id)
        WindowRegistry.shared.register(fixture.backID, window: fixture.hostBack)

        let deadline = Date(timeIntervalSinceNow: 10)
        while fixture.back.selectedSessionID != linked.id, Date() < deadline { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.05)) }
        XCTAssertEqual(fixture.back.selectedSessionID, linked.id)
        XCTAssertEqual(fixture.library.frontmostWindowID, fixture.backID)
    }
}

@MainActor
final class LiveDaemons {
    let socketDirectory: String
    private let state: URL
    let zmx = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("agterm/Resources/zmx/zmx")
    private var names: [String] = []
    private var suspended: [pid_t] = []

    init(stateDirectory: URL) {
        state = stateDirectory
        socketDirectory = ZmxSupport.socketDirectory(forStateDirectory: stateDirectory.path)
    }

    func start(paneID: UUID, command: [String]) throws {
        try start(name: ZmxSupport.daemonName(for: paneID), command: command)
    }

    func start(name: String, command: [String]) throws {
        names.append(name)
        _ = try run(["attach", "--detached", name] + command, readsOutput: false)
    }

    func waitForCommands(of sessions: [Session], lookup: ZmxDaemonForeground) throws {
        let deadline = Date().addingTimeInterval(10)
        for session in sessions {
            let view = try XCTUnwrap(session.surface as? GhosttySurfaceView)
            while ForegroundProcess.command(for: view, shellBasename: "zsh", zmxForeground: lookup) == nil {
                guard Date() < deadline else { throw POSIXError(.ETIMEDOUT) }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
        }
    }

    func leaderPID(paneID: UUID) throws -> pid_t {
        let name = ZmxSupport.daemonName(for: paneID)
        return try XCTUnwrap(ZmxListParser.parse(run(["list"])).first { $0.name == name }?.leaderPID)
    }

    func suspend(paneID: UUID) throws {
        try suspend(leader: leaderPID(paneID: paneID))
    }

    func suspend(leader: pid_t) throws {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, leader]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0, info.kp_proc.p_pid == leader
        else { throw POSIXError(.ESRCH) }
        let daemon = info.kp_eproc.e_ppid
        guard daemon > 1, kill(daemon, SIGSTOP) == 0 else { throw POSIXError(.ESRCH) }
        suspended.append(daemon)
    }

    func stop() {
        for pid in suspended { kill(pid, SIGCONT) }
        if !names.isEmpty { _ = try? run(["kill"] + names + ["--force"], readsOutput: false) }
        try? FileManager.default.removeItem(atPath: socketDirectory)
    }

    private func run(_ arguments: [String], readsOutput: Bool = true) throws -> String {
        let process = Process()
        process.executableURL = zmx
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        environment["ZMX_DIR"] = socketDirectory
        environment["HOME"] = state.path
        environment["SHELL"] = "/bin/zsh"
        environment.removeValue(forKey: "ZMX_SESSION")
        environment.removeValue(forKey: "ZMX_SESSION_PREFIX")
        environment.removeValue(forKey: "ZDOTDIR")
        process.environment = environment
        process.currentDirectoryURL = state
        let output = Pipe()
        process.standardOutput = readsOutput ? output : FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning, Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        if process.isRunning {
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
            throw POSIXError(.ETIMEDOUT)
        }
        return readsOutput ? String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self) : ""
    }
}

@MainActor
private struct LinkFixture {
    let state: URL
    let library: WindowLibrary
    let delegate = AppDelegate()
    let frontID: UUID
    let backID: UUID
    let front: AppStore
    let back: AppStore
    let hostFront: NSWindow
    let hostBack: NSWindow

    init() throws {
        state = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-open-url-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: state)
        frontID = try XCTUnwrap(library.activeWindowID)
        backID = library.newWindow(name: "back").id
        library.frontmostWindowID = frontID
        front = try XCTUnwrap(library.store(for: frontID))
        back = try XCTUnwrap(library.store(for: backID))
        hostFront = Self.register(frontID)
        hostBack = Self.register(backID)
        delegate.library = library
        delegate.actions = AppActions(library: library)
    }

    private static func register(_ id: UUID) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        WindowRegistry.shared.register(id, window: window)
        return window
    }

    func tearDown() {
        [frontID, backID].forEach { WindowRegistry.shared.unregister($0) }
        [hostFront, hostBack].forEach { $0.orderOut(nil) }
        try? FileManager.default.removeItem(at: state)
    }
}
