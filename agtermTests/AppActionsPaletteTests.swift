import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for `AppActions`' palette surface: the ⌃⇧P palette's "Move Session to X" destinations,
/// built from live `AppStore` state in the app target so it needs a window library and a real store, and the built-in
/// dispatch `perform(_:)` routes a keybound action through.
@MainActor
final class AppActionsPaletteTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-palette-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            actions = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    // a subtitle match left a destructive row alone and preselected for Return
    func testRefusalQueryLeavesNoRowInACallerSuppliedConfirm() {
        let rows = [PaletteItem(title: "Confirm", subtitle: "cannot be undone", run: {}), PaletteItem(title: "Cancel", run: {})]
        XCTAssertTrue(CommandPalette.ranked(rows, query: "no", keepsSourceOrder: false, callerSupplied: true).isEmpty)
    }

    func testMoveRowsMoveTheSessionSelectedWhenTheyRun() throws {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let first = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        let second = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        let target = store.addWorkspace(name: "target")
        store.selectSession(first.id)
        let move = try XCTUnwrap(actions.paletteActions().first { $0.id == "move-\(target.id)" })

        store.selectSession(second.id)
        XCTAssertTrue(move.isEnabled())
        move.run()

        XCTAssertEqual(store.workspace(forSession: first.id)?.id, owner)
        XCTAssertEqual(store.workspace(forSession: second.id)?.id, target.id)
    }

    func testActionCatalog() {
        XCTAssertEqual(Action.bindable.count, 70)
        XCTAssertEqual(Action.paletteOrder.count, 78)
        XCTAssertEqual(Set(Action.paletteOrder).count, 78)
        XCTAssertEqual(Set(Action.allCases).subtracting(Action.paletteOrder),
                       [.newWindow, .renameWindow, .deleteWindow, .commandPalette, .customCommandPalette, .sessionPalette])
        XCTAssertEqual(Action.toggleSearch.title, "Find…")
    }
}

extension AppActionsPaletteTests {
    func testPaletteDismissalAndReplacement() throws {
        let controller = PaletteController()
        actions.palette = controller
        controller.open(.actions)
        let disabled = PaletteItem(title: "Disabled", isEnabled: { false }, run: { XCTFail("Disabled item ran") })
        PaletteMode.actions.run(disabled, controller: controller)
        XCTAssertEqual(controller.mode, .actions)
        let theme = try XCTUnwrap(actions.paletteActions().first { $0.title == Action.selectTheme.title })
        PaletteMode.actions.run(theme, controller: controller)
        XCTAssertEqual(controller.mode, .themes)
        PaletteMode.themes.run(PaletteItem(title: "Theme") { XCTFail("Return must leave a theme preview untouched") }, controller: controller)
        XCTAssertEqual(controller.mode, .themes)
        XCTAssertFalse(PaletteMode.themes.keepsSourceOrder)
        XCTAssertFalse(PaletteMode.themes.isEditor)
        var calls = 0
        let item = PaletteItem(title: "Pick") { calls += 1 }
        PaletteMode.picker.run(item, controller: controller)
        XCTAssertEqual(controller.mode, .themes)
        controller.open(.focusEditor)
        PaletteMode.focusEditor.run(item, controller: controller)
        XCTAssertEqual(controller.mode, .focusEditor)
        XCTAssertEqual(calls, 2)
    }

    func testThemeRollbackAndCommit() {
        let model = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        actions.settingsModel = model
        model.setSystemThemes(light: "GitHub Light", dark: "Dracula")
        actions.beginThemePreview()
        actions.previewTheme("Nord")
        actions.previewTheme("Solarized Dark")
        actions.cancelThemePreview()
        XCTAssertEqual(model.settings.theme, "GitHub Light")
        XCTAssertEqual(model.settings.darkTheme, "Dracula")
        actions.beginThemePreview()
        actions.previewTheme("Nord")
        actions.commitThemePreview()
        actions.cancelThemePreview()
        let saved = SettingsStore(directory: stateDir).load()
        XCTAssertEqual(saved.activeTheme(isDark: GhosttyApp.currentIsDark()), "Nord")
        model.setLightTheme("agterm")
    }
}
