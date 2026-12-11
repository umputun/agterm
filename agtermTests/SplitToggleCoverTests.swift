import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for `AppActions.toggleSplit`'s cover rung — ⌘D / the toolbar button / View ▸ Split /
/// the palette all funnel through it — and for `closeSplit`, the palette's teardown beside it.
/// Lives here rather than in `agtermUITests` for the same reasons as
/// `SessionNavRevealTests`: it reaches `AppActions` through `@testable import agterm`, observes MODEL flags
/// (`isSplit`, `scratchActive`) that need no terminal surface, and runs on every push via `scripts/test-app.sh`.
@MainActor
final class SplitToggleCoverTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-split-cover-tests-\(UUID().uuidString)", isDirectory: true)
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

    private func activeSession() throws -> Session {
        let store = try XCTUnwrap(library.activeStore)
        return try XCTUnwrap(store.activeSession)
    }

    func testShownScratchIsDismissedInsteadOfClosingTheSplit() throws {
        let session = try activeSession()
        actions.toggleSplit()
        session.scratchActive = true

        actions.closeSplit()

        XCTAssertFalse(session.scratchActive, "the cover goes first, as it does for ⌘D and ⌘W")
        XCTAssertTrue(session.hasSplit, "a live pane must not be destroyed behind a cover that hides it")
    }

    func testFullOverlayMakesCloseSplitInert() throws {
        let session = try activeSession()
        actions.toggleSplit()
        session.overlayActive = true
        session.overlaySizePercent = nil

        actions.closeSplit()

        XCTAssertTrue(session.hasSplit, "the panes are invisible under a full overlay and must not be torn down")
    }
}
