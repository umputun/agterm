import AppKit
import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class AppActionsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private var actions: AppActions!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-actions-tests-\(UUID().uuidString)", isDirectory: true)
            try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
            library = WindowLibrary(directory: stateDir)
            settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
            actions = AppActions(library: library)
            actions.settingsModel = settings
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            HtmlOverlayRegistry.shared.setZoom(1, viewers: 1)
            HtmlOverlayRegistry.shared.closePageSession = nil
            actions = nil
            settings = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    // a window step must never reach the `openWindow` hub: for a target still attaching its raise fails, the
    // hub falls back to enqueueClaim + a fresh scene, and one store ends up with two windows. No NSWindow is
    // registered under XCTest, so every raise here fails — the state the guard exists for.
    func testWindowStepNeverOpensASceneForAnUnattachedTarget() throws {
        _ = library.newWindow(name: "second")
        XCTAssertTrue(library.canStepWindows, "two open windows are needed for a step to have a target")
        let before = library.frontmostWindowID
        var opened: [WindowInfo.ID] = []
        actions.openWindow = { opened.append($0) }

        actions.selectNextWindow()
        actions.selectPreviousWindow()

        XCTAssertEqual(opened, [], "an unraisable step must drop, not spawn a second scene for the store")
        XCTAssertEqual(library.frontmostWindowID, before, "a step that did not raise must not move frontmost")
    }
}
