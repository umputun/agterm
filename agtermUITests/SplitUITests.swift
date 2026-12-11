import XCTest

/// End-to-end test for the one-level vertical split. The split panes are Metal
/// `GhosttySurfaceView`s with no readable accessibility text, so this uses the terminal
/// itself as the oracle: each pane's shell has a distinct `tty`, so typing `tty > file`
/// in the focused pane records which shell received the keystrokes. That verifies the
/// split opens a separate shell, that opening moves focus to the new right pane, that the
/// keyboard nav (⌘⌥←/→) moves focus between panes, and that closing keeps the focused pane.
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
        app.launchForUITest()
    }

    override func tearDown() async throws {
        app?.terminate()
        if let stateDir { try? FileManager.default.removeItem(at: stateDir) }
        if let markerDir { try? FileManager.default.removeItem(at: markerDir) }
    }

    func testHorizontalShortcutCreatesTransposesAndTogglesWithoutReplacingPanes() throws {
        let row = app.staticTexts["session-row"]
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded session should exist")
        row.click()
        usleep(800_000)

        let primaryTTY = ttyAfterCommand(named: "horizontal-primary")
        XCTAssertNotNil(primaryTTY)
        let splitButton = app.buttons["split-toggle"]
        XCTAssertTrue(splitButton.waitForExistence(timeout: 5))

        app.typeKey("d", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitSplitValue(splitButton, "both-horizontal"), "⌘⇧D creates a top/bottom split")
        let splitTTY = ttyAfterCommand(named: "horizontal-split")
        XCTAssertNotNil(splitTTY)
        XCTAssertNotEqual(splitTTY, primaryTTY)

        app.typeKey("1", modifierFlags: .control)
        XCTAssertEqual(ttyAfterCommand(named: "horizontal-primary-before-transpose"), primaryTTY)
        app.typeKey("d", modifierFlags: .command)
        XCTAssertTrue(waitSplitValue(splitButton, "both"), "⌘D transposes the shown split to left/right")
        XCTAssertEqual(ttyAfterCommand(named: "horizontal-primary-after-transpose"), primaryTTY,
                       "transposing preserves the focused primary terminal")

        app.typeKey("d", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitSplitValue(splitButton, "both-horizontal"), "⌘⇧D transposes it back to top/bottom")
        app.typeKey("2", modifierFlags: .control)
        XCTAssertEqual(ttyAfterCommand(named: "horizontal-split-after-transpose"), splitTTY,
                       "transposing preserves the split terminal")

        app.typeKey("d", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitSplitValue(splitButton, "bottom"), "same-axis shortcut hides onto the focused bottom pane")
        app.typeKey("d", modifierFlags: [.command, .shift])
        XCTAssertTrue(waitSplitValue(splitButton, "both-horizontal"), "same-axis shortcut re-shows top/bottom")
    }

    // Regression for #303: promotion into the primary slot does not change the surrounding SwiftUI
    // branch, so the terminal host must remount for the promoted surface or the visible pane stays the
    // dead primary while the live survivor is stranded off-screen.
    func testExitPrimaryPaneWhileSplitHiddenHostsAndFocusesSurvivor() throws {
        let row = app.staticTexts["session-row"]
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded session should exist")
        row.click()
        usleep(800_000)

        let splitButton = app.buttons["split-toggle"]
        XCTAssertTrue(splitButton.waitForExistence(timeout: 5), "split toolbar button should exist")

        splitButton.click()
        usleep(800_000)
        let rightTTY = ttyAfterCommand(named: "hidden-survivor")
        XCTAssertNotNil(rightTTY, "right shell should write its tty")

        app.typeKey("1", modifierFlags: .control)
        usleep(500_000)
        splitButton.click()
        XCTAssertTrue(waitSplitValue(splitButton, "left"), "the hidden split should show the primary pane")

        app.typeText("exit")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(waitSplitValue(splitButton, "none"), "promotion should leave a regular non-split session")
        XCTAssertTrue(row.waitForExistence(timeout: 5), "exiting the hidden primary must keep the session")

        // typed WITHOUT focusing — this fails if SwiftUI kept hosting the torn-down primary surface.
        XCTAssertEqual(ttyAfterCommand(named: "after-hidden-promotion"), rightTTY,
                       "the promoted hidden survivor should be visible and focused")
    }

    // exiting the promoted main pane must dispatch on the surface's LIVE role (primary after promotion)
    // and collapse onto the FRESH right pane; the survivor's stale split onExit would tear that pane
    // down and strand the dead main. The only test guarding the role-aware dispatch.
    func testPromoteThenResplitThenExitMainCollapsesToFreshSplit() throws {
        let row = app.staticTexts["session-row"]
        XCTAssertTrue(row.waitForExistence(timeout: 20), "seeded session should exist")
        row.click()
        usleep(800_000)

        let splitButton = app.buttons["split-toggle"]
        XCTAssertTrue(splitButton.waitForExistence(timeout: 5), "split toolbar button should exist")

        splitButton.click()
        usleep(800_000)
        app.typeKey(.rightArrow, modifierFlags: [.command, .option])
        usleep(500_000)
        let promotedTTY = ttyAfterCommand(named: "promoted")
        XCTAssertNotNil(promotedTTY, "right shell should write its tty")

        app.typeKey(.leftArrow, modifierFlags: [.command, .option])
        usleep(500_000)
        app.typeText("exit")
        app.typeKey(.return, modifierFlags: [])
        usleep(1_500_000) // shell exit + promotion + auto-focus retry
        XCTAssertTrue(row.waitForExistence(timeout: 5), "exiting the primary must keep the session (promoted survivor)")
        XCTAssertEqual(ttyAfterCommand(named: "after-promote"), promotedTTY,
                       "the promoted survivor is the session's sole pane and holds focus")

        splitButton.click()
        usleep(800_000)
        let freshRightTTY = ttyAfterCommand(named: "fresh-right")
        XCTAssertNotNil(freshRightTTY, "the re-split's fresh right shell should write its tty")
        XCTAssertNotEqual(freshRightTTY, promotedTTY, "re-split opens a fresh right pane, distinct from the promoted main")

        app.typeKey(.leftArrow, modifierFlags: [.command, .option])
        usleep(500_000)
        app.typeText("exit")
        app.typeKey(.return, modifierFlags: [])
        usleep(1_500_000)

        XCTAssertTrue(row.waitForExistence(timeout: 5), "exiting the promoted main pane must keep the session")
        // typed WITHOUT focusing — a torn-down fresh right or a stranded dead main fails here.
        XCTAssertEqual(ttyAfterCommand(named: "final"), freshRightTTY,
                       "exiting the promoted main collapses onto the fresh right pane, not tears it down")
    }

    /// Types `tty > <markerDir>/<name>` into the focused terminal and returns the tty the
    /// shell wrote (trimmed), or nil if nothing was written within the timeout.
    private func ttyAfterCommand(named name: String) -> String? {
        let file = markerDir.appendingPathComponent(name)
        app.typeText("tty > '\(file.path)'")
        app.typeKey(.return, modifierFlags: [])
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if let contents = try? String(contentsOf: file, encoding: .utf8) {
                let trimmed = contents.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
            usleep(150_000)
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
