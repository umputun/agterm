import AppKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for the plain-session-nav pane reveal (`AppActions.navigatePlain(_:)`). This lives in
/// the app-hosted target rather than `agtermUITests` on purpose: it reaches `AppActions` directly through
/// `@testable import agterm`, needs no terminal surface to observe the outcome (the reveal's `.left`/nil
/// arm writes the MODEL flag `splitFocused` before it ever touches first responder), and — unlike the
/// XCUITest suite, which CI does not run — it runs on every push via `scripts/test-app.sh`.
@MainActor
final class SessionNavRevealTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-session-nav-tests-\(UUID().uuidString)", isDirectory: true)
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

    func testVisitingACompletionRevealsAnUnrealizedHiddenSplit() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        store.setSplitVisibility(session.id, shown: true)
        store.setSplitVisibility(session.id, shown: false)
        session.splitFocused = false
        store.applyControlStatus(AgentIndicator(status: .completed, autoReset: true, statusPane: .right), forSession: session.id)
        XCTAssertNil(session.splitSurface)

        let indicator = store.selectSession(session.id)
        actions.revealActiveBlockedPane(captured: indicator)

        XCTAssertFalse(session.isSplit)
        XCTAssertEqual(session.renderedPanes, [.right])
        XCTAssertEqual(session.agentIndicator.status, .idle)
    }

    // `next` wraps within the filtered set, so a one-element set re-selects the current session, and
    // `selectSession` does not short-circuit a same-target select — it still returns an indicator, and
    // revealing on it would clear `splitFocused` on a keystroke that moved nothing. An UNTAGGED `blocked`
    // routes to the `.left`/nil arm, the arm that does the clearing.
    func testPlainNavThatMovesNothingKeepsSplitFocus() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        XCTAssertEqual(store.navigableSessions.count, 1, "the wrap-onto-self case needs a one-element set")

        session.agentIndicator = AgentIndicator(status: .blocked)
        session.splitFocused = true

        actions.selectNextSession()

        XCTAssertEqual(store.selectedSessionID, session.id, "wrapping in a one-element set re-selects it")
        XCTAssertTrue(session.splitFocused,
                      "a nav step that moved nothing must leave the user on the split pane he was typing in")
    }
}
