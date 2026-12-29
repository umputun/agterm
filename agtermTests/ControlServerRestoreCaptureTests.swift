import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for `restore.capture` and for the checked save both restore commands acknowledge on: the
/// gate on the master setting, the response shape, and the failed-write ack. The argv read itself needs a
/// live `GhosttySurfaceView`, so a hosted session captures nothing and reports zero — which is exactly what
/// makes the gate and the reported text testable without driving the UI.
@MainActor
final class ControlServerRestoreCaptureTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settingsModel: SettingsModel!
    private var server: ControlServer!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-restore-capture-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            settingsModel = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
            XCTAssertTrue(settingsModel.setRestoreMode(.rerun))
            server = makeServer(launchMode: .rerun)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            server = nil
            settingsModel = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
        }
        try await super.tearDown()
    }

    func testTheRefusalLeavesAnEarlierCaptureAlone() {
        for session in library.allOpenSessions() {
            session.createSplitTerminal()
            session.foregroundCommand = ["sleep", "12345"]
            session.splitForegroundCommand = ["sleep", "12345"]
        }

        XCTAssertTrue(settingsModel.setRestoreMode(.live))
        _ = makeServer(launchMode: .rerun).captureRestoreCommands()

        // the SPLIT slot is what pins the gate. A hosted session has no `GhosttySurfaceView`, so the main
        // slot is never assigned and survives with the guard deleted too; the split slot is nil'd
        // unconditionally by the capture's `else` for a session with no shown split, so it goes red the
        // moment the guard stops returning early.
        XCTAssertTrue(library.allOpenSessions().allSatisfy { $0.splitForegroundCommand == ["sleep", "12345"] },
                      "with the setting off the command must not clear the split slot")
        XCTAssertTrue(library.allOpenSessions().allSatisfy { $0.foregroundCommand == ["sleep", "12345"] },
                      "with the setting off the command must not touch the slots at all")
    }

    func testCaptureReportsAFailedSave() throws {
        let windowsDir = try unwritableWindowsDirectory()
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: windowsDir.path) }

        let response = server.captureRestoreCommands()

        XCTAssertFalse(response.ok, "a capture whose save failed must not answer ok")
        XCTAssertEqual(response.error?.contains("save failed"), true, "the error should name the failed save")
    }

    func testLiveLaunchConfiguredForRerunCapturesThroughTheDaemonLookup() throws {
        let worker = try startWorker()
        defer { stopWorker(worker) }
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        session.surface = GhosttySurfaceView(
            workingDirectory: "/tmp", env: ["AGTERM_PANE_ID": session.paneIdentity.uuidString], backedByZmx: true)
        let daemon = ZmxSupport.daemonName(for: session.paneIdentity)
        let server = makeServer(launchMode: .live,
                                zmxDaemonForeground: ZmxDaemonForeground { $0 == daemon ? worker.processIdentifier : nil })

        let response = server.captureRestoreCommands()

        XCTAssertTrue(response.ok, response.error ?? "")
        XCTAssertEqual(response.result?.count, 1)
        XCTAssertEqual(try XCTUnwrap(savedSession()).foregroundCommand?.last, "30")
    }

    // a captured command still waiting to run is replayed twice: once by its pane, again after a crash.
    func testACommandStillWaitingToRunStaysOutOfTheSavedWindow() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        session.hasSplit = true
        session.isSplit = false
        session.pendingForegroundCommand = ["npm", "run", "dev"]
        session.pendingSplitForegroundCommand = ["tail", "-f", "log"]

        XCTAssertTrue(server.captureRestoreCommands().ok)

        let saved = try XCTUnwrap(savedSession())
        XCTAssertNil(saved.foregroundCommand)
        XCTAssertNil(saved.splitForegroundCommand)
        XCTAssertEqual(session.takePendingForegroundCommand(pane: .right), ["tail", "-f", "log"])
    }

    /// Pacing widens the gap between a pane mounting and spawning from milliseconds to seconds, so the
    /// disarm has to reach a seed that has not resolved yet. A capture-only session, since the command
    /// deliberately leaves the sticky pins alone.
    func testClearBeforeTheSeedResolvesLeavesAPlainShell() throws {
        let session = try XCTUnwrap(library.allOpenSessions().first)
        session.wasRestored = true
        session.pendingForegroundCommand = ["npm", "run", "dev"]
        let provider = LaunchSeedProvider.pane(
            session: session, pane: .left, disposition: .ordinary,
            policy: .init(restoreEnabled: true, denylist: [], runningNames: nil))
        XCTAssertTrue(provider.shouldPace)

        XCTAssertTrue(server.clearRestoreCommands().ok)

        let seed = provider.resolve(.left)
        XCTAssertNil(seed.command)
        XCTAssertNil(seed.initialInput)
    }

    private func makeServer(launchMode: RestoreMode,
                            zmxDaemonForeground: ZmxDaemonForeground? = nil) -> ControlServer {
        ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: settingsModel,
            identity: AppIdentity(version: "9.9.9", commit: "testsha"),
            launchRestoreMode: launchMode,
            zmxDaemonForeground: zmxDaemonForeground,
            socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path
        )
    }

    private func savedSession() throws -> SessionSnapshot? {
        let windowID = try XCTUnwrap(library.activeWindowID)
        return PersistenceStore(
            directory: stateDir.appendingPathComponent("windows"), fileName: "\(windowID.uuidString).json")
            .load().workspaces.first?.sessions.first
    }

    private func startWorker() throws -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        try process.run()
        return process
    }

    private func stopWorker(_ process: Process) {
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
    }

    /// The atomic write creates a temp file in the directory, so 0o500 makes it throw.
    private func unwritableWindowsDirectory() throws -> URL {
        XCTAssertTrue(library.saveAllOpenChecked(), "precondition: the store should be writable to start")
        let windowsDir = stateDir.appendingPathComponent("windows")
        XCTAssertTrue(FileManager.default.fileExists(atPath: windowsDir.path),
                      "precondition: the first save should have created the windows directory")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: windowsDir.path)
        return windowsDir
    }
}
