---
worth: yes
where: agterm/Views/WorkspaceSidebar.swift:focusActiveTerminal
added: 2026-12-26
---
# a sidebar that appears under an open dashboard takes its keyboard

Mounting the sidebar calls `focusActiveTerminal`, which never checks for an open dashboard, so the selected
session's terminal gets the keyboard behind the grid. When that session is not in the grid, the next keys go to a
hidden shell. `agtermctl sidebar show` with the grid open did it in 6 of 6 tries on a Debug copy.

The app can also do it with no script: with auto-hide of inactive windows' sidebars on, switching to another agterm
window and back shows the sidebar again (`WindowLibrary.applyInactiveWindowSidebarHiding`). That case was read in the
code and not run. The sidebar button and shortcut are blocked while the grid is open.

A one-line return at the top of `focusActiveTerminal` when the dashboard of the store's window is open fixed 6 of 6.
Surfaced reviewing PR #1454.
