import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class AppActionsOverlayTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private var actions: AppActions!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-actions-overlay-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        library = WindowLibrary(directory: stateDir)
        settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        actions = AppActions(library: library)
        actions.settingsModel = settings
    }

    override func tearDown() async throws {
        actions = nil
        settings = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        stateDir = nil
        try await super.tearDown()
    }

    private func activeSession() throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        return (store, try XCTUnwrap(store.activeSession))
    }

    func testCommandWSkipsAHiddenSessionOverlayAndClosesTheFocusedPaneOverlay() throws {
        let (store, session) = try activeSession()
        XCTAssertTrue(store.openOverlay(session.id, command: "less"))
        XCTAssertNil(store.openPaneOverlay(session.id, pane: .left, command: "htop"))
        session.overlayHidden = true

        XCTAssertTrue(actions.closeActiveSession())

        XCTAssertNil(session.paneOverlay(.left), "the visible pane overlay is the one in front")
        XCTAssertTrue(session.overlayActive, "the hidden session overlay stays")
        XCTAssertTrue(session.overlayHidden)
    }

    func testCommandWClosesTheScratchOverlayThenHidesTheScratch() throws {
        let (store, session) = try activeSession()
        XCTAssertNil(store.openPaneOverlay(session.id, pane: .left, command: "htop"))
        store.toggleScratch(session.id)
        XCTAssertNil(store.openPaneOverlay(session.id, pane: .scratch, command: "lazygit"))

        XCTAssertTrue(actions.closeActiveSession())
        XCTAssertNil(session.paneOverlay(.scratch))
        XCTAssertTrue(session.scratchActive)

        XCTAssertTrue(actions.closeActiveSession())
        XCTAssertFalse(session.scratchActive)
        XCTAssertNotNil(session.paneOverlay(.left), "the overlay under the scratch stays")
    }

    func testFindKeepsItsQueryInAHiddenScratchUntilTheVisibleTerminalStartsItsOwn() throws {
        let (store, session) = try activeSession()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let main = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        let scratch = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        defer {
            for view in [main, scratch] { view.teardown(); view.removeFromSuperview() }
            window.orderOut(nil)
        }
        for view in [main, scratch] {
            view.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
            window.contentView?.addSubview(view)
            view.createSurface()
            XCTAssertTrue(view.isRealized)
            agtermApp.wireSearchCallbacks(view, store: store, sessionID: session.id, actions: actions)
        }
        session.surface = main
        session.scratchSurface = scratch
        store.toggleScratch(session.id)
        actions.toggleSearch()
        waitForSearch(in: session)
        XCTAssertTrue(session.searchSurface === scratch)
        actions.updateSearchNeedle("needle")

        store.toggleScratch(session.id)
        XCTAssertTrue(session.searchSurfaceCovered)
        store.toggleScratch(session.id)
        XCTAssertFalse(session.searchSurfaceCovered)
        XCTAssertEqual(session.searchNeedle, "needle")

        store.toggleScratch(session.id)
        actions.toggleSearch()
        waitForSearch(in: session)
        scratch.onSearchEnd?()
        XCTAssertTrue(session.searchActive)
        XCTAssertTrue(session.searchSurface === main)
        XCTAssertEqual(session.searchNeedle, "")
    }

    private func waitForSearch(in session: Session) {
        let deadline = Date().addingTimeInterval(5)
        while !session.searchActive, Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertTrue(session.searchActive)
    }
}
