---
worth: maybe
where: agterm/Ghostty/GhosttySurfaceView.swift:retryReparentFocus
added: 2026-12-26
---
# a Find closed just before the dashboard opens takes its keyboard

Closing Find starts `focusAfterReparent`, whose retries at 50 and 100 ms check the palette and questions but not the
dashboard. A dashboard opened within that time loses the keyboard to the selected terminal behind it:
`session search --close` followed at once by `dashboard <other session>` did it in 3 of 3 tries on a Debug copy.
Esc followed quickly by the dashboard shortcut may do the same and was not tried.

A plain "dashboard is open" check in the retry is wrong: `handlePaneExit` uses the same retry when the dashboard's
last pane exits, while the dashboard still reads as open, so the check has to ask `DashboardController.hasLiveMember`.
Surfaced reviewing PR #1454.
