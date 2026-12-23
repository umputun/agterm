import XCTest

/// End-to-end tests for the user-editable keymap (`<stateDir>/config/keymap.conf`). Seeded via the
/// isolated `AGTERM_STATE_DIR` before launch so `SettingsModel` parses it at init. A custom command's
/// effect is observed as a side effect: it `touch`es a tempfile the test polls for.
@MainActor
final class KeymapUITests: XCTestCase {
    private var app: XCUIApplication!
    private var stateDir: URL!
    private var markerDir: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-uitest-\(UUID().uuidString)", isDirectory: true)
        markerDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-keymap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: markerDir, withIntermediateDirectories: true)
        app = XCUIApplication()
        app.launchEnvironment["AGTERM_STATE_DIR"] = stateDir.path
    }

    override func tearDown() async throws {
        app?.terminate()
        if let stateDir { try? FileManager.default.removeItem(at: stateDir) }
        if let markerDir { try? FileManager.default.removeItem(at: markerDir) }
    }

    // the palette's search field is a text field hosted IN the agterm terminal window, so this proves the
    // dispatcher leaves editing shortcuts to the field even inside a registered window.
    func testCustomCommandDoesNotFireWhileTextFieldFocused() throws {
        let marker = markerDir.appendingPathComponent("textfield-guard")
        seedKeymap("command \"Touch F\" cmd+shift+e touch '\(marker.path)'\n")
        app.launchForUITest()
        XCTAssertTrue(app.staticTexts["session-row"].firstMatch.waitForExistence(timeout: 20), "seeded session should exist")

        openPalette("Command Palette")
        let field = app.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5), "palette search field should appear")
        field.click()
        for _ in 0..<3 { app.typeKey("e", modifierFlags: [.command, .shift]) }
        XCTAssertFalse(poll({ FileManager.default.fileExists(atPath: marker.path) }, timeout: 3),
                       "a bound chord must not fire while a text field has focus")

        // positive control: the same chord must fire once the field yields focus, so the negative above
        // cannot pass on a dead binding.
        app.typeKey(.escape, modifierFlags: [])
        XCTAssertTrue(chordFiresMarker(marker) { app.typeKey("e", modifierFlags: [.command, .shift]) },
                      "after the palette closes, the same chord should fire (binding was live)")

        // Open the same palette from the keyboard. Its query owns native undo.
        app.typeKey("p", modifierFlags: [.control, .shift])
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.click()
        let initialValue = field.value as? String
        field.typeText("x")
        XCTAssertEqual(field.value as? String, "x")
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(poll { field.exists && field.value as? String == initialValue },
                      "native undo should clear the typed character, got \(String(describing: field.value))")

        app.typeKey(.escape, modifierFlags: [])
        let rows = app.staticTexts.matching(identifier: "session-row")
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(poll { rows.count == 2 })
        app.typeKey("w", modifierFlags: .command)
        XCTAssertTrue(poll { rows.count == 1 })
        app.typeKey("z", modifierFlags: .command)
        XCTAssertTrue(poll { rows.count == 2 }, "terminal undo should reopen the session")
    }

    // MARK: - Helpers

    private func seedKeymap(_ contents: String) {
        let configDir = stateDir.appendingPathComponent("config", isDirectory: true)
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let url = configDir.appendingPathComponent("keymap.conf")
        try? contents.write(to: url, atomically: true, encoding: .utf8)
    }

    /// Run `press` (a chord/leader keystroke burst) and poll for `marker` to appear, retrying the press
    /// a few times. Focus return / shell readiness is async, so the first burst after focusTerminal can
    /// land before the surface is genuinely first responder and be dropped — re-pressing is idempotent
    /// for a `touch <file>` command.
    private func chordFiresMarker(_ marker: URL, attempts: Int = 6, perAttempt: TimeInterval = 2.5,
                                  press: () -> Void) -> Bool {
        for _ in 0..<attempts {
            press()
            if poll({ FileManager.default.fileExists(atPath: marker.path) }, timeout: perAttempt) { return true }
        }
        return false
    }

    private func openPalette(_ menuTitle: String) {
        app.menuBars.menuBarItems["Navigate"].click()
        let item = app.menuItems[menuTitle]
        XCTAssertTrue(item.waitForExistence(timeout: 5), "Navigate menu should offer \(menuTitle)")
        item.click()
    }

    private func poll(_ condition: () -> Bool, timeout: TimeInterval = 5) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            usleep(150_000)
        }
        return false
    }
}
