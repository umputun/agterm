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

    func testSettingsWindowHasSixTabsAndThemePersists() throws {
        app.typeKey(",", modifierFlags: .command)

        for tab in ["General", "Appearance", "Interface", "Notifications", "Agent Status", "Key Mapping"] {
            XCTAssertTrue(app.buttons[tab].firstMatch.waitForHittable(timeout: 12), "Settings should have a \(tab) tab")
        }

        let themePicker = settingsControl(tab: "Appearance", control: "settings-theme")
        themePicker.click()
        let choice = app.menuItems["Alabaster"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "the theme menu should list themes")
        choice.click()

        XCTAssertTrue(poll { self.settingsValue("theme") == "Alabaster" }, "the chosen theme should persist to settings.json")
    }

    func testWindowOpacitySliderPersists() throws {
        let opacity = settingsControl(tab: "Appearance", control: "settings-bg-opacity")
        opacity.adjust(toNormalizedSliderPosition: 0.5)

        XCTAssertTrue(poll { (self.settingsDouble("backgroundOpacity") ?? 1) < 1 },
                      "moving the opacity slider should persist a sub-1 backgroundOpacity to settings.json")
    }

    func testIgnoreReduceTransparencyTogglePersistsAndAppearanceTabFits() throws {
        let toggle = settingsControl(tab: "Appearance", control: "settings-ignore-reduce-transparency")

        let last = app.descendants(matching: .any)["settings-inactive-pane-mute"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 5), "the Appearance tab's last control should exist")
        let window = app.windows.containing(.any, identifier: "settings-ignore-reduce-transparency").firstMatch
        XCTAssertLessThanOrEqual(last.frame.maxY, window.frame.maxY, "the Appearance tab's last control should be on screen")
        let before = last.frame.minY
        last.scroll(byDeltaX: 0, deltaY: -80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(last.frame.minY, before, accuracy: 0.5, "the Appearance tab should not scroll")

        toggle.click()
        XCTAssertTrue(poll { self.settingsBool("ignoreReduceTransparency") == true },
                      "turning the toggle on should persist ignoreReduceTransparency=true")
        toggle.click()
        XCTAssertTrue(poll { self.settingsObject()?["ignoreReduceTransparency"] == nil },
                      "turning the toggle off should remove ignoreReduceTransparency from settings.json")
    }

    func testNotificationsTogglePersists() throws {
        // type-agnostic match (a grouped-Form Toggle surfaces as a switch/checkbox depending on macOS)
        let toggle = settingsControl(tab: "Notifications", control: "settings-notifications")
        toggle.click() // turn it off (default on)

        XCTAssertTrue(poll { self.settingsBool("notificationsEnabled") == false },
                      "turning notifications off should persist notificationsEnabled=false")
    }

    func testStatusResetPickerPersists() throws {
        let picker = settingsControl(tab: "Agent Status", control: "settings-status-clear")

        picker.click()
        let onEnter = app.menuItems["On Enter"]
        XCTAssertTrue(onEnter.waitForExistence(timeout: 5), "the status-reset picker should offer 'On Enter'")
        onEnter.click()
        XCTAssertTrue(poll { self.settingsValue("statusReset") == "enter" },
                      "selecting 'On Enter' should persist statusReset=enter to settings.json")

        picker.click()
        let disabled = app.menuItems["Disabled"]
        XCTAssertTrue(disabled.waitForExistence(timeout: 5), "the status-reset picker should offer 'Disabled'")
        disabled.click()
        XCTAssertTrue(poll { self.settingsValue("statusReset") == "never" },
                      "selecting 'Disabled' should persist statusReset=never to settings.json")

        picker.click()
        let firstKey = app.menuItems["On first key"]
        XCTAssertTrue(firstKey.waitForExistence(timeout: 5), "the status-reset picker should offer 'On first key'")
        firstKey.click()
        XCTAssertTrue(poll { self.settingsObject()?["statusReset"] == nil },
                      "the default 'On first key' should remove statusReset from settings.json")
    }

    func testInputSourceModePickerPersistsAndTheKeyMappingTabFits() throws {
        let mode = settingsControl(tab: "Key Mapping", control: "settings-input-source-mode")
        XCTAssertFalse(mode.isEnabled, "the mode picker should be disabled while no layout is chosen")

        app.terminate()
        let seeded = #"{ "terminalInputSource": "com.umputun.agterm.uitest.unavailable" }"#
        try Data(seeded.utf8).write(to: stateDir.appendingPathComponent("settings.json"))
        app.launchForUITest()
        XCTAssertTrue(app.staticTexts["session-row"].firstMatch.waitForHittable(timeout: 20), "seeded session should be hittable")

        let picker = settingsControl(tab: "Key Mapping", control: "settings-input-source-mode")
        XCTAssertTrue(picker.isEnabled, "the mode picker should be enabled once a layout is chosen")

        let last = app.descendants(matching: .any)["settings-hooks-reload"].firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 5), "the Key Mapping tab's last control should exist")
        let window = app.windows.containing(.any, identifier: "settings-input-source-mode").firstMatch
        XCTAssertLessThanOrEqual(last.frame.maxY, window.frame.maxY, "the Key Mapping tab's last control should be on screen")
        let before = last.frame.minY
        last.scroll(byDeltaX: 0, deltaY: -80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(last.frame.minY, before, accuracy: 0.5, "the Key Mapping tab should not scroll")
        picker.click()
        let switchOnFocus = app.menuItems["Switch on focus"]
        XCTAssertTrue(switchOnFocus.waitForExistence(timeout: 5), "the mode picker should offer 'Switch on focus'")
        switchOnFocus.click()
        XCTAssertTrue(poll { self.settingsValue("inputSourceMode") == "switchOnFocus" },
                      "selecting 'Switch on focus' should persist inputSourceMode=switchOnFocus to settings.json")

        picker.click()
        let lock = app.menuItems["Lock"]
        XCTAssertTrue(lock.waitForExistence(timeout: 5), "the mode picker should offer 'Lock'")
        lock.click()
        XCTAssertTrue(poll { self.settingsObject()?["inputSourceMode"] == nil },
                      "the default 'Lock' should remove inputSourceMode from settings.json")
    }

    // a grouped Form scrolls, so an overflowing tab still reports every control as hittable, and its last
    // text can sit inside the window while the section's bottom inset does not. Scrolling is the only
    // direct measure: content that fits does not move.
    private func assertGeneralTabFits(control: String, file: StaticString = #filePath, line: UInt = #line) {
        let window = app.windows.containing(.any, identifier: control).firstMatch
        let hint = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@", "Also loads")).firstMatch
        XCTAssertTrue(hint.waitForExistence(timeout: 5), "the General tab's closing hint should exist", file: file, line: line)
        XCTAssertLessThanOrEqual(hint.frame.maxY, window.frame.maxY, "the closing hint should be on screen", file: file, line: line)
        let before = hint.frame.minY
        hint.scroll(byDeltaX: 0, deltaY: -80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(hint.frame.minY, before, accuracy: 0.5, "the General tab should not scroll", file: file, line: line)
    }

    func testFlaggedViewLayoutPickerPersists() throws {
        let picker = settingsControl(tab: "General", control: "settings-flagged-view-layout")
        assertGeneralTabFits(control: "settings-flagged-view-layout")

        picker.click()
        let tree = app.menuItems["Workspace tree"]
        XCTAssertTrue(tree.waitForExistence(timeout: 5), "the layout picker should offer 'Workspace tree'")
        tree.click()
        XCTAssertTrue(poll { self.settingsValue("flaggedViewLayout") == "tree" },
                      "selecting 'Workspace tree' should persist flaggedViewLayout=tree to settings.json")

        picker.click()
        let plain = app.menuItems["Flat list, names only"]
        XCTAssertTrue(plain.waitForExistence(timeout: 5), "the layout picker should offer 'Flat list, names only'")
        plain.click()
        XCTAssertTrue(poll { self.settingsValue("flaggedViewLayout") == "plain" },
                      "selecting 'Flat list, names only' should persist flaggedViewLayout=plain to settings.json")

        picker.click()
        let flat = app.menuItems["Flat list"]
        XCTAssertTrue(flat.waitForExistence(timeout: 5), "the layout picker should offer 'Flat list'")
        flat.click()
        XCTAssertTrue(poll { self.settingsValue("flaggedViewLayout") == nil },
                      "the default 'Flat list' should remove flaggedViewLayout from settings.json")
    }

    func testLinkOpenModePickerPersists() throws {
        let picker = settingsControl(tab: "General", control: "settings-link-open-mode")
        assertGeneralTabFits(control: "settings-link-open-mode")

        picker.click()
        let overlay = app.menuItems["Session overlay"]
        XCTAssertTrue(overlay.waitForExistence(timeout: 5), "the link picker should offer 'Session overlay'")
        overlay.click()
        XCTAssertTrue(poll { self.settingsValue("linkOpenMode") == "overlay" },
                      "selecting 'Session overlay' should persist linkOpenMode=overlay to settings.json")

        for (label, raw) in [("Session overlay at 95%", "overlay95"), ("Session overlay at 75%", "overlay75"),
                             ("Session overlay at 50%", "overlay50")] {
            picker.click()
            let item = app.menuItems[label]
            XCTAssertTrue(item.waitForExistence(timeout: 5), "the link picker should offer '\(label)'")
            item.click()
            XCTAssertTrue(poll { self.settingsValue("linkOpenMode") == raw },
                          "selecting '\(label)' should persist linkOpenMode=\(raw) to settings.json")
        }

        picker.click()
        let browser = app.menuItems["Browser"]
        XCTAssertTrue(browser.waitForExistence(timeout: 5), "the link picker should offer 'Browser'")
        browser.click()
        XCTAssertTrue(poll { self.settingsValue("linkOpenMode") == nil },
                      "the default 'Browser' should remove linkOpenMode from settings.json")
    }

    func testPhonesTabFitsAndAddPhoneRefusesACodeSshdCannotConfirm() throws {
        let add = settingsControl(tab: "Phones", control: "settings-phones-add")
        let window = app.windows.containing(.any, identifier: "settings-phones-add").firstMatch
        let note = app.staticTexts.matching(NSPredicate(format: "value BEGINSWITH %@", "Remove stops new logins")).firstMatch
        XCTAssertTrue(note.waitForExistence(timeout: 5), "the Phones tab should say what Remove does")
        XCTAssertLessThanOrEqual(note.frame.maxY, window.frame.maxY, "the Remove note should be on screen")
        let before = note.frame.minY
        note.scroll(byDeltaX: 0, deltaY: -80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(note.frame.minY, before, accuracy: 0.5, "the Phones tab should not scroll")
        try window.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "settings-phones.png"))

        add.click()
        let refusal = app.staticTexts["settings-phones-unconfirmed"].firstMatch
        XCTAssertTrue(refusal.waitForExistence(timeout: 15), "Add Phone… should open the sheet and refuse without sshd's settings")
        XCTAssertTrue((refusal.value as? String)?.hasPrefix("No pairing code: sshd did not report") == true,
                      "the refusal should name what is missing, got \(String(describing: refusal.value))")
        XCTAssertFalse(app.buttons["settings-phones-copy"].isEnabled, "a refused sheet has no code to copy")
        try window.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "settings-phones-add.png"))
        app.buttons["Cancel"].firstMatch.click()
        XCTAssertTrue(refusal.waitForNonExistence(timeout: 5), "Cancel should close the sheet")
        XCTAssertFalse(FileManager.default.fileExists(atPath: stateDir.appendingPathComponent("ssh/.ssh").path),
                       "a refused code should write no keys file")
    }

    func testPhonesInactivityTimerPersistsAndTheTabFits() throws {
        let picker = settingsControl(tab: "Phones", control: "settings-phones-idle")
        let window = app.windows.containing(.any, identifier: "settings-phones-idle").firstMatch
        XCTAssertLessThanOrEqual(picker.frame.maxY, window.frame.maxY, "the inactivity timer should be on screen")
        let before = picker.frame.minY
        picker.scroll(byDeltaX: 0, deltaY: -80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(picker.frame.minY, before, accuracy: 0.5, "the Phones tab should not scroll")
        try window.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "settings-phones-idle.png"))

        picker.click()
        let five = app.menuItems["5 minutes"]
        XCTAssertTrue(five.waitForExistence(timeout: 5), "the timer should offer '5 minutes'")
        five.click()
        XCTAssertTrue(poll { self.settingsObject()?["macIdleMinutes"] as? Int == 5 },
                      "selecting '5 minutes' should persist macIdleMinutes=5 to settings.json")

        picker.click()
        let off = app.menuItems["Off"]
        XCTAssertTrue(off.waitForExistence(timeout: 5), "the timer should offer 'Off'")
        off.click()
        XCTAssertTrue(poll { self.settingsObject()?["macIdleMinutes"] == nil },
                      "the default 'Off' should remove macIdleMinutes from settings.json")
    }

    func testPhonesNonStandardSshdPersistsBlocksAddPhoneUntilValidAndTheTabFits() throws {
        let toggle = settingsControl(tab: "Phones", control: "settings-phones-sshd-enabled")
        toggle.click()
        let server = { self.settingsObject()?["pairingSshd"] as? [String: Any] }
        XCTAssertTrue(poll { server()?["enabled"] as? Bool == true }, "the toggle should persist pairingSshd.enabled")
        let problem = app.staticTexts["settings-phones-sshd-problem"].firstMatch
        let add = app.buttons["settings-phones-add"].firstMatch
        let problemText = { problem.exists ? problem.value as? String : nil }
        XCTAssertTrue(poll { problemText() == "choose the sshd program" }, "an unset program should be reported")
        XCTAssertFalse(add.isEnabled, "Add Phone should wait for a usable sshd")

        app.terminate()
        let seeded = #"{ "pairingSshd": { "enabled": true, "program": "/usr/sbin/sshd" } }"#
        try Data(seeded.utf8).write(to: stateDir.appendingPathComponent("settings.json"))
        app.launchForUITest()
        XCTAssertTrue(app.staticTexts["session-row"].firstMatch.waitForHittable(timeout: 20), "seeded session should be hittable")
        let toggleAgain = settingsControl(tab: "Phones", control: "settings-phones-sshd-enabled")
        XCTAssertTrue(poll { add.isEnabled && !problem.exists }, "an executable program should allow Add Phone")

        let port = app.textFields["settings-phones-sshd-port"].firstMatch
        port.click()
        port.typeKey("x", modifierFlags: [])
        XCTAssertTrue(poll { server()?["port"] as? String == "x" }, "malformed port text should persist as typed")
        XCTAssertTrue(poll { problemText() == "the port must be 1 to 65535" }, "a malformed port should be reported")
        XCTAssertFalse(add.isEnabled, "Add Phone should wait for a valid port")
        port.typeKey("a", modifierFlags: .command)
        port.typeKey(.delete, modifierFlags: [])
        XCTAssertTrue(poll { server()?["port"] as? String == "" }, "clearing the port should persist an empty override")
        XCTAssertTrue(poll { add.isEnabled && !problem.exists }, "an empty port should take the config's")
        port.typeKey("2", modifierFlags: [])
        let unanswered = app.staticTexts["settings-phones-sshd-unanswered"].firstMatch
        XCTAssertTrue(poll { (unanswered.exists ? unanswered.value as? String : nil)?.hasSuffix(" port 2.") == true },
                      "a port nothing answers on should be reported beside the fields")
        for key in ["2", "2", "2"] { port.typeKey(key, modifierFlags: []) }
        XCTAssertTrue(poll { server()?["port"] as? String == "2222" }, "the report should leave the port field focused")
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "settings-phones-remote-login").firstMatch.exists,
                       "the Remote Login banner should stay away from a non-standard server")

        let picker = app.descendants(matching: .any).matching(identifier: "settings-phones-idle").firstMatch
        let window = app.windows.containing(.any, identifier: "settings-phones-idle").firstMatch
        XCTAssertLessThanOrEqual(picker.frame.maxY, window.frame.maxY, "the inactivity timer should stay on screen")
        let before = picker.frame.minY
        picker.scroll(byDeltaX: 0, deltaY: -80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(picker.frame.minY, before, accuracy: 0.5, "the Phones tab should not scroll with the sshd fields shown")
        try window.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: NSTemporaryDirectory() + "settings-phones-sshd.png"))

        toggleAgain.click()
        XCTAssertTrue(poll { server()?["enabled"] as? Bool == false && server()?["program"] as? String == "/usr/sbin/sshd" },
                      "turning it off should keep the fields and clear enabled")
        XCTAssertTrue(poll { !port.exists && add.isEnabled }, "turning it off should hide the fields and keep Add Phone on")
    }

    func testDockBouncePickerPersists() throws {
        let picker = settingsControl(tab: "Notifications", control: "settings-dock-bounce")

        picker.click()
        let untilFocused = app.menuItems["Until focused"]
        XCTAssertTrue(untilFocused.waitForExistence(timeout: 5), "the dock-bounce picker should offer 'Until focused'")
        untilFocused.click()
        XCTAssertTrue(poll { self.settingsValue("dockBounce") == "untilFocused" },
                      "selecting 'Until focused' should persist dockBounce=untilFocused to settings.json")

        picker.click()
        let once = app.menuItems["Once"]
        XCTAssertTrue(once.waitForExistence(timeout: 5), "the dock-bounce picker should offer 'Once'")
        once.click()
        XCTAssertTrue(poll { self.settingsValue("dockBounce") == "once" },
                      "selecting 'Once' should persist dockBounce=once to settings.json")

        picker.click()
        let none = app.menuItems["None"]
        XCTAssertTrue(none.waitForExistence(timeout: 5), "the dock-bounce picker should offer 'None'")
        none.click()
        XCTAssertTrue(poll { self.settingsValue("dockBounce") == nil },
                      "selecting None (the default) should remove the dockBounce key from settings.json")
    }

    func testBadgeResetPickerPersistsAndTheNotificationsTabFits() throws {
        let picker = settingsControl(tab: "Notifications", control: "settings-badge-reset")
        let window = app.windows.containing(.any, identifier: "settings-badge-reset").firstMatch
        let last = app.descendants(matching: .any).matching(identifier: "settings-attention-button").firstMatch
        XCTAssertTrue(last.waitForExistence(timeout: 5), "the Notifications tab's last control should exist")
        XCTAssertLessThanOrEqual(last.frame.maxY, window.frame.maxY, "the last control should be on screen")
        let before = last.frame.minY
        last.scroll(byDeltaX: 0, deltaY: -80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(last.frame.minY, before, accuracy: 0.5, "the Notifications tab should not scroll")

        picker.click()
        let onEnter = app.menuItems["On Enter"]
        XCTAssertTrue(onEnter.waitForExistence(timeout: 5), "the badge-reset picker should offer 'On Enter'")
        onEnter.click()
        XCTAssertTrue(poll { self.settingsValue("badgeReset") == "enter" },
                      "selecting 'On Enter' should persist badgeReset=enter to settings.json")

        picker.click()
        let disabled = app.menuItems["Disabled"]
        XCTAssertTrue(disabled.waitForExistence(timeout: 5), "the badge-reset picker should offer 'Disabled'")
        disabled.click()
        XCTAssertTrue(poll { self.settingsValue("badgeReset") == "never" },
                      "selecting 'Disabled' should persist badgeReset=never to settings.json")

        picker.click()
        let firstKey = app.menuItems["On first key"]
        XCTAssertTrue(firstKey.waitForExistence(timeout: 5), "the badge-reset picker should offer 'On first key'")
        firstKey.click()
        XCTAssertTrue(poll { self.settingsObject()?["badgeReset"] == nil },
                      "the default 'On first key' should remove badgeReset from settings.json")
    }

    func testNotificationSoundPickerPersists() throws {
        let picker = settingsControl(tab: "Notifications", control: "settings-notification-sound")

        picker.click()
        let glass = app.menuItems["Glass"]
        XCTAssertTrue(glass.waitForExistence(timeout: 5), "the notification-sound picker should offer 'Glass'")
        glass.click()
        XCTAssertTrue(poll { self.settingsValue("notificationSoundName") == "Glass" },
                      "selecting 'Glass' should persist notificationSoundName=Glass to settings.json")

        picker.click()
        let none = app.menuItems["None"]
        XCTAssertTrue(none.waitForExistence(timeout: 5), "the notification-sound picker should offer 'None'")
        none.click()
        XCTAssertTrue(poll { self.settingsValue("notificationSoundName") == nil },
                      "selecting None (the default) should remove the notificationSoundName key from settings.json")
    }

    // split off the persistence flow deliberately: a layout failure here would otherwise mask every
    // persistence leg.
    func testAgentStatusShapePickerRowLayoutAndOptions() throws {
        let picker = settingsControl(tab: "Agent Status", control: "settings-status-shape-blocked")

        // the Sound picker is the flush-right reference: every sibling section's trailing control ends
        // at the tab's right margin.
        let soundPicker = settingsControl(tab: "Agent Status", control: "settings-status-blocked-sound")
        assertGlyphRowsLineUp(against: soundPicker, context: "default shapes")

        // Capsule is the widest silhouette and a menu button sizes to its glyph, so a too-narrow or
        // non-trailing column only knocks the row out of line here.
        picker.click()
        let capsuleOption = app.menuItems["Capsule"]
        XCTAssertTrue(capsuleOption.waitForExistence(timeout: 5), "the shape picker should offer 'Capsule'")
        capsuleOption.click()
        XCTAssertTrue(poll { self.settingsValue("blockedStatusShape") == "capsule" },
                      "selecting 'Capsule' should reach the Blocked row before its geometry is measured")
        assertGlyphRowsLineUp(against: soundPicker, context: "Blocked row on the widest silhouette")

        XCTAssertTrue(app.buttons["settings-status-reset"].firstMatch.waitForHittable(timeout: 5),
                      "the Reset button should stay reachable without scrolling")

        // the options are symbols only; each keeps its shape name for VoiceOver, which is what these
        // menu-item lookups match on.
        picker.click()
        let triangle = app.menuItems["Triangle"]
        XCTAssertTrue(triangle.waitForExistence(timeout: 5), "the shape picker should offer 'Triangle'")
        let shapes = ["Circle", "Square", "Triangle", "Down Triangle", "Play", "Diamond", "Capsule", "Seal", "Star",
                      "Bolt", "Bell", "Checkmark"]
        for shape in shapes {
            XCTAssertTrue(app.menuItems[shape].exists, "the shape picker should offer '\(shape)'")
        }
        XCTAssertEqual(picker.menuItems.count, shapes.count, "every shape should be in the option list, and nothing else")
        XCTAssertFalse(app.menuItems["Default"].exists, "the shape picker should no longer offer a 'Default' entry")
        app.typeKey(.escape, modifierFlags: []) // leave the popup closed, the option list picks nothing
    }

    func testAgentStatusShapePickerPersists() throws {
        let picker = settingsControl(tab: "Agent Status", control: "settings-status-shape-blocked")
        let activeShape = settingsControl(tab: "Agent Status", control: "settings-status-shape-active")

        picker.click()
        let triangle = app.menuItems["Triangle"]
        XCTAssertTrue(triangle.waitForExistence(timeout: 5), "the shape picker should offer 'Triangle'")
        triangle.click()
        XCTAssertTrue(poll { self.settingsValue("blockedStatusShape") == "triangle" },
                      "selecting 'Triangle' should persist blockedStatusShape=triangle to settings.json")

        // a second status through the same flow: a copy-pasted binding driving the wrong status only
        // shows up once two rows are exercised.
        activeShape.click()
        let star = app.menuItems["Star"]
        XCTAssertTrue(star.waitForExistence(timeout: 5), "the active shape picker should offer 'Star'")
        star.click()
        XCTAssertTrue(poll { self.settingsValue("activeStatusShape") == "star" },
                      "selecting 'Star' on the Active row should persist activeStatusShape=star to settings.json")
        XCTAssertEqual(settingsValue("blockedStatusShape"), "triangle", "the Active row must not rewrite the Blocked shape")

        app.terminate()
        app.launchForUITest()
        XCTAssertTrue(app.staticTexts["session-row"].firstMatch.waitForHittable(timeout: 20), "seeded session should be hittable")
        let restored = settingsControl(tab: "Agent Status", control: "settings-status-shape-blocked")
        XCTAssertTrue(poll { (restored.value as? String) == "Triangle" },
                      "after a relaunch the shape picker should show the stored Triangle, got \(String(describing: restored.value))")
        let restoredActive = app.descendants(matching: .any).matching(identifier: "settings-status-shape-active").firstMatch
        XCTAssertTrue(poll { (restoredActive.value as? String) == "Star" },
                      "after a relaunch the Active picker should show the stored Star, got \(String(describing: restoredActive.value))")

        restored.click()
        let fallback = app.menuItems["Circle"]
        XCTAssertTrue(fallback.waitForExistence(timeout: 5), "the shape picker should offer 'Circle'")
        fallback.click()
        XCTAssertTrue(poll { self.settingsObject()?["blockedStatusShape"] == nil },
                      "selecting Circle (the default) should remove the blockedStatusShape key from settings.json")
        XCTAssertEqual(settingsValue("activeStatusShape"), "star", "clearing the Blocked shape must leave the Active one alone")

        // without this leg, a resetAgentStatus() missing its three shape-clearing lines ships green.
        let reset = app.buttons["settings-status-reset"].firstMatch
        XCTAssertTrue(reset.waitForHittable(timeout: 5), "the Reset button should be clickable")
        reset.click()
        XCTAssertTrue(poll { self.settingsObject()?["activeStatusShape"] == nil },
                      "Reset to defaults should clear activeStatusShape out of settings.json")
        XCTAssertTrue(poll { (restoredActive.value as? String) == "Circle" },
                      "after the reset the Active picker should fall back to Circle, got \(String(describing: restoredActive.value))")
    }

    func testToolbarModePickerPersists() throws {
        // compact is the default and maps back to nil; Normal/Hidden write a stable key.
        let picker = settingsControl(tab: "Appearance", control: "settings-toolbar-mode")

        picker.click()
        let hidden = app.menuItems["Hidden"]
        XCTAssertTrue(hidden.waitForExistence(timeout: 5), "the toolbar dropdown should offer a Hidden item")
        hidden.click()
        XCTAssertTrue(poll { self.settingsValue("toolbarMode") == "hidden" },
                      "selecting Hidden should persist toolbarMode=hidden to settings.json")

        picker.click()
        let compact = app.menuItems["Compact"]
        XCTAssertTrue(compact.waitForExistence(timeout: 5), "the toolbar dropdown should offer a Compact item")
        compact.click()
        XCTAssertTrue(poll { self.settingsValue("toolbarMode") == nil },
                      "selecting Compact (the default) should remove the toolbarMode key from settings.json")

        picker.click()
        let normal = app.menuItems["Normal"]
        XCTAssertTrue(normal.waitForExistence(timeout: 5), "the toolbar dropdown should offer a Normal item")
        normal.click()
        XCTAssertTrue(poll { self.settingsValue("toolbarMode") == "normal" },
                      "selecting Normal should persist toolbarMode=normal to settings.json")
    }

    func testSidebarDensityPickerPersistsAndTheAppearanceTabFits() throws {
        let picker = settingsControl(tab: "Appearance", control: "settings-sidebar-density")
        let last = app.sliders["settings-inactive-pane-mute"]
        XCTAssertTrue(last.waitForExistence(timeout: 5), "the Appearance tab's last control should exist")
        let window = app.windows.containing(.any, identifier: "settings-sidebar-density").firstMatch
        XCTAssertLessThanOrEqual(last.frame.maxY, window.frame.maxY, "the last control should be on screen")
        let before = last.frame.minY
        last.scroll(byDeltaX: 0, deltaY: -80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(last.frame.minY, before, accuracy: 0.5, "the Appearance tab should not scroll")

        picker.click()
        let compact = app.menuItems["Compact"]
        XCTAssertTrue(compact.waitForExistence(timeout: 5), "the density picker should offer Compact")
        compact.click()
        XCTAssertTrue(poll { self.settingsValue("sidebarDensity") == "compact" },
                      "selecting Compact should persist sidebarDensity=compact to settings.json")

        picker.click()
        let standard = app.menuItems["Default"]
        XCTAssertTrue(standard.waitForExistence(timeout: 5), "the density picker should offer Default")
        standard.click()
        XCTAssertTrue(poll { self.settingsValue("sidebarDensity") == nil },
                      "the default density should remove sidebarDensity from settings.json")
    }

    func testCursorStyleAndBlinkPickersPersist() throws {
        let picker = settingsControl(tab: "Appearance", control: "settings-cursor-style")

        picker.click()
        let bar = app.menuItems["Bar"]
        XCTAssertTrue(bar.waitForExistence(timeout: 5), "the cursor dropdown should offer a Bar item")
        bar.click()
        XCTAssertTrue(poll { self.settingsValue("cursorStyle") == "bar" },
                      "selecting Bar should persist cursorStyle=bar to settings.json")

        picker.click()
        let shapeDefault = app.menuItems["Default"]
        XCTAssertTrue(shapeDefault.waitForExistence(timeout: 5), "the cursor dropdown should offer a Default item")
        shapeDefault.click()
        XCTAssertTrue(poll { self.settingsObject()?["cursorStyle"] == nil },
                      "selecting Default should remove the cursorStyle key from settings.json")

        let blink = settingsControl(tab: "Appearance", control: "settings-cursor-blink")
        blink.click()
        let steady = app.menuItems["Steady"]
        XCTAssertTrue(steady.waitForExistence(timeout: 5), "the blink dropdown should offer a Steady item")
        steady.click()
        XCTAssertTrue(poll { self.settingsBool("cursorBlink") == false },
                      "selecting Steady should persist cursorBlink=false")

        blink.click()
        let blinkDefault = app.menuItems["Default"]
        XCTAssertTrue(blinkDefault.waitForExistence(timeout: 5), "the blink dropdown should offer a Default item")
        blinkDefault.click()
        XCTAssertTrue(poll { self.settingsObject()?["cursorBlink"] == nil },
                      "selecting Default should remove the cursorBlink key from settings.json")
    }

    func testInterfaceTabFitsWithTheHiddenByDefaultToggles() throws {
        let toggle = settingsControl(tab: "Interface", control: "settings-interface-overlayToggle")
        XCTAssertEqual(toggle.value as? Int, 0, "the overlays button is off until opted in")
        let backForward = app.descendants(matching: .any).matching(identifier: "settings-interface-backForward").firstMatch
        XCTAssertTrue(backForward.exists && backForward.isHittable, "the back and forward toggle renders in the Title bar grid")
        XCTAssertEqual(backForward.value as? Int, 0, "the back and forward buttons are off until opted in")
        let info = app.popUpButtons["settings-session-info-display"]
        XCTAssertTrue(info.waitForExistence(timeout: 5) && info.isHittable, "the session info picker renders on the tab")
        XCTAssertEqual(info.value as? String, "Always", "the session info line shows everywhere by default")
        info.click()
        let flaggedOnly = app.menuItems["Flagged"]
        XCTAssertTrue(flaggedOnly.waitForExistence(timeout: 5), "the picker should offer Flagged")
        flaggedOnly.click()
        XCTAssertTrue(poll { self.settingsObject()?["sessionInfoDisplay"] as? String == "flagged" },
                      "choosing Flagged should persist sessionInfoDisplay=flagged")
        let window = app.windows.containing(.any, identifier: "settings-session-info-display").firstMatch
        XCTAssertLessThanOrEqual(info.frame.maxY, window.frame.maxY, "the tab's last control should be on screen")
        let multiWindow = app.descendants(matching: .any).matching(identifier: "settings-auto-hide-inactive-sidebars").firstMatch
        XCTAssertTrue(multiWindow.exists && multiWindow.isHittable, "the multi-window toggle still renders inside the Sidebar section")
        let chevrons = app.descendants(matching: .any).matching(identifier: "settings-interface-workspaceChevrons").firstMatch
        XCTAssertTrue(chevrons.exists && chevrons.isHittable, "the workspace chevrons toggle renders in the Sidebar grid")
        let updates = app.descendants(matching: .any).matching(identifier: "settings-interface-updates").firstMatch
        XCTAssertTrue(updates.exists && updates.isHittable, "the update icon toggle renders in the Title bar grid")
        XCTAssertEqual(updates.value as? Int, 1, "the update icon is on by default")
        let before = info.frame.minY
        info.scroll(byDeltaX: 0, deltaY: -80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(info.frame.minY, before, accuracy: 0.5, "the Interface tab should not scroll")

        toggle.click()
        XCTAssertTrue(poll { self.settingsStringArray("shownInterfaceElements")?.contains("overlayToggle") == true },
                      "enabling the overlays button should persist into shownInterfaceElements")
        XCTAssertLessThanOrEqual(info.frame.maxX, window.frame.maxX, "the widest choice stays inside the window")
    }

    func testQuickTerminalSizePickerPersists() throws {
        let picker = settingsControl(tab: "General", control: "settings-quick-terminal-size")
        assertGeneralTabFits(control: "settings-quick-terminal-size")

        picker.click()
        let seventy = app.menuItems["70% of screen"]
        XCTAssertTrue(seventy.waitForExistence(timeout: 5), "the size dropdown should offer a 70% item")
        seventy.click()
        XCTAssertTrue(poll { self.settingsDouble("quickTerminalSizePercent") == 70 },
                      "selecting 70% should persist quickTerminalSizePercent=70 to settings.json")

        picker.click()
        let byDefault = app.menuItems["Default"]
        XCTAssertTrue(byDefault.waitForExistence(timeout: 5), "the size dropdown should offer a Default item")
        byDefault.click()
        XCTAssertTrue(poll { self.settingsObject()?["quickTerminalSizePercent"] == nil },
                      "selecting Default should remove the quickTerminalSizePercent key from settings.json")
    }

    func testRestoreModePickerPersists() throws {
        let picker = settingsControl(tab: "General", control: "settings-restore-mode")
        picker.click()
        let live = app.menuItems["Live sessions"]
        XCTAssertTrue(live.waitForExistence(timeout: 5), "the restore-mode picker should offer live sessions")
        live.click()

        XCTAssertTrue(poll { self.settingsValue("restoreMode") == "live" },
                      "selecting live sessions should persist restoreMode=live")
        XCTAssertNil(settingsObject()?["restoreRunningCommand"], "the legacy boolean must stay absent")
        XCTAssertTrue(app.staticTexts["settings-restore-restart-hint"].exists,
                      "the setting should say that a restart is required")
    }

    func testConfirmCloseSessionTogglePersists() throws {
        let toggle = settingsControl(tab: "General", control: "settings-confirm-close-session")
        toggle.click() // turn it on (default off)

        XCTAssertTrue(poll { self.settingsBool("confirmCloseSession") == true },
                      "turning confirm-before-closing on should persist confirmCloseSession=true")
    }

    func testAttentionIncludesActiveTogglePersists() throws {
        let toggle = settingsControl(tab: "Agent Status", control: "settings-attention-includes-active")
        let window = app.windows.containing(.any, identifier: "settings-attention-includes-active").firstMatch
        let reset = app.buttons["settings-status-reset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5), "the tab's last control should exist")
        XCTAssertLessThanOrEqual(reset.frame.maxY, window.frame.maxY, "Reset to defaults should be on screen")
        let before = reset.frame.minY
        reset.scroll(byDeltaX: 0, deltaY: -80)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        XCTAssertEqual(reset.frame.minY, before, accuracy: 0.5, "the Agent Status tab should not scroll")
        toggle.click()
        XCTAssertTrue(poll { self.settingsBool("attentionIncludesActive") == true },
                      "turning attention-includes-active on should persist attentionIncludesActive=true")
        toggle.click()
        XCTAssertTrue(poll { self.settingsBool("attentionIncludesActive") == nil },
                      "turning it off (the default) should remove the attentionIncludesActive key")
    }

    func testAttentionAcrossWindowsTogglePersists() throws {
        let toggle = settingsControl(tab: "Agent Status", control: "settings-attention-across-windows")
        let window = app.windows.containing(.any, identifier: "settings-attention-across-windows").firstMatch
        let reset = app.buttons["settings-status-reset"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5), "the tab's last control should exist")
        XCTAssertLessThanOrEqual(reset.frame.maxY, window.frame.maxY, "Reset to defaults should be on screen")
        toggle.click()
        XCTAssertTrue(poll { self.settingsBool("attentionNavigationAcrossWindows") == true },
                      "turning cross-window attention on should persist attentionNavigationAcrossWindows=true")
        toggle.click()
        XCTAssertTrue(poll { self.settingsBool("attentionNavigationAcrossWindows") == nil },
                      "turning it off (the default) should remove the attentionNavigationAcrossWindows key")
    }

    func testWorkspaceRowClickExpandsTogglePersists() throws {
        let toggle = settingsControl(tab: "General", control: "settings-workspace-row-click-expands")
        toggle.click() // turn it off (default on)

        XCTAssertTrue(poll { self.settingsBool("workspaceRowClickExpands") == false },
                      "turning row-click expansion off should persist workspaceRowClickExpands=false")
    }

    func testNewSessionDirectoryPickerPersists() throws {
        let picker = settingsControl(tab: "General", control: "settings-new-session-directory")
        picker.click()
        let choice = app.menuItems["Current session's directory"]
        XCTAssertTrue(choice.waitForExistence(timeout: 5), "the picker should list the new-session directory modes")
        choice.click()

        XCTAssertTrue(poll { self.settingsValue("newSessionDirectory") == "currentSession" },
                      "choosing current-session should persist newSessionDirectory=currentSession to settings.json")
    }

    func testScrollSpeedSliderPersists() throws {
        let slider = settingsControl(tab: "General", control: "settings-scroll-speed")
        slider.adjust(toNormalizedSliderPosition: 1.0) // drag to max (10), away from the default 3

        XCTAssertTrue(poll { (self.settingsDouble("mouseScrollMultiplier") ?? 3) > 3 },
                      "moving the scroll-speed slider should persist a >3 mouseScrollMultiplier to settings.json")
    }

    func testInterfaceElementTogglePersists() throws {
        // the Interface tab's toggles are default-on (element visible).
        let toggle = settingsControl(tab: "Interface", control: "settings-interface-split")
        toggle.click()
        XCTAssertTrue(poll { self.settingsStringArray("hiddenInterfaceElements")?.contains("split") == true },
                      "hiding the Split view element should persist \"split\" into hiddenInterfaceElements")

        toggle.click()
        XCTAssertTrue(poll { self.settingsObject()?["hiddenInterfaceElements"] == nil },
                      "re-showing the last hidden element should remove hiddenInterfaceElements from settings.json")
    }

    func testSessionIconsToggleHidesOnlyTheSessionRowIcon() throws {
        let sessionIcon = app.descendants(matching: .any).matching(identifier: "session-icon").firstMatch
        let workspaceIcon = app.descendants(matching: .any).matching(identifier: "workspace-icon").firstMatch
        XCTAssertTrue(sessionIcon.waitForExistence(timeout: 20), "the session row shows its icon by default")

        settingsControl(tab: "Interface", control: "settings-interface-sessionIcons").click()

        XCTAssertTrue(poll { self.settingsStringArray("hiddenInterfaceElements")?.contains("sessionIcons") == true },
                      "hiding session icons should persist \"sessionIcons\" into hiddenInterfaceElements")
        XCTAssertTrue(poll { !sessionIcon.exists }, "the open window's session row should drop its icon live")
        XCTAssertTrue(workspaceIcon.exists, "the workspace row keeps its icon; the two toggles are independent")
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

    /// Asserts the three Agent Status glyph rows are laid out as one block: each row's color well and
    /// shape picker share a row, every shape picker ends flush with `reference` (a sibling section's
    /// trailing control, so the tab has no ragged right edge and the pickers form one column), and the
    /// color wells share a leading edge. Every check is control-vs-control, never an absolute coordinate —
    /// the offsets themselves move with any Form-style, font or OS-metric change, these relationships
    /// must not. `context` names the state being measured so a failure says which one broke.
    private func assertGlyphRowsLineUp(against reference: XCUIElement, context: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        var wellLeadingEdges: [CGFloat] = []
        for status in ["active", "blocked", "completed"] {
            let well = app.descendants(matching: .any).matching(identifier: "settings-status-\(status)").firstMatch
            let shape = app.descendants(matching: .any).matching(identifier: "settings-status-shape-\(status)").firstMatch
            XCTAssertTrue(well.waitForHittable(timeout: 5), "the \(status) color well should be on this tab (\(context))",
                          file: file, line: line)
            XCTAssertTrue(shape.frame.minY <= well.frame.midY && well.frame.midY <= shape.frame.maxY,
                          "the \(status) color well and shape picker should sit on the same row (\(context))",
                          file: file, line: line)
            XCTAssertEqual(shape.frame.maxX, reference.frame.maxX, accuracy: 1,
                           "the \(status) shape picker should end flush with the reference control (\(context))",
                           file: file, line: line)
            wellLeadingEdges.append(well.frame.minX)
        }
        for edge in wellLeadingEdges.dropFirst() {
            XCTAssertEqual(edge, wellLeadingEdges[0], accuracy: 1,
                           "the color wells should stack in one column (\(context))", file: file, line: line)
        }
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

    private func settingsValue(_ key: String) -> String? {
        settingsObject()?[key] as? String
    }

    private func settingsBool(_ key: String) -> Bool? {
        (settingsObject()?[key] as? NSNumber)?.boolValue
    }

    private func settingsDouble(_ key: String) -> Double? {
        (settingsObject()?[key] as? NSNumber)?.doubleValue
    }

    private func settingsStringArray(_ key: String) -> [String]? {
        settingsObject()?[key] as? [String]
    }

    private func settingsObject() -> [String: Any]? {
        let file = stateDir.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    }
}
