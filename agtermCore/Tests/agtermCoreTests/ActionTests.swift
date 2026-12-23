import Foundation
import Testing
@testable import agtermCore

struct ActionTests {
    @Test func shippedDefaultsAreAllDistinct() {
        // resolveBuiltinOverrides' termination argument depends on this: every collision must involve at
        // least one user override, so no two shipped defaults may claim the same chord.
        let defaults = Action.bindable.compactMap(\.defaultChord)
        #expect(Set(defaults).count == defaults.count)
    }

    @Test func keymapAndPaletteOrder() {
        let bindings = """
        new_window rename_window delete_window previous_window next_window new_workspace rename_workspace
        delete_workspace new_session new_root_session open_directory rename_session duplicate_session new_companion
        duplicate_companion convert_companion close_session reopen_recent undo_close clear_status increase_font_size
        decrease_font_size reset_font_size toggle_split toggle_horizontal_split toggle_scratch toggle_terminal_zoom
        toggle_overlay reload_page toggle_search toggle_sidebar select_theme toggle_fullscreen toggle_flagged_view
        toggle_flag focus_workspace toggle_workspace_filter previous_workspace next_workspace
        toggle_workspace_collapse focus_left_pane focus_right_pane previous_session next_session
        previous_attention_session next_attention_session first_session last_session session_back session_forward
        quick_terminal session_palette command_palette custom_command_palette show_attention dashboard attach_remote
        open_remote_window detached_sessions new_remote_session attach_remote_attention edit_flagged_sessions
        edit_focused_workspaces snooze_1h snooze_4h snooze_8h snooze_1d snooze_2d snooze_1w go_to_snoozed
        """.split(whereSeparator: \.isWhitespace).map(String.init)
        let rows = """
        new_session new_root_session new_workspace open_directory rename_session duplicate_session new_companion
        duplicate_companion convert_companion rename_workspace close_session reopen_recent undo_close clear_status
        previous_session next_session previous_attention_session next_attention_session previous_workspace
        next_workspace previous_window next_window first_session last_session session_back session_forward
        show_attention toggle_split toggle_horizontal_split closeSplit swapPanes toggle_scratch toggle_overlay
        reload_page toggle_terminal_zoom toggle_sidebar toggle_flag focus_workspace toggle_search quick_terminal
        dashboard toggle_fullscreen increase_font_size decrease_font_size reset_font_size select_theme attach_remote
        attach_remote_attention open_remote_window detached_sessions new_remote_session editKeymap reloadKeymap
        editHooks reloadHooks editGhosttyConfig reloadConfig editRemotes delete_workspace toggle_flagged_view
        clearFlagged edit_flagged_sessions clearFocus edit_focused_workspaces addWorkspaceToFocus
        toggle_workspace_filter expandWorkspaces collapseWorkspaces toggle_workspace_collapse focus_left_pane
        focus_right_pane snooze_1h snooze_4h snooze_8h snooze_1d snooze_2d snooze_1w go_to_snoozed
        """.split(whereSeparator: \.isWhitespace).map(String.init)
        let keymap = parseKeymap("").keymap
        let listing = ControlKeymap.project(keymap: keymap, diagnostics: [], path: "keymap.conf")
        #expect(listing.actions.map(\.action) == bindings)
        #expect(Action.paletteOrder.map(\.rawValue) == rows)
    }

    @Test func catalogBindings() {
        for action in Action.allCases {
            if let chord = action.defaultChord {
                #expect(parseKeybind(chord.displayString) == [chord])
            }
            let parsed = parseKeymap("map ctrl+opt+k \(action.rawValue)")
            #expect(parsed.diagnostics.isEmpty == action.isBindable)
        }
        #expect(Action.allCases.count == 84)
        #expect(Action.allCases.filter(\.allowsRepeat).count == 12)
        #expect(parseKeymap("").keymap.primaryBindings[Chord(mods: [.command, .shift], key: "=")] == .increaseFontSize)
    }

    @Test(arguments: ["map cmd+shift+= toggle_sidebar", "map cmd+shift+=>s toggle_sidebar",
                      "command \"custom\" cmd+shift+= echo yes"])
    func preserveExplicitBinding(line: String) {
        let parsed = parseKeymap(line)
        #expect(parsed.diagnostics.isEmpty)
        #expect(parsed.keymap.equivalent(for: .increaseFontSize) == nil)
    }
}
