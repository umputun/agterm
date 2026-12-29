import XCTest
@testable import agterm
import agtermCore

@MainActor
final class SettingsModelTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var model: SettingsModel!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-settings-model-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            model = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            GhosttyApp.shared.setFlaggedViewLayout(.flat)
            GhosttyApp.shared.setSidebarDensity(.standard)
            HtmlOverlayRegistry.shared.setZoom(1, viewers: 1)
            model = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testPersistAndApplyDuringThemePreviewKeepsTheCommittedTheme() {
        let committed = model.settings.theme

        model.previewTheme("Dracula")
        model.setSidebarDensity(.compact)
        let saved = SettingsStore(directory: stateDir).load()
        model.revertThemePreview(theme: committed, darkTheme: nil)
        model.setConfirmCloseSession(true)

        XCTAssertEqual(saved.theme, committed)
        XCTAssertEqual(saved.sidebarDensity, "compact")
        XCTAssertEqual(SettingsStore(directory: stateDir).load().theme, committed)
    }
}
