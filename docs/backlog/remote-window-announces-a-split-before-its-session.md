---
worth: later
where: agtermCore/Sources/agtermCore/AppStore+Catalog.swift:addCatalogSplit
added: 2026-12-30
---
# a remote window announces a split before the session that has it

When a remote window first lists a session that already shows a split, `addCatalogSplit` emits `pane.split` before
the session joins its workspace and before its `session.created`. `emitPaneVisibility` finds no workspace for it, so
a hook on that event gets an empty workspace id. A split added later to a listed session is announced correctly.

Fix: when the session is being inserted, emit its `pane.split` after `session.created`; keep the event where it is for
a session already in the tree. v0.50.0 has it too. Found by reading the code while reviewing #1507, not reproduced.
