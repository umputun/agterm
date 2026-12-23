---
worth: later
where: agterm/Resources/agent-status/agterm-codex-status.sh:watch_for_blocker
added: 2026-12-23
---
# scrolling away from an open Codex approval clears its blocked mark

The Codex watcher reads the pane with a default `session text`, which returns the scrolled view. Scrolling
up while an approval prompt is open takes its footer out of the read, so the watcher treats the prompt as
answered and drops blocked. Scrolling back down restores it. It affects every Codex approval.

Agreed fix, in a PR of its own after #1350 merges, since both change the same lines: before clearing the
mark, confirm that the prompt is gone with `session text --lines 12`, which reads the end of the buffer
whatever the scroll position, and check the token again after that read. Found by reading the code while
reviewing #1350; reproduce it on a real pane first.
