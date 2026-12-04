---
worth: later
where: agterm/Views/SettingsView.swift
added: 2026-12-04
---
# Settings hover help names default chords of rebindable actions

The Settings label tooltips name ⌃⌥↑/⌃⌥↓ (`previous_attention_session`, `next_attention_session`), ⌘W
(`close_session`) and ⌘Z (`undo_close`). keymap.conf can rebind all four, and after a rebind the tooltip
names keys that no longer do that. Palette and toolbar tooltips go through `shortcutGlyph` and
`Keymap.glyphHint`, so a rebind updates them; these tooltips should too. ⌘Q and ⌘-click are not keymap
actions and stay as written. Surfaced by revmux round 1 on the osc-progress branch.
