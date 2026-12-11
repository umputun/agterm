import XCTest

/// Real UI tests for drag-and-drop reorder within the sidebar. These launch the
/// actual app and drive the `NSOutlineView` through the accessibility API, the
/// coverage the host-free `agtermCore` unit tests cannot reach (the drag-drop
/// index handling lives in `WorkspaceSidebar.Coordinator`).
@MainActor
final class ReorderUITests: XCTestCase {
    private var app: XCUIApplication!
    private var stateDir: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        // a fresh temp dir per test seeds exactly one "workspace 1" + one session and keeps the real
        // workspaces.json untouched.
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-uitest-\(UUID().uuidString)", isDirectory: true)
        app = XCUIApplication()
        app.launchEnvironment["AGTERM_STATE_DIR"] = stateDir.path
        app.launchForUITest()
    }

    override func tearDown() async throws {
        app?.terminate()
        if let stateDir { try? FileManager.default.removeItem(at: stateDir) }
    }

    func testDragSelectedSessionsAcrossWorkspacesMovesBlock() throws {
        try relaunchWithWorkspaces([
            (name: "one", sessions: ["aaa", "bbb"]),
            (name: "two", sessions: ["ccc", "ddd"]),
        ])
        sessionRow(named: "aaa").click()
        modifiedClick(sessionRow(named: "bbb"), modifiers: .shift)
        sessionRow(named: "aaa").rightClick()
        XCTAssertTrue(presentedMenuItem("Close 2 Sessions").waitForExistence(timeout: 5),
                      "the source rows must remain multi-selected before dragging")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])

        dragSelectedRow(named: "aaa", onto: "ccc")

        XCTAssertTrue(pollWorkspaceSessionNames([
            "one": [],
            "two": ["ccc", "aaa", "bbb", "ddd"],
        ], timeout: 10), "the selected block should move after ccc in workspace two")
    }

    // MARK: - Fixture

    /// Relaunches with named workspaces and sessions. `confirmClose` opts one focused test back into the
    /// close modal that ordinary XCUITest launches suppress to avoid hanging unrelated close flows.
    private func relaunchWithWorkspaces(_ fixtures: [(name: String, sessions: [String])], root: [String]? = nil,
                                        confirmClose: Bool = false) throws {
        let snapshotFile = stateDir.windowSnapshotFile()
        app.terminate()

        var firstSessionID: String?
        let sessions = { (names: [String]) -> [[String: Any]] in
            names.map { name in
                let id = UUID().uuidString
                if firstSessionID == nil { firstSessionID = id }
                return ["id": id, "customName": name, "cwd": NSHomeDirectory()]
            }
        }
        var workspaces = fixtures.map { ["id": UUID().uuidString, "name": $0.name, "sessions": sessions($0.sessions)] as [String: Any] }
        if let root { workspaces.append(["id": UUID().uuidString, "name": "", "root": true, "sessions": sessions(root)]) }
        let selectedSessionID = try XCTUnwrap(firstSessionID, "the fixture must contain at least one session")
        let snapshot: [String: Any] = [
            "version": 1,
            "selectedSessionID": selectedSessionID,
            "workspaces": workspaces,
            "sidebarVisible": true,
        ]
        let data = try JSONSerialization.data(withJSONObject: snapshot, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: snapshotFile, options: .atomic)
        if confirmClose {
            try Data(#"{"confirmCloseSession":true}"#.utf8)
                .write(to: stateDir.appendingPathComponent("settings.json"), options: .atomic)
        }

        app = XCUIApplication()
        app.launchEnvironment["AGTERM_STATE_DIR"] = stateDir.path
        if confirmClose { app.launchEnvironment["AGTERM_UITEST_ALLOW_CLOSE_CONFIRMATION"] = "1" }
        app.launchForUITest()
        for name in fixtures.flatMap(\.sessions) + (root ?? []) {
            XCTAssertTrue(sessionRow(named: name).waitForExistence(timeout: 10), "seeded session \(name) should be visible")
        }
    }

    // MARK: - Helpers

    /// The (single, seeded) session row, matched by its stable accessibility identifier.
    private func sessionRow() -> XCUIElement { app.staticTexts["session-row"] }

    /// A session row matched by its displayed name (lands in the StaticText `value`). Constrained
    /// to the `session-row` identifier so it never matches the window title (which carries the same
    /// cwd-basename text).
    private func sessionRow(named name: String) -> XCUIElement {
        app.staticTexts
            .matching(NSPredicate(format: "identifier == %@ AND value == %@", "session-row", name))
            .firstMatch
    }

    /// A workspace row matched by its displayed name (lands in the StaticText `value`), constrained
    /// to the `workspace-row` identifier.
    private func workspaceRow(named name: String) -> XCUIElement {
        app.staticTexts
            .matching(NSPredicate(format: "identifier == %@ AND value == %@", "workspace-row", name))
            .firstMatch
    }

    /// Drags the session row named `source` onto the row named `target`. Two details make the
    /// NSOutlineView drag deliver to the drop delegate reliably:
    /// 1. drag via `coordinate(withNormalizedOffset:)`, NOT element-to-element — the AX element is
    ///    the recycled `NSTextField` inside the row, while the drag tracking lives in the outline,
    ///    so a coordinate drag targets the outline machinery directly;
    /// 2. use the mouse-native `click(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)`
    ///    (with a final hold), NOT the touch `press(...)`.
    private func dragRow(named source: String, onto target: String, at offset: CGFloat = 0.5) {
        let from = sessionRow(named: source)
        let to = sessionRow(named: target)
        XCTAssertTrue(from.waitForHittable(timeout: 10), "\(source) row should be hittable to drag")
        XCTAssertTrue(to.waitForHittable(timeout: 10), "\(target) row should be hittable as a drop target")
        // the outline only begins a drag from the SELECTED row, so an unselected source never starts one.
        from.click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let start = from.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = to.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: offset))
        start.click(forDuration: 0.7, thenDragTo: end, withVelocity: 180, thenHoldForDuration: 0.25)
    }

    private func dragRow(named source: String, toTopOf target: String) {
        let from = sessionRow(named: source)
        let to = sessionRow(named: target)
        XCTAssertTrue(from.waitForHittable(timeout: 10), "\(source) row should be hittable to drag")
        XCTAssertTrue(to.waitForHittable(timeout: 10), "\(target) row should be hittable as a drop target")
        from.click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let start = from.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = to.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.05))
        start.click(forDuration: 0.7, thenDragTo: end, withVelocity: 180, thenHoldForDuration: 0.25)
    }

    private func dragRow(named source: String, ontoWorkspace workspace: String, hold: TimeInterval) {
        let from = sessionRow(named: source)
        let to = workspaceRow(named: workspace)
        XCTAssertTrue(from.waitForHittable(timeout: 10), "\(source) row should be hittable to drag")
        XCTAssertTrue(to.waitForHittable(timeout: 10), "\(workspace) row should be hittable as a drop target")
        from.click()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let start = from.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = to.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.7, thenDragTo: end, withVelocity: 180, thenHoldForDuration: hold)
    }

    /// Drags from a row that is already part of the current selection. Unlike `dragRow`, this must not
    /// click the source first: a plain click would collapse the multi-selection before the drag begins.
    private func dragSelectedRow(named source: String, onto target: String) {
        let from = sessionRow(named: source)
        let to = sessionRow(named: target)
        XCTAssertTrue(from.waitForHittable(timeout: 10), "\(source) row should be hittable to drag")
        XCTAssertTrue(to.waitForHittable(timeout: 10), "\(target) row should be hittable as a drop target")
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let start = from.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = to.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.click(forDuration: 0.7, thenDragTo: end, withVelocity: 180, thenHoldForDuration: 0.25)
    }

    /// Xcode's macOS XCUIElement has no modifier-click overload, so apply XCTest key modifiers
    /// around a coordinate click to exercise AppKit's normal Shift/Cmd selection path.
    private func modifiedClick(_ element: XCUIElement, modifiers: XCUIElement.KeyModifierFlags) {
        XCTAssertTrue(element.waitForHittable(timeout: 10), "row should be hittable for modified click")
        app.activate()
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        let coordinate = element.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        XCUIElement.perform(withKeyModifiers: modifiers) {
            coordinate.click()
        }
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
    }

    /// The on-screen (hittable) menu item with `title`, filtering out the closed menu-bar twin.
    private func presentedMenuItem(_ title: String, timeout: TimeInterval = 5) -> XCUIElement {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let matches = app.menuItems.matching(identifier: title).allElementsBoundByIndex
            if let hit = matches.first(where: { $0.exists && $0.isHittable }) { return hit }
            usleep(150_000)
        }
        return app.menuItems[title].firstMatch
    }

    /// Polls every named workspace's persisted session labels, preserving each workspace's session order.
    private func pollWorkspaceSessionNames(_ expected: [String: [String]], timeout: TimeInterval) -> Bool {
        stateDir.pollSnapshot(equals: expected, timeout: timeout) { obj in
            guard let workspaces = obj["workspaces"] as? [[String: Any]] else { return nil }
            var result: [String: [String]] = [:]
            for workspace in workspaces {
                guard let name = workspace["name"] as? String,
                      expected.keys.contains(name),
                      let sessions = workspace["sessions"] as? [[String: Any]] else { continue }
                result[name] = sessions.compactMap { $0["customName"] as? String }
            }
            return result.count == expected.count ? result : nil
        }
    }
}
