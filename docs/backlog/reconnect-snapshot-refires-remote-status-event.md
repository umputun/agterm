---
worth: maybe
where: agtermCore/Sources/agtermCore/AppStore+RemotePresentation.swift:applyRemoteSnapshotStatus
added: 2026-12-17
---
# a viewer re-fires a remote row's status event on every reconnect

When a remote stream drops, `withdrawRemoteReplicas` replaces the bridged glyph with the row's own remaining activity,
usually idle, and emits that status event. The reconnect snapshot then re-applies the origin's status through `applyRemoteSnapshotStatus` →
`applyRemoteStatus` → `setAgentIndicator`, which emits a fresh `completed` (or `blocked`) event for a turn the
origin already reported. An `on status` hook on the viewer runs again on every network blip, and on every origin
restart once completions persist there (#1264).

Withdrawing the glyph on disconnect is deliberate (a glyph outliving the stream that fed it describes nothing), so the
fix is a design call: whether a re-applied status with the origin's unchanged `changedAt` emits no event, and whether
the withdrawal's own status event should fire at all. Surfaced reviewing #1264.
