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

    func testPlainVisitKeepsThePaneChosenByHidingTheSplit() throws {
        let store = try XCTUnwrap(library.activeStore)
        let (session, other) = try hiddenSplitOverCompletedPrimary(in: store)

        for _ in 0..<2 {
            store.selectSession(other.id)
            actions.selectPreviousSession()
            XCTAssertEqual(store.selectedSessionID, session.id)
            XCTAssertEqual(session.renderedPanes, [.right])
        }
    }

    func testANewCompletionIsRevealedOnceThenThePaneChosenAfterItStays() throws {
        let store = try XCTUnwrap(library.activeStore)
        let (session, other) = try hiddenSplitOverCompletedPrimary(in: store)
        store.applyControlStatus(AgentIndicator(status: .completed, statusPane: .left), forSession: session.id)

        store.selectSession(other.id)
        actions.selectPreviousSession()
        XCTAssertEqual(session.renderedPanes, [.left])

        actions.setSplitFocus(true, of: session)
        store.selectSession(other.id)
        actions.selectPreviousSession()
        XCTAssertEqual(session.renderedPanes, [.right])
    }

    func testAttentionNavRevealsTheStatusPaneOverTheChosenOne() throws {
        let store = try XCTUnwrap(library.activeStore)
        let (session, other) = try hiddenSplitOverCompletedPrimary(in: store)

        store.selectSession(other.id)
        actions.selectNextAttentionSession()

        XCTAssertEqual(store.selectedSessionID, session.id)
        XCTAssertEqual(session.renderedPanes, [.left])
    }

    func testALateRevealIsNotAPaneChoiceOverANewerBlock() throws {
        let store = try XCTUnwrap(library.activeStore)
        let (session, other) = try hiddenSplitOverCompletedPrimary(in: store)
        let captured = AgentIndicator(status: .completed, statusPane: .right)
        store.applyControlStatus(captured, forSession: session.id)
        store.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: session.id)
        actions.revealActiveBlockedPane(captured: captured, keepingChosenPane: true)
        XCTAssertEqual(session.renderedPanes, [.right])

        store.selectSession(other.id)
        actions.selectPreviousSession()
        XCTAssertEqual(session.renderedPanes, [.left])
    }

    func testAPlainVisitKeepsTheScratchOverTheChosenPane() throws {
        let store = try XCTUnwrap(library.activeStore)
        let (session, other) = try hiddenSplitOverCompletedPrimary(in: store)
        store.toggleScratch(session.id)

        store.selectSession(other.id)
        actions.selectPreviousSession()

        XCTAssertTrue(session.scratchActive)
        XCTAssertTrue(session.splitFocused)
    }

    func testAPaneBannerIsAPaneChoiceAndAControlNoteIsNot() throws {
        let store = try XCTUnwrap(library.activeStore)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let (session, other) = try hiddenSplitOverCompletedPrimary(in: store)
        for (status, banner, isControl, kept) in [(StatusPane.left, PaneRole.split, false, OverlayPane.right),
                                                  (.right, .main, false, .left), (.right, .main, true, .right)] {
            session.splitFocused = status == .right
            store.applyControlStatus(AgentIndicator(status: .completed, statusPane: status), forSession: session.id)
            actions.reveal(windowID: windowID, sessionID: session.id, pane: banner, isControl: isControl)
            store.selectSession(other.id)
            actions.selectPreviousSession()
            XCTAssertEqual(session.renderedPanes, [kept])
        }
    }

    private func hiddenSplitOverCompletedPrimary(in store: AppStore) throws -> (Session, Session) {
        let session = try XCTUnwrap(store.activeSession)
        let workspace = try XCTUnwrap(store.workspace(forSession: session.id))
        let other = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        store.selectSession(session.id)
        store.setSplitVisibility(session.id, shown: true)
        store.applyControlStatus(AgentIndicator(status: .completed, statusPane: .left), forSession: session.id)
        actions.toggleCurrentSplit()
        XCTAssertEqual(session.renderedPanes, [.right])
        return (session, other)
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
