---
worth: later
where: agterm/Views/UndoCloseShortcut.swift:handleKeyDown
added: 2026-12-23
---
# a held function key mapped to undo_close reopens several sessions

With `map f5 undo_close` and several sessions closed moments ago, holding F5 reopens one per key repeat.
A held function key fires once everywhere else (#619), but `UndoCloseShortcut` never looks at `isARepeat`.

Fix: after a function key press it handled, consume that key's repeats and release without running the action again,
as `CustomCommandRunner` does with `consumedKeyCodes`. Found by reading the code in the #1376 review, not reproduced in the app.
Deferred because the planned single key monitor will rework both monitors.
