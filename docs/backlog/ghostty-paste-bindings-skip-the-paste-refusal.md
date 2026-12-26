---
worth: later
where: agterm/Ghostty/GhosttySurfaceView+Paste.swift:userPaste
added: 2026-12-25
---
# Ghostty's own paste bindings skip the refusal on a disconnected pane

The menu's Paste refuses a remote pane that lost its host, and says why. Two pastes on such a pane do not go through
it: physical ⌘V on a Latin layout that puts another letter on that key, and a mouse button bound to a paste action.
The text goes to a terminal with nothing left to read it, and no message says so.

`pasteClipboard` checks `pasteRefusal` and `userPaste` reports the reason, and a Ghostty binding reaches neither. A
plain key on that pane is taken as a retry first, but a Command key and the mouse are not. A pane another Mac leads is
not affected: its cover takes the mouse, and Command keys stop before the terminal.

Found while fixing the menu paste in https://github.com/umputun/agterm/pull/1450, not reproduced.
