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

    private func activeSession() throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        return (store, try XCTUnwrap(store.activeSession))
    }

    private func surfaceView(token: String) -> GhosttySurfaceView {
        GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat", env: ["AGTERM_PANE_ID": token])
    }
}
