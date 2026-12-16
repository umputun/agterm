---
worth: yes
where: agterm/Views/UndoCloseShortcut.swift:handleKeyDown
added: 2026-12-16
---
# ⌘Z ignores a pending remote or attached undo

`handleKeyDown` takes the `undo_close` chord only while `store.pendingCloseSummary` is set, which is the local
pending close. After a terminate in a server window (`RemoteCatalogActions.undoIDs`) or of a row attached from
another host (`WindowLibrary.attachedUndos`), with no local close pending, ⌘Z passes through and does nothing,
while File ▸ Reopen Closed Item and the palette (`AppActions+Palette.swift`) restore it. With a local close also
pending, `undoOriginCloseIfNewer` in `AppActions+AttachedRecent.swift` may undo the newer attached terminate,
so the chord works only by accident of a second close.

Fix: gate the chord on the same "anything undoable" test the menu item uses, so ⌘Z and Reopen Closed Item
always agree. Surfaced reviewing https://github.com/umputun/agterm/pull/1255.
