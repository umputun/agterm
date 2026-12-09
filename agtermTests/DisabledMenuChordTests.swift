import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class DisabledMenuChordTests: XCTestCase {
    private static let rightBracket: UInt16 = 30
    private static let leftBracket: UInt16 = 33
    private static let aKey: UInt16 = 0
    private static let forward = Chord(mods: [.command], key: "]")
    private static let back = Chord(mods: [.command], key: "[")

    private var priorUsesUserKeyEquivalents = true

    // App Shortcuts from System Settings would replace a built item's key equivalent by its title.
    override func setUp() async throws {
        try await super.setUp()
        priorUsesUserKeyEquivalents = NSMenuItem.usesUserKeyEquivalents
        NSMenuItem.usesUserKeyEquivalents = false
        DisabledMenuChord.isDisabledMenuChord = { $0 == Self.forward || $0 == Self.back }
    }

    override func tearDown() async throws {
        DisabledMenuChord.reset()
        NSMenuItem.usesUserKeyEquivalents = priorUsesUserKeyEquivalents
        try await super.tearDown()
    }

    private func key(_ type: NSEvent.EventType, code: UInt16, characters: String, repeating: Bool = false,
                     flags: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: 0,
                                       windowNumber: 0, context: nil, characters: characters,
                                       charactersIgnoringModifiers: characters, isARepeat: repeating, keyCode: code))
    }

    private func forward(_ type: NSEvent.EventType, repeating: Bool = false) throws -> NSEvent {
        try key(type, code: Self.rightBracket, characters: "]", repeating: repeating)
    }

    private func back(_ type: NSEvent.EventType) throws -> NSEvent {
        try key(type, code: Self.leftBracket, characters: "[")
    }

    private func menuBar(_ key: String, mods: NSEvent.ModifierFlags = .command, enabled: Bool,
                         action: Selector? = nil) -> NSMenu {
        let item = NSMenuItem(title: "Forward", action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.isEnabled = enabled
        let navigate = NSMenu(title: "Navigate")
        navigate.autoenablesItems = false
        navigate.addItem(item)
        let top = NSMenuItem(title: "Navigate", action: nil, keyEquivalent: "")
        top.submenu = navigate
        let bar = NSMenu(title: "")
        bar.addItem(top)
        return bar
    }

    func testADisabledMenuChordIsSwallowedUntilReleased() throws {
        XCTAssertTrue(DisabledMenuChord.consumes(try forward(.keyDown)))
        XCTAssertTrue(DisabledMenuChord.consumes(try forward(.keyDown, repeating: true)))
        XCTAssertTrue(DisabledMenuChord.consumes(try forward(.keyUp)))
        XCTAssertFalse(DisabledMenuChord.consumes(try forward(.keyUp)))
    }

    func testOverlappingSwallowedKeysEachKeepTheirRelease() throws {
        XCTAssertTrue(DisabledMenuChord.consumes(try forward(.keyDown)))
        XCTAssertTrue(DisabledMenuChord.consumes(try back(.keyDown)))
        XCTAssertTrue(DisabledMenuChord.consumes(try back(.keyUp)))
        XCTAssertTrue(DisabledMenuChord.consumes(try forward(.keyDown, repeating: true)))
        XCTAssertTrue(DisabledMenuChord.consumes(try forward(.keyUp)))
    }

    func testAFreshPressIsJudgedAfreshAfterAReleaseWentElsewhere() throws {
        XCTAssertTrue(DisabledMenuChord.consumes(try forward(.keyDown)))
        DisabledMenuChord.isDisabledMenuChord = { _ in false }
        XCTAssertFalse(DisabledMenuChord.consumes(try forward(.keyDown)))
        XCTAssertFalse(DisabledMenuChord.consumes(try forward(.keyUp)))
    }

    func testTypingReachesTheProgram() throws {
        XCTAssertFalse(DisabledMenuChord.consumes(try key(.keyDown, code: Self.aKey, characters: "a", flags: [])))
        XCTAssertFalse(DisabledMenuChord.consumes(try key(.keyDown, code: Self.aKey, characters: "a")))
    }

    func testNothingIsSwallowedBeforeTheAppInstallsTheLookup() throws {
        DisabledMenuChord.reset()
        XCTAssertFalse(DisabledMenuChord.consumes(try forward(.keyDown)))
        XCTAssertFalse(DisabledMenuChord.consumes(try forward(.keyUp)))
    }

    func testSwallowsOnlyABuiltinChordWhoseMenuItemIsDisabled() {
        let keymap = Keymap(builtinOverrides: [:], commands: [])
        XCTAssertTrue(DisabledMenuChord.swallows(Self.forward, keymap: keymap, mainMenu: menuBar("]", enabled: false)))
        XCTAssertTrue(DisabledMenuChord.swallows(Self.forward, keymap: keymap,
                                                 mainMenu: menuBar("]", enabled: false, action: Selector(("menuAction:")))))
        XCTAssertFalse(DisabledMenuChord.swallows(Self.forward, keymap: keymap, mainMenu: menuBar("]", enabled: true)))
        // undo_close carries no menu key equivalent, so cmd+z with nothing to undo stays the program's
        XCTAssertFalse(DisabledMenuChord.swallows(Chord(mods: [.command], key: "z"), keymap: keymap,
                                                  mainMenu: menuBar("]", enabled: false)))
    }

    func testFollowsTheKeymapRatherThanTheShippedChord() {
        let keymap = Keymap(builtinOverrides: [.sessionForward: Chord(mods: [.command], key: "y")], commands: [])
        XCTAssertTrue(DisabledMenuChord.swallows(Chord(mods: [.command], key: "y"), keymap: keymap,
                                                 mainMenu: menuBar("y", enabled: false)))
        XCTAssertFalse(DisabledMenuChord.swallows(Self.forward, keymap: keymap, mainMenu: menuBar("]", enabled: false)))
    }

    func testOnlyACommandChordIsSwallowed() {
        let bare = Chord(mods: [], key: "a")
        let control = Chord(mods: [.control], key: "p")
        let keymap = Keymap(builtinOverrides: [.sessionForward: bare, .sessionPalette: control], commands: [])
        XCTAssertFalse(DisabledMenuChord.swallows(bare, keymap: keymap, mainMenu: menuBar("a", mods: [], enabled: false)))
        XCTAssertFalse(DisabledMenuChord.swallows(control, keymap: keymap, mainMenu: menuBar("p", mods: .control, enabled: false)))
    }

    func testAnotherItemSharingAMenulessActionsChordDoesNotClaimIt() {
        let chord = Chord(mods: [.command], key: "y")
        let keymap = Keymap(builtinOverrides: [.undoClose: chord], commands: [])
        XCTAssertFalse(DisabledMenuChord.swallows(chord, keymap: keymap, mainMenu: menuBar("y", enabled: false)))
    }

    func testAStockItemIsNotAgtermsOwn() {
        let keymap = Keymap(builtinOverrides: [:], commands: [])
        XCTAssertFalse(DisabledMenuChord.swallows(Self.forward, keymap: keymap,
                                                  mainMenu: menuBar("]", enabled: false, action: #selector(NSText.copy(_:)))))
    }

    func testAFreshPressElsewhereDropsOwnership() throws {
        XCTAssertTrue(DisabledMenuChord.consumes(try forward(.keyDown)))
        DisabledMenuChord.forget(Self.rightBracket)
        XCTAssertFalse(DisabledMenuChord.consumes(try forward(.keyDown, repeating: true)))
        XCTAssertFalse(DisabledMenuChord.consumes(try forward(.keyUp)))
    }
}
