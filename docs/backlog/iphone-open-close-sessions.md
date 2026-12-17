---
worth: maybe
where: ios/App/Views/SessionsView.swift:SessionRow
added: 2026-12-17
---
# iPhone app cannot open or close sessions

The phone works only with sessions that already exist. rashpile asked to open and close them from the phone
(https://github.com/umputun/agterm/discussions/1180), as the author of
https://github.com/umputun/agterm/discussions/1003 did earlier; whether to build it waits on rashpile's answer
about what he would start.

Scope decided 2026-12-17, if it is built:

- Open is one action on an existing session's row: a new shell next to it, in its workspace. No form, picker,
  launcher or setting. The directory the phone knows is the catalog's `cwd`, the primary pane's, which can differ
  from the split the user was in.
- Close ships with open, behind a confirmation naming the host, the session and the companions it takes along.
  A plain single close is immediate, and an `--undoable` one gets 3 s of grace (`AppStore.pendingCloseGraceInterval`)
  only when the host grants it, so the confirmation is what protects the user.

The host side exists: the phone can run `session new --after ID --cwd ... --no-select` and
`session close --target ID [--undoable]` over its link, the way it answers questions; on a Mac it targets the
origin window with `--window ID`. The
phone's activity catalog has its own epoch, so `--op-id` receipts need a plain catalog snapshot first; without
them a lost reply leaves the outcome unknown and must never be resent. A Mac whose display sleeps cannot start the
new shell yet (`session-new-waits-for-display-wake.md`).
