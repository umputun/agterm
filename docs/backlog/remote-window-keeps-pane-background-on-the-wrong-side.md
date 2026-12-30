---
worth: later
where: agtermCore/Sources/agtermCore/AppStore+Catalog.swift:reconcileCatalogPanes
added: 2026-12-29
---
# a remote window keeps a pane's background on the wrong side after a missed split and swap

Open a remote window on a session with one pane and give that pane its own background on the viewing Mac. While the
window is disconnected, split the session on the host and swap the panes. After the reconnect the old pane is on the
right, and its background is still on the left, on the new pane.

The catalog goes from [A] to [B, A] in one step. `reconcileCatalogPanes` sees a new primary, tears A down, puts B in
its place and adds A again as a fresh split. It never runs `swapPanes`, which moves the backgrounds and pane overlays.
The background was reproduced with a test on `RemoteCatalogMirror`: open [A] with a left override, then receive [B, A].
By reading the code, a pane overlay stays behind the same way.

Fix: when the row has no split and its pane is the incoming second one, add the incoming first pane as the split before
the primary is reconciled. The existing `swapPanes(allowingUnrealized: true)` branch then swaps them and the attach
refresh runs as usual. The row must have no split: with [A, C] becoming [B, A], C still holds the split slot.

No running program is lost. Clearing the left background and setting it on the right repairs it by hand. Present since
#949, found while reviewing #1504.
