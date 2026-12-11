import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for the app-side picker seam: window resolution, per-window registry lookup,
/// palette coordination, and the optional follow presentation all require the real app target.
@MainActor
final class ControlServerPickTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var server: ControlServer!
    private var registeredPickIDs: Set<WindowInfo.ID> = []
    private var registeredWindows: [WindowInfo.ID: NSWindow] = [:]
    private var registeredZoomIDs: Set<WindowInfo.ID> = []
    private var registeredDashboardIDs: Set<WindowInfo.ID> = []

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-control-pick-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
            let settings = SettingsModel(
                library: library,
                settingsStore: SettingsStore(directory: stateDir)
            )
            server = ControlServer(
                library: library,
                actions: actions,
                settingsModel: settings,
                identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                socketPath: stateDir.appendingPathComponent("control.sock").path
            )
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            for id in registeredPickIDs {
                PickRegistry.shared.unregister(id)
            }
            for id in registeredZoomIDs {
                TerminalZoomRegistry.shared.unregister(id)
            }
            for id in registeredDashboardIDs {
                DashboardControllerRegistry.shared.unregister(id)
            }
            for (id, window) in registeredWindows {
                WindowRegistry.shared.unregister(id)
                window.close()
            }
            registeredPickIDs.removeAll()
            registeredZoomIDs.removeAll()
            registeredDashboardIDs.removeAll()
            registeredWindows.removeAll()
            server = nil
            actions = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testCloseSessionChordCancelsPickAheadOfTerminalZoom() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let controller = registerPick(windowID)
        let zoom = TerminalZoomController()
        TerminalZoomRegistry.shared.register(windowID, controller: zoom)
        registeredZoomIDs.insert(windowID)
        let pick = makePick("command-w")
        XCTAssertTrue(controller.open(pick))
        zoom.set(.on, target: .session(session.id, .primary))

        XCTAssertTrue(actions.closeActiveSession())

        XCTAssertEqual(
            controller.result(for: pick.id),
            ControlPickResult(result: .cancelled)
        )
        XCTAssertEqual(
            zoom.target,
            .session(session.id, .primary),
            "the terminal zoom behind a pending pick must survive the first close-session chord"
        )
    }

    private func makePick(_ id: String) -> PendingPick {
        PendingPick(id: id, items: [ControlPickItem(id: "item", label: "Item")])
    }

    private func registerPick(_ id: WindowInfo.ID) -> PickController {
        let controller = PickController()
        PickRegistry.shared.register(id, controller: controller)
        registeredPickIDs.insert(id)
        return controller
    }
}
