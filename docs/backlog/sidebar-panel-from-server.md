---
worth: maybe
where: agtermCore/Sources/agtermCore/CatalogRoot.swift:HeadlessCommandPolicy
added: 2026-12-16
---
# sidebar panels opened from agterm-server or another Mac

The sidebar panel (https://github.com/umputun/agterm/discussions/1256) shipped Mac-owned: a remote window shows this
Mac's own panel, agterm-server refuses the `sidebar.panel.*` commands (`HeadlessCommandPolicy.physicalWindowCommands`),
and a script on another Mac opens a panel only in that Mac's windows, never in the windows viewing its sessions.
Eugene approved that exception for v1.

A server-origin panel would let a script on the host put its page into every Mac window viewing that host's catalog.
It needs the remote owner work `window-overlay.md` describes (an owner-held page channel and reservation independent
of any row, served content over page-serve), a rule for which panel wins when the viewing Mac has its own, and a
capability check so an older viewer refuses rather than drops it.
