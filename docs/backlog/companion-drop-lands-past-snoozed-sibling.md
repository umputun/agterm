---
worth: later
where: agterm/Views/WorkspaceSidebar+DragDrop.swift:resolveCompanionReparent
added: 2026-12-18
---
# a drop on a companion lands past a snoozed sibling

Under a parent with companions A, H, B where H is snoozed, dragging a companion from another group onto A should
place it right after A (sidebar.md, Companions). Validation computes the right full slot (1), but the drop is
retargeted to the parent row with the visible gap (1) as its highlight, and `acceptDrop` resolves that gap again
through `SidebarDrop.fullSlot([0, 2], 1)`, which gives 2. The session lands after H, which shows only once H
returns: A, H, moved, B.

Fix: keep the original companion row as the drop item for an on-item drop, as the flagged-tree path already does,
or carry the resolved full slot through acceptance instead of re-deriving it from the visible gap.
Surfaced by revmux round 2 on the session-snooze branch (#1274).
