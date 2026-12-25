---
paths:
  - "agterm/Views/WorkspaceSidebar*.swift"
  - "agterm/Views/SidebarRowViews.swift"
  - "agterm/Views/SidebarOutlineView.swift"
  - "agterm/Views/SidebarRenameController.swift"
  - "agtermCore/Sources/agtermCore/SidebarDrop.swift"
  - "agtermCore/Sources/agtermCore/SidebarMode.swift"
  - "agtermCore/Sources/agtermCore/Reorder.swift"
  - "agtermUITests/ReorderUITests.swift"
---

## Sidebar

- `WorkspaceSidebar` is an AppKit `NSOutlineView`, chosen over SwiftUI `List` for native
  cross-workspace drag-and-drop. Its `@MainActor` Coordinator caches reference-type `SidebarNode`s so
  reloads retain identity, expansion, and selection.
- `SidebarDensity` ([[settings]]) sets row padding, indent, info-line spacing, the name's lift and the selection
  inset. Rows sit edge to edge, so the padding is the only gap between items and the selection pill shrinks with
  the row. A density change re-applies `rowHeight` and `indentationPerLevel` and rebuilds; cells are reused, so
  `viewFor` resets `titleCenter` and `SidebarInfoCellView.apply` resets `infoTop` on every configure.
- macOS 27 reserves a wider leading strip than the disclosure triangle occupies, stranding the row icon
  mid-gap. `SidebarOutlineView.frameOfCell` trims the surplus, gated on that version; its doc comment owns
  the reasoning. While the strip is reserved, `frameOfOutlineCell` is native except on an empty workspace: the
  triangle keeps its place and `handleSingleClick` reads that frame. Earlier layouts must stay untouched: do not re-gate.
  An aligned top-level leaf (Top-level sessions) is the one row placed on every version while the strip is reserved.
- `reservesDisclosureColumn` drops that strip on every version while `InterfaceElement.workspaceChevrons` is
  hidden and in the flat and plain flagged lists, which never draw a level-0 triangle. Level-0 triangles then get
  an empty frame and a companion parent's ends at its content; never hide one through
  `shouldShowOutlineCellForItem`, which makes AppKit refuse to collapse that item. A workspace row with no rows
  under it gets the empty frame with the strip kept. An in-place row edit leaves the triangle as it was, so
  `RowContent.hasRows` reloads the workspace row on its first or last session. A dropped strip also narrows
  the scroll view's left inset from 8 to 6, keyed on the flag, never the setting.
  The flat and plain lists (`listsSessionsFlat`) also start the selection pill at the row edge and their cells at 6,
  so the icon keeps the tree's 8pt padding inside it; a hidden-chevron tree keeps the 8pt pill except on rows whose
  first glyph sits at the outline's edge (Top-level sessions).
  Every workspace row menu offers Collapse/Expand Workspace through the row click's
  `toggleExpansion`, so a hidden chevron with row click off still leaves a mouse fold.
- macOS 27 hides `NSMenuItem` images under the default `preferredImageVisibility` (`.automatic`), which is
  how the Tint submenu's swatches vanished. Any menu item whose image carries meaning sets `.visible`, by key
  (`setValue(1, forKey: "preferredImageVisibility")`) while CI builds with the macOS 26 SDK, which lacks the property.

## Drag and row actions

- Session drops honor `proposedChildIndex`; `SidebarDrop.resolveSession` applies the same-parent
  downward `childIndex - 1` adjustment. A selected-row drag writes all `sidebarSelectionIDs` in visual
  order; an unselected-row drag writes only itself. `resolveSessions` removes the entire mixed-source
  block before inserting it atomically in visual order.
- Workspace rows use pasteboard type `com.umputun.agterm.workspace`, which must remain registered or
  AppKit will not call validate/accept. Do not use AppKit's proposed item/index for workspace moves:
  expanded session rows make every gap appear inside a workspace. Instead, count workspace-row midpoints
  above `draggingLocation`, ignoring sessions.
- Under a focus filter, that cursor slot is in visible space. Map it through
  `workspaceInsertIndex(visibleIndices:slot:)`: before the first visible row uses that row's full index;
  otherwise insert after the last visible row above the cursor. Give the visible slot to
  `setDropItem` for highlighting and the full-array index to `resolveWorkspace`.
- Keep all remove/insert, drop-on-row, no-op, and index-space arithmetic host-free in `SidebarDrop`;
  the Coordinator only maps pasteboard IDs and store locations.
- The sidebar panel (`SidebarPanelView`) stacks in the column's bottom inset above the footer, outside the outline
  and every selection, filter and reorder rule. Its page never becomes first responder: `refusesFocus` plus WebKit's
  private `_setShouldSuppressFirstResponderChanges:`, without which a page focusing its own element calls
  `makeFirstResponder` itself; a macOS lacking the switch sets `AppStore.sidebarPanelUnavailable` at launch.
  Text never enters it: `SidebarPanelView` turns drops off (`setDropsEnabled(false)`), and `refusesText` keeps a
  right-click on an editable element from opening the menu that offers Paste.
- The footer provides workspace creation and New Session/Open Directory. Workspace row menus repeat the
  session actions. Hover shows `workspace-add-session` only when `InterfaceElement.workspaceAddSession`
  is enabled.
- A workspace-row click toggles expansion through the outline action, excluding the disclosure frame.
  Defer by `NSEvent.doubleClickInterval` and cancel on double-click so rename does not flicker through a
  toggle. Clicks on several names within that interval are kept per workspace and applied together after the last one;
  a rename, an icon click or "+" cancels only its own workspace's. This click routing is keep-in-sync exempt.
  `GhosttyApp.workspaceRowClickExpands` (default on) gates the whole-row target only; the disclosure triangle toggles natively and stays unconditional.
  The deferred item re-reads that mirror when it fires, so turning the setting off inside the deferral
  window cancels every pending toggle.
  The row icon acts like the triangle: a click toggles at once whatever the setting, and the second click of
  a double-click arrives only as `doubleAction`, which toggles back instead of renaming.
  A workspace with no rows ignores row and icon clicks in both directions, since no triangle would show the fold; the
  menu item, the key and the control commands still fold it.
  Route the row-click toggle through `outline.animator()` so it animates
  like the triangle; a bare `expandItem`/`collapseItem` silently drops the animation. Do not gate that on
  Reduce Motion — both hit targets reach the same AppKit animation, so a gate would re-split them. Every
  other expand/collapse site stays unanimated: bulk or programmatic. Control expansion instead persists through
  `AppActions.setWorkspaceExpanded`, then posts `.agtermSetWorkspaceExpanded` to synchronize a live outline.
- A session-row click selects, then asynchronously calls `revealActiveBlockedPane` with the captured
  pre-reset indicator. Blocked/completed pane tags reveal split, scratch, or primary, unless a hidden split
  keeps the pane the user chose (see [[menu-actions]]); idle and active use
  ordinary focus and never dismiss a merely shown scratch.
- Accessibility IDs are `session-row`, `workspace-row`, `edit-field`, and `add-session`. Rename appears
  as `TextField` for sessions but `StaticText` for workspaces, so tests match the identifier across types.

## Multi-selection and flagged view

- `selectedSessionID` remains the active terminal. Transient `sidebarSelectionIDs` is normalized to
  visible order. Shift/Command selection mirrors from AppKit; `allowsEmptySelection` must stay true
  because filtered views can contain no sessions.
- Right-click inside a selection preserves it; outside narrows to the clicked row.
  Control-click takes the same `menu(for:)` path from `SidebarOutlineView.mouseDown` (issue #668), never
  `rightMouseDown`, which ignores a left-button event.
  The workspace row's `AddSessionButton` passes a Control-click up the responder chain to it, since NSButton
  would otherwise fire the "+" action.
  `sidebarSelectionTargets` filters through the visible projection. Batch move, soft close, flag,
  clear-status, and mark-for-attention operate on all targets.
- Copy Name writes `Session.displayName`, or the workspace name, to `NSPasteboard.general`. A blank
  workspace name and a vanished row both count as absent, and nothing to copy leaves the pasteboard
  untouched rather than clearing it. No control form — see `control-api.md`.
- Rename, Copy Name, Duplicate Session, New Companion, Duplicate as Companion, Convert to Companion, and Reveal in
  Finder appear only for one target. Duplicate as Companion is omitted on a page row; Convert to Companion is omitted
  on a companion row; a row attached from another host is converted by its origin. Duplicate inserts a fresh
  login-shell session immediately after the source in the same workspace, using only
  `Session.focusedCwd`. It does not copy name, command, panes, status, flag, font size, or watermark.
  `session.duplicate` provides the control form; its `tree.cwd` can differ from focused cwd when a split's
  non-primary pane is focused.
- Move to lists Top-Level Sessions first, then the workspaces, for top-level rows and batches. On a single companion row it lists the same
  workspaces, each promoting it there appended (`AppActions.promoteCompanion`; a rootless owner's Top-Level Sessions disabled), its own
  workspace included. Move Under, on a companion row only, lists the window's other top-level sessions under workspace headers, minus the
  current parent and what `canMoveCompanion` refuses.
- `SidebarMode` is per-window `.tree` or `.flagged`. `flaggedSessions` is the derived tree-order
  projection; sessions keep one owning workspace and flags survive moves but not deletion.
- Each store keeps `flaggedOrder`, the saved order the flat and plain layouts render through
  `orderedFlaggedSessions`; the flagged tree keeps tree order. `AppStore+FlaggedOrder.swift` owns order maintenance.
- Flagged mode has three layouts, chosen by the app-wide `FlaggedViewLayout` setting ([[settings]]), not per window.
  `flat` is one non-expandable outline labeled `session : workspace`.
  `plain` is the same outline labeled by session name alone, so every `== .flat` test is about the suffix
  and every `== .tree` test about workspace rows.
  `tree` renders workspace rows holding only their flagged sessions, omits workspaces with none, and drops the suffix.
  All use base terminal/split icons, status, and badge, ignore workspace focus, and show
  the tinted non-scrolling hint `No flagged sessions.` with an `Add Sessions…` link when empty.
- Session rows drag in every flagged layout; workspace rows drag only in the ordinary tree. A flat or plain
  drop is a `moveFlagged` resolved by `SidebarDrop.resolveFlaggedReorder`, and a gap arrives with no item.
  A flagged-tree drop maps its visible slot through `flaggedTreeChildIndex` into the ordinary `moveSessions`
  path and is refused when `FlaggedTree.changesView` sees no visible change. A top-level drop lands before a whole
  group: above a group's first shown member it goes before the parent the view hides, and a gap between two shown
  members of one group is refused, since the move would place it after the group. A drop ON a session row there
  keeps that row as the drop item, since `acceptDrop` reads back what `validateDrop` set.
- `SidebarScrollView.layout()` owns placement of the non-scrolling empty-state stack.
  The link calls `perform(.editFlaggedSessions, in:)`, asking `isEnabled(in:)` at the click, and declines first
  mouse so a background-window click only activates the window.
- The layout is orthogonal to `SidebarMode`, never a third case: every `sidebarMode == .flagged` check in
  `agtermCore` means "the flagged set is what is visible", which holds in every layout.
  `AppStore.rendersWorkspaceRows(flaggedLayout:)` is the one predicate for "the outline has workspace rows".
  Rendering reads `GhosttyApp.flaggedViewLayout`; navigation reads each store's `flaggedLayout` mirror, which
  `WindowLibrary` seeds before restore. `SettingsModel.applyFlaggedViewLayout` is the only setter of both.
- `Coordinator.workspaceProjection` yields the workspace rows for the ordinary tree AND the flagged tree, so
  `rebuildAndReload` keeps one expansion-restore path. Never add a parallel flagged-tree build.
- A flagged-tree header badge sums only its flagged children (`displayedUnseen(for:)`), in both the cell
  builder and the content-diff builder. `Workspace.unseenCount` sums every session and would report
  notifications from rows the view leaves out.
- The flagged tree shares `Workspace.isExpanded` with the ordinary tree, so folding a group folds that
  workspace in both. Deliberate: `tree` reports one `collapsed` per workspace, and a second folding memory
  would make every script that reads it mode-aware.
- Mode flips call `reselectIfSelectionHidden` only when the active session would disappear. Mutators
  no-op without saving on unknown/unchanged IDs and prune transient selection when rows disappear.
- Workspace rows offer Flag All Sessions / Unflag All Sessions over every session of the workspace, hidden ones
  included, disabled when it has none; `workspace.flag` is the control form.
- GUI surfaces are `flagged-view-toggle`, row Flag/Unflag, View-menu Show Flagged/Show All, Flag Session,
  Clear Flagged, Edit Flagged Sessions, the empty-state link, palette entries, and keyless built-ins
  `toggleFlaggedView`/`toggleFlag`. Clear Flagged is not a built-in and confirms unless under XCUITest.
- In tree mode, flagged rows swap to `terminal.fill` or `rectangle.split.2x1.fill`; flagged mode retains
  unfilled base icons because every row is flagged. This same-size symbol swap avoids layout shift.
  `RowContent.flagged` limits reload to the changed row.
- A remote row (`Session.remoteHost != nil`, an attached row or a remote window's) takes `cloud` instead,
  `icloud.slash` while it shows a notice, each filled when flagged as every other row icon is.
  A heavier WEIGHT marks its split, since a hidden split is state nothing else reveals and `.fill` is
  already the flag; the focused-workspace icon distinguishes itself the same way. On a filled cloud the
  bold weight is barely distinguishable, an accepted trade-off.
  The split axis is not distinguished — no cloud symbol carries both arrangements. The title bar draws
  the same `cloud` beside the host, gated by `InterfaceElement.remoteHost`.
  See [[control-api]].
- `InterfaceElement.workspaceIcons`/`.sessionIcons` hide a row kind's leading icon: `setIconVisible` zeroes its
  width and gap so the name takes the slot, on every cell configuration and, through `reapplyRowIconVisibility`,
  on `.agtermAppearanceChanged`. Everything the icon encodes goes with it; only the remote notice moves, into the
  name's tooltip, because it is the one fact with nowhere else to show.
- A row's tint (`Session.tint`, `Workspace.tint`) colors its icon and/or name through `SidebarCellView.setColors`,
  selected rows included, so every retint keeps it; `RowContent.tint` reloads that row alone. The Tint submenu
  checks an entry only when every target shares it and disables Show On unless every target is tinted.
  An untinted row counts as the last Show On pick (`Coordinator.tintPlacement`, app-wide, never persisted), which a
  menu color pick starts it on; the palette and `session.tint` keep starting on the icon.
- A session row's `SidebarProgressBar` (2 pt, under the name) is redrawn in place by `applyRowProgress`, which
  `reconcile` runs on every path, a rename in flight included: it touches no row, so it cannot detach the editor.
  It never joins `RowContent`, so a report never reloads a row. [[control-api]] Progress owns what it shows.
- A session with an info line (`session.info`, [[control-api]]) uses the `session-info-cell` identifier and a
  taller row from `SidebarInfoMetrics`: the plain row, plus one line set 1.5 points smaller with a 9-point
  minimum, lifted 6 points into the plain row's bottom padding. The title row centers in a band of plain
  row height, so the name sits where a plain row puts it. `heightOfRowByItem` and the cell read the same `sessionInfo(forSession:)` gate.
  `RowContent.info` reloads the row and calls `noteHeightOfRows`, which a reload alone does not do.
  The height change is never animated: a reload during the animation leaves the cell misplaced for good.
- `SidebarInfoCellView` rebuilds its colors on every `setColors`. A colored fragment keeps its `TintColor`
  on a selected row, as a row tint does, and uncolored text follows the selection foreground. Color emoji
  are drawn at 0.7 of the line's size, centered on cap height, because a full-size glyph reads oversized
  and low. A text-default symbol counts as emoji only with VS16, and VS15 always keeps text form.
- `AppSettings.sessionInfoDisplay` (`always`|`flagged`|`off`, nil = always) decides where the line shows,
  mirrored to `GhosttyApp.sessionInfoDisplay`. `flagged` shows it in the flagged view only. Hiding never
  clears the line. The picker takes the Settings ▸ Interface Sidebar section's last row alone.

## Projections

- A projection is a per-window named set of session ids (`sidebarProjections`) the sidebar can show in place of the
  tree (`activeProjection`), over a base `sidebarMode` of `.tree`. Control-only in v1 ([[control-api]]); in memory only.
- Two predicates and no inline spelling: `showsOrdinaryTree` (tree mode and no projection) gates everything that
  belongs to the full tree, and `projectedSessions`/`projectedSessionIDs` say what the projection shows: its listed
  sessions a snooze leaves shown, plus each such companion's parent, so it keeps the tree's shape.
  `showsOrdinaryTree` guards the focus override and reveal, `canStepWorkspaces`, the forced focus expansion and
  workspace-row drags. The flag setters and `commitFocus` skip their reselect while
  `activeProjection != nil`, since neither changes what a projection shows; close reselection counts a projection as
  narrowing.
- Members survive the loss of their session (an undoable close, a remote catalog reload) and are intersected with
  live sessions at display time; `tree` reports live members only. `set` on the shown projection prunes the
  multi-selection but never moves the selection, so a script republishing on events cannot redirect typing.
- It renders as the tree filtered: `flaggedLayout` is `.tree` under a projection, `rowFilter` (the projection's rows,
  else `flagged` in Flagged, less snoozed sessions) drives `workspaceProjection`, `displayedUnseen` and every drop
  index, and `nestsCompanions` (tree mode, so a projection too) nests companions with their `displayName` and fold
  state. Drops take the ordinary tree's paths over rendered rows; `FlaggedTree.changesView` refuses a reorder that
  moves only unlisted sessions, and a nest compares the listed companions. Focus does not apply.
  A Finder directory drop is refused, since the session it makes would not be listed.
- Every toggle leaves a projection for the tree through `AppStore.applySidebarViewMode(.toggle)`: footer, View menu,
  palette, keymap and `sidebar.mode`. `ActionContext.sidebarShowsFlaggedOnly` is `!showsOrdinaryTree`, so they read
  Show All Sessions and stay enabled with nothing flagged; `sidebar mode flagged` is what enters Flagged from one.
- A remote catalog reload that leaves no selection picks from `navigableSessions` before the whole tree
  (`RemoteCatalogMirror.selectRow`).

## Workspace focus

- Focus state is `focusedWorkspaceIDs: Set<UUID>` plus `focusEnabled`; turning the filter off preserves
  the marked set. `visibleWorkspaces` returns tree-order members only while enabled, with a defensive
  full-tree fallback. Flagged mode ignores focus.
- Route every mutation through `commitFocus(ids:enabled:)`, which clamps empty sets, avoids unchanged
  writes/saves, prunes sidebar selection, and saves:
  - `setFocusedWorkspace` replaces the set with one ID and enables it. It backs row Focus/Unfocus,
    `focusActiveWorkspace`, `Action.focusWorkspace`, and `workspace.focus on/toggle`.
  - `clearFocus` empties and disables; it backs the plain Clear Focus menu/palette item.
  - `setFocusMembership` changes one member without disturbing others.
  - `setFocusEnabled` changes only the flag; it backs the footer, menu, built-in, and `workspace.filter`.
- Reject nonexistent IDs when adding or replacing; always allow removal. Keep both fields
  `public internal(set)`.
- `soleFocusedWorkspaceID` is the only predicate for an applied one-workspace zoom. Use it for
  `isSoleFocus`, force expansion, and empty-space Finder-drop fallback. Keep target-resolution helpers
  and lifecycle helpers in `AppStore+Focus.swift`.
- Marking never enables the filter. Preserve `focusEnabled` while members remain; disable only when the
  last member leaves. This lets users build a set while the full tree stays visible.
- `focusEnabled && focusedWorkspaceIDs.isEmpty` is forbidden:
  1. enabling an empty set is a no-op and the footer toggle is disabled;
  2. removing the last member disables;
  3. restore prunes stale IDs and disables if none remain.
- The complete row-visibility contract is
  `sidebarVisible && ((sidebarMode == "tree" && activeProjection == null && (!workspaceFilter || focused)) ||
  (activeProjection != null && one of its sessions is listed in that projection and survives snooze filtering) ||
  (sidebarMode == "flagged" && sidebarFlaggedLayout == "tree" && one of its sessions is flagged and survives snooze
  filtering))`.
  Do not shorten it, and keep the parentheses: focus restricts the ordinary tree only.
  `focused && workspaceFilter` fails when filtering is off, while `!workspaceFilter || focused` ignores
  hidden-sidebar and flat-list rendering.
- Selecting outside the applied set disables filtering but preserves membership. Creating a visible
  workspace while filtering adds it to the set. Background `session.new --no-select --create-workspace`
  and `workspace.new --collapsed` opt out. Removal prunes membership and disables on empty.
- Pending-close undo and Reopen Closed Item restore membership but never `focusEnabled`; the flag is
  current window state, not restored-item state. This avoids a three-second pending snapshot overriding
  a newer toggle and a shared, indefinitely persisted `RecentClosedWorkspace` from window A changing
  window B. Restoring the last removed member therefore returns with filtering off until explicitly enabled.
- Both `PendingWorkspaceClose` and `RecentClosedWorkspace` store only `focusMember`. The recent field is
  optional because missing required keys would make `RecentClosedStore.load()` discard the entire legacy
  list; nil means unmarked. Keep both restore legs because pending state expires after three seconds.
- `foldingPendingCloses` ORs absorbed `focusMember` values into a replacement close. The live set has
  already lost the first membership, and recent-close deduplication overwrites by workspace ID.
  `rebuiltWorkspaceShell` lacks membership input and also serves session reopen, so it must not restore it.
- Marked workspace rows use the same `square.grid.2x2` at `.black` weight, not a fill: fill identifies a
  flagged session, weight identifies focus membership. The 16x15 black image and 15x14 regular image sit
  in a fixed 16x16 `NSImageView`, so the 1pt size difference does not move layout. Render membership even while filtering
  is off. `RowContent.focusMember` limits reload to that row.
- `focus-filter-toggle` replaces the deleted single-workspace pill. It uses a filled grid when active,
  manual 0.35 opacity and disabled state when the set is empty, and accessibility value `on`/`off`.
  It remains usable while filtering is off and is gated by `InterfaceElement.focusFilter`.

## Navigation and selection

- `navigableSessions` is the shown projection's members, else flagged sessions in flagged mode, sessions of visible
  workspaces in filtered tree mode, otherwise all sessions, less what a snooze hides. All next/previous/first/last and attention navigation use this live
  set; next/previous wrap, and missing/invalid selection chooses its first item.
- The same scope drives `session.go`, menu/palette navigation, Ctrl-Tab candidates (while preserving MRU
  order), and the Ctrl-P session palette. This supersedes global navigation that revealed hidden targets.
- `selectSession` calls `disableFocusIfSelectionOutsideSet`. An explicit hidden selection, notification,
  move, or close disables filtering but keeps the set, keeping active session and
  `currentWorkspaceID` visible. It is a no-op while filtering is off, selection is nil/in-set, mode is
  flagged, or a projection is shown; flagged mode is cross-workspace and sticky.
- Narrowing calls `reselectIfSelectionHidden` from `commitFocus`, `setSidebarMode`, both flag setters, and
  the end of restore after MRU seeding. Choose the most recent navigable session, then the first. Nil
  selection stays nil; with an empty visible set the selection stays unless a snooze hides it, which moves it to the
  most recent session still shown in the whole tree, else to none.
- Snoozed sessions split selection into two kinds of caller. An explicit open goes through `AppStore.openSession`
  (or `wakeForOpen` where the caller writes the selection itself), which wakes a delivery-held target and the snoozed
  parent still hiding it; a remote-window or attached row is woken on this Mac like a local one.
  Explicit: a sidebar click, ⌃P, Ctrl-Tab, the Dock menu, the Recent popover, the attention palette and bell,
  banner clicks, session links, the dashboard cell and `dashboard --target`, `session.select`, `session.search`,
  `session.type --select`, `visitAttached`, Convert to Companion and pending-close undo asked on this host, and every
  Recent Closed reopen, which also drops the reopened sessions' snoozes. A convert or undo a catalog viewer asks for
  (a Mac's server window, `CatalogIntent.operation` on agterm-server) leaves a snooze that holds its target in place.
  `dashboard --target` wakes only the sessions left after expansion and the cell cap, and `--mru` wakes none.
  Everything else is automatic and never wakes: `followSession` for overlay, page and scratch `--follow` (an attached
  row's included) and a server window's create-then-select (`selectWhenShown`) refuses a hidden session or one under a
  snoozed parent, `addSession` never selects under a snoozed parent, close and workspace reselection,
  `selectWorkspace`, mirror reconciliation and history steps skip hidden sessions, a mirror keeps a nil selection once
  its window has shown rows (only an empty window or a removed selection takes the saved or first row), and auto-follow takes its targets from `attentionSessions`. `repairSnoozeHiddenSelection` runs after a snooze hides the
  selected session or a move takes it under a snoozed parent. Anything else that hides it (an episode ending, a close,
  promotion, a nest or move of other sessions, a catalog update that moved none of the selected row) holds it through
  `holdSnoozeHiddenSelection` until the user leaves it; a return or a mode change never moves the selection.
- Move Under lists no snoozed parent, and a nest or companion drop onto a snoozed parent is refused; the control
  move is not, and the moved session inherits the snooze.
- Known gaps are intentional: background `addSession(select: false)` and non-active `moveSession` can
  populate an empty visible set without selecting it. Explicit selection of an unflagged session while
  flagged also remains invisible rather than forcing a mode change.
- Terminal focus needs no app bridge: `TerminalSurfaceHost.updateNSView` resigns inactive surfaces and
  `focusIfNeeded` claims the active one. Auto-follow alone posts a pane-specific notification.

## Reconciliation and expansion

- `TreeShape` reflects the `workspaceProjection` rows wherever workspace rows render, and one stable
  `flaggedShapeID` group under the flat flagged list. Mode and effective-layout changes always rebuild; the
  effective layout is nil under the ordinary tree, so a setting change there rebuilds nothing.
  `ViewKey` (mode, effective layout, shown projection) is what a switch compares, so moving between two projections
  rebuilds and reveals the selection like a mode flip.
  Observation must read mode, `activeProjection`, `sidebarProjections`, both focus fields, `flaggedOrder`, and every
  session flag: membership redraws icons; enabled
  state reshapes the tree. The layout is not observable and arrives on `.agtermAppearanceChanged`.
- `rebuildAndReload` records what it rendered (`lastView`, `lastShape`, the row-content
  snapshot) itself, not `reconcile`: the mount builds directly, and an unrecorded first build makes the next
  reconcile rebuild for a change that never happened.
- A rebuild that only adds or removes session rows under unchanged containers, each visible and expanded or the outline
  root, edits them in place in every layout instead of `reloadData` (`WorkspaceSidebar+RowInsertion.swift` owns why);
  the mount, a metrics change and anything else reload fully.
- A mode or layout switch moves the selected row, possibly under a collapsed workspace, while the selected id
  stays the same. `rebuildAndReload` compares against the previously rendered mode and layout before
  overwriting them and clears `lastRevealedSelection` only for that switch, so the next `syncSelection`
  reveals it with persistence suppressed. No other rebuild may clear it, or a deliberate fold reopens.
  `appearanceChanged` calls `syncSelection` after `reconcile` because that path never reaches `updateNSView`.
- A reload under an open rename detaches its field editor, and a detached standard editor that takes a mouse-down
  spins TextKit 2 on the main thread. While `SidebarRenameController.isRenameInFlight` (editing, committing, or a
  mouse-down still tracking in the editor), rebuilds, row reloads, metrics, selection sync and focus hand-back
  wait for `flushDeferredRenameUpdates`, and `SidebarNameFieldEditor` ignores a mouse-down once detached.
  Renaming another row commits the open edit first; a repeat for the edited row keeps it. End-editing commits to
  the row `beginEditing` recorded, since collapsing its workspace takes the field's row away mid-edit.
- Track expansion independently in `expandedWorkspaceIDs`. `NSOutlineView` drops expansion when items
  leave the data source, so expand/collapse delegate callbacks and `expandAll` update the set and
  `rebuildAndReload` reapplies it after flagged-mode round trips, where the flat list drops every workspace
  node and the flagged tree drops the ones holding nothing flagged.
- Expand Workspaces opens all. Collapse Workspaces closes all except the current workspace, which it
  shows open and scrolls visible when listed; that one keeps its saved fold, so it can still fold behind the selection.
  Collapse/Expand Workspace (singular, `toggle_workspace_collapse`) folds the active one alone,
  which is the row those two never fold; it routes through `AppActions.setWorkspaceExpanded(_:expanded:in:)`,
  the same persist-then-notify path as `workspace.collapse`/`.expand`. Scope notifications by the target `AppStore` object so only that window's Coordinator acts.
  Both no-op under the flat flagged list. In either tree layout they apply to all workspaces, including
  those the view omits. Menus/palette target frontmost; `sidebar.expand`/`sidebar.collapse` resolve
  `--window` and can target background windows.

## Top-level sessions

- The root container has no row: `workspaceProjection` yields it first and the Coordinator lists its session nodes as
  level-0 rows ahead of the workspace rows.
- A root parent and its companions: without the disclosure strip the parent's triangle has no room, so
  `SidebarOutlineView.rootBlockShift` indents them one step instead of reserving the strip. With the strip the parent
  stays level with the workspace rows and, while both workspace glyphs show, `selectionMinX(atRow:)` starts its pill
  at 0, over the triangle.
- A root leaf (an outline row with no children) follows the same layout while both workspace glyphs show. Once either
  is hidden (`alignsTopLevelLeaves`), the leaf's icon lines up with the workspace row's first visible glyph, the
  chevron, the workspace icon or the name, on every version: under the chevron its x comes from AppKit's native
  level-0 triangle frame, never a constant. It keeps that column while every workspace is empty and draws no triangle.
  While a top-level session draws a disclosure triangle in the current tree, the leaf keeps the sibling icon column
  instead, since a leaf under that chevron reads as its parent; `triangleAnchor`, refreshed by every full reload,
  answers it, and a first or last companion always reloads fully (`rowLayout`).
  Hiding either glyph re-tiles through `applySidebarMetricsIfChanged`, not only the cells.
- A row whose first glyph sits at the outline's edge (`overhangsLeadingEdge`: a top-level session while either glyph
  is hidden, and a companion parent at any level while chevrons are hidden) starts its pill 4pt into the scroll view's
  left inset. `SidebarRowView` draws that pill in an unclipped `CAShapeLayer`, since its own drawing stops at its
  bounds; widening the row through `rect(ofRow:)` instead misplaces its disclosure button, which AppKit positions
  against its internal row origin. A drop target draws its pill in the row, trimmed at the edge, under AppKit's drop
  feedback.
- A gap among the level-0 session rows, the one above the first workspace row included, drops into the root
  (`SidebarDrop.isRootGap`); workspace drags count only named workspace rows (`namedWorkspaces`), offset by the
  root block's row count for the highlight.
- The root is a focus member like a workspace: hidden under an applied filter unless marked, marked from a root
  session's row menu, the View menu or the focus editor.

## Companions

- In the ordinary tree and a projection a companion row nests under its parent's row (`sessionNodes(for:)`); every
  flagged layout lists companions unindented as `parent › companion`, since it hides part of the tree.
  `TreeShape.parentIDs` carries the nesting, so a regroup rebuilds.
- `expandedParentIDs` tracks open parents the way `expandedWorkspaceIDs` tracks workspaces: only a genuine
  toggle persists, through `setSessionExpanded`. A selection reveal opens the workspace, then the parent, with
  persistence suppressed. `applyParentExpansion(under:)` re-applies parents when their workspace opens.
- A folded parent shows `companion-marker` for the companions `companionsByStatus` returns, beside its own glyph and
  badge, tinted by the first one's status color (its `--color` override included) and labeled with each name and status.
  Ties go to sidebar order, never to `statusChangedAt`, which observation ignores. `RowContent.foldedAttention` reloads
  it on a companion's change and `reapplyStatusGlyphs` on a Settings color change. Unread alone shows no marker.
  `companionsNeedingAttention` stays public for agterm-linux's sidebar snapshot.
- In the ordinary tree one dragged companion moves under another top-level session (`SidebarDrop.companionReparent`):
  a drop on that row puts it first in the group, a gap in another group at that gap, a drop on another group's
  companion right after it, and each asks `canMoveCompanion`. Within its own group it reorders among its siblings. Dropped on a workspace row or
  in a gap among top-level rows, the root's included, it becomes top-level there (`resolveCompanionPromotion`, asking `canPromoteCompanion`),
  and so do several companions, in sidebar order: each lands before the top-level row at that slot (`promotionAnchor`), while a
  server window sends the original slot's placement, in reverse when it is an after-anchor.
  Several companions dropped in a gap within a group or on a companion keep the sibling-only rule and ask `canMoveSessions`;
  on the center of a top-level row they nest.
  A drag holding a top-level session nests only on such a center. Either way every dragged row is top-level or every one a companion,
  and they land first in its group in sidebar order, a top-level one with its own companions
  (`AppActions.moveCompanions`: slots from `nestSlots` locally and on attached rows, while a server window sends the
  rows in reverse at one mapped index); a refused nest refuses the drop rather than reordering. No flagged drag changes a parent: the flagged tree keeps
  siblings, and the flat and plain lists reorder `flaggedOrder` (`moveFlagged`). Move Under is the reparenting path there.
- `syncSelection` reveals on a change of the selected row's parent or workspace as well as of the selection, so a
  session moved into a folded group stays in view.
  A `reveals: false` open (`AppStore.suppressesReveal`) holds every reveal off until another selection or a parent
  change, a mode switch's included; an expand re-syncs only such a held selection, so its row gets its highlight.
- Companion rows keep the `session-row` identifier with accessibility label `companion`; the value stays the name.
- Convert to Companion, a companion move, a promotion and a parent's close can change a `parentID` after creation. A recorded parent can therefore be
  a companion by the time its child reopens: both session restore paths and a workspace reopen resolve it through
  `groupRoot(of:)` (`placeReopenedCompanions` joins a companion to a parent open elsewhere), and Recent
  Closed's `restoresSession` finds a parent inside a closed group or workspace, not only as an entry's root.
  A group hard close finalizes the parked companions of every member, not only of the closed parent.
- `session.collapse`/`.expand` mirror the workspace pair: `AppActions.setSessionExpanded` persists, then posts
  `.agtermSetSessionExpanded`, which updates `expandedParentIDs` even when no nested row is shown and drives a
  visible row under suppression. It posts on an unchanged value too, since a reveal may have opened the row.

## Persistence

- Optional snapshot fields preserve legacy decode without a version bump: `SessionSnapshot.flagged`
  defaults false, `sidebarMode` tree, focus IDs empty, focus disabled, and `WorkspaceSnapshot.collapsed`
  false/expanded.
- `focusedWorkspaceID` remains decode-only. When the new IDs key is absent, migrate a legacy ID to a
  one-member enabled set; the new key wins. Encode IDs in tree order, then intersect them with restored
  workspaces through `restoreFocus`.
- Store `collapsed` as the inverse of `isExpanded` and only encode true, keeping all-expanded snapshots
  byte-compatible. Seed `expandedWorkspaceIDs` from the model in `makeNSView`.
- Persist only genuine user toggles through per-workspace `setWorkspaceExpanded` or one
  `setWorkspacesExpanded` save. Wrap programmatic expansion/collapse during restore, rebuild, selection
  reveal, and sole-focus force expansion in `suppressExpansionPersist`.
- Force expansion only for a sole focused workspace. For a multi-workspace set, repeatedly expanding
  every member after tree changes would undo deliberate collapses and diverge from `tree` read-back.
- A reveal opens a saved-folded group without changing the saved fold, and the group is open only while it holds a
  selected session: on each selection move `foldBackAfterMove` closes `AppStore.leftRevealedGroupIDs`
  (`WorkspaceSidebar+Reveal.swift`). The multi-selection and, in the ordinary tree, a sole focused workspace count as
  holding it, and a workspace a successful drop opened stays until the next move.
  Within `NSEvent.doubleClickInterval` of a click on a session or workspace row, its "+" included, any move folds only after
  that interval, and waits out a drag, a rename and a pending workspace-name click, since rows moving under the pointer
  would take the second click. Until then Visible steps still enter the group, which is still shown.
  Outside that interval a keyboard or control move folds at once when no drag, rename or workspace-name click is pending.
  A name click applies what it asked for when it was made, saving it even when a selection move already opened the row.
