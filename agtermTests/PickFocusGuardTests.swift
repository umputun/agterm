import SwiftUI
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for the guards on the terminal focus retry loops: the window-scoped picker predicate
/// both loops read, and the selection gate that keeps a control-addressed background session from taking
/// first responder. The registries and the window library are app-side state, so this cannot live in
/// agtermCore's host-free tests.
@MainActor
final class PickFocusGuardTests: XCTestCase {
    func testSessionAskGuardTracksPaneSelectionAndHigherPriorityInput() throws {
        let fixture = try SessionAskTestFixture()
        defer { fixture.close() }
        try fixture.open(pane: .right)
        fixture.session.splitFocused = true
        fixture.mount()
        let catcher = try XCTUnwrap(fixture.catcher)
        let input = try XCTUnwrap(catcher.sessionInput)
        XCTAssertTrue(input.ownsInput(in: fixture.window, pane: .right))
        XCTAssertFalse(input.ownsInput(in: fixture.window, pane: .left))
        XCTAssertTrue(GhosttySurfaceView.pickOwnsFocus(in: fixture.window, session: fixture.session, pane: .right))
        XCTAssertFalse(GhosttySurfaceView.pickOwnsFocus(in: fixture.window, session: fixture.session, pane: .left))
        fixture.session.splitFocused = false
        XCTAssertFalse(input.ownsInput(in: fixture.window))
        input.selectPane()
        XCTAssertTrue(fixture.session.splitFocused)
        fixture.store.selectedSessionID = nil
        XCTAssertFalse(input.ownsInput(in: fixture.window))
        fixture.store.selectedSessionID = fixture.session.id
        fixture.actions.renamePending = true
        XCTAssertFalse(input.ownsInput(in: fixture.window))
        XCTAssertTrue(GhosttySurfaceView.pickOwnsFocus(in: fixture.window, session: fixture.session, pane: .right))
        fixture.actions.renamePending = false
        let palette = PaletteController()
        fixture.actions.palette = palette
        palette.open(.actions)
        XCTAssertFalse(input.ownsInput(in: fixture.window))
        XCTAssertTrue(GhosttySurfaceView.pickOwnsFocus(in: fixture.window, session: fixture.session, pane: .right))
        palette.close()
        let pick = PickController()
        PickRegistry.shared.register(fixture.windowID, controller: pick)
        XCTAssertTrue(pick.open(PendingPick(id: "picker", items: [])))
        XCTAssertFalse(input.ownsInput(in: fixture.window))
        pick.cancel()
        XCTAssertTrue(input.ownsInput(in: fixture.window))
        XCTAssertTrue(pick.openAsk(PendingAsk(id: "gui", title: "GUI", buttons: [], style: .gui)))
        XCTAssertFalse(input.ownsInput(in: fixture.window))
        pick.cancelAsk()
        let content = try XCTUnwrap(fixture.window.contentView)
        let editor = NSTextView()
        let page = NativeTextView(theme: NativeTextTheme(HtmlOverlayRegistry.shared.theme(backgroundColor: nil), zoom: 1), gutter: false)
        content.addSubview(editor)
        content.addSubview(page)
        defer {
            editor.removeFromSuperview()
            page.removeFromSuperview()
        }
        XCTAssertTrue(fixture.window.makeFirstResponder(editor))
        XCTAssertFalse(input.ownsInput(in: fixture.window))
        XCTAssertTrue(fixture.window.makeFirstResponder(page.body))
        XCTAssertTrue(input.ownsInput(in: fixture.window))
        fixture.window.keyEligible = false
        XCTAssertFalse(input.ownsInput(in: fixture.window))
    }

    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var registeredWindowIDs: Set<UUID> = []
    private var registeredWindows: [UUID: NSWindow] = [:]

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-pick-focus-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            for id in registeredWindowIDs {
                PickRegistry.shared.unregister(id)
            }
            for (id, window) in registeredWindows {
                WindowRegistry.shared.unregister(id)
                window.orderOut(nil)
            }
            registeredWindows.removeAll()
            actions = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testSelectionGuardReadsTheSessionsOwnWindowNotTheFrontmostOne() throws {
        let frontStore = try XCTUnwrap(library.activeStore)
        let frontWorkspace = try XCTUnwrap(frontStore.currentWorkspaceID)
        let front = try XCTUnwrap(frontStore.addSession(toWorkspace: frontWorkspace, cwd: NSHomeDirectory()))
        frontStore.selectSession(front.id)

        let backgroundID = library.newWindow(name: "background").id
        let backStore = try XCTUnwrap(library.store(for: backgroundID))
        let backWorkspace = try XCTUnwrap(backStore.currentWorkspaceID)
        let shown = try XCTUnwrap(backStore.addSession(toWorkspace: backWorkspace, cwd: NSHomeDirectory()))
        let hidden = try XCTUnwrap(backStore.addSession(toWorkspace: backWorkspace, cwd: NSHomeDirectory()))
        backStore.selectSession(shown.id)

        XCTAssertTrue(actions.sessionIsSelected(front))
        XCTAssertTrue(actions.sessionIsSelected(shown),
                      "selected in its own window is enough; being in a background window is not a block")
        XCTAssertFalse(actions.sessionIsSelected(hidden),
                       "a mounted-but-hidden session must not take first responder")

        backStore.selectSession(hidden.id)
        XCTAssertTrue(actions.sessionIsSelected(hidden))
        XCTAssertFalse(actions.sessionIsSelected(shown), "the guard follows the selection, both ways")
    }

    func testTerminalRetryGuardTracksPickerForOwningAppKitWindow() throws {
        let ownerID = try XCTUnwrap(library.activeWindowID)
        let otherID = library.newWindow(name: "other").id
        let ownerWindow = registerWindow(ownerID)
        let otherWindow = registerWindow(otherID)
        let controller = registerPick(ownerID)

        XCTAssertFalse(GhosttySurfaceView.pickOwnsFocus(in: ownerWindow))
        XCTAssertTrue(controller.open(PendingPick(
            id: "in-flight-focus",
            items: [ControlPickItem(id: "one", label: "One")]
        )))

        XCTAssertTrue(GhosttySurfaceView.pickOwnsFocus(in: ownerWindow),
                      "an already-running focus retry must stop once this window gains a picker")
        XCTAssertFalse(GhosttySurfaceView.pickOwnsFocus(in: otherWindow),
                       "a picker must not stop a retry in another window")
        XCTAssertFalse(GhosttySurfaceView.pickOwnsFocus(in: nil))
    }

    private func registerPick(_ windowID: UUID) -> PickController {
        let controller = PickController()
        PickRegistry.shared.register(windowID, controller: controller)
        registeredWindowIDs.insert(windowID)
        return controller
    }

    /// Opt out of `isReleasedWhenClosed` for the same reason `ControlServerPickTests` does: this suite only
    /// hides its windows today, but a window it holds must not be released out from under ARC if one ever
    /// gets closed.
    private func registerWindow(_ windowID: UUID) -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        WindowRegistry.shared.register(windowID, window: window)
        registeredWindows[windowID] = window
        return window
    }
}
