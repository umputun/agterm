---
worth: later
where: agterm/Views/SidebarOutlineView.swift:reservesDisclosureColumn
added: 2026-12-24
---
# the rules and the guide need an update once empty workspaces lose their triangle

https://github.com/umputun/agterm/pull/1407 hides the disclosure triangle on a workspace with no rows, on the Mac and
the iPhone. Its review asks that a click then no longer folds or unfolds such a workspace. The idea is accepted, so
these go in with or right after the merge; if the PR is closed unmerged, drop this item.

- `CLAUDE.md` and the `updates` paragraph of `.claude/rules/settings.md` name the update button as the only Settings >
  Interface element shown by state. Add the workspace triangle as the second exception.
- `site/docs.html` says a click on a workspace's icon or row, or a tap on the phone, folds it: the sidebar list (the
  icon line and the PR's own new line), the iPhone section and the row-click setting. Say that an empty one does not.
- The `reservesDisclosureColumn` comment says the flag is false when no level-0 row draws a triangle. That is untrue
  when every workspace is empty: the strip stays, so a first session never shifts the rows.
