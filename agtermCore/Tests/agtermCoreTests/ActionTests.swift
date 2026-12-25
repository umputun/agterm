import Foundation
import Testing
@testable import agtermCore

struct ActionTests {
    @Test func onlyNavigationStepsAndFontAdjustmentsRepeat() {
        let expected: Set<Action> = [
            .previousSession, .nextSession, .previousVisibleSession, .nextVisibleSession,
            .previousAttentionSession, .nextAttentionSession, .previousWorkspace, .nextWorkspace,
            .previousWindow, .nextWindow, .sessionBack, .sessionForward, .increaseFontSize, .decreaseFontSize
        ]
        #expect(Set(Action.allCases.filter(\.isRepeatable)) == expected)
    }

    @Test func shippedDefaultsAreAllDistinct() {
        // resolveBuiltinOverrides' termination argument depends on this: every collision must involve at
        // least one user override, so no two shipped defaults may claim the same chord.
        let defaults = Action.bindable.compactMap(\.defaultChord)
        #expect(Set(defaults).count == defaults.count)
    }

    @Test func aPaletteOnlyCommandCannotClaimAnExistingShortcut() {
        let (keymap, diagnostics) = parseKeymap("""
            map ctrl+opt+k toggle_search
            map ctrl+opt+k closeSplit
            map ctrl+opt+p session_palette
            """)
        #expect(diagnostics.map(\.line) == [2])
        #expect(keymap.equivalent(for: .toggleSearch) == Chord(mods: [.control, .option], key: "k"))
        #expect(keymap.equivalent(for: .sessionPalette) == Chord(mods: [.control, .option], key: "p"))
        let listing = ControlKeymap.project(keymap: keymap, diagnostics: diagnostics, path: "keymap.conf")
        let names = listing.actions.map(\.action)
        #expect(names.contains("toggle_search"))
        #expect(names.contains("session_palette"))
        #expect(!names.contains("closeSplit"))
    }
}
