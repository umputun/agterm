---
worth: later
where: agterm/Ghostty/GhosttySurfaceView+Paste.swift:pasteRefusal
added: 2026-12-22
---
# a disconnected or ended remote pane still takes drops and pastes

When a remote pane's attach stops, a card says the connection was lost or the session ended. `remotePaneStopped`
forgets the pane's lead, so `pasteRefusal` finds nothing to refuse: a dropped or pasted file is still copied to the
host when it can be reached, though the stopped terminal cannot use it. A pane another Mac leads refuses both.

Found by reading the code while closing the drops that reached panes under dialogs, not reproduced. The fix belongs in
`pasteRefusal`, so it changes ⌘V too, and needs a check with a real remote session.
