import AppKit
import agtermCore

/// DisabledMenuChord keeps a built-in action's menu chord out of the pane while its menu item is disabled. AppKit
/// runs no action for a disabled item's key equivalent, but the press still reaches the pane's `keyDown`, where it
/// counted as typing: it cleared a blocked or completed glyph under Status reset "first key" and reached the program.
@MainActor
enum DisabledMenuChord {
    /// isDisabledMenuChord answers `swallows(_:keymap:mainMenu:)` for the live keymap and menu. Installed by the app.
    static var isDisabledMenuChord: ((_ chord: Chord) -> Bool)?

    /// Keys swallowed on press, held until released so neither their repeats nor their release reach the program.
    private static var swallowedKeyCodes: Set<UInt16> = []

    static func consumes(_ event: NSEvent) -> Bool {
        if event.type == .keyUp { return swallowedKeyCodes.remove(event.keyCode) != nil }
        guard event.type == .keyDown else { return false }
        // a menu action can disable its item before the first repeat reaches the pane
        if event.isARepeat, swallowedKeyCodes.contains(event.keyCode) { return true }
        // a fresh press proves an earlier release went elsewhere
        swallowedKeyCodes.remove(event.keyCode)
        guard let chord = event.menuChord, isDisabledMenuChord?(chord) == true else { return false }
        swallowedKeyCodes.insert(event.keyCode)
        return true
    }

    /// Whether `chord` is a Command chord of a built-in whose disabled agterm menu item carries it. Control and Option
    /// chords stay terminal input (shell history, an interrupt, a typed character) even while their action is gated.
    static func swallows(_ chord: Chord, keymap: Keymap, mainMenu: NSMenu?) -> Bool {
        guard chord.mods.contains(.command),
              let action = BuiltinAction.allCases.first(where: { keymap.equivalent(for: $0) == chord }),
              !menulessActions.contains(action) else { return false }
        return ControlServer.menuDisables(chord, in: mainMenu)
    }

    /// The built-ins a key monitor dispatches with no menu item of their own, so a same-chord item is not theirs.
    private static let menulessActions: Set<BuiltinAction> = [.undoClose, .toggleFullscreen]

    /// forget drops a key's ownership on a fresh press anywhere in the app, which the pane may never see.
    static func forget(_ keyCode: UInt16) {
        swallowedKeyCodes.remove(keyCode)
    }

    static func reset() {
        isDisabledMenuChord = nil
        swallowedKeyCodes = []
    }
}
