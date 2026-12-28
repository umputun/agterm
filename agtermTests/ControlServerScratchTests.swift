import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for which `session.scratch` calls move the window's selection.
@MainActor
final class ControlServerScratchTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var server: ControlServer!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-control-scratch-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            server = ControlServer(
                library: library,
                actions: AppActions(library: library),
                settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                socketPath: stateDir.appendingPathComponent("control.sock").path
            )
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            server = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    private func twoSessions() throws -> (store: AppStore, background: Session, selected: Session) {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let background = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        let selected = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        store.selectSession(selected.id)
        return (store, background, selected)
    }

    func testActionAcknowledgesBeforeRunningOnSelection() async throws {
        let (_, background, selected) = try twoSessions()
        XCTAssertFalse(server.runAction(.closeSplit).ok)
        XCTAssertTrue(server.runAction(.toggleScratch).ok)
        XCTAssertFalse(selected.scratchActive)
        await withCheckedContinuation { continuation in RunLoop.main.perform { continuation.resume() } }
        XCTAssertTrue(selected.scratchActive)
        XCTAssertFalse(background.scratchActive)
    }

    func testActionIsRefusedDuringEventTracking() throws {
        _ = try twoSessions()
        let server = try XCTUnwrap(self.server)
        let timer = Timer(timeInterval: 0, repeats: false) { _ in
            MainActor.assumeIsolated {
                let reply = server.runAction(.closeSession)
                XCTAssertFalse(reply.ok)
                XCTAssertEqual(reply.error, "event tracking in progress")
            }
        }
        RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate() }
        let deadline = Date().addingTimeInterval(1)
        while timer.isValid && Date() < deadline {
            RunLoop.main.run(mode: .eventTracking, before: deadline)
        }
        XCTAssertFalse(timer.isValid, "event tracking timer never fired")
    }

    func testQueuedActionRechecksEnablementAfterSelectionChanges() async throws {
        let (store, _, selected) = try twoSessions()
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        XCTAssertTrue(server.runAction(.toggleScratch).ok)
        let page = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory(), content: .page))
        XCTAssertEqual(store.selectedSessionID, page.id)
        await withCheckedContinuation { continuation in RunLoop.main.perform { continuation.resume() } }
        XCTAssertFalse(page.scratchActive)
        XCTAssertFalse(selected.scratchActive)
    }

    func testACommandReplacesARestoredLiveScratchsDaemon() throws {
        let (store, background, _) = try twoSessions()
        let saved = UUID()
        store.recordLiveScratch(background.id, identity: saved)

        let shown = server.scratchSession(background.id.uuidString, window: nil, mode: "on", command: "htop", follow: false)
        XCTAssertTrue(shown.ok, "\(shown)")

        XCTAssertNil(background.scratchDaemon)
        XCTAssertTrue(background.scratchActive)
        let view = agtermApp.makeScratchSurface(for: background, store: store, env: [:], suppressAutoFocus: true,
                                                actions: AppActions(library: library), decision: RestoreMode.live.launchDecision(liveUnavailableReason: nil))
        let fresh = try XCTUnwrap(background.scratchDaemon?.identity)
        defer { ZmxLeadBook.shared.forget(pane: fresh) }
        XCTAssertNotEqual(fresh, saved)
        XCTAssertEqual(view.paneToken, fresh.uuidString)
        XCTAssertNil(background.scratchCommand, "the factory spent the command on the new daemon")
    }
}
