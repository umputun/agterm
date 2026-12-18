---
worth: yes
where: ios/App/Views/SessionsView.swift:SessionRow
added: 2026-12-17
---
# iPhone app cannot open or close sessions

The phone works only with sessions that already exist. rashpile asked to open and close them from the phone
(https://github.com/umputun/agterm/discussions/1180), as the author of
https://github.com/umputun/agterm/discussions/1003 did earlier. His cases
(https://github.com/umputun/agterm/discussions/1180#discussioncomment-20499312): a second agent next to a busy one
in an open workspace, and starting work in a project that has no workspace, which his own keymap.conf launcher does on
the Mac. Reply with the scope below: https://github.com/umputun/agterm/discussions/1180#discussioncomment-20500090.

Scope decided 2026-12-17:

- Every create on a Mac host targets the source window with `--window W` and passes `--no-select`, so the Mac's selection
  stays put.
- A session's long-press menu gets the Mac's Duplicate Session, New Companion and Close Session.
  Duplicate sends `session new --after ID --cwd ...`; the phone knows only the catalog's `cwd`, the primary pane's.
  New Companion is `session new --parent ID`.
- New Session on the list opens a session in a picked workspace (`--workspace ID`) or a typed name
  (`--workspace-name NAME --create-workspace`, which reuses the first workspace with that name), starting in `$HOME`
  like the Mac's New Session default.
- Custom Commands on the long-press menu lists `keymap list`'s commands, confirms with name, host and session, and runs
  `keymap run --target ID --window W` with the name as an operand. Mac hosts only, approved: agterm-server has no
  keymap.conf and refuses `keymap.*`, so the item is hidden there. It reports only that the command started.
- Close confirms with "Close NAME on HOST?", the companions it takes listed from the full catalog, and Terminate and
  Cancel. It sends the checked close (`--expect-companions`), which agterm-server serves too in the same work; a changed
  companion set is refused and asked again, and a host without the checked close gets no Close Session.
- The pane card's "Close", which only leaves the screen, becomes "Back", as on the page card.
- A create whose reply confirms an id opens that session once it is live, even under a filter; a confirmed id not live
  within a bounded wait says "Session created, but not yet available on this phone"; a lost reply says the outcome is
  unknown. Nothing is resent.

Before any of it ships, a Mac whose display sleeps must start the new shell
(`session-new-waits-for-display-wake.md`): first an experiment with the off-window creation `session restart` uses.
Waking the display from the host was rejected: it lights an unattended screen and can mark the Mac in use, which
cancels held phone questions.
