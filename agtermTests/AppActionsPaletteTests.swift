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

    func testDeleteWindowRowDisablesWhenOnlyOneWindowRemains() throws {
        let second = library.newWindow()
        let delete = try XCTUnwrap(actions.paletteActions().first { $0.title == "Delete Window" })
        XCTAssertTrue(delete.isEnabled())

        library.removeWindow(second.id)
        XCTAssertFalse(delete.isEnabled())
        XCTAssertFalse(delete.runIfEnabled())
        XCTAssertEqual(library.windows.count, 1)
    }

    // Find was disabled with the terminal-only commands on a page session whose page has its own Find
    func testFindIsEnabledOnlyForAPageSessionWithItsOwnFind() throws {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let terminal = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        for (source, enabled) in [(HtmlSource.markdown(path: "/tmp/notes.md"), true), (.file(path: "/tmp/page.html", grantRoot: nil), false)] {
            _ = try store.addPageSession(after: terminal.id, overlay: HtmlOverlay(source: source)).get()
            XCTAssertEqual(Action.toggleSearch.isEnabled(in: actions.actionContext), enabled)
        }
    }

    // an ask from a remote host sits in the session's own slot, and Find opened under it took its keyboard
    func testFindIsDisabledWhileAnAskCoversTheActivePageSession() throws {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let terminal = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        let page = try store.addPageSession(after: terminal.id, overlay: HtmlOverlay(source: .markdown(path: "/tmp/notes.md"))).get()
        let ask = PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: [ControlAskButton(id: "yes", label: "Yes")], style: .gui)
        XCTAssertTrue(page.openAsk(ask))
        XCTAssertFalse(Action.toggleSearch.isEnabled(in: actions.actionContext))
    }

    func testKeyboardPaletteLaunchersOpenAndCloseTheRequestedPalette() {
        // the launchers are off while a window outside the registry has the keyboard, as the host's own can on CI
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let windowID = UUID()
        WindowRegistry.shared.register(windowID, window: window)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        defer {
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            WindowRegistry.shared.unregister(windowID)
        }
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
