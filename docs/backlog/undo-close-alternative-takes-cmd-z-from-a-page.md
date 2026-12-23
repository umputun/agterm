---
worth: later
where: agterm/Commands/CustomCommandRunner.swift:handleKeyDown
added: 2026-12-23
---
# ⌘Z as an undo_close alternative reopens a session from a focused HTML form

With `map f5|cmd+z undo_close` and a session closed moments ago, ⌘Z typed in a focused HTML page reopens that
session instead of undoing the typing.
With the default binding the page keeps ⌘Z: `UndoCloseShortcut.yieldsChord` leaves the chord to a focused text field or page.
That check covers only the action's menu chord, the first single chord on the line. Every other alternative goes through
`CustomCommandRunner`, which passes over native text fields but not pages, and `AppActions.perform` has no such rule.

Fix: the runner leaves a single-chord `undo_close` alternative to the page when `yieldsChord` says so. A leader sequence
keeps firing. Found by reading the code in the #1376 review, not reproduced in the app.
Deferred because the planned single key monitor will rework both monitors.
