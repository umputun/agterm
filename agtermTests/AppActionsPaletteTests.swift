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

    func testWindowActionsAppearOnceAndPaletteLaunchersStayOut() {
        XCTAssertFalse(actions.paletteActions().contains { $0.title == "Delete Window" })
        _ = library.newWindow()
        let rows = actions.paletteActions()
        let titles = rows.map(\.title)
        for action in [Action.newWindow, .renameWindow, .deleteWindow] {
            XCTAssertEqual(titles.filter { $0 == action.title }.count, 1)
        }
        for launcher in [Action.commandPalette, .sessionPalette, .customCommandPalette] {
            XCTAssertFalse(titles.contains(launcher.title))
        }
    }

    func testDeleteWindowRowDisablesWhenOnlyOneWindowRemains() throws {
        let second = library.newWindow()
        let delete = try XCTUnwrap(actions.paletteActions().first { $0.title == "Delete Window" })
        XCTAssertTrue(delete.isEnabled())

        library.removeWindow(second.id)
        XCTAssertFalse(delete.isEnabled())
        XCTAssertFalse(delete.runIfEnabled())
        XCTAssertEqual(library.windows.count, 1)
    }

    func testKeyboardPaletteLaunchersOpenAndCloseTheRequestedPalette() {
        let palette = PaletteController()
        actions.palette = palette
        for (action, mode) in [(Action.commandPalette, PaletteMode.actions), (.sessionPalette, .sessions),
                               (.customCommandPalette, .customCommands)] {
            actions.perform(action, in: nil)
            XCTAssertEqual(palette.mode, mode)
            actions.perform(action, in: nil)
            XCTAssertNil(palette.mode)
        }
    }
}
