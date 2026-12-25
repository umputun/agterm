---
worth: later
where: agtermCore/Sources/agtermCore/AppStore+Catalog.swift:refreshCatalogBinding
added: 2026-12-25
---
# a remote status stays unmatched when the catalog adds its pane

A remote window's catalog and presentation streams reconnect independently. Add a split on the host while the window
is disconnected, block an agent in the new pane and hide the split. If the presentation snapshot arrives first,
`applyRemoteStatus` finds no local pane for the status and records its owner as unknown. The catalog then adds the pane
and `refreshCatalogBinding` updates the binding, but nothing resolves the status again.

The session shows the blocked mark, yet a visit and attention navigation both leave the left pane showing, and
ordinary typing in the right pane does not clear the status. An auto-reset status can clear on the first visit without
showing its pane. It lasts until another status update, or a reconnect that reloads the status once the pane is known.

Fix: keep the host's pane identity with the bridged status and resolve it again when the binding changes, without
counting that as a new status write. Found by reading the code while reviewing #1448, not reproduced.
