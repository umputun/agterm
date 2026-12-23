---
worth: yes
where: agtermCore/Sources/agtermCore/AppStore+Snapshot.swift:session(from:launchRestore:)
added: 2026-12-23
---
# a reopened window ignores its sessions' restore pins

Closing a window and reopening it while agterm runs leaves every `session restore` pin unarmed. In Re-run mode the
window's shells ended with it, so a `--command claude` session pinned to `claude --resume <id>` starts an empty
conversation, a pinned plain session comes back at a prompt, and `--none` does not stop a `--command`.
https://github.com/umputun/agterm/pull/1348 makes a closed session run its pin on reopen, so once it is merged the
two reopens follow opposite rules. Agreed: one rule for both, as its own change after that PR.

- Arm both pins whenever `session(from:)` rebuilds a session, and keep only the captured commands under
  `launchRestore`. The separate arming in `reopenedSession(from:)` then goes away.
- In Live mode a surviving daemon ignores the pin, and fresh-shell mode never runs one.
- A notification click or `window select` can reopen a window, and in Re-run could then start the pinned command of
  every pane that spawns at once.
- `SpawnPacer` paces only the launch, and a window can hold many pinned sessions, so decide whether to pace this too.
- `bootstrapLoadArmsRestoreOverridesButAMidProcessReloadDoesNot` guards today's behavior on purpose, and
  `troubleshooting.md`, the `zmx kill` help and `settings.md` describe it.

Found by reading the code, not reproduced.
