---
worth: later
where: agterm/Control/ControlServer.swift:buildTree
added: 2026-12-23
---
# the tree's leader scan still runs on the main thread

For a window with a local Live pane, each `tree` read scans for shell pids on the main actor.
With 56 sessions and 112 daemons, that took 9-10 ms of `buildTree`'s 15-18 ms median main-thread CPU time (#1368).
It runs on every read on purpose: a daemon can be replaced with no event reaching the app (#574, #1101), so a remembered leader can name a dead or wrong process.

Pick this up only if typing or drawing still stalls once #1368 and fewer reads from the callers are in.

The scan alone can move off the main actor, but its result can be stale by the time it is applied.
A scan that sees the old shell just before a restart is applied after the replacement took the same daemon name, and the old shell can still answer for up to 500 ms between zmx's SIGHUP and SIGKILL.
A pid check does not catch it, since that process is still alive.

One shape closes it for restarts agterm makes: a main-actor revision captured before the scan.
It advances on every lifecycle change, at a kill before the wait for the old program (`programEnded`), and on every accepted snapshot.
It is checked before both `acceptLeaderSnapshot` and `liveAttributions`.
A scan whose revision no longer matches is dropped, and the read falls back once to the scan on the main actor.
It cannot detect a daemon replaced from outside agterm with no event.
