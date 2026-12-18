---
worth: yes
where: ios/App/Views/SessionActionSheets.swift:NewSessionSheet
added: 2026-12-17
---
# New Session shows Loading workspaces forever when the catalog was refused

After a final refusal or repeated unreadable snapshots, `MacFeed` keeps the window listed with `fresh` false
and a refusal. `HostSessions.availability` still serves New Session, the sheet filters the stale catalog out,
and with no other window it shows "Loading workspaces" with Create Session disabled indefinitely. Fix: show the
catalog's refusal when no usable destination remains, and keep the spinner for catalogs still loading.
