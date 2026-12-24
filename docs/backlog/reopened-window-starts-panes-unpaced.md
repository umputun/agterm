---
worth: maybe
where: agtermCore/Sources/agtermCore/SpawnPacer.swift:arm
added: 2026-12-23
---
# a reopened window starts its panes unpaced

`SpawnPacer` spaces out pane starts at launch only. Opening a closed window while agterm runs starts the pins and
`--command`s of its shown panes together in Re-run mode. On a Debug build 12 `--command` sessions started within
71 ms on a window reopen, against 1.7 s for the same 12 at launch. The cost is a few seconds of high CPU when a
window with many agents is reopened; no work is lost. A workspace reopened from Recent Closed is unpaced too.

- `arm` replaces the queue, so a window reopened while the launch still drains would drop the panes waiting in it.
  It has to merge instead, and it is public in `agtermCore`, which agterm-linux builds on.
- In Live mode `LaunchSeedPolicy.runningNames` is the daemon list from app start. A daemon lost since then would start
  unpaced, and one created since then would wait for a permit only to reattach.

Split off https://github.com/umputun/agterm/issues/1397, which made a reopened window run its pins.
