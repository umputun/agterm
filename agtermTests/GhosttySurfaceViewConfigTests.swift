import agtermCore
import AppKit
import GhosttyKit
import XCTest
@testable import agterm

@MainActor
final class GhosttySurfaceViewConfigTests: XCTestCase {
    private var stateDir: URL!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-surface-config-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    // a per-surface config replaced the surface's wait_after_command, so a background set mid-run lost the hold
    func testAWaitPaneKeepsItsHoldThroughABackgroundAndAReload() throws {
        let fix = try paneFixture(backedByZmx: false, wait: true)
        fix.view.session?.backgroundWatermark = BackgroundWatermark(kind: .color, colorHex: "#203040")

        fix.view.applyWatermarkFromSession()
        XCTAssertEqual(waitsAfterCommand(fix.view), true)
        let colored = fix.view.ownedConfigs.last
        fix.settings.reloadGhosttyConfig()

        XCTAssertNotEqual(fix.view.ownedConfigs.last, colored)
        XCTAssertEqual(waitsAfterCommand(fix.view), true)
        XCTAssertNotEqual(abnormalExitRuntime(fix.view), 0)
    }

    private func paneFixture(backedByZmx: Bool, wait: Bool) throws -> (settings: SettingsModel, view: GhosttySurfaceView) {
        let library = WindowLibrary(directory: stateDir)
        let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory()))
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat", waitAfterCommand: wait,
                                      backedByZmx: backedByZmx)
        view.session = session
        session.surface = view
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 320), styleMask: [],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = view
        addTeardownBlock { window.orderOut(nil) }
        XCTAssertTrue(view.isRealized)
        return (settings, view)
    }

    /// waitsAfterCommand reads the hold from the view's per-surface config, nil when it has none.
    private func waitsAfterCommand(_ view: GhosttySurfaceView) -> Bool? {
        guard let config = view.ownedConfigs.last else { return nil }
        var value = false
        let key = "wait-after-command"
        let read = key.withCString { ghostty_config_get(config, &value, $0, UInt(key.utf8.count)) }
        return read ? value : nil
    }

    /// abnormalExitRuntime reads the threshold from the view's per-surface config, nil when it has none.
    private func abnormalExitRuntime(_ view: GhosttySurfaceView) -> UInt32? {
        guard let config = view.ownedConfigs.last else { return nil }
        var value: UInt32 = 0
        let key = "abnormal-command-exit-runtime"
        let read = key.withCString { ghostty_config_get(config, &value, $0, UInt(key.utf8.count)) }
        return read ? value : nil
    }
}
