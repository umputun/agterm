import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class StockMenuChordTests: XCTestCase {
    private var priorUsesUserKeyEquivalents = true

    // AppKit substitutes an App Shortcut from System Settings by menu-item TITLE the moment the item joins
    // a menu, replacing the key equivalent these tests set. "Close" and Close Session are both rebindable,
    // and both titles are load-bearing here, so the substitution is suppressed rather than the titles changed.
    override func setUp() {
        super.setUp()
        priorUsesUserKeyEquivalents = NSMenuItem.usesUserKeyEquivalents
        NSMenuItem.usesUserKeyEquivalents = false
    }

    override func tearDown() {
        NSMenuItem.usesUserKeyEquivalents = priorUsesUserKeyEquivalents
        super.tearDown()
    }

    private func keymap(_ overrides: [Action: Chord] = [:], unbound: Set<Action> = []) -> Keymap {
        Keymap(builtinOverrides: overrides, commands: [], builtinUnbound: unbound)
    }

    // A File menu shaped like the real one: agterm's Close Session (a SwiftUI closure button, so no
    // distinguishing selector) above the stock Close carrying `performClose:`.
    private func makeFileMenu(oursKey: String = "", stockKey: String = "") -> (menu: NSMenu, ours: NSMenuItem, stock: NSMenuItem) {
        let ours = NSMenuItem(title: AppDelegate.closeSessionItemTitle, action: nil, keyEquivalent: oursKey)
        if !oursKey.isEmpty { ours.keyEquivalentModifierMask = .command }
        let stock = NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: stockKey)
        if !stockKey.isEmpty { stock.keyEquivalentModifierMask = .command }
        let submenu = NSMenu(title: "File")
        submenu.addItem(ours)
        submenu.addItem(stock)
        let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
        fileItem.submenu = submenu
        let main = NSMenu()
        main.addItem(fileItem)
        return (main, ours, stock)
    }

    private func item(_ title: String, _ selector: String, key: String, mask: NSEvent.ModifierFlags) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: NSSelectorFromString(selector), keyEquivalent: key)
        item.keyEquivalentModifierMask = mask
        return item
    }

    private func ownItem(_ title: String, key: String, mask: NSEvent.ModifierFlags) -> NSMenuItem {
        item(title, "menuAction:", key: key, mask: mask)
    }

    private func menu(_ items: [NSMenuItem], title: String = "Edit") -> NSMenu {
        let submenu = NSMenu(title: title)
        items.forEach(submenu.addItem)
        let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        top.submenu = submenu
        let main = NSMenu()
        main.addItem(top)
        return main
    }

    private func assertOwnsCommandW(_ item: NSMenuItem, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(item.keyEquivalent, "w", message, file: file, line: line)
        XCTAssertEqual(item.keyEquivalentModifierMask, .command, message, file: file, line: line)
    }

    /// A menu item has no shortcut when its key equivalent is empty; the modifier mask alone is inert and
    /// AppKit defaults it to `.command` even for an item created with no key, so asserting on it would
    /// fail for items this reconcile never touches.
    private func assertNoChord(_ item: NSMenuItem, _ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(item.keyEquivalent, "", message, file: file, line: line)
    }

    func testRecoversFromSwiftUIUnbindingOurItem() {
        let menu = makeFileMenu(oursKey: "", stockKey: "w")
        AppDelegate.applyStockMenuChords(keymap(), in: menu.menu)

        assertOwnsCommandW(menu.ours, "Close Session should get ⌘W back")
        assertNoChord(menu.stock, "the stock Close should have released ⌘W")
    }

    // regression: a rebuild between claim and release left our item on the freed ⌘V, and paste stopped working.
    func testStaleOwnCarrierIsClearedAndTheStockChordRestored() {
        let paste = item("Paste", "paste:", key: "", mask: .command)
        let split = ownItem("Toggle Vertical Split", key: "v", mask: .command)
        AppDelegate.applyStockMenuChords(keymap(), in: menu([paste, split]))

        assertNoChord(split, "our stale ⌘V must be released")
        XCTAssertEqual(paste.keyEquivalent, "v", "Paste takes ⌘V back")
    }

    func testNoShippedDefaultCollidesWithAStockChord() {
        let stock = Set(AppDelegate.stockMenuChords.map(\.chord))
        for action in Action.bindable {
            guard let chord = keymap().equivalent(for: action) else { continue }
            XCTAssertFalse(stock.contains(chord), "\(action.rawValue) ships \(chord.displayString), a stock chord")
        }
    }
}

extension StockMenuChordTests {
    func testNativeCollisionIsRecheckedAfterMutationAndReplacement() {
        let ownership = MenuOwnership()
        ownership.start()
        defer { ownership.stop() }
        let chord = Chord(mods: .command, key: "w")
        let fixture = makeFileMenu(oursKey: "w")
        XCTAssertFalse(ownership.isNative(chord, action: .closeSession, in: fixture.menu))
        let services = NSMenu()
        let service = NSMenuItem(title: "Service", action: NSSelectorFromString("service:"), keyEquivalent: "w")
        services.addItem(service)
        let parent = NSMenuItem()
        parent.submenu = services
        fixture.menu.items.first?.submenu?.addItem(parent)
        XCTAssertTrue(ownership.isNative(chord, action: .closeSession, in: fixture.menu))
        XCTAssertFalse(ownership.isNative(chord, action: .closeSession, in: makeFileMenu(oursKey: "w").menu))
    }
}
