---
worth: yes
where: plugins/agterm/skills/agterm/reference.md
added: 2026-12-04
---
# progress clear reasons exited and closed are undefined for agents

The skill and site/commands.html list `exited` and `closed` without defining them. `exited` comes only from
a held exit (`onExitHeld`: `--wait` and remote panes), a companion parent's respawn, and a remote scratch
that exits. A pane's own
shell exiting otherwise reports `closed` (a split's shell exit, promotion, a sole pane's exit), the same as
a user's `session split close`. An agent waiting for `reason=exited` to learn that a build's pane ended
misses the common case. The mapping is deliberate per control-api.md, so the fix is contract text, not
code. Surfaced by revmux round 1 on the osc-progress branch.
