---
worth: later
where: agterm/AppActions+SidebarExpansion.swift:expandAllWorkspaces
added: 2026-12-24
---
# sidebar expand and collapse do nothing while the sidebar is hidden

`agtermctl sidebar expand` and `sidebar collapse` answer ok and change nothing when the target window's
sidebar is hidden. `expandAllWorkspaces(in:)` and `collapseOtherWorkspaces(in:)` only post a notification,
and the sidebar coordinator that handles it is mounted only while the sidebar is visible.

`site/commands.html` says `--window` lets a script expand a background window's tree. With "Active window
only" on, every background window has its sidebar hidden, so that use never works there.

The single-workspace path, `setWorkspaceExpanded(_:expanded:in:)`, saves to the store first and then posts,
so it has no such problem. The bulk pair can do the same through `AppStore.setWorkspacesExpanded`.

Surfaced reviewing PR #1389, which works in the same fold code, so do it after that PR is settled.
