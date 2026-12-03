---
worth: maybe
where: agtermCore/Sources/agtermCore/InputSourceLock.swift:selectionFailed
added: 2026-12-03
---
# a Lock-mode refusal mid-span drops the layout owed on leave

In `lock` mode `selectionFailed` clears `baseline` on any refused selection. That is right for a refusal at
engagement, where nothing is owed yet, and wrong for one later in the same focus span: the next refresh
re-engages with `baseline = current`, so leaving agterm restores the agterm layout (or nothing) instead of
the one selected before agterm.

Two ways in:

- enter from A, T is selected, then the configured layout changes to T2 and macOS refuses T2;
- in `switchOnFocus`, enter from A with T refused (the baseline A is kept), switch manually to B, then change
  Mode to Lock: `setTarget(T, .lock)` retries T, macOS refuses again, and Lock clears A.

Both need macOS to refuse an enabled, select-capable source, and how often that happens is unknown. Behavior
dates from #727 (00dbb240); #1161 added the second trigger. Keeping the baseline after a mid-span refusal
changes what Lock restores, so it was left out of #1161 for a separate decision.
