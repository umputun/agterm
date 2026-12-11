import XCTest

/// Drives the Settings window (Cmd+,): confirms the six tabs exist and that choosing a theme in
/// Appearance persists to the hermetic `settings.json` (file oracle, like the other UI tests).
@MainActor
final class SettingsUITests: XCTestCase {
    private var app: XCUIApplication!
    private var stateDir: URL!

    override func setUp() async throws {
        continueAfterFailure = false
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-uitest-\(UUID().uuidString)", isDirectory: true)
        app = XCUIApplication()
        app.launchEnvironment["AGTERM_STATE_DIR"] = stateDir.path
        app.launchEnvironment["AGTERM_SSH_FIXTURE"] = stateDir.appendingPathComponent("ssh").path
        app.launchForUITest()
        XCTAssertTrue(app.staticTexts["session-row"].firstMatch.waitForHittable(timeout: 20), "seeded session should be hittable")
    }

    override func tearDown() async throws {
        app?.terminate()
        if let stateDir { try? FileManager.default.removeItem(at: stateDir) }
    }

    func testCommandWClosesTheSettingsWindowNotTheSession() throws {
        // #401: close_session owns ⌘W app-wide, so ⌘W over Settings reached the deck behind it.
        app.typeKey("n", modifierFlags: .command)
        XCTAssertTrue(poll { self.sessionRowCount() == 2 }, "⌘N should add a second session")

        let control = settingsControl(tab: "General", control: "settings-confirm-close-session")

        app.typeKey("w", modifierFlags: .command)

        XCTAssertTrue(poll({ !control.exists }, timeout: 10), "⌘W should close the Settings window")
        // both rows still readable is also the window-survival oracle: they render inside it.
        XCTAssertEqual(sessionRowCount(), 2, "⌘W over Settings must leave the terminal sessions alone")
    }

    // MARK: - Helpers

    /// Opens the Settings window (Cmd+,) if needed, switches to `tab`, and returns the control with
    /// `control` id once it is hittable — RETRYING the tab click each tick. A stale Settings window
    /// (restored from a prior test on a different tab) can be half-open or non-key when the first
    /// click lands, silently dropping it so the tab never switches and the control never renders;
    /// retrying until the control is actually hittable is robust to that.
    @discardableResult
    private func settingsControl(tab: String, control: String, timeout: TimeInterval = 12,
                                 file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        let target = app.descendants(matching: .any).matching(identifier: control).firstMatch
        let tabButton = app.buttons[tab].firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if target.exists, target.isHittable { return target }
            if tabButton.exists, tabButton.isHittable {
                tabButton.click()
            } else {
                app.typeKey(",", modifierFlags: .command) // settings not open yet (or lost) — (re)open
            }
            RunLoop.current.run(until: Date().addingTimeInterval(0.25))
        }
        XCTFail("Settings '\(tab)' control '\(control)' never became hittable", file: file, line: line)
        return target
    }

    private func sessionRowCount() -> Int {
        app.staticTexts.matching(identifier: "session-row").count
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
