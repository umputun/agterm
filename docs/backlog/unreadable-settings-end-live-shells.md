---
worth: later
where: agtermCore/Sources/agtermCore/SettingsStore.swift:load
added: 2026-12-10
---
# a broken settings file ends shells kept by Live mode

When `settings.json` has a JSON mistake or can't be read, `SettingsStore.load` returns the seeded
defaults, and their restore mode is `none`. The launch reap (`ZmxClient.reap`,
`ZmxReapPolicy.namesToKill`) takes that as a choice not to keep shells and ends the detached pane
daemons of this state directory.

The app writes the file atomically, so the cause is usually outside it: a hand edit, changed
permissions or disk damage. Falling back to the defaults is intended, the kill is a side effect.
Found by reading, not reproduced.

Fix: skip the reap when the file exists but can't be read or decoded. An unknown `restoreMode` value
also decodes to `none` without an error, so a mistyped mode needs the same care.
