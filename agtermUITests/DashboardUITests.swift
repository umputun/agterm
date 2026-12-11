import XCTest

/// End-to-end tests for the dashboard grid overlay (Task 11). Subclasses `ControlAPITestCase` to reuse the
/// isolated-state-dir + control-socket harness: the dashboard is OPENED/CLOSED over the socket
/// (`{"cmd":"dashboard",…}`) and its live state is read back through `tree`
/// (`dashboardMembers`/`dashboardHighlighted`/`dashboardFontSize`/`dashboardFontMode`), while the overlay,
/// its cells, and the keyboard highlight are observed through the accessibility ids `dashboard`,
/// `dashboard-cell`, and `dashboard-highlighted`.
///
/// What XCUITest can and cannot see is called out at each assertion: the member terminals are Metal-backed
/// `GhosttySurfaceView`s with no readable a11y text, so "view-only" is proven through observable side effects
/// (a leaked keystroke would echo into the surface buffer, read via `session.text`) rather than a pixel read,
/// and the font PIXEL size / the visual restore-on-close are covered by the manual dev-instance check in the
/// plan's Post-Completion, not here.
@MainActor
final class DashboardUITests: ControlAPITestCase {
    // MARK: - pane refs (#331)

    // `acceptsFirstResponder=false` blocks only NEW grabs, never a HELD one, so the focused split surface
    // carries first responder across the reparent unless viewOnly resigns it.
    // Deliberately does NOT use `openDashboard`: its post-open cell click forces a key-catcher re-grab that
    // MASKS this race, so the test would pass on the broken code.
    func testDashboardOverFocusedSplitPaneGivesKeyboardToKeyCatcher() throws {
        let ids = try prepareSessions(extra: 0) // just the seeded session
        let id = ids[0]

        // the GUI click establishes XCUITest key routing; the split button then hands first responder to
        // the new right pane (SplitUITests idiom).
        let row = app.staticTexts["session-row"]
        XCTAssertTrue(row.waitForExistence(timeout: 15), "the seeded row should exist")
        row.click()
        settle(0.6)
        let splitButton = app.buttons["split-toggle"]
        XCTAssertTrue(splitButton.waitForExistence(timeout: 5), "split toolbar button should exist")
        splitButton.click()
        XCTAssertTrue(try pollSplit(id, timeout: 10), "the session should report a split")
        XCTAssertTrue(try pollSplitFocused(id, expected: true, timeout: 10), "opening the split focuses the right pane")

        let response = try sendCommand(#"{"cmd":"dashboard","args":{"targets":["\#(id)"]}}"#)
        XCTAssertEqual(response["ok"] as? Bool, true, "dashboard open should succeed: \(response)")
        XCTAssertTrue(dashboardOverlay.waitForExistence(timeout: 15), "the dashboard overlay should appear")
        XCTAssertTrue(pollCellCount(2, timeout: 15), "the split session opens as two pane cells")
        XCTAssertTrue(pollDashHighlightedRef("\(id):left", timeout: 8), "the highlight starts on the primary pane cell")

        // a bare arrow is the discriminator: the carried-in split surface would swallow it instead.
        settle(0.5)
        app.typeKey(.rightArrow, modifierFlags: [])
        XCTAssertTrue(pollDashHighlightedRef("\(id):right", timeout: 8),
                      "a bare arrow walks the highlight — the key-catcher, not the reparented split pane, owns keys")
    }

    // MARK: - element queries

    private var dashboardOverlay: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "dashboard").firstMatch
    }

    private func dashboardCells() -> XCUIElementQuery {
        app.descendants(matching: .any).matching(identifier: "dashboard-cell")
    }

    // MARK: - socket helpers

    /// Create `extra` sessions (each `session.new`), wait for them all in the sidebar, and return every
    /// session id (seeded first) in tree order — the order the dashboard uses for member/grid placement.
    @discardableResult
    private func prepareSessions(extra: Int) throws -> [String] {
        for _ in 0..<extra {
            XCTAssertEqual(try sendCommand(#"{"cmd":"session.new"}"#)["ok"] as? Bool, true, "session.new should succeed")
        }
        XCTAssertTrue(pollSessionRowCount(extra + 1, timeout: 15), "all sessions should appear in the sidebar")
        return try allSessionIDs()
    }

    // MARK: - tree read-back

    private func treeTop() throws -> [String: Any] {
        let tree = try sendCommand(#"{"cmd":"tree"}"#)
        let result = try XCTUnwrap(tree["result"] as? [String: Any], "tree should carry a result")
        return try XCTUnwrap(result["tree"] as? [String: Any], "result should carry a tree")
    }

    private func allSessionIDs() throws -> [String] {
        let workspace = try XCTUnwrap((treeTop()["workspaces"] as? [[String: Any]])?.first, "a seeded workspace")
        let sessions = try XCTUnwrap(workspace["sessions"] as? [[String: Any]], "workspace sessions")
        return try sessions.map { try XCTUnwrap($0["id"] as? String, "session id") }
    }

    private func dashHighlighted() -> String? { (try? treeTop())?["dashboardHighlighted"] as? String }

    // MARK: - polling

    private func pollCellCount(_ expected: Int, timeout: TimeInterval) -> Bool {
        let cells = dashboardCells()
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if cells.count == expected { return true }
            usleep(200_000)
        }
        return cells.count == expected
    }

    /// Polls `tree.dashboardHighlighted` until it equals `ref` exactly (case-insensitive pane ref), for the
    /// split test where the two cells share a session and only the pane part distinguishes them.
    private func pollDashHighlightedRef(_ ref: String, timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if dashHighlighted()?.lowercased() == ref.lowercased() { return true }
            usleep(200_000)
        }
        return dashHighlighted()?.lowercased() == ref.lowercased()
    }

    /// Drain the run loop for `seconds` — the async-settle idiom the control suites use, so an @Observable
    /// mutation (highlight move, member-change font apply, reparent) has landed before the next read.
    private func settle(_ seconds: TimeInterval) {
        RunLoop.current.run(until: Date().addingTimeInterval(seconds))
    }
}
