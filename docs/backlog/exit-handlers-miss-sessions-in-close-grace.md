---
worth: later
where: agterm/agtermApp.swift:handlePaneExit
added: 2026-12-16
---
# exits during the close grace are dropped

A soft-closed session leaves the visible tree but keeps its surfaces for the undo grace. Every exit path
resolves the session through the visible-only `store.session(withID:)`, so an exit inside the grace is lost:

- primary or split shell exit, `handlePaneExit` (`agtermApp.swift`): a split that exits while parked is never
  promoted, and undo brings back the dead pane;
- session overlay program exit, `AppStore.closeOverlay` (`AppStore+Panes.swift`): undo brings back a dead
  overlay still covering the terminal;
- pane overlay exit, `closePaneOverlay` and `recordPaneOverlayExit` (`AppStore+Panes.swift`, wired in
  `agtermApp.swift`): the exit is consumed once and the slot survives the undo.

Rare at the 3-second grace, real whenever a program ends right after its session is closed. Fix: let these
handlers also resolve pending-close sessions (`pendingCloseSession(withID:)`), or replay the exits on undo.
Surfaced reviewing https://github.com/umputun/agterm/pull/1255.
