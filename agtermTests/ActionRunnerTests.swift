import AppKit
import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ActionRunnerTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var window: NSWindow!
    private var windowID: WindowInfo.ID!
    private var started: [KeyboardMonitor] = []
    private var failureServers: [ControlServer] = []

    /// A menu chord deliberately unlike `toggle_sidebar`'s shipped one, so the monitor cannot appear to work
    /// by accident, plus the leader alternative every case below drives.
    private static let sidebarKeymap = "map cmd+ctrl+shift+s|ctrl+a>s toggle_sidebar\n"

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-runner-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            // `NSWindow` defaults isReleasedWhenClosed to true; see the hosted-test rule in ui-tests.md.
            window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            // the monitor fires only for an agterm terminal window, which the registry is what decides.
            // `WindowRegistry.shared` is process-global, so the id is retained for tearDown to unregister.
            windowID = UUID()
            WindowRegistry.shared.register(windowID, window: window)
            // a key window left by another test disabled the palettes and ctrl-tab
            NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            started.forEach { $0.stop() }
            started = []
            for storeID in library.openIDs() {
                for session in library.store(for: storeID)?.workspaces.flatMap(\.sessions) ?? [] {
                    session.discardHudBody()
                }
            }
            failureServers.forEach { $0.stop() }
            failureServers = []
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            WindowRegistry.shared.unregister(windowID)
            windowID = nil
            window.orderOut(nil)
            window = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    private var configDir: URL { stateDir.appendingPathComponent("config", isDirectory: true) }

    private func write(keymap: String) throws {
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try keymap.write(to: ConfigPaths.keymapPath(configDirectory: configDir), atomically: true, encoding: .utf8)
    }

    private struct Fixture {
        let runner: ActionRunner
        let monitor: KeyboardMonitor
        let settings: SettingsModel
        let actions: AppActions
        let store: AppStore
        let sidebarBefore: Bool
    }

    /// A started monitor over `keymap` written into an isolated config directory — the matcher is built from
    /// the parsed keymap, so a seeded file is the only way to reach it — plus the store and the sidebar state
    /// the chord is expected to flip. The settings model comes back so a test can rewrite the file and drive
    /// the reload path; the monitor is stopped at teardown.
    private func fixture(keymap: String = ActionRunnerTests.sidebarKeymap) throws -> Fixture {
        try write(keymap: keymap)
        let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        settings.setConfigDirectory(configDir.path)
        let actions = AppActions(library: library)
        actions.settingsModel = settings
        let runner = ActionRunner(library: library, actions: actions,
                                         usage: CustomCommandUsageStore(directory: stateDir), socketProvider: { "" })
        let monitor = KeyboardMonitor(actions: actions, settings: settings, runner: runner)
        monitor.start()
        started.append(monitor)
        let store = try XCTUnwrap(library.activeStore)
        return Fixture(runner: runner, monitor: monitor, settings: settings, actions: actions, store: store,
                       sidebarBefore: store.sidebarVisible)
    }

    private func keyDown(_ key: String, keyCode: UInt16, mods: NSEvent.ModifierFlags,
                         type: NSEvent.EventType = .keyDown, repeating: Bool = false, at time: TimeInterval = 0) -> NSEvent {
        NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: time,
                         windowNumber: window.windowNumber, context: nil,
                         characters: key, charactersIgnoringModifiers: key, isARepeat: repeating, keyCode: keyCode)!
    }

    func testDisabledMenuShortcutOwnsPressRepeatsAndRelease() throws {
        let fix = try fixture(keymap: "map cmd+f5 session_forward")
        XCTAssertFalse(Action.sessionForward.isEnabled(in: fix.actions.actionContext))
        let press = keyDown("\u{f708}", keyCode: 96, mods: [.command, .function])
        XCTAssertTrue(fix.monitor.handle(press, in: window))
        XCTAssertTrue(fix.monitor.handle(f5(repeating: true), in: nil))
        XCTAssertTrue(fix.monitor.handle(f5(type: .keyUp), in: nil))
        XCTAssertFalse(fix.monitor.handle(f5(type: .keyUp), in: nil))
    }

    func testDisabledForwardRepeatAfterLeavingEditorDoesNotClaimRelease() throws {
        let fix = try fixture()
        XCTAssertFalse(Action.sessionForward.isEnabled(in: fix.actions.actionContext))
        let editor = NSTextView()
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        let held = keyDown("]", keyCode: 30, mods: .command, repeating: true)
        try XCTSkipUnless(held.menuChord?.key == "]", "key 30 is not ] on this keyboard layout")
        XCTAssertFalse(fix.monitor.handle(keyDown("]", keyCode: 30, mods: .command), in: window))
        XCTAssertFalse(fix.monitor.handle(held, in: window))
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(fix.monitor.handle(held, in: window))
        XCTAssertFalse(fix.monitor.handle(keyDown("]", keyCode: 30, mods: [], type: .keyUp), in: window))
    }

    func testLateCommandOnlySuppressesDisabledPrimaryRepeats() throws {
        let fix = try fixture(keymap: "map cmd+f5 session_forward")
        let monitor = fix.monitor
        XCTAssertFalse(monitor.handle(f5(), in: window))
        XCTAssertTrue(monitor.handle(keyDown("\u{f708}", keyCode: 96, mods: [.command, .function], repeating: true), in: window))
        XCTAssertFalse(monitor.handle(f5(repeating: true), in: window))
        XCTAssertFalse(monitor.handle(f5(type: .keyUp), in: window))
        for (key, code) in [("]", UInt16(30)), ("r", 15), ("z", 6), ("t", 17)] {
            XCTAssertFalse(monitor.handle(keyDown(key, keyCode: code, mods: .command, repeating: true), in: window))
        }
    }

    func testUnownedShortcutsReachTerminal() throws {
        let fix = try fixture(keymap: "map ctrl+f5 session_forward")
        XCTAssertFalse(fix.monitor.handle(keyDown("\u{f708}", keyCode: 96, mods: [.control, .function]), in: window))
        XCTAssertFalse(fix.monitor.handle(keyDown("r", keyCode: 15, mods: .command), in: window))
        XCTAssertFalse(fix.monitor.handle(keyDown("z", keyCode: 6, mods: .command), in: window))
    }

    func testReloadPageYieldsOnlyItsPrimaryChordWithoutAPage() throws {
        let fix = try fixture(keymap: "map cmd+r|opt+r|ctrl+a>r reload_page")
        let primary = keyDown("r", keyCode: 15, mods: .command)
        let alternative = keyDown("r", keyCode: 15, mods: .option)
        try XCTSkipUnless(primary.menuChord?.key == "r" && alternative.menuChord?.key == "r" && leader.menuChord?.key == "a")
        XCTAssertFalse(fix.monitor.handle(primary, in: window))
        XCTAssertTrue(fix.monitor.handle(alternative, in: window))
        XCTAssertTrue(fix.monitor.handle(keyDown("r", keyCode: 15, mods: [], repeating: true), in: window))
        XCTAssertTrue(fix.monitor.handle(keyDown("r", keyCode: 15, mods: [], type: .keyUp), in: window))
        XCTAssertTrue(fix.monitor.handle(leader, in: window))
        XCTAssertTrue(fix.monitor.handle(keyDown("r", keyCode: 15, mods: []), in: window))
    }

    func testTerminalClaimFollowsTheKeyAcrossWindows() throws {
        let fix = try fixture()
        let pane = UUID()
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), env: ["AGTERM_PANE_ID": pane.uuidString])
        let previous = HeldQuestionKey.handBack
        defer { HeldQuestionKey.handBack = previous }
        HeldQuestionKey.handBack = { _, id in id == pane }
        let press = keyDown("a", keyCode: 0, mods: [])
        XCTAssertFalse(fix.monitor.handle(press, in: window))
        XCTAssertTrue(fix.monitor.presses.consumesTerminalEvent(press, in: view))
        XCTAssertTrue(fix.monitor.handle(keyDown("a", keyCode: 0, mods: [], repeating: true), in: nil))
        XCTAssertTrue(fix.monitor.handle(keyDown("a", keyCode: 0, mods: [], type: .keyUp), in: nil))
        XCTAssertFalse(fix.monitor.handle(press, in: window))
    }

    func testControlReleaseCommitsTheSwitcherUnlessEscapeCancelledIt() throws {
        let fix = try fixture()
        let monitor = fix.monitor
        let previous = try XCTUnwrap(fix.store.selectedSessionID)
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let current = try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        let tab = keyDown("\t", keyCode: 48, mods: .control)
        let release = keyDown("", keyCode: 59, mods: [], type: .flagsChanged)

        XCTAssertTrue(monitor.handle(tab, in: window))
        XCTAssertTrue(monitor.handle(keyDown("\u{1b}", keyCode: 53, mods: .control), in: window))
        XCTAssertFalse(monitor.handle(release, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, current.id)

        XCTAssertTrue(monitor.handle(tab, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, current.id)
        XCTAssertFalse(monitor.handle(release, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, previous)
    }

    func testPhysicalPaneShortcutsSurviveRebindingAndNonDigitLayouts() throws {
        let fix = try fixture(keymap: "map f5 focus_left_pane\nmap f6 focus_right_pane")
        let monitor = fix.monitor
        let session = try XCTUnwrap(fix.store.activeSession)
        session.hasSplit = true
        session.isSplit = true
        XCTAssertTrue(monitor.handle(keyDown("é", keyCode: 19, mods: .control), in: window))
        XCTAssertTrue(session.splitFocused)
        XCTAssertTrue(monitor.handle(keyDown("&", keyCode: 18, mods: .control), in: window))
        XCTAssertFalse(session.splitFocused)
        XCTAssertFalse(monitor.handle(keyDown("2", keyCode: 19, mods: [.control, .shift]), in: window))
        XCTAssertFalse(monitor.handle(keyDown("2", keyCode: 84, mods: [.control, .numericPad]), in: window))
        XCTAssertFalse(monitor.handle(keyDown("3", keyCode: 20, mods: .control), in: window))
        XCTAssertTrue(monitor.handle(keyDown("\u{f709}", keyCode: 97, mods: []), in: window))
        XCTAssertTrue(session.splitFocused)
    }

    func testPaneFallbackWorksInFieldEditorsButRequiresAFreshPress() throws {
        let fix = try fixture()
        let session = try XCTUnwrap(fix.store.activeSession)
        session.hasSplit = true
        session.isSplit = true
        let editor = NSTextView()
        editor.isFieldEditor = true
        window.contentView = editor
        for (key, code) in [("2", UInt16(19)), ("1", 18)] {
            XCTAssertTrue(window.makeFirstResponder(editor))
            XCTAssertTrue(fix.monitor.handle(keyDown(key, keyCode: code, mods: .control), in: window))
            XCTAssertEqual(session.splitFocused, code == 19)
            XCTAssertTrue(fix.monitor.handle(keyDown(key, keyCode: code, mods: [], type: .keyUp), in: window))
        }
        window.makeFirstResponder(nil)
        XCTAssertFalse(fix.monitor.handle(keyDown("2", keyCode: 19, mods: []), in: window))
        XCTAssertFalse(fix.monitor.handle(keyDown("2", keyCode: 19, mods: .control, repeating: true), in: window))
        XCTAssertFalse(session.splitFocused)
        XCTAssertFalse(fix.monitor.handle(keyDown("2", keyCode: 19, mods: [], type: .keyUp), in: window))
    }

    func testDirectPaneKeyBindingRunsInsteadOfFocusingPane() throws {
        let press = keyDown("2", keyCode: 19, mods: .control)
        let chord = try XCTUnwrap(press.menuChord)
        let fix = try fixture(keymap: "map \(chord.displayString) toggle_sidebar")
        let session = try XCTUnwrap(fix.store.activeSession)
        session.hasSplit = true
        session.isSplit = true
        XCTAssertTrue(fix.monitor.handle(press, in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertFalse(session.splitFocused)
        XCTAssertTrue(fix.monitor.handle(keyDown("2", keyCode: 19, mods: [], type: .keyUp), in: window))
    }

    func testPrimaryPaneKeyBindingReachesMenuFromFieldEditor() throws {
        let chord = try XCTUnwrap(keyDown("2", keyCode: 19, mods: .control).menuChord)
        let fix = try fixture(keymap: "map \(chord.displayString) toggle_sidebar")
        let editor = NSTextView()
        editor.isFieldEditor = true
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        let target = MenuTarget(fix, action: .toggleSidebar)
        let menu = NSMenu()
        let item = menu.addItem(withTitle: "Toggle Sidebar", action: #selector(MenuTarget.performAction(_:)),
                                keyEquivalent: chord.key)
        item.keyEquivalentModifierMask = .control
        item.target = target
        let press = try current(keyDown(chord.key, keyCode: 19, mods: .control))
        XCTAssertFalse(fix.monitor.handle(press, in: window))
        XCTAssertEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(menu.performKeyEquivalent(with: press))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(fix.monitor.handle(keyDown(chord.key, keyCode: 19, mods: .control, repeating: true), in: window))
        XCTAssertTrue(fix.monitor.handle(keyDown(chord.key, keyCode: 19, mods: [], type: .keyUp), in: window))
    }

    func testPaneKeyLeaderIsListedAndDoesNotArmInAnEditor() throws {
        let press = keyDown("2", keyCode: 19, mods: .control)
        let chord = try XCTUnwrap(press.menuChord).displayString
        let fix = try fixture(keymap: "map \(chord)>f5 toggle_sidebar")
        let session = try XCTUnwrap(fix.store.activeSession)
        session.hasSplit = true
        session.isSplit = true
        let server = controlServer(fix)
        let actions = try XCTUnwrap(server.listKeymap().result?.keymap?.actions)
        XCTAssertNil(actions.first { $0.action == "focus_right_pane" }?.alternates)
        XCTAssertEqual(actions.first { $0.action == "toggle_sidebar" }?.alternates, ["\(chord)>f5"])
        let editor = NSTextView()
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(fix.monitor.handle(press, in: window))
        XCTAssertFalse(session.splitFocused)
        window.makeFirstResponder(nil)
        XCTAssertFalse(fix.monitor.handle(f5(), in: window))
        XCTAssertTrue(fix.monitor.handle(press, in: window))
        XCTAssertTrue(fix.monitor.handle(f5(), in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertFalse(session.splitFocused)

        try write(keymap: "map f6 focus_right_pane")
        fix.settings.reloadKeymap()
        let reloaded = try XCTUnwrap(server.listKeymap().result?.keymap?.actions)
        XCTAssertEqual(reloaded.first { $0.action == "focus_right_pane" }?.alternates, [chord])
        XCTAssertTrue(fix.monitor.handle(press, in: window))
        XCTAssertTrue(session.splitFocused)
    }

    func testPaneKeyAsLeaderTailDoesNotSwitchPanesOnRepeat() throws {
        let press = keyDown("2", keyCode: 19, mods: .control)
        let chord = try XCTUnwrap(press.menuChord).displayString
        let fix = try fixture(keymap: "map f5>\(chord) toggle_sidebar")
        let session = try XCTUnwrap(fix.store.activeSession)
        session.hasSplit = true
        session.isSplit = true
        XCTAssertTrue(fix.monitor.handle(f5(), in: window))
        XCTAssertTrue(fix.monitor.handle(press, in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(fix.monitor.handle(keyDown("2", keyCode: 19, mods: .control, repeating: true), in: window))
        XCTAssertFalse(session.splitFocused)
        XCTAssertTrue(fix.monitor.handle(keyDown("2", keyCode: 19, mods: [], type: .keyUp), in: window))
        XCTAssertTrue(fix.monitor.handle(press, in: window))
        XCTAssertTrue(session.splitFocused)
    }

    func testMappedPaneKeysNeverFallBackAndAPageNeverGetsThem() throws {
        let press = keyDown("2", keyCode: 19, mods: .control)
        let chord = try XCTUnwrap(press.menuChord).displayString
        let fix = try fixture(keymap: "map \(chord) session_forward")
        let session = try XCTUnwrap(fix.store.activeSession)
        session.hasSplit = true
        session.isSplit = true
        XCTAssertFalse(Action.sessionForward.isEnabled(in: fix.actions.actionContext))
        let release = keyDown("2", keyCode: 19, mods: [], type: .keyUp)
        XCTAssertFalse(fix.monitor.handle(press, in: window))
        XCTAssertFalse(session.splitFocused)

        _ = try openPage(fix, focus: .native)
        XCTAssertFalse(Action.sessionForward.isEnabled(in: fix.actions.actionContext))
        XCTAssertTrue(fix.monitor.handle(press, in: window))
        XCTAssertTrue(fix.monitor.handle(release, in: window))
        XCTAssertFalse(session.splitFocused)

        try write(keymap: "map \(chord) toggle_sidebar")
        fix.settings.reloadKeymap()
        XCTAssertTrue(fix.monitor.handle(press, in: window))
        XCTAssertTrue(fix.monitor.handle(release, in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertFalse(session.splitFocused)
    }

    // regression: the pane Ctrl-2 focused got the key's release, and its repeats once Control was up.
    func testSwitcherAndPaneShortcutsKeepTheirKeyUntilRelease() throws {
        let fix = try fixture()
        let monitor = fix.monitor
        for (key, code) in [("2", UInt16(19)), ("\t", 48)] {
            XCTAssertTrue(monitor.handle(keyDown(key, keyCode: code, mods: .control), in: window), key)
            XCTAssertTrue(monitor.handle(keyDown(key, keyCode: code, mods: [], repeating: true), in: window), key)
            XCTAssertTrue(monitor.handle(keyDown(key, keyCode: code, mods: [], type: .keyUp), in: window), key)

            XCTAssertFalse(monitor.handle(keyDown(key, keyCode: code, mods: []), in: window), key)
            XCTAssertEqual(monitor.handle(keyDown(key, keyCode: code, mods: .control, repeating: true), in: window), code == 48, key)
            XCTAssertFalse(monitor.handle(keyDown(key, keyCode: code, mods: [], type: .keyUp), in: window), key)
        }
    }

    // regression: Control released in another app left the switcher open, and the next modifier press picked a session.
    func testLosingTheKeyWindowEndsTheSessionSwitcherWithoutPicking() throws {
        let fix = try fixture()
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        for _ in 0..<2 { _ = fix.store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let selected = fix.store.selectedSessionID
        let monitor = fix.monitor
        XCTAssertTrue(monitor.handle(keyDown("\t", keyCode: 48, mods: .control), in: window))
        XCTAssertTrue(monitor.switcher.isActive)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertFalse(monitor.switcher.isActive)
        XCTAssertFalse(monitor.handle(keyDown("", keyCode: 56, mods: .shift, type: .flagsChanged), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, selected)
    }

    func testCtrlTabAloneLeavesMappedShortcutsWithAgterm() throws {
        let fix = try fixture(keymap: "map f5 toggle_sidebar")
        let page = HtmlOverlayWebView()
        page.takesCtrlTab = { true }
        window.contentView = page
        XCTAssertTrue(window.makeFirstResponder(page))
        XCTAssertFalse(fix.monitor.handle(keyDown("\t", keyCode: 48, mods: .control), in: window))
        XCTAssertFalse(fix.monitor.switcher.isActive)
        XCTAssertTrue(fix.monitor.handle(f5(), in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
    }

    func testALateUnusedCtrlTabFromAPageSwitchesOnceAndOnlyForItsOwnPress() throws {
        let fix = try fixture()
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let sessions = try (0..<3).map { _ in try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: "/tmp")).id }
        let monitor = fix.monitor, page = HtmlOverlayWebView(), tab = keyDown("\t", keyCode: 48, mods: .control)
        let release = keyDown("", keyCode: 59, mods: [], type: .flagsChanged)
        page.takesCtrlTab = { true }
        window.contentView = page
        XCTAssertTrue(window.makeFirstResponder(page))

        XCTAssertFalse(monitor.handle(tab, in: window))
        XCTAssertFalse(monitor.handle(keyDown("a", keyCode: 0, mods: []), in: window))
        monitor.returnCtrlTab(from: page, reverse: false)
        XCTAssertFalse(monitor.switcher.isActive)

        XCTAssertFalse(monitor.handle(tab, in: window))
        XCTAssertFalse(monitor.handle(tab, in: window))
        XCTAssertFalse(monitor.handle(release, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, sessions[2])
        monitor.returnCtrlTab(from: page, reverse: false)
        XCTAssertEqual(fix.store.selectedSessionID, sessions[1])
        monitor.returnCtrlTab(from: page, reverse: false)
        XCTAssertEqual(fix.store.selectedSessionID, sessions[1])
        XCTAssertFalse(monitor.switcher.isActive)

        let held = keyDown("\t", keyCode: 48, mods: [], repeating: true), up = keyDown("\t", keyCode: 48, mods: [], type: .keyUp)
        XCTAssertFalse(monitor.handle(up, in: window))
        XCTAssertFalse(monitor.handle(tab, in: window))
        monitor.returnCtrlTab(from: page, reverse: false)
        XCTAssertFalse(monitor.handle(keyDown("x", keyCode: 7, mods: .control), in: window))
        XCTAssertFalse(monitor.handle(release, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, sessions[2])
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(monitor.handle(held, in: window))
        let other = HtmlOverlayWebView()
        other.takesCtrlTab = { true }
        page.addSubview(other)
        XCTAssertTrue(window.makeFirstResponder(other))
        XCTAssertTrue(monitor.handle(keyDown("\t", keyCode: 48, mods: .control, repeating: true), in: window))
        XCTAssertTrue(monitor.handle(up, in: window))
        XCTAssertFalse(monitor.handle(held, in: window))
    }

    // regression: with Settings in front, Ctrl-Tab and the palettes acted in the terminal window behind it.
    func testAnotherWindowWithTheKeyboardTurnsOffTheSwitcherAndPalettes() throws {
        let fix = try fixture()
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        for _ in 0..<2 { _ = fix.store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let monitor = fix.monitor
        let settings = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        settings.isReleasedWhenClosed = false
        let controlTab = keyDown("\t", keyCode: 48, mods: .control)
        defer { NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: settings) }

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: settings)
        _ = monitor.handle(controlTab, in: settings)
        XCTAssertFalse(monitor.switcher.isActive)
        XCTAssertFalse(Action.sessionPalette.isEnabled(in: fix.actions.actionContext))

        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        _ = monitor.handle(controlTab, in: window)
        XCTAssertTrue(monitor.switcher.isActive)
        XCTAssertTrue(Action.sessionPalette.isEnabled(in: fix.actions.actionContext))
        monitor.switcher.cancel()
    }

    func testKeyboardPaletteLaunchersOpenAndCloseTheRequestedPalette() throws {
        let fix = try fixture()
        let palette = PaletteController()
        fix.actions.palette = palette
        for (action, mode) in [(Action.commandPalette, PaletteMode.actions), (.sessionPalette, .sessions),
                               (.customCommandPalette, .customCommands)] {
            fix.runner.run(action, in: window)
            XCTAssertEqual(palette.mode, mode)
            fix.runner.run(action, in: window)
            XCTAssertNil(palette.mode)
        }
    }

    func testSwitcherAndPaneShortcutsCancelPendingAndRepeatingLeaders() throws {
        let fix = try fixture(keymap: "map ctrl+a>s --repeat toggle_sidebar")
        let monitor = fix.monitor
        XCTAssertTrue(monitor.handle(leader, in: window))
        XCTAssertTrue(monitor.handle(keyDown("2", keyCode: 19, mods: .control), in: window))
        XCTAssertFalse(monitor.handle(sidebarTail, in: window))
        XCTAssertEqual(fix.store.sidebarVisible, fix.sidebarBefore)

        XCTAssertTrue(monitor.handle(leader, in: window))
        XCTAssertTrue(monitor.handle(sidebarTail, in: window))
        XCTAssertTrue(monitor.handle(keyDown("\t", keyCode: 48, mods: .control), in: window))
        XCTAssertTrue(monitor.handle(keyDown("s", keyCode: 1, mods: [], type: .keyUp), in: window))
        XCTAssertFalse(monitor.handle(sidebarTail, in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
    }

    func testHeldUndoCloseFunctionKeyRestoresOnlyOneSessionPerPress() throws {
        let fix = try fixture(keymap: "map f5 undo_close")
        let monitor = fix.monitor
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let first = try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        let second = try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        XCTAssertTrue(fix.store.softCloseSession(first.id))
        XCTAssertTrue(fix.store.softCloseSession(second.id))

        XCTAssertTrue(monitor.handle(f5(), in: window))
        XCTAssertTrue(monitor.handle(f5(repeating: true), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, second.id)
        XCTAssertNotNil(fix.store.pendingCloseSession(withID: first.id))
        XCTAssertTrue(monitor.handle(f5(type: .keyUp), in: nil))
        XCTAssertTrue(monitor.handle(f5(), in: nil))
        XCTAssertEqual(fix.store.selectedSessionID, first.id)
        XCTAssertTrue(monitor.handle(f5(repeating: true), in: nil))
        XCTAssertTrue(monitor.handle(f5(type: .keyUp), in: nil))
        XCTAssertFalse(monitor.handle(f5(), in: nil))
    }

    func testFocusedPageKeepsUndoAlternativeButAllowsExplicitLeader() throws {
        let undo = keyDown("z", keyCode: 6, mods: .command)
        try XCTSkipUnless(leader.menuChord?.key == "a" && undo.menuChord?.key == "z",
                          "these key positions do not produce Ctrl-A and ⌘Z on this layout")
        let fix = try fixture(keymap: "map f5|cmd+z|ctrl+a>cmd+z undo_close\nmap f6>s toggle_sidebar")
        let monitor = fix.monitor
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let session = try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        XCTAssertTrue(fix.store.softCloseSession(session.id))
        _ = try openPage(fix, focus: .web)

        XCTAssertFalse(monitor.handle(undo, in: window))
        XCTAssertTrue(monitor.handle(keyDown("\u{f709}", keyCode: 97, mods: []), in: window))
        XCTAssertFalse(monitor.handle(undo, in: window))
        XCTAssertNotNil(fix.store.pendingCloseSession(withID: session.id))
        XCTAssertTrue(monitor.handle(leader, in: window))
        XCTAssertTrue(monitor.handle(undo, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, session.id)
    }

    func testUndoCloseChordFinishesALeaderBeforeRestoringAClosedSession() throws {
        let undo = keyDown("z", keyCode: 6, mods: .command)
        try XCTSkipUnless(leader.menuChord?.key == "a" && undo.menuChord?.key == "z",
                          "these key positions do not produce Ctrl-A and ⌘Z on this layout")
        let fix = try fixture(keymap: "map ctrl+a>cmd+z toggle_sidebar")
        let monitor = fix.monitor
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let session = try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        XCTAssertTrue(fix.store.softCloseSession(session.id))

        XCTAssertTrue(monitor.handle(leader, in: window))
        XCTAssertTrue(monitor.handle(undo, in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(monitor.handle(keyDown("z", keyCode: 6, mods: .command, type: .keyUp), in: nil))

        let editor = NSTextView()
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(monitor.handle(undo, in: window))
        XCTAssertNotNil(fix.store.pendingCloseSession(withID: session.id))

        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(monitor.handle(undo, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, session.id)
    }

    func testAScratchCommandOnAnAttachedSessionNamesTheLocalScratchShell() throws {
        let fixture = try fixture()
        let workspace = try XCTUnwrap(fixture.store.workspaces.first?.id)
        let session = try XCTUnwrap(fixture.store.addSession(toWorkspace: workspace, cwd: "/srv", remoteHost: "box"))
        let before = fixture.runner.context(for: session, in: fixture.store, selectionSurface: nil, pane: .scratch)
        session.scratchCwd = "/Users/me/docs"

        let scratch = fixture.runner.context(for: session, in: fixture.store, selectionSurface: nil, pane: .scratch)
        let left = fixture.runner.context(for: session, in: fixture.store, selectionSurface: nil, pane: .left)

        XCTAssertEqual(before.sessionPWD, "/srv")
        XCTAssertEqual(scratch.sessionPWD, "/Users/me/docs")
        XCTAssertEqual(scratch.sessionHost, "")
        XCTAssertEqual(left.sessionPWD, "/srv")
        XCTAssertEqual(left.sessionHost, "box")
    }

    private var leader: NSEvent { keyDown("a", keyCode: 0, mods: [.control]) }
    private var sidebarTail: NSEvent { keyDown("s", keyCode: 1, mods: []) }

    func testOnlyLatestHeldTailCanRepeat() throws {
        let fix = try fixture(keymap: "map ctrl+a>s|ctrl+a>b --repeat toggle_sidebar")
        let second = keyDown("b", keyCode: 11, mods: [])
        XCTAssertTrue(fix.monitor.handle(leader, in: window))
        XCTAssertTrue(fix.monitor.handle(sidebarTail, in: window))
        XCTAssertTrue(fix.monitor.handle(second, in: window))
        XCTAssertEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(fix.monitor.handle(keyDown("s", keyCode: 1, mods: [], repeating: true), in: window))
        XCTAssertEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(fix.monitor.handle(keyDown("s", keyCode: 1, mods: [], type: .keyUp), in: window))
        XCTAssertTrue(fix.monitor.handle(keyDown("b", keyCode: 11, mods: [], repeating: true), in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
    }

    // a tail released while a menu tracks never reaches the monitor, which left the window open with no timer.
    func testMenuTrackingClosesTheWindowOfAHeldTail() throws {
        let fix = try fixture(keymap: "map ctrl+a>s|ctrl+a>b --repeat toggle_sidebar")

        XCTAssertTrue(fix.monitor.handle(leader, in: window))
        XCTAssertTrue(fix.monitor.handle(sidebarTail, in: window))
        NotificationCenter.default.post(name: NSMenu.didBeginTrackingNotification, object: NSMenu())
        // A fresh S would reset its own held press even if the notification were ignored.
        XCTAssertFalse(fix.monitor.handle(keyDown("b", keyCode: 11, mods: []), in: window))
        XCTAssertEqual(fix.store.sidebarVisible, !fix.sidebarBefore)
    }

    private enum PageFocus { case web, native }

    private func openPage(_ fix: Fixture, focus: PageFocus?) throws -> Session {
        let session = try XCTUnwrap(fix.store.activeSession)
        let page = HtmlOverlay(source: .file(path: "/tmp/agterm-runner-page.html", grantRoot: nil))
        XCTAssertNil(fix.store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil))
        switch focus {
        case .web:
            let webView = HtmlOverlayWebView(frame: NSRect(x: 0, y: 0, width: 200, height: 100),
                                             configuration: WKWebViewConfiguration())
            window.contentView?.addSubview(webView)
            XCTAssertTrue(window.makeFirstResponder(webView))
        case .native:
            let text = NativeTextView(theme: NativeTextTheme(HtmlOverlayRegistry.shared.theme(backgroundColor: nil), zoom: 1),
                                      gutter: false)
            text.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
            window.contentView?.addSubview(text)
            XCTAssertTrue(window.makeFirstResponder(text.body))
        case nil: break
        }
        return session
    }

    private var commandW: NSEvent { keyDown("w", keyCode: 13, mods: [.command]) }

    func testUnusedReturnFromWebKitCannotFollowFocus() throws {
        let monitor = try fixture().monitor
        monitor.stop() // intercept WebKit's resend below and drive handle with the test window
        let page = HtmlOverlayWebView()
        window.contentView = page
        window.makeKeyAndOrderFront(nil)
        page.loadHTMLString("<p>Return is unused</p>", baseURL: nil)
        wait { !page.isLoading }
        XCTAssertFalse(page.isLoading)
        XCTAssertTrue(window.makeFirstResponder(page))
        let press = keyDown("\r", keyCode: 36, mods: [])
        var returned: NSEvent?
        let observer = try XCTUnwrap(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.windowNumber == press.windowNumber, event.keyCode == press.keyCode else { return event }
            returned = event
            return nil
        })
        defer { NSEvent.removeMonitor(observer) }
        window.sendEvent(press)
        let field = NSTextField()
        page.addSubview(field)
        XCTAssertTrue(window.makeFirstResponder(field))
        wait { returned != nil }
        let event = try XCTUnwrap(returned)
        XCTAssertIdentical(event, press)
        XCTAssertTrue(monitor.handle(event, in: window))
        XCTAssertFalse(monitor.handle(keyDown("\r", keyCode: 36, mods: []), in: window))
        XCTAssertTrue(window.makeFirstResponder(page))
        XCTAssertFalse(monitor.handle(event, in: window))
        window.contentView = HtmlOverlayWebView()
        XCTAssertTrue(window.makeFirstResponder(window.contentView))
        XCTAssertTrue(monitor.handle(event, in: window))
    }

    // regression: a focused page swallowed ⌘W and chords, leaving a chromeless page with no way to close
    func testChordsReachTheCommandsOverAFocusedPage() throws {
        let fix = try fixture()
        for focus in [PageFocus.web, .native] {
            let session = try openPage(fix, focus: focus)
            let sidebar = fix.store.sidebarVisible

            XCTAssertTrue(fix.monitor.handle(leader, in: window), "\(focus)")
            XCTAssertTrue(fix.monitor.handle(sidebarTail, in: window), "\(focus)")
            XCTAssertEqual(fix.store.sidebarVisible, !sidebar, "\(focus)")
            XCTAssertTrue(fix.monitor.handle(commandW, in: window), "\(focus)")
            XCTAssertNil(session.htmlOverlay, "⌘W should close the page, \(focus)")
            XCTAssertTrue(fix.store.workspaces.flatMap(\.sessions).contains { $0 === session }, "the session stays")
            window.contentView?.subviews.forEach { $0.removeFromSuperview() }
        }
    }

    func testFocusedPageGetsFirstChanceAtMenuShortcuts() throws {
        let fix = try fixture()
        let selected = fix.store.selectedSessionID
        _ = try openPage(fix, focus: .web)
        XCTAssertFalse(fix.monitor.handle(keyDown("p", keyCode: 35, mods: .control), in: window))
        XCTAssertFalse(fix.monitor.handle(nextSession(), in: window))
        XCTAssertFalse(fix.monitor.handle(keyDown("d", keyCode: 2, mods: .command), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, selected)
    }

    func testFocusedPageKeepsDisabledOverridesOutOfTheResponderChain() throws {
        let fix = try fixture(keymap: "map f6 toggle_overlay\nmap f5 reload_page")
        let page = HtmlOverlayWebView(frame: .zero, configuration: WKWebViewConfiguration())
        window.contentView = page
        XCTAssertTrue(window.makeFirstResponder(page))
        XCTAssertFalse(Action.toggleOverlay.isEnabled(in: fix.actions.actionContext))
        XCTAssertTrue(fix.monitor.handle(keyDown("\u{f709}", keyCode: 97, mods: []), in: window))
        XCTAssertTrue(fix.monitor.handle(f5(), in: window))
        XCTAssertTrue(fix.monitor.handle(f5(type: .keyUp), in: window))
    }

    func testAuxiliaryWindowYieldsFreshKeysAndFinishesEarlierClaims() throws {
        let fix = try fixture(keymap: "map f5 toggle_sidebar")
        let other = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        XCTAssertFalse(fix.monitor.handle(f5(), in: other))
        XCTAssertFalse(fix.monitor.handle(keyDown("\t", keyCode: 48, mods: .control), in: other))
        XCTAssertEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        let panel = QuickTerminalPanel(onBecomeKey: {}, onResignKey: {})
        XCTAssertTrue(fix.monitor.handle(f5(), in: panel))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(fix.monitor.handle(f5(repeating: true), in: other))
        XCTAssertTrue(fix.monitor.handle(f5(type: .keyUp), in: other))
        XCTAssertFalse(fix.monitor.handle(f5(type: .keyUp), in: other))

        XCTAssertFalse(fix.monitor.handle(nextSession(), in: other))
        fix.monitor.recordMenuAction(.nextSession, event: nextSession())
        XCTAssertFalse(fix.monitor.handle(nextSession(repeating: true), in: other))
        XCTAssertTrue(fix.monitor.handle(keyDown("\u{f701}", keyCode: 125, mods: [], repeating: true), in: other))
        XCTAssertTrue(fix.monitor.handle(keyDown("", keyCode: 125, mods: [], type: .keyUp), in: other))
    }

    @MainActor
    private final class MenuTarget: NSObject {
        let context: MenuContext
        let action: Action
        var pasteCount = 0

        init(_ fix: Fixture, action: Action) {
            context = MenuContext(context: fix.actions.actionContext, settings: fix.settings, monitor: fix.monitor)
            self.action = action
        }

        @objc func performAction(_ sender: Any?) { context.dispatch(action) }
        @objc func paste(_ sender: Any?) { pasteCount += 1 }
    }

    private func current(_ event: NSEvent) throws -> NSEvent {
        NSApp.postEvent(event, atStart: true)
        return try XCTUnwrap(NSApp.nextEvent(matching: [.keyDown, .keyUp], until: Date(timeIntervalSinceNow: 0.2),
                                             inMode: .default, dequeue: true))
    }

    func testMenuNewSessionRunsOnceButNativePasteRepeats() throws {
        let fix = try fixture(keymap: "map f5 new_session")
        let editor = NSTextView()
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        let target = MenuTarget(fix, action: .newSession)
        let menu = NSMenu()
        menu.addItem(withTitle: "New Session", action: #selector(MenuTarget.performAction(_:)), keyEquivalent: "\u{f708}").target = target
        menu.addItem(withTitle: "Paste", action: #selector(MenuTarget.paste(_:)), keyEquivalent: "v").target = target
        let monitor = fix.monitor
        let press = try current(f5())
        let count = fix.store.navigableSessions.count
        XCTAssertFalse(monitor.handle(press, in: window))
        menu.performActionForItem(at: 0)
        window.makeFirstResponder(nil)
        let held = f5(repeating: true)
        for _ in 0..<3 where !monitor.handle(held, in: window) {
            menu.performActionForItem(at: 0)
        }
        XCTAssertEqual(fix.store.navigableSessions.count, count + 1)
        XCTAssertTrue(monitor.handle(f5(type: .keyUp), in: window))
        XCTAssertFalse(monitor.handle(f5(type: .keyUp), in: window))

        for repeating in [false, true] {
            let paste = try current(keyDown("v", keyCode: 9, mods: .command, repeating: repeating))
            if !monitor.handle(paste, in: window) { menu.performActionForItem(at: 1) }
        }
        XCTAssertEqual(target.pasteCount, 2)
        XCTAssertFalse(monitor.handle(try current(keyDown("v", keyCode: 9, mods: [], type: .keyUp)), in: window))
    }

    func testMenuForwardOwnsRepeatsAndReleaseAfterHistoryRunsOut() throws {
        let fix = try fixture()
        let store = fix.store
        let first = try XCTUnwrap(store.selectedSessionID)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let second = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        fix.actions.selectSessionBack()
        XCTAssertEqual(store.selectedSessionID, first)
        let editor = NSTextView()
        editor.isFieldEditor = true
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        let target = MenuTarget(fix, action: .sessionForward)
        let menu = NSMenu()
        menu.addItem(withTitle: "Forward", action: #selector(MenuTarget.performAction(_:)), keyEquivalent: "]").target = target
        let press = try current(keyDown("]", keyCode: 30, mods: .command))
        XCTAssertFalse(fix.monitor.handle(press, in: window))
        menu.performActionForItem(at: 0)
        XCTAssertEqual(store.selectedSessionID, second.id)
        XCTAssertFalse(store.canNavigateHistory(.forward))
        window.makeFirstResponder(nil)
        XCTAssertTrue(fix.monitor.handle(keyDown("]", keyCode: 30, mods: .command, repeating: true), in: window))
        XCTAssertEqual(store.selectedSessionID, second.id)
        XCTAssertTrue(fix.monitor.handle(try current(keyDown("]", keyCode: 30, mods: [], type: .keyUp)), in: window))
        XCTAssertFalse(fix.monitor.handle(keyDown("]", keyCode: 30, mods: [], type: .keyUp), in: window))
    }

    func testMenuStepContinuesInTerminalAndIgnoresUnrelatedMenuEvents() throws {
        let fix = try fixture()
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        for _ in 0..<2 { _ = fix.store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let ids = fix.store.navigableSessions.map(\.id)
        fix.store.selectSession(ids[0])
        let target = MenuTarget(fix, action: .nextSession)
        target.context.dispatch(.nextSession, event: nextSession())
        XCTAssertEqual(fix.store.selectedSessionID, ids[1])
        fix.monitor.recordMenuAction(.newSession, event: nil)
        fix.monitor.recordMenuAction(.newSession, event: nextSession(repeating: true))
        XCTAssertTrue(fix.monitor.handle(nextSession(repeating: true), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[2])
    }

    func testSecondaryNavigationRepeatsInTerminalAndOnPageButStaysOutOfEditors() throws {
        let fix = try fixture(keymap: "map cmd+opt+down|ctrl+j next_session")
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        for _ in 0..<2 { _ = fix.store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let ids = fix.store.navigableSessions.map(\.id)
        fix.store.selectSession(ids[0])
        let press = keyDown("j", keyCode: 38, mods: .control)
        try XCTSkipUnless(press.menuChord?.key == "j")
        XCTAssertTrue(fix.monitor.handle(press, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[1])
        let held = keyDown("j", keyCode: 38, mods: .control, repeating: true)
        XCTAssertTrue(fix.monitor.handle(held, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[2])
        _ = try openPage(fix, focus: .web)
        XCTAssertTrue(fix.monitor.handle(held, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[0])

        let editor = NSTextView()
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertTrue(fix.monitor.handle(held, in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[0])
        let other = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        XCTAssertTrue(fix.monitor.handle(held, in: other))
        XCTAssertEqual(fix.store.selectedSessionID, ids[0])
        XCTAssertTrue(fix.monitor.handle(keyDown("j", keyCode: 38, mods: [], type: .keyUp), in: other))
        XCTAssertFalse(fix.monitor.handle(held, in: window))
    }

    private func f5(type: NSEvent.EventType = .keyDown, repeating: Bool = false, at time: TimeInterval = 0) -> NSEvent {
        keyDown("\u{f708}", keyCode: 96, mods: [], type: type, repeating: repeating, at: time)
    }

    func testMonitorClaimsAnAlternativeOverAPageThroughRelease() throws {
        let fix = try fixture(keymap: "map f6|f5 toggle_sidebar")
        _ = try openPage(fix, focus: .web)
        XCTAssertTrue(fix.monitor.handle(f5(), in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        window.makeFirstResponder(nil)
        XCTAssertTrue(fix.monitor.handle(f5(repeating: true), in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(fix.monitor.handle(f5(type: .keyUp), in: nil))
        XCTAssertFalse(fix.monitor.handle(f5(repeating: true), in: window))
    }

    func testPrimaryFunctionKeyRepeatsOnPagesAndYieldsToEditors() throws {
        let fix = try fixture(keymap: "map f5 next_session")
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        for _ in 0..<2 { _ = fix.store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let ids = fix.store.navigableSessions.map(\.id)
        fix.store.selectSession(ids[0])
        XCTAssertTrue(fix.monitor.handle(f5(), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[1])
        XCTAssertTrue(fix.monitor.handle(f5(repeating: true), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[2])
        _ = try openPage(fix, focus: .web)
        XCTAssertTrue(fix.monitor.handle(f5(repeating: true), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[0])
        let editor = NSTextView()
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(fix.monitor.handle(f5(repeating: true), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[0])
        XCTAssertTrue(fix.monitor.handle(f5(type: .keyUp), in: window))
    }

    func testHeldFunctionKeyStaysConsumedAfterSessionHistoryRunsOut() throws {
        let fix = try fixture(keymap: "map f5 session_back")
        let first = try XCTUnwrap(fix.store.selectedSessionID)
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        _ = fix.store.addSession(toWorkspace: workspace, cwd: "/tmp")
        XCTAssertTrue(fix.store.canNavigateHistory(.back))
        XCTAssertTrue(fix.monitor.handle(f5(), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, first)
        XCTAssertFalse(fix.store.canNavigateHistory(.back))
        XCTAssertTrue(fix.monitor.handle(f5(repeating: true), in: window))
        XCTAssertTrue(fix.monitor.handle(f5(type: .keyUp), in: window))
    }

    private func nextSession(repeating: Bool = false) -> NSEvent {
        keyDown("\u{f701}", keyCode: 125, mods: [.command, .option], repeating: repeating)
    }

    func testVisibleSessionShortcutsLeaveAFocusedWebPageWithoutClosingIt() throws {
        let fix = try fixture(keymap: "map cmd+shift+up previous_visible_session\nmap cmd+shift+down next_visible_session")
        let store = fix.store
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        for _ in 0..<2 { _ = store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        store.noteSidebarExpansion([workspace])
        let ids = store.navigableSessions.map(\.id)
        store.selectSession(ids[1])
        let session = try openPage(fix, focus: .web)
        let page = try XCTUnwrap(session.htmlOverlay?.id)
        let web = try XCTUnwrap(window.firstResponder)
        for (key, code, target) in [("\u{f700}", UInt16(126), ids[0]), ("\u{f701}", UInt16(125), ids[2])] {
            store.selectSession(session.id)
            XCTAssertTrue(window.makeFirstResponder(web))
            XCTAssertTrue(fix.monitor.handle(keyDown(key, keyCode: code, mods: [.command, .shift]), in: window))
            XCTAssertEqual(store.selectedSessionID, target)
            XCTAssertEqual(session.htmlOverlay?.id, page)
            XCTAssertTrue(fix.monitor.handle(keyDown(key, keyCode: code, mods: [], type: .keyUp), in: window))
        }
    }

    func testHeldNavigationYieldsToPagesAndEditorsAndKeepsRelease() throws {
        let fix = try fixture()
        let store = fix.store
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        for _ in 0..<5 { _ = store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let ids = store.navigableSessions.map(\.id)
        store.selectSession(ids[0])
        XCTAssertTrue(fix.monitor.handle(nextSession(), in: window))
        XCTAssertEqual(store.selectedSessionID, ids[1])
        for focus in [PageFocus.web, .native] {
            let session = try openPage(fix, focus: focus)
            XCTAssertFalse(fix.monitor.handle(nextSession(repeating: true), in: window))
            XCTAssertEqual(store.selectedSessionID, ids[1])
            XCTAssertTrue(store.closeHtmlOverlay(try XCTUnwrap(session.htmlOverlay?.id)))
            window.contentView?.subviews.forEach { $0.removeFromSuperview() }
        }
        let editor = NSTextView()
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(fix.monitor.handle(nextSession(repeating: true), in: window))
        XCTAssertEqual(store.selectedSessionID, ids[1])
        window.makeFirstResponder(nil)
        XCTAssertTrue(fix.monitor.handle(nextSession(repeating: true), in: window))
        XCTAssertEqual(store.selectedSessionID, ids[2])
        XCTAssertTrue(fix.monitor.handle(keyDown("", keyCode: 125, mods: [], type: .keyUp), in: window))
    }

    func testAHeldShortcutWrittenInTheKeymapStepsAcrossPagesEvenWhenItRepeatsTheDefault() throws {
        let fix = try fixture(keymap: "map cmd+opt+down next_session")
        let store = fix.store
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        for _ in 0..<3 { _ = store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let ids = store.navigableSessions.map(\.id)
        store.selectSession(ids[0])
        XCTAssertTrue(fix.monitor.handle(nextSession(), in: window))
        for (index, focus) in [PageFocus.web, .native].enumerated() {
            _ = try openPage(fix, focus: focus)
            XCTAssertTrue(fix.monitor.handle(nextSession(repeating: true), in: window))
            XCTAssertEqual(store.selectedSessionID, ids[index + 2])
        }
        XCTAssertTrue(fix.monitor.handle(keyDown("", keyCode: 125, mods: [], type: .keyUp), in: window))
    }

    @MainActor
    private final class AskedPage {
        let view = HtmlOverlayWebView()
        var answers: [@MainActor (Bool) -> Void] = []

        init(in window: NSWindow, monitor: KeyboardMonitor) {
            view.pageKeysFirst = true
            view.takesCtrlTab = { true }
            view.onKey = { [unowned self] event in
                var pending: NSEvent? = event
                self.answers.append { [weak window, weak monitor] kept in
                    guard let press = pending else { return }
                    pending = nil
                    if !kept { XCTAssertTrue(monitor?.handle(press, in: window) == true) }
                }
                return true
            }
            window.contentView = view
            window.makeFirstResponder(view)
        }
    }

    func testWebKitReturnsOnlyUnusedMappedShortcutsToTheMonitor() throws {
        let fix = try fixture(keymap: "map f5 toggle_sidebar")
        fix.monitor.stop()
        let observer = try XCTUnwrap(NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [window] event in
            guard event.windowNumber == window?.windowNumber else { return event }
            XCTAssertTrue(fix.monitor.handle(event, in: window))
            return nil
        })
        defer { NSEvent.removeMonitor(observer) }
        let page = HtmlOverlayWebView()
        page.pageKeysFirst = true
        page.takesCtrlTab = { true }
        window.contentView = page
        window.makeKeyAndOrderFront(nil)
        page.loadHTMLString("""
            <script>
            let count = 0;
            addEventListener('keydown', e => {
                if (++count === 1) e.preventDefault();
                document.title = String(count);
            });
            </script>
            """, baseURL: nil)
        wait { !page.isLoading }
        XCTAssertTrue(window.makeFirstResponder(page))
        XCTAssertTrue(fix.monitor.handle(f5(), in: window))
        wait { page.title == "1" }
        XCTAssertEqual(page.title, "1")
        XCTAssertEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(fix.monitor.handle(f5(), in: window))
        wait { fix.store.sidebarVisible != fix.sidebarBefore }
        XCTAssertEqual(page.title, "2")
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
    }

    func testAKeysFirstPageCanKeepAMappedPressOrRepeat() throws {
        let fix = try fixture(keymap: "map f5 next_session\nmap f6 toggle_sidebar")
        let store = fix.store, monitor = fix.monitor
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        for _ in 0..<2 { _ = store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let ids = store.navigableSessions.map(\.id)
        store.selectSession(ids[0])
        let page = AskedPage(in: window, monitor: fix.monitor)

        // Drain the autoreleased NSEvent as AppKit does between physical presses.
        autoreleasepool {
            XCTAssertTrue(monitor.handle(f5(), in: window))
            page.answers[0](true)
        }
        XCTAssertEqual(store.selectedSessionID, ids[0])
        XCTAssertTrue(monitor.handle(f5(repeating: true), in: window))
        XCTAssertTrue(monitor.handle(f5(repeating: true), in: window))
        guard page.answers.count == 2 else { return XCTFail("expected one pending repeat") }
        page.answers[1](false)
        page.answers[1](false)
        XCTAssertEqual(store.selectedSessionID, ids[1])
        XCTAssertTrue(monitor.handle(f5(repeating: true), in: window))
        XCTAssertFalse(monitor.handle(f5(type: .keyUp), in: window))
        page.answers[2](false)
        XCTAssertEqual(store.selectedSessionID, ids[1])

        XCTAssertTrue(monitor.handle(keyDown("\u{f709}", keyCode: 97, mods: []), in: window))
        page.answers[3](false)
        XCTAssertNotEqual(store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(monitor.handle(keyDown("\u{f709}", keyCode: 97, mods: [], repeating: true), in: window))
        page.answers[4](false)
        XCTAssertNotEqual(store.sidebarVisible, fix.sidebarBefore)
    }

    private func nextVisible(at time: TimeInterval) -> NSEvent {
        keyDown("\u{f701}", keyCode: 125, mods: [.command, .shift], at: time)
    }

    /// A `--page-keys-first` page open in the first of four sessions, asked for keys only while it is in sight there.
    private func steppingPage(_ fix: Fixture) throws -> (page: AskedPage, ids: [UUID]) {
        let store = fix.store
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        for _ in 0..<3 { _ = store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        store.noteSidebarExpansion([workspace])
        let ids = store.navigableSessions.map(\.id)
        store.selectSession(ids[0])
        let overlay = HtmlOverlay(source: .file(path: "/tmp/agterm-runner-page.html", grantRoot: nil), javascript: true, pageKeysFirst: true)
        XCTAssertNil(store.openHtmlOverlay(ids[0], pane: nil, overlay: overlay, sizePercent: nil))
        store.setHtmlLoadState(overlay.id, state: .loaded, error: nil)
        XCTAssertTrue(store.takesCtrlTab(overlay.id))
        let page = AskedPage(in: window, monitor: fix.monitor)
        page.view.takesCtrlTab = { store.takesCtrlTab(overlay.id) }
        return (page, ids)
    }

    private static let steppingKeymap = "map cmd+shift+down next_visible_session\nmap f5 toggle_sidebar\nmap f6 toggle_split"

    // regression: the first answer took its page out of sight, and the second quick press was lost.
    func testQuickPressesOfOneSessionStepAllCountAndNoOtherWaitingShortcutFollows() throws {
        let fix = try fixture(keymap: Self.steppingKeymap)
        let store = fix.store, monitor = fix.monitor
        let (page, ids) = try steppingPage(fix)
        let split = keyDown("\u{f709}", keyCode: 97, mods: [], at: 3)
        for press in [nextVisible(at: 1), keyDown("\u{f708}", keyCode: 96, mods: [], at: 2), split, nextVisible(at: 4)] {
            XCTAssertTrue(monitor.handle(press, in: window))
        }
        XCTAssertEqual(page.answers.count, 4)
        page.answers[0](false)
        XCTAssertEqual(store.selectedSessionID, ids[1])
        page.answers[1](false)
        page.answers[2](false)
        page.answers[3](false)
        XCTAssertEqual(store.selectedSessionID, ids[2])
        XCTAssertEqual(store.sidebarVisible, fix.sidebarBefore)
        XCTAssertFalse(store.navigableSessions.contains { $0.hasSplit })
    }

    func testAWaitingStepStopsWhenAnotherSessionIsPickedOrAnythingIsClicked() throws {
        let fix = try fixture(keymap: Self.steppingKeymap)
        let store = fix.store, monitor = fix.monitor
        let (page, ids) = try steppingPage(fix)
        for round in 0..<2 {
            store.selectSession(ids[0])
            XCTAssertTrue(window.makeFirstResponder(page.view))
            let first = page.answers.count, time = TimeInterval(round * 10)
            XCTAssertTrue(monitor.handle(nextVisible(at: time + 1), in: window))
            XCTAssertTrue(monitor.handle(nextVisible(at: time + 2), in: window))
            page.answers[first](false)
            XCTAssertEqual(store.selectedSessionID, ids[1])
            if round == 0 { store.selectSession(ids[3]) } else { monitor.clicked(try click(at: NSPoint(x: 10, y: 10))) }
            page.answers[first + 1](false)
            XCTAssertEqual(store.selectedSessionID, round == 0 ? ids[3] : ids[1])
        }
    }

    private func click(at point: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    }

    func testLeavingThePageCancelsItsWaitingShortcutsEvenWhenTheFocusComesBack() throws {
        let fix = try fixture(keymap: "map f5 toggle_sidebar")
        let store = fix.store, monitor = fix.monitor
        let page = AskedPage(in: window, monitor: fix.monitor)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = content
        page.view.frame = NSRect(x: 0, y: 0, width: 200, height: 300)
        content.addSubview(page.view)
        XCTAssertTrue(window.makeFirstResponder(page.view))

        XCTAssertTrue(monitor.handle(f5(), in: window))
        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertTrue(window.makeFirstResponder(page.view))
        page.answers[0](false)
        XCTAssertEqual(store.sidebarVisible, fix.sidebarBefore)

        XCTAssertTrue(monitor.handle(f5(), in: window))
        monitor.clicked(try click(at: NSPoint(x: 300, y: 100)))
        page.answers[1](false)
        XCTAssertEqual(store.sidebarVisible, fix.sidebarBefore)

        XCTAssertTrue(monitor.handle(f5(), in: window))
        monitor.clicked(try click(at: NSPoint(x: 100, y: 100)))
        page.answers[2](false)
        XCTAssertNotEqual(store.sidebarVisible, fix.sidebarBefore)
    }

    // regression: WebKit sends a key its page left unused back through NSApp, which cancelled the shortcut after it.
    func testAnotherKeyCancelsOnlyTheShortcutsPressedBeforeIt() throws {
        let fix = try fixture(keymap: "map f5 next_session")
        let store = fix.store, monitor = fix.monitor
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        for _ in 0..<3 { _ = store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let ids = store.navigableSessions.map(\.id)
        store.selectSession(ids[0])
        let page = AskedPage(in: window, monitor: fix.monitor)
        // the second one shares the shortcut's physical key
        for (index, unused) in [keyDown("a", keyCode: 0, mods: [], at: 1), keyDown("\u{f708}", keyCode: 96, mods: .shift, at: 11)].enumerated() {
            let time = TimeInterval(index * 10)
            XCTAssertFalse(monitor.handle(unused, in: window))
            XCTAssertTrue(monitor.handle(f5(at: time + 2), in: window))
            XCTAssertFalse(monitor.handle(unused, in: window))
            page.answers[index](false)
            XCTAssertEqual(store.selectedSessionID, ids[index + 1])
        }
        XCTAssertTrue(monitor.handle(f5(repeating: true, at: 13), in: window))
        page.answers[2](false)
        XCTAssertEqual(store.selectedSessionID, ids[3])

        XCTAssertTrue(monitor.handle(f5(at: 20), in: window))
        XCTAssertFalse(monitor.handle(keyDown("a", keyCode: 0, mods: [], at: 21), in: window))
        page.answers[3](false)
        XCTAssertEqual(store.selectedSessionID, ids[3])
    }

    // regression: the page under the pointer got the repeats of a mapped key the terminal had been sent.
    func testRepeatsOfAKeyAgtermNeverClaimedStayOffAPageAndRunNothing() throws {
        let fix = try fixture(keymap: "map f5 next_session")
        let store = fix.store, monitor = fix.monitor
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        _ = store.addSession(toWorkspace: workspace, cwd: "/tmp")
        let editor = NSTextView()
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(monitor.handle(f5(), in: window))
        let selected = store.selectedSessionID

        window.contentView = NSView()
        _ = try openPage(fix, focus: .native)
        XCTAssertTrue(monitor.handle(f5(repeating: true), in: window))
        let page = AskedPage(in: window, monitor: fix.monitor)
        XCTAssertTrue(monitor.handle(f5(repeating: true), in: window))
        XCTAssertEqual(page.answers.count, 1)
        page.answers.first?(false)
        XCTAssertEqual(store.selectedSessionID, selected)
        XCTAssertFalse(monitor.handle(f5(type: .keyUp), in: window))
    }

    func testAStalledPageTakesAFewPressesAndNeverBlocksAnotherPage() throws {
        let fix = try fixture(keymap: "map f5 toggle_sidebar")
        let monitor = fix.monitor
        let stalled = AskedPage(in: window, monitor: fix.monitor)
        for _ in 0..<KeyboardMonitor.maxOffers {
            XCTAssertTrue(monitor.handle(f5(), in: window))
            XCTAssertFalse(monitor.handle(f5(type: .keyUp), in: window))
        }
        XCTAssertTrue(monitor.handle(f5(), in: window))
        XCTAssertTrue(monitor.handle(f5(type: .keyUp), in: window))
        XCTAssertEqual(stalled.answers.count, KeyboardMonitor.maxOffers)

        let other = AskedPage(in: window, monitor: fix.monitor)
        XCTAssertTrue(monitor.handle(f5(), in: window))
        XCTAssertEqual(other.answers.count, 1)
        for answer in stalled.answers {
            answer(false)
            XCTAssertEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        }
        other.answers[0](false)
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
    }

    func testEditorCancelsLeadersAndStopsHeldTailThroughRelease() throws {
        let fix = try fixture(keymap: "map f5|f6|ctrl+a>s --repeat toggle_sidebar")
        let editor = NSTextView()
        window.contentView = editor
        let monitor = fix.monitor
        XCTAssertTrue(monitor.handle(leader, in: window))
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(monitor.handle(keyDown("\u{1b}", keyCode: 53, mods: []), in: window))
        XCTAssertFalse(monitor.handle(leader, in: window))
        XCTAssertFalse(monitor.handle(f5(), in: window))
        XCTAssertFalse(monitor.handle(keyDown("\u{f709}", keyCode: 97, mods: []), in: window))
        window.makeFirstResponder(nil)
        XCTAssertFalse(monitor.handle(sidebarTail, in: window))
        XCTAssertTrue(monitor.handle(leader, in: window))
        XCTAssertTrue(monitor.handle(sidebarTail, in: window))
        XCTAssertTrue(window.makeFirstResponder(editor))
        let repeatTail = keyDown("s", keyCode: 1, mods: [], repeating: true)
        XCTAssertTrue(monitor.handle(repeatTail, in: window))
        window.makeFirstResponder(nil)
        XCTAssertTrue(monitor.handle(repeatTail, in: window))
        XCTAssertTrue(monitor.handle(keyDown("s", keyCode: 1, mods: [], type: .keyUp), in: window))
        XCTAssertFalse(monitor.handle(sidebarTail, in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
    }

    func testHeldNextSessionContinuesWhenAnAskTakesFocus() throws {
        let fix = try fixture()
        let store = fix.store
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        for _ in 0..<4 { _ = store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let ids = store.navigableSessions.map(\.id)
        store.selectSession(ids[0])
        XCTAssertTrue(fix.monitor.handle(nextSession(), in: window))
        XCTAssertEqual(store.selectedSessionID, ids[1])

        let ask = AskKeyCatcher.KeyCatcherView(frame: .zero)
        window.contentView?.addSubview(ask)
        XCTAssertTrue(window.makeFirstResponder(ask))
        XCTAssertTrue(fix.monitor.handle(nextSession(repeating: true), in: window))
        XCTAssertEqual(store.selectedSessionID, ids[2])
        window.makeFirstResponder(nil)
        XCTAssertTrue(fix.monitor.handle(nextSession(repeating: true), in: window))
        XCTAssertEqual(store.selectedSessionID, ids[3])
        let up = keyDown("\u{f701}", keyCode: 125, mods: [], type: .keyUp)
        XCTAssertTrue(fix.monitor.handle(up, in: window))
        XCTAssertFalse(fix.monitor.handle(nextSession(repeating: true), in: window))
    }

    func testFontIncreaseAcceptsKeypadPlusAndShiftedPlusButLeavesExplicitBindingsAlone() throws {
        let fix = try fixture()
        let keypad = keyDown("+", keyCode: 69, mods: [.command, .numericPad])
        let shifted = keyDown("+", keyCode: 24, mods: [.command, .shift])
        XCTAssertTrue(fix.monitor.handle(keypad, in: window))
        let keypadEquals = keyDown("=", keyCode: 81, mods: [.command, .shift, .numericPad])
        XCTAssertFalse(fix.monitor.handle(keypadEquals, in: window))
        try XCTSkipUnless(shifted.menuChord?.key == "=", "key 24 is not = on this keyboard layout")
        XCTAssertTrue(fix.monitor.handle(shifted, in: window))
        XCTAssertFalse(fix.monitor.handle(keyDown("=", keyCode: 24, mods: .command), in: window))

        // The plain layout can produce "+" where the Command layout has a different base key.
        let otherKey = keyDown("+", keyCode: 7, mods: [.command, .shift])
        XCTAssertFalse(fix.monitor.handle(otherKey, in: window))

        try write(keymap: "map cmd+shift+= toggle_sidebar")
        fix.settings.reloadKeymap()
        XCTAssertTrue(fix.monitor.handle(shifted, in: window))
        XCTAssertNotEqual(fix.store.sidebarVisible, fix.sidebarBefore)
        XCTAssertTrue(fix.monitor.handle(keypad, in: window))

        let editor = NSTextView()
        window.contentView = editor
        XCTAssertTrue(window.makeFirstResponder(editor))
        XCTAssertFalse(fix.monitor.handle(shifted, in: window))
        let repeated = keyDown("+", keyCode: 24, mods: [.command, .shift], repeating: true)
        XCTAssertFalse(fix.monitor.handle(repeated, in: window))
    }

    func testReloadDuringHoldDoesNotRedirectRepeatsToTheNewBinding() throws {
        let fix = try fixture()
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        for _ in 0..<3 { _ = fix.store.addSession(toWorkspace: workspace, cwd: "/tmp") }
        let ids = fix.store.navigableSessions.map(\.id)
        fix.store.selectSession(ids[0])
        XCTAssertTrue(fix.monitor.handle(nextSession(), in: window))
        try write(keymap: "map cmd+opt+up next_session\nmap cmd+opt+down previous_session")
        fix.settings.reloadKeymap()
        XCTAssertTrue(fix.monitor.handle(nextSession(repeating: true), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[1])
        XCTAssertTrue(fix.monitor.handle(nextSession(), in: window))
        XCTAssertEqual(fix.store.selectedSessionID, ids[0])
    }

    // keymap.md requires the reload path, not only a seeded file: the matcher rebuilds on
    // `.agtermKeymapChanged`, so a built-in alternative added by an edit must start firing without a restart.
    func testKeymapReloadRebindsTheBuiltinAlternatives() throws {
        let fix = try fixture(keymap: "map cmd+shift+l toggle_split\n")
        XCTAssertFalse(fix.monitor.handle(leader, in: window), "nothing is bound to ctrl+a yet")

        try write(keymap: Self.sidebarKeymap)
        fix.settings.reloadKeymap()
        // the rebuild rides a main-queue notification block, so run the loop in slices until it lands.
        let deadline = Date().addingTimeInterval(5)
        var armed = false
        while !armed, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            armed = fix.monitor.handle(leader, in: window)
        }
        XCTAssertTrue(armed, "the reloaded keymap should arm ctrl+a")

        XCTAssertTrue(fix.monitor.handle(sidebarTail, in: window))
        XCTAssertEqual(fix.store.sidebarVisible, !fix.sidebarBefore)
    }

    /// Records what the runner would put on screen for a failed command.
    private final class HudRecorder: @unchecked Sendable {
        struct Post {
            let session: String
            let spec: HudSpec
            let pane: OverlayPane?
            var message: String { spec.message }
            var detail: String? { spec.detail }
        }

        var posts: [Post] = []
        var refuse = false

        var hud: FailureHud {
            FailureHud(open: { [self] session, spec, pane in
                posts.append(Post(session: session, spec: spec, pane: pane))
                return refuse ? "refused by test" : nil
            })
        }
    }

    /// A runner wired to `recorder`, plus a session for its commands to fire in.
    private func failureFixture(_ recorder: HudRecorder, useControlServer: Bool = false) throws -> (runner: ActionRunner, session: Session) {
        try write(keymap: ActionRunnerTests.sidebarKeymap)
        let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        settings.setConfigDirectory(configDir.path)
        let actions = AppActions(library: library)
        actions.settingsModel = settings
        var hud = recorder.hud
        if useControlServer {
            let server = ControlServer(library: library, actions: actions, settingsModel: settings,
                                       identity: AppIdentity(version: "9.9.9"),
                                       socketPath: "/tmp/agterm-failure-\(UUID().uuidString.prefix(8)).sock")
            failureServers.append(server)
            hud = FailureHud(open: { sessionID, spec, pane in
                _ = recorder.hud.open(sessionID, spec, pane)
                let response = server.openCommandFailureHud(sessionID, spec: spec, pane: pane)
                return response.ok ? nil : response.error ?? "refused without a reason"
            })
        }
        let runner = ActionRunner(library: library, actions: actions,
                                         usage: CustomCommandUsageStore(directory: stateDir),
                                         socketProvider: { "" }, failureHud: hud)
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        store.selectSession(session.id)
        return (runner, session)
    }

    /// Spins the run loop until `body` is true or the deadline passes, since the spawn, its exit and the
    /// stderr drain all land asynchronously.
    private func wait(upTo seconds: TimeInterval = 5, until body: () -> Bool) {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline, !body() {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
    }

    private func openerRule(_ shell: String, errorHud: Bool = false) -> FileOpener {
        FileOpener(selectors: [.extension("md")],
                   command: CustomCommand(name: "*.md", command: shell, shortcut: "", errorHud: errorHud), line: 1)
    }

    private func openerEvents() -> [ControlEvent] {
        guard let run = library.readEvents(ControlEventReadOptions(cursor: nil, kinds: nil, limit: 1)).result?.events?.run else { return [] }
        let read = ControlEventReadOptions(cursor: ControlEventCursor(run: run, after: 0), kinds: [.openerRun], limit: 1000)
        return library.readEvents(read).result?.events?.items ?? []
    }

    func testAnOpenRuleRunsItsTextVerbatimFromHomeWithTheClickedPaneInItsEnvironment() throws {
        let fix = try failureFixture(HudRecorder())
        let primary = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        let split = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        primary.session = fix.session
        split.session = fix.session
        fix.session.createSplitTerminal()
        fix.session.surface = primary
        fix.session.splitSurface = split
        let out = stateDir.appendingPathComponent("opener-\(UUID().uuidString).txt")
        let rule = openerRule(#"printf '%s|%s|%s|%s|{AGT_SESSION_NAME}' "$AGT_PATH:$AGT_LINE" "$AGT_PANE" "$AGT_SESSION_ID" "$PWD" > "# + out.path)

        XCTAssertNil(fix.runner.runOpener(rule, location: .init(path: "/tmp/a b.md", line: 12), surface: split))
        wait { FileManager.default.fileExists(atPath: out.path) && ((try? String(contentsOf: out, encoding: .utf8)) ?? "").hasSuffix("}") }

        let written = try String(contentsOf: out, encoding: .utf8)
        XCTAssertEqual(written, "/tmp/a b.md:12|right|\(fix.session.id.uuidString)|\(NSHomeDirectory())|{AGT_SESSION_NAME}")
        let event = try XCTUnwrap(openerEvents().last)
        XCTAssertEqual(event.session, fix.session.id.uuidString)
        XCTAssertEqual(event.payload.path, "/tmp/a b.md")
        XCTAssertEqual(event.payload.selector, "*.md")
        XCTAssertEqual(event.payload.pane, "right")
        XCTAssertNil(event.payload.host)
    }

    // a closed split's view keeps its weak session pointer, which once launched it with the primary's context
    func testAClickFromAClosedSplitStillRetainedRunsNothing() throws {
        let fix = try failureFixture(HudRecorder())
        let primary = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        let closed = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), command: "/bin/cat")
        primary.session = fix.session
        closed.session = fix.session
        fix.session.surface = primary
        let out = stateDir.appendingPathComponent("opener-closed-\(UUID().uuidString).txt")

        XCTAssertEqual(fix.runner.runOpener(openerRule(": > " + out.path), location: .init(path: "/tmp/a.md"), surface: closed),
                       "the clicked pane is gone")
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))

        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
        XCTAssertTrue(openerEvents().isEmpty)
    }

    func testADescendantKeepsWritingToStderrAfterTheCommandExits() throws {
        let recorder = HudRecorder()
        let fix = try failureFixture(recorder)
        let marker = stateDir.appendingPathComponent("late-\(UUID().uuidString).ok")
        // the subshell outlives its parent holding the same stderr. Its marker is written only if that late
        // write SUCCEEDED: a capture a background process can be killed by fails this test, not passes it.
        fix.runner.run(CustomCommand(name: "orphan",
                                     command: "( sleep 0.6; echo late >&2 && : > \(marker.path) ) & "
                                         + "echo boom >&2; exit 5",
                                     shortcut: "ctrl+a>p", errorHud: true))

        wait { !recorder.posts.isEmpty }
        XCTAssertEqual(recorder.posts.first?.message, "orphan: exit 5")
        XCTAssertEqual(recorder.posts.first?.detail, "boom", "the report belongs to the command, not its child")

        wait { FileManager.default.fileExists(atPath: marker.path) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path),
                      "the descendant's write must reach a live pipe, not a closed one")
        XCTAssertEqual(recorder.posts.count, 1, "a late write reports nothing of its own")
    }

    func testStderrPastThePipeBufferDoesNotWedgeTheCommandAndKeepsItsLastLine() throws {
        let recorder = HudRecorder()
        let fix = try failureFixture(recorder)
        // 512 KiB is well past the 64 KiB pipe buffer: a capture that only read at exit would deadlock here.
        fix.runner.run(CustomCommand(name: "flood",
                                     command: "for i in $(seq 1 8192); do "
                                         + "printf 'xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\\n' >&2; "
                                         + "done; echo 'final line' >&2; exit 1",
                                     shortcut: "ctrl+a>p", errorHud: true))

        wait(upTo: 20) { !recorder.posts.isEmpty }

        XCTAssertEqual(recorder.posts.first?.detail, "final line")
    }

    /// Runs `command` from `surface` and returns what it wrote, or nil if it never wrote anything. The spawn
    /// is a detached `/bin/sh`, so the file is the only channel back.
    private func fired(_ runner: ActionRunner, from surface: GhosttySurfaceView,
                       writing body: String) throws -> String? {
        let probe = stateDir.appendingPathComponent("probe-\(UUID().uuidString).txt")
        runner.runFromKeybind(CustomCommand(name: "probe", command: "printf '%s' \(body) > \(probe.path)",
                                            shortcut: "ctrl+a>p"),
                              focusedSurface: surface)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            // sh truncates the redirect target before printf writes; poll past that zero-byte window.
            if let written = try? String(contentsOf: probe, encoding: .utf8), !written.isEmpty { return written }
        }
        return nil
    }

    // #434: an overlay view is sessionless, so a chord fired inside one took the palette path's FOCUSED pane.
    func testAChordFiredInsideAPaneOverlayNamesThePaneThatOverlayCovers() throws {
        let fix = try fixture()
        let owner = try XCTUnwrap(fix.store.currentWorkspaceID)
        let session = try XCTUnwrap(fix.store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        session.createSplitTerminal()
        session.splitSurface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        session.hasSplit = true
        session.isSplit = true
        session.splitFocused = true
        XCTAssertEqual(session.focusedPane, .right, "focus sits in the split, which is what makes this a trap")
        XCTAssertNil(fix.store.openPaneOverlay(session.id, pane: .left, command: "true"))
        let overlay = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        session.setPaneOverlaySurface(overlay, pane: .left)
        XCTAssertNil(overlay.session, "an overlay view is sessionless; that is what routed it to the palette path")

        let written = try fired(fix.runner, from: overlay, writing: "\"$AGT_PANE $AGT_SESSION_ID\"")

        XCTAssertEqual(written, "left \(session.id.uuidString)",
                       "the chord must name the covered pane and stay on the overlay's own session")
    }

    private func tokenedSplitSession(_ fix: Fixture) throws -> (session: Session, main: GhosttySurfaceView, split: GhosttySurfaceView) {
        let owner = try XCTUnwrap(fix.store.currentWorkspaceID)
        let session = try XCTUnwrap(fix.store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        let main = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), env: ["AGTERM_PANE_ID": "main-tok"])
        main.session = session
        session.surface = main
        let split = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(), env: ["AGTERM_PANE_ID": "split-tok"])
        split.session = session
        session.createSplitTerminal()
        session.splitSurface = split
        session.hasSplit = true
        session.isSplit = true
        return (session, main, split)
    }

    // #602: the role names the slot, the token names the terminal, and only the token survives a swap.
    func testAChordCarriesTheTokenOfTheTerminalItFiredInAcrossASwap() throws {
        let fix = try fixture()
        let (session, main, split) = try tokenedSplitSession(fix)
        XCTAssertEqual(try fired(fix.runner, from: split, writing: "\"$AGT_PANE $AGT_PANE_ID\""), "right split-tok")
        XCTAssertEqual(try fired(fix.runner, from: main, writing: "\"$AGT_PANE $AGT_PANE_ID\""), "left main-tok")

        XCTAssertNil(fix.store.swapPanes(session.id))

        XCTAssertEqual(try fired(fix.runner, from: split, writing: "\"$AGT_PANE $AGT_PANE_ID\""), "left split-tok")
        XCTAssertEqual(try fired(fix.runner, from: main, writing: "\"$AGT_PANE $AGT_PANE_ID\""), "right main-tok")
    }

    private func controlServer(_ fix: Fixture) -> ControlServer {
        fix.actions.actionRunner = fix.runner
        let server = ControlServer(library: library, actions: fix.actions, settingsModel: fix.settings,
                                   identity: AppIdentity(version: "9.9.9"),
                                   socketPath: "/tmp/agterm-run-\(UUID().uuidString.prefix(8)).sock")
        failureServers.append(server)
        return server
    }

    func testKeymapRunStartsTheNamedCommandForTheAddressedSessionNotTheActiveOne() throws {
        let probe = stateDir.appendingPathComponent("probe-\(UUID().uuidString).txt")
        let fix = try fixture(keymap: "command \"Mark\" printf '%s|%s|%s' \"$AGT_SESSION_ID\" \"$AGT_PANE\" \"$AGT_PANE_ID\" > \(probe.path)\n")
        let owner = try XCTUnwrap(fix.store.currentWorkspaceID)
        let background = try XCTUnwrap(fix.store.addSession(toWorkspace: owner, cwd: NSTemporaryDirectory(),
                                                            select: false))
        XCTAssertNotEqual(fix.store.selectedSessionID, background.id)
        let server = controlServer(fix)
        let id = background.id.uuidString

        XCTAssertEqual(server.runCustomCommand(name: "Mark", target: id, window: nil, paneID: nil),
                       ControlResponse(ok: true, result: ControlResult(id: id)))
        XCTAssertEqual(waitForProbe(probe)?.components(separatedBy: "|").prefix(2), [id, "left"])

        let hidden = UUID()
        background.createSplitTerminal(id: hidden)
        background.hasSplit = true
        background.splitFocused = false
        try FileManager.default.removeItem(at: probe)
        XCTAssertEqual(server.runCustomCommand(name: "Mark", target: id, window: nil, paneID: hidden.uuidString),
                       ControlResponse(ok: true, result: ControlResult(id: id)))
        XCTAssertEqual(waitForProbe(probe), "\(id)|right|\(hidden.uuidString)")
    }

    private func waitForProbe(_ probe: URL) -> String? {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            if let text = try? String(contentsOf: probe, encoding: .utf8), !text.isEmpty { return text }
        }
        return nil
    }

    func testScratchChordKeepsItsOwnerAfterSelectionChanges() throws {
        for anotherWindow in [false, true] {
            try assertSessionlessChordContext(surfaceKind: .scratch, selectedInAnotherWindow: anotherWindow)
        }
    }

    private enum SessionlessSurfaceKind: String {
        case scratch, overlay, paneOverlay
    }

    private func assertSessionlessChordContext(surfaceKind: SessionlessSurfaceKind, selectedInAnotherWindow: Bool) throws {
        let fix = try fixture()
        let ownerWindow = try XCTUnwrap(library.activeWindowID)
        let ownerWorkspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let ownerDir = stateDir.appendingPathComponent("owner-\(UUID().uuidString)")
        let splitDir = ownerDir.appendingPathComponent("split")
        try FileManager.default.createDirectory(at: splitDir, withIntermediateDirectories: true)
        let owner = try XCTUnwrap(fix.store.addSession(toWorkspace: ownerWorkspace, cwd: ownerDir.path))
        let surface = GhosttySurfaceView(workingDirectory: ownerDir.path, command: "/bin/cat")
        defer {
            surface.teardown()
            surface.removeFromSuperview()
        }
        switch surfaceKind {
        case .scratch:
            owner.scratchActive = true
            owner.scratchSurface = surface
        case .overlay, .paneOverlay:
            owner.createSplitTerminal()
            owner.splitSurface = GhosttySurfaceView(workingDirectory: splitDir.path)
            owner.hasSplit = true
            owner.isSplit = true
            owner.splitFocused = true
            owner.splitCwd = splitDir.path
            if surfaceKind == .overlay {
                owner.overlayActive = true
                owner.overlaySurface = surface
            } else {
                owner.rightOverlay = PaneOverlay(command: "true")
                owner.setPaneOverlaySurface(surface, pane: .right)
            }
        }
        XCTAssertNil(surface.session)
        surface.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView?.addSubview(surface)
        surface.createSurface()
        XCTAssertTrue(surface.isRealized)
        XCTAssertTrue(surface.inject(text: "owner-selection"))
        let deadline = Date().addingTimeInterval(5)
        while surface.readScreenText(all: false, lines: nil)?.contains("owner-selection") != true, Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        XCTAssertTrue(surface.performBindingAction("select_all"))
        let selection = try XCTUnwrap(surface.readSelection())
        XCTAssertTrue(selection.contains("owner-selection"))

        let selectedStore = selectedInAnotherWindow ? try XCTUnwrap(library.store(for: library.newWindow().id)) : fix.store
        let selectedWorkspace = try XCTUnwrap(selectedStore.currentWorkspaceID)
        let selected = try XCTUnwrap(selectedStore.addSession(toWorkspace: selectedWorkspace, cwd: stateDir.path))
        selectedStore.selectSession(selected.id)
        XCTAssertTrue(library.activeStore?.activeSession === selected)

        let written = try XCTUnwrap(fired(fix.runner, from: surface,
                                         writing: "\"$AGT_SESSION_ID|$AGT_SESSION_PWD|$AGT_PANE|$AGT_SELECTION|$AGT_WINDOW_ID|$AGT_WORKSPACE_ID|$PWD\""))
        let fields = written.components(separatedBy: "|")
        let cwd = surfaceKind == .scratch ? ownerDir : splitDir
        XCTAssertEqual(Array(fields.prefix(6)), [owner.id.uuidString, cwd.path, surfaceKind == .scratch ? "scratch" : "right",
                                                 selection, ownerWindow.uuidString, ownerWorkspace.uuidString],
                       "\(surfaceKind), selected in another window: \(selectedInAnotherWindow)")
        let actualCwd = URL(fileURLWithPath: try XCTUnwrap(fields.last)).resolvingSymlinksInPath()
        XCTAssertEqual(actualCwd.path, cwd.resolvingSymlinksInPath().path)
    }

    func testAChordFiredInSplitPaneResolvesSplitPaneWorkingDirectory() throws {
        let fix = try fixture()
        let leftDir = stateDir.appendingPathComponent("left-cwd")
        let rightDir = stateDir.appendingPathComponent("right-cwd")
        try FileManager.default.createDirectory(at: leftDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: rightDir, withIntermediateDirectories: true)

        let owner = try XCTUnwrap(fix.store.currentWorkspaceID)
        let session = try XCTUnwrap(fix.store.addSession(toWorkspace: owner, cwd: leftDir.path))
        let split = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        split.session = session
        session.createSplitTerminal()
        session.splitSurface = split
        session.splitCwd = rightDir.path
        session.hasSplit = true
        session.isSplit = true
        session.splitFocused = true

        let written = try fired(fix.runner, from: split, writing: "\"$AGT_SESSION_PWD|$AGT_SESSION_HOST|$PWD\"")
        let fields = try XCTUnwrap(written).components(separatedBy: "|")
        XCTAssertEqual(Array(fields.prefix(2)), [rightDir.path, ""])
        XCTAssertEqual(URL(fileURLWithPath: fields[2]).resolvingSymlinksInPath().path,
                       rightDir.resolvingSymlinksInPath().path)
    }

    // #738: a deleted session directory refused every custom command fired from that session.
    func testALocalSessionWhoseDirectoryIsNotThereRunsTheCommandInHome() throws {
        let file = stateDir.appendingPathComponent("plain.txt")
        try Data().write(to: file)
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path

        let fix = try fixture()
        let owner = try XCTUnwrap(fix.store.currentWorkspaceID)

        for reported in [stateDir.appendingPathComponent("deleted").path, file.path] {
            let session = try XCTUnwrap(fix.store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
            session.currentCwd = reported
            let surface = GhosttySurfaceView(workingDirectory: NSHomeDirectory())
            surface.session = session
            session.surface = surface

            let written = try fired(fix.runner, from: surface, writing: "\"$AGT_SESSION_PWD|$PWD\"")
            let fields = try XCTUnwrap(written).components(separatedBy: "|")
            XCTAssertEqual(fields.first, reported)
            XCTAssertEqual(fields.last.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, home)
        }
    }
}
