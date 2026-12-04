---
worth: maybe
where: agterm/agtermApp+Progress.swift:wireProgress
added: 2026-12-04
---
# progress routing checks only the first window holding a session id

Older snapshots can restore one session id in two open windows (`CustomCommandRunnerTests` covers that
case). `store(forSession:)` returns the first matching store, and the surface check then drops every report
from the second window's pane: no bar, no tree progress, no events. Surfaced by revmux round 1 on the
osc-progress branch.
