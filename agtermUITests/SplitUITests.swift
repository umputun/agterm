import XCTest

/// A pane is a Metal view with no readable text, so the oracle is each shell's distinct `tty`, typed into
/// whichever pane holds the keyboard.
@MainActor
final class SplitUITests: XCTestCase {
    private var app: XCUIApplication!
    private var stateDir: URL!
    private var markerDir: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-uitest-\(UUID().uuidString)", isDirectory: true)
        markerDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-split-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: markerDir, withIntermediateDirectories: true)
        app = XCUIApplication()
        app.launchEnvironment["AGTERM_STATE_DIR"] = stateDir.path
        app.launchEnvironment["M"] = markerDir.path
        app.launchForUITest()
    }

    override func tearDown() async throws {
        app?.terminate()
        if let stateDir { try? FileManager.default.removeItem(at: stateDir) }
        if let markerDir { try? FileManager.default.removeItem(at: markerDir) }
    }

    // #303: the pane surviving its exited primary stayed off-screen.
    func testExitingTheMainPaneLeavesTheOtherVisibleAndFocused() throws {
        let row = app.staticTexts["session-row"]
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded session should exist")
        row.click()
        let splitButton = app.buttons["split-toggle"]

        splitButton.click()
        XCTAssertTrue(waitSplitValue(splitButton, "both"))
        let survivor = try XCTUnwrap(tty(named: "a"), "the new right pane should have the keyboard")
        app.typeKey("1", modifierFlags: .control)
        splitButton.click()
        XCTAssertTrue(waitSplitValue(splitButton, "left"), "the hidden split should show the primary pane")
        app.typeText("exit\n")
        XCTAssertTrue(waitSplitValue(splitButton, "none"), "promotion should leave a session with one pane")
        XCTAssertEqual(tty(named: "b"), survivor, "the promoted hidden pane should be visible and focused")

        splitButton.click()
        XCTAssertTrue(waitSplitValue(splitButton, "both"))
        let fresh = try XCTUnwrap(tty(named: "c", unless: survivor), "the fresh right pane should have the keyboard")
        app.typeKey("1", modifierFlags: .control)
        XCTAssertEqual(tty(named: "d", unless: fresh), survivor, "control-1 should focus the promoted main pane")
        app.typeText("exit\n")
        XCTAssertTrue(waitSplitValue(splitButton, "none"), "exiting the promoted main pane must keep the session")
        XCTAssertEqual(tty(named: "e"), fresh, "the fresh right pane should survive, visible and focused")
    }

    /// The tty of the shell holding the keyboard, retyped while the write is missing or still comes from
    /// `stale`, the pane focus is leaving. `$M` is `markerDir`: XCUITest types a full path in 2.5 s.
    private func tty(named name: String, unless stale: String? = nil) -> String? {
        let file = markerDir.appendingPathComponent(name)
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            try? FileManager.default.removeItem(at: file)
            app.typeText("tty>$M/\(name)\n")
            let round = Date().addingTimeInterval(1.5)
            while Date() < round {
                if let contents = try? String(contentsOf: file, encoding: .utf8) {
                    let trimmed = contents.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trimmed == stale { break }
                    if !trimmed.isEmpty { return trimmed }
                }
                usleep(50_000)
            }
        }
        return nil
    }

    /// Polls the split button's accessibilityValue (none/both/left/right/both-horizontal/top/bottom),
    /// covering the observation lag between a state change and the title-bar re-render.
    private func waitSplitValue(_ button: XCUIElement, _ value: String, timeout: TimeInterval = 8) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if (button.value as? String) == value { return true }
            usleep(150_000)
        }
        return false
    }
}
