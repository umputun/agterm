---
worth: later
where: agtermCore/Sources/agtermCore/RemoteRespawn.swift:observe
added: 2026-12-26
---
# a newly attached pane can miss its origin's restart while only the status stream is down

On a session attached from another Mac, `RemoteRespawnBook` keeps the last restart count per local pane. A pane that
attaches later, because the origin added a split or a closed pane was brought back with ⌘D, gets a new local id and no
count of its own. If the origin restarts that pane while the presentation stream is down but the pane's own ssh is up,
the attach exits, the restart frame is missed, and the reconnect snapshot becomes the first count for the new id.
`due` then sees nothing newer, so the pane stays on its ended screen although the replacement is running.

Fix: keep the origin's latest count by daemon for the row and give it to the new pane in
`AppStore+RemoteLayout.swift:addOriginSplit`'s attach path; the held-exit and retry state stays with the new id.
The count carries the origin's epoch, and a daemon missing from the reported counts means zero.
Found by reading the code while reviewing #1457, not reproduced. The gap is older than that PR, which only added
returned panes to it.
