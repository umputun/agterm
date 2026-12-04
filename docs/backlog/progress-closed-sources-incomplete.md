---
worth: yes
where: .claude/rules/control-api.md
added: 2026-12-04
---
# clear-reason contract lists closed sources incompletely

control-api.md's Progress section attributes `closed` only to `AppStore+Panes` split close and promotion.
`releaseScratchOwnedState` (scratch close, `dropScratchDaemon`) and `releaseLeavingSession` (hard and soft
close, workspace removal, window close) also clear with `.closed`, and they are the most common sources. A
maintainer auditing teardown paths against the list would miss them. Surfaced by revmux round 1 on the
osc-progress branch.
