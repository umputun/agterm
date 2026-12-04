import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class AgtermAppProgressTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-progress-wiring-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
    }

    override func tearDown() async throws {
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    func testAReportFromTheSessionsOwnSurfaceReachesTheStore() throws {
        let (store, session) = try activeSession()
        let view = surfaceView(token: session.paneIdentity.uuidString)
        session.surface = view
        agtermApp.wireProgress(view, sessionID: session.id, library: library)

        view.onProgress?(.update(PaneProgress(state: .set, percent: 42)))

        XCTAssertEqual(store.shownProgress(of: session)?.progress, PaneProgress(state: .set, percent: 42))
    }

    // a replaced surface's late report would otherwise bring back a report its replacement cleared
    func testAReportFromASurfaceThatLeftItsSlotIsDropped() throws {
        let (store, session) = try activeSession()
        let retired = surfaceView(token: session.paneIdentity.uuidString)
        agtermApp.wireProgress(retired, sessionID: session.id, library: library)
        session.surface = surfaceView(token: session.paneIdentity.uuidString)

        retired.onProgress?(.update(PaneProgress(state: .set, percent: 42)))

        XCTAssertNil(store.shownProgress(of: session))
    }

    func testAProgramOverlaysReportReachesTheRowAndItsHeldExitClearsIt() throws {
        let (store, session) = try activeSession()
        XCTAssertTrue(store.openOverlay(session.id, command: "build", wait: true))
        let view = agtermApp.makeOverlaySurface(for: session, store: store, pane: nil, env: [:], library: library)
        session.overlaySurface = view

        view.onProgress?(.update(PaneProgress(state: .set, percent: 42)))
        XCTAssertEqual(store.shownProgress(of: session), ShownProgress(pane: .overlay, progress: PaneProgress(state: .set, percent: 42)))

        view.onExitHeld?()
        XCTAssertNil(store.shownProgress(of: session))
        XCTAssertTrue(session.overlayActive, "a held exit keeps the overlay up")
    }

    func testAPaneOverlaysReportIsKeptApartFromItsPane() throws {
        let (store, session) = try activeSession()
        session.surface = surfaceView(token: session.paneIdentity.uuidString)
        XCTAssertNil(store.openPaneOverlay(session.id, pane: .left, command: "build"))
        let view = agtermApp.makeOverlaySurface(for: session, store: store, pane: .left, env: [:], library: library)
        session.setPaneOverlaySurface(view, pane: .left)

        view.onProgress?(.update(PaneProgress(state: .pause, percent: nil)))

        XCTAssertNotEqual(view.progressToken, session.surface?.progressToken)
        XCTAssertEqual(store.shownProgress(of: session)?.pane, .overlayLeft)
    }

    func testOverlaysReportUnderTokensOfTheirOwn() throws {
        let (store, session) = try activeSession()
        session.surface = surfaceView(token: session.paneIdentity.uuidString)
        XCTAssertNil(store.openPaneOverlay(session.id, pane: .left, command: "build"))
        let pane = agtermApp.makeOverlaySurface(for: session, store: store, pane: .left, env: [:], library: library)
        session.setPaneOverlaySurface(pane, pane: .left)
        XCTAssertTrue(store.openOverlay(session.id, command: "quiet", wait: false))
        let silent = agtermApp.makeOverlaySurface(for: session, store: store, pane: nil, env: [:], library: library)
        session.overlaySurface = silent

        pane.onProgress?(.update(PaneProgress(state: .set, percent: 42)))

        XCTAssertFalse(pane.progressToken.isEmpty)
        XCTAssertFalse(silent.progressToken.isEmpty)
        XCTAssertNotEqual(pane.progressToken, silent.progressToken)
        XCTAssertTrue(session.programOverlayVisible)
        let node = store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
        XCTAssertEqual(node?.progress?.map(\.pane), ["overlay-left"])
        XCTAssertNil(store.shownProgress(of: session))
    }

    func testAHudIsNotWiredForProgress() throws {
        let (store, session) = try activeSession()
        store.openHud(session.id, command: "hud.sh", spec: HudSpec(message: "building"),
                      file: stateDir.appendingPathComponent("body").path, size: HudPanelSize(widthPercent: 30, heightPercent: 8))

        XCTAssertNil(agtermApp.makeOverlaySurface(for: session, store: store, pane: nil, env: [:], library: library).onProgress)
    }

    private func activeSession() throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        return (store, try XCTUnwrap(store.activeSession))
    }

    private func surfaceView(token: String) -> GhosttySurfaceView {
        GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat", env: ["AGTERM_PANE_ID": token])
    }
}
