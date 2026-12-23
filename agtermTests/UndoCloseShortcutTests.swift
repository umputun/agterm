import AppKit
import WebKit
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for `UndoCloseShortcut.chord(from:)`, the `NSEvent` → `Chord` half of the undo-close
/// monitor. It lives here rather than in `agtermCoreTests` because the mapping reads `NSEvent` accessors
/// an AppKit-free target cannot construct.
///
/// Only the ASCII-capable-layout branch is reachable: the branch is chosen by the LIVE input source
/// (`KeyboardLayout.isASCIICapable`), which a test cannot set without changing the machine's keyboard.
/// The non-Latin branch is covered deterministically in `KeybindTests`, which takes the layout as a
/// parameter.
@MainActor
final class UndoCloseShortcutTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var shortcut: UndoCloseShortcut!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-undo-close-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            shortcut = UndoCloseShortcut(actions: AppActions(library: library))
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            shortcut = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    /// A shortcut whose `AppActions` carries a settings model over `keymap`, seeded into an isolated config
    /// directory — the parsed keymap is the only way to reach `equivalent(for:)`.
    private func shortcut(keymap: String) throws -> UndoCloseShortcut {
        let configDir = stateDir.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        try keymap.write(to: ConfigPaths.keymapPath(configDirectory: configDir), atomically: true, encoding: .utf8)
        let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        settings.setConfigDirectory(configDir.path)
        let actions = AppActions(library: library)
        actions.settingsModel = settings
        return UndoCloseShortcut(actions: actions)
    }

    /// A key press as the active layout reports it: `characters` is what the layout puts on that physical
    /// position, `keyCode` is the position itself.
    private func keyDown(_ characters: String, keyCode: UInt16, flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0,
            context: nil, characters: characters, charactersIgnoringModifiers: characters,
            isARepeat: false, keyCode: keyCode
        ))
    }

    // MARK: which focus keeps the chord for its own undo

    func testTextFieldAndFocusedPageKeepTheChord() {
        let webView = HtmlOverlayWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let inner = NSView()
        webView.addSubview(inner)

        XCTAssertTrue(UndoCloseShortcut.yieldsChord(to: NSTextView()))
        XCTAssertTrue(UndoCloseShortcut.yieldsChord(to: webView))
        XCTAssertTrue(UndoCloseShortcut.yieldsChord(to: inner))
    }
}
