---
worth: maybe
where: agtermCore/Sources/agtermCore/WindowLibrary+RecentClosed.swift:reopenRecentClosedUnrecorded
added: 2026-12-17
---
# reopening a companion during its parent's undo grace clears the parent's completion

A companion closed on its own, then its background parent soft-closed while showing an `autoReset` completion: reopening
the companion from Recent Closed within the parent's 3-second grace reopens the parent first, which undoes the pending
close and selects the parent, then restores the companion and selects it. The selection observer treats the parent as
left and clears its completion, though nobody looked at it. After the grace the parent is rebuilt from its snapshot,
which carries no completion, so only the grace window is affected.

The fix changes how the recursive reopen moves the selection (put the original selection back under
`restoringSelection` before the companion takes it, or reopen the prerequisite unselected) and its failure path.
Surfaced by the review of the departing auto-reset clear.
