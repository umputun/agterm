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

    private func activeSession() throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        return (store, try XCTUnwrap(store.activeSession))
    }

    private func surfaceView(token: String) -> GhosttySurfaceView {
        GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat", env: ["AGTERM_PANE_ID": token])
    }
}
