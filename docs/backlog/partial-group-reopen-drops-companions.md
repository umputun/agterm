---
worth: later
where: agterm/Control/ControlServer+AttachedRecent.swift:reopenAttached
added: 2026-12-23
---
# retrying a partly attached group reopen leaves its companions out

When the origin no longer lists the parent session, reopening it from Recent Closed asks the origin to reopen its
entry, which can bring back a whole group: the session and its companions.
`reattach` then attaches each one. If a companion fails to attach after the parent attaches, for example on a failed
ssh lookup, the entry stays for another try, but the group's session ids lived only in that call.
A failed listing right after the origin reopened the group loses them too.

On the retry the origin already lists the parent, so `reopenAttached` passes only that id on.
With the parent shown, the reopen counts as complete, reports success and removes the entry, and the companion never
appears here.
Following does not add it either: attaching the parent calls `baselineCompanions` with the companions the origin has
at that moment, which marks them as already handled.

A missing terminal companion keeps running on the origin and can be attached through File ▸ Attach Remote.
That picker leaves page companions out; a page needs `agtermctl zmx attach HOST PAGE_ID` in the window showing its
attached parent.
A fix has to keep the reopened ids with the entry until every one of them is attached.

Surfaced reviewing PR #1366 and deferred because it needs an attach to fail partway and has a way around it.
