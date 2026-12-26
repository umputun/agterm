---
worth: later
where: agtermCore/Sources/agtermCore/AppStore+Catalog.swift:reconcileCatalogPanes
added: 2026-12-25
---
# a remote window's split hidden before its right pane starts may never connect

In a remote window, show a split on the host and hide it again before the viewing Mac has started its right pane, with
the left pane focused there. The catalog applies the hide at once through `setSplitVisibility`, the deck unmounts the
right pane, and nothing starts its attach. The pane stays unconnected on the viewer until the split is shown again;
the host's own shell is not affected.

A session attached on its own already waits: `applyRemoteLayout` holds the hide until both panes run, and
`applyMissedHide` applies it then. Copying only the wait would leave the split shown for good, because
`applyMissedHide` reads the presentation layout, which catalog sessions never get.

Fix: apply the latest catalog state again once the pane is realized, or set `hiddenSplitToStart` so the deck starts the
hidden pane unseen, as it does for a reopened session. Found by reading the code while reviewing #1446, not reproduced.
