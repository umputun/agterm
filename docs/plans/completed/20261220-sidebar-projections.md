# Sidebar projections (control API and CLI)

## Overview

- A sidebar projection is a named set of sessions a caller supplies; the sidebar shows only those sessions, under
  their real workspace rows, in tree order. A window holds several and switches between them.
- It turns "active agents", "waiting for me" and "recent activity" into scripts: a hook or custom command computes
  the set and publishes it, and agterm never learns why a session is in one.
- Requested by a user after the phone's All/Flagged/Recent filters; v1 is control API and CLI only. v2 (not this
  plan) adds the UI: make a projection from selected sessions, a toolbar button, a picker, phone parity.

## Context (from discovery)

- Spec: the settled design page (decisions in the table below), written during the brainstorm.
- Core: `AppStore.swift` (`setSidebarMode` at 835 with its equal-mode guard), `AppStore+Focus.swift`
  (`navigableSessions`, `reselectIfSelectionHidden`, `disableFocusIfSelectionOutsideSet`, `currentWorkspaceID`),
  `AppStore+CloseReselection.swift`, `AppStore+Status.swift:135` (`statusSince` set only on a real change,
  `statusChangedAt` restamped on every write), `AppStore+Catalog.swift:283` (catalog refresh calls `setFlag`).
- Control: `ControlProtocol.swift` (`sidebar.mode` and siblings), `ControlDispatcher.swift:610`,
  `ControlTree.swift` (`sidebarMode` read-back), `ControlProjection.swift` (`ControlSessionNode`, exposes
  `statusChangedAt` only), `agtermctlKit/MiscCommands.swift:776`, `agterm/Control/ControlServer+AppCommands.swift`
  (`setSidebarViewMode` acts on `library.activeStore` only).
- Sidebar: `agterm/Views/WorkspaceSidebar+FlaggedLayout.swift` (`workspaceProjection`, `displayedUnseen`,
  `rendersWorkspaceRows`), `WorkspaceSidebar+DragDrop.swift` (`flaggedTree` at 205, `flaggedIndices` at 223 and 404, companion drop rules at 215),
  `WorkspaceSidebar.swift` reconcile and `TreeShape`.
- Toggles: `agterm/agtermApp+Menus.swift:369`, `PaletteCatalog.swift:291,390`, `WindowContentView.swift:799-809`
  (`flagged-view-toggle`), built-in `toggleFlaggedView`; all are two-state today and disabled with zero flags.
- Remote: `RemoteCatalogMirror.swift:320-334` reconciles the same store and applies saved state once;
  presentation frames carry the origin's `changedAt` only, and a viewer's catalog requests no activity, so no
  origin `statusSince` reaches this Mac.
- `sidebarMode == .tree` sites that mean "ordinary tree": `canStepWorkspaces` (`AppStore+Focus.swift:185`),
  `sidebarShowsWorkspaceTree` (`AppActions+Palette.swift:27`), `nestsCompanions` (`WorkspaceSidebar+Companions.swift:24`),
  forced focus expansion (`WorkspaceSidebar.swift:663`), `SidebarDrop.resolveDirectoryWorkspace` (`SidebarDrop.swift:22`),
  the workspace drag guard (`WorkspaceSidebar+DragDrop.swift:24`), close reselection's `narrowed`
  (`AppStore+CloseReselection.swift:30`), `showsSessionInfo` (`WorkspaceSidebar+RowRendering.swift:52`).
- Line limits (1000): `agtermctlKit/MiscCommands.swift` 994, `WorkspaceSidebar.swift` 998, `AppActions.swift` 993,
  `Control/ControlServer.swift` 988. Edits there stay net-zero or move into extensions.
- Page bridge: `HtmlBridge.withDefaults` already writes a page's window into `args.window` for `sidebar.mode`,
  which the server ignores today.
- Rules: `.claude/rules/sidebar.md` (flagged view, focus, navigation, reconciliation), `.claude/rules/control-api.md`
  (dispatcher-first commands, read-back, skill and site sync).
- Prior art: `cookbook/flag-recent-agents` approximates Recent with flags and `statusChangedAt`.

## Decisions carried from the draft

| Decision in the design page | Status | Reason |
|---|---|---|
| Per-window storage, like `sidebar mode` and focus | kept | hooks get `AGT_WINDOW_ID`; app-wide lists from two windows would overwrite each other |
| Membership is real session ids, at most once per projection, a session may be in several | kept | |
| Workspaces are the only groups; members show under their real workspace rows | kept | Eugene's pick |
| Tree order, reusing Flagged's tree layout path | kept | Eugene's pick |
| No query language and no script runner; hooks and custom commands publish | kept | |
| Identical write is a no-op | kept | a `tree.changed` hook cannot loop |
| Flagged untouched: flags, `flaggedOrder`, layouts, drag rules, focus | kept | |
| One snooze-filtered order feeds outline, navigation, batch targets, close fallback; attention list stays global | kept | |
| Explicit switch reselects; republish, timer, flag or focus change never moves the selection | kept | |
| Remote windows work by this Mac's ids; headless server has no sidebar | kept | |
| In memory only; sidebar returns as Workspaces after relaunch | kept | Eugene's pick |
| No UI at all in v1, no name label | kept | Eugene's pick, knowingly against the state-the-user-cannot-see rule |
| Expose `statusSince` in `tree` plus a cookbook Recent recipe | kept | Eugene's pick |
| Phone keeps its own filters | kept | Eugene's pick; phone parity comes with v2 |
| Remote `statusSince` | added | Eugene's pick: the origin's stamp travels beside the status in the presentation frames |
| `set` takes JSON on stdin | changed | ids as positional arguments: scripts already build them with `jq -r`, and an empty list is no arguments |
| Every existing toggle returns from a projection to Workspaces, even with zero flags | kept | codex review |
| Active projection transient over base `.tree`; mode compare covers A to B and tree to tree | kept | codex review |
| `sidebar mode` gains `--window` | kept | `show` can target a background window; an HTML page's `sidebar.mode` keeps acting on the frontmost window (see Behavior change) |
| Focus ignored until return; `setFlag`/`commitFocus` callers guarded | kept | codex review |
| Remote: keep ids through detach and reload, intersect with live sessions | kept | codex review |
| Session drops reuse Flagged's filtered mapping with membership; workspace drags and Finder imports off | kept | codex review |
| Companion without its parent shows unindented as `parent › companion` | kept | needs the flagged-tree predicate below: under base `.tree` the code would nest and label as the ordinary tree |

## Development Approach

- **testing approach**: Regular (code first, then tests)
- complete each task fully before moving to the next; make small, focused changes
- tests follow CLAUDE.md "Tests", which overrides the general rule of a test per function: add a test only where a
  named user failure has nothing else to show it, write it in `agtermCore`, keep each well under half a second
- run the touched tests after each change; the gates run once at the end
- **CRITICAL: update this plan file when scope changes during implementation**

## Testing Strategy

- **unit tests** (`agtermCore`, Swift Testing), only for the failures named in each task:
  input reaching the wrong session (navigation scope, a republish redirecting typing), a hook loop (identical write),
  a remote reload losing a projection, and a close selecting a hidden neighbor.
- **UI tests**: none added; XCUITests are outside the gate and need Eugene's go-ahead.
- **gates**: `make test`, `make test-app`, `make lint`, and `make test-ios` because `agtermCore` changes; run once,
  in Task 4.

## Progress Tracking

- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix, blockers with ⚠️ prefix
- update the plan if implementation deviates from scope

## Solution Overview

- `AppStore` gains per-window projections (`name → Set<UUID>`) and an optional active name, both in memory.
  `sidebarMode` stays `.tree` underneath an active projection, so a save while one is shown restores Workspaces and
  the ~25 `sidebarMode == .flagged` checks keep their meaning.
- Two predicates carry the rest. "Sessions the sidebar shows": under a projection, tree-order sessions whose id is a
  live member, minus snoozed ones, ignoring workspace focus; `navigableSessions`, close fallback and sidebar
  selection targets read it. "Ordinary tree": `sidebarMode == .tree && activeProjection == nil`; every `.tree` site
  listed in Context that means the full workspace tree reads it instead of the raw mode.
- The sidebar renders a projection through the flagged tree's path (member-only workspace rows, unindented
  companions labelled `parent › companion`, filtered session drops), forced regardless of `FlaggedViewLayout`.
- Three new control commands plus `--window` on `sidebar mode`, and read-back on `tree`.

## Technical Details

- Store state (stored vars in `AppStore.swift`, `public internal(set)`): `sidebarProjections: [String: Set<UUID>]`,
  `activeProjection: String?`. Neither is in `Snapshot` or `RemoteWindowViewState`. Methods live in
  `AppStore+Projection.swift`.
- `setProjection(_ name:, sessions:)`: validates the name (non-empty, at most 64 characters) and every id against the
  store first, then returns unchanged when the set is equal; otherwise replaces atomically. It never activates. When
  the name is active it prunes sidebar selection without reselecting, so a narrowed-then-widened set cannot revive a
  hidden batch target (`AppStore+SidebarSelection.swift:25-34`) and never moves the selected session.
- `showProjection(_ name:)`: unknown name errors; showing the already-active name is a no-op; otherwise sets
  `sidebarMode = .tree` and `activeProjection = name`, prunes sidebar selection, `reselectIfSelectionHidden`.
- `deleteProjection(_ name:)`: unknown name errors; deleting the active one returns to Workspaces with reselect.
- `setSidebarMode(_:)`: the guard compares mode AND active name; any call clears `activeProjection`, so tree to tree
  leaves a projection.
- `tree.changed`: a changed `set`, any `show` or `delete` that changes state, and a mode change that clears a
  projection schedule it; an equal `set` and a repeated `show` do not.
- Members are kept as stored and intersected with live sessions at display time, so a remote catalog reload or a
  detach does not lose them until the next `set`, which validates against live sessions and replaces the set; read-back reports live members only, so a read-modify-`set` round trip never trips the
  unknown-id check. Closing the window drops the store and its projections.
- Guards: `setFlag` (both setters in `AppStore+SessionState`) and `commitFocus` skip `reselectIfSelectionHidden` only
  while a projection is active, keeping every other repair; close reselection counts a projection as narrowed;
  workspace stepping (`canStepWorkspaces`, `sidebarShowsWorkspaceTree`) is off under a projection, as in Flagged.
- `sessionInfoDisplay = flagged` shows info lines only in the flagged view; a projection follows the ordinary tree.
- Remote rows carry the origin's stamp (Eugene's pick) as a sibling of the status, never inside it: idle travels
  as an omitted `status` key (`PresentationFrame+Codable.swift:19,86`), so a nested field could not carry it.
  - Wire: optional `statusSince` beside `status` on the status delta and on `PresentationSnapshot`. The public
    `PresentationFrame.Body` enum keeps its cases: the delta's stamp is an optional `PresentationFrame` property
    the codec writes as a sibling key on status frames only, and the snapshot gains an optional field. Both inits
    take a defaulted argument, so the phone, agterm-linux and older viewers are unaffected.
  - Origin: set where both origins build the snapshot (`AppStore.presentationSnapshot`) and publish the delta
    (`AppStore+Status.swift:95`). `PresentationHub` carries the stamp beside the body through publish, the held
    queue and replay (`:44`, `:278`, `:439-445`) and frame construction (`:607`), since its shape filter sees only
    the body; `RemotePresentationClient` forwards the delta's stamp where it unwraps the envelope (`:441`).
  - Viewer: a new `statusSince` effect in `RemotePresentationEffects` with a no-op default, called after
    `status` and `snapshotStatus`, so no existing closure type changes. The app's stamp setter repeats
    `applyRemoteSnapshotStatus`'s guard (only a bridged status or idle), since the effect runs even when that
    snapshot was rejected; a locally active session keeps its own stamp. Attached rows and remote windows alike.
  - An absent stamp (older origin, or an origin restarted with none) keeps the row's local history; the docs say
    so.
- Control: `sidebar.projection.set` (`name`, `sessions: [String]`), `sidebar.projection.show` (`name`),
  `sidebar.projection.delete` (`name`), all with `window`; `sidebar.mode` gains `window`. Ids are full session ids
  or the forms other session targets accept. `tree` window level: `activeProjection: String?`,
  `projections: [{name, sessions}]` sorted by name. `ControlSessionNode` gains `statusSince: Double?`.
  `ControlActions` gets new methods with defaults in `ControlActionsDefaults.swift`, and `setSidebarViewMode` keeps
  its current form beside a defaulted window-taking overload, so existing conformers keep conforming; a new
  `Command` case can still break an exhaustive switch downstream.
  `HeadlessCommandPolicy` refuses the three commands like every other sidebar command.
- CLI: `agtermctl sidebar projection set <name> [<session-id>...] [--window W]`, `show <name> [--window W]`,
  `delete <name> [--window W]`, `agtermctl sidebar mode [tree|flagged|toggle] [--window W]`, in a new
  `SidebarProjectionCommands.swift` beside `SidebarPanelCommands.swift`; dispatcher arms in
  `ControlDispatcher+SidebarProjection.swift`.
- Row-visibility contract, stated in `ControlProjection.swift`, commands.html, the skill and the rules, gains the
  projection term: under a projection a session row is visible when it is a live member not hidden by a snooze, and
  the ordinary-tree term requires `activeProjection == null`.
- Behavior change avoided: the page bridge stops writing a page's window into `sidebar.mode`, so an HTML page's
  `sidebar.mode` keeps changing the frontmost window as today; a page that wants its own window passes `window`.
- Security: the input is a name and session ids from a socket client, which can already flag, hide and close
  sessions. Unknown ids are refused, names are length-capped and render nowhere in v1, and every toggle plus
  `sidebar mode tree` returns to Workspaces.

## What Goes Where

- **Implementation Steps**: code, tests and docs in this repo.
- **Post-Completion**: manual check in a Debug instance.

## Implementation Steps

### Task 1: Projection state, visibility, navigation and guards in agtermCore

**Files:**
- Modify: `agtermCore/Sources/agtermCore/AppStore.swift`
- Create: `agtermCore/Sources/agtermCore/AppStore+Projection.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+Focus.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+SessionState.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+SidebarSelection.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+CloseReselection.swift`
- Modify: `agtermCore/Sources/agtermCore/PresentationFrames.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+Presentation.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+RemotePresentation.swift`
- Modify: `agtermCore/Sources/agtermCore/PresentationFrame+Codable.swift`
- Modify: `agtermCore/Sources/agtermCore/PresentationHub.swift`
- Modify: `agtermCore/Sources/agtermCore/RemotePresentationClient.swift`
- Modify: `agterm/Control/ControlServer+RemotePresentation.swift` (wires the new effect; app target)
- Modify: `agtermCore/Tests/agtermCoreTests/AppStoreNavigationTests.swift`

- [x] stored state in `AppStore.swift`; `setProjection`, `showProjection`, `deleteProjection` and the two predicates
      in `AppStore+Projection.swift`; `setSidebarMode` compares mode and active name and clears the projection;
      `tree.changed` scheduled only on a real change
- [x] route `navigableSessions`, sidebar selection targets and close fallback through "sessions the sidebar shows";
      close reselection counts a projection as narrowed
- [x] ordinary-tree predicate at `canStepWorkspaces`, `disableFocusIfSelectionOutsideSet` and the sole-focus
      override in `currentWorkspaceID`; public `SidebarDrop.resolveDirectoryWorkspace` keeps its signature
- [x] guard `setFlag` (both setters) and `commitFocus` while a projection is active; prune without reselect on an
      active `set`
- [x] origin `statusSince` as a sibling of the status on the delta and the snapshot, through the codec,
      `PresentationHub` and a new defaulted `statusSince` effect in `RemotePresentationClient`
- [x] test: an idle snapshot and a live status delta carrying `statusSince` each reach the store through the hub and
      the client's effects (held and replayed included), and frames an
      older origin wrote (no stamp key) still decode and keep local history (a reconnect misreporting Recent; bytes
      an older build wrote)
- [x] test: next/previous and the scoped MRU (`navigableRecentSessions`) stay inside the projection in tree order, ignoring focus, and
      workspace stepping is refused
- [x] test: republishing the active projection (narrow, then widen) and `setFlag` (the path a catalog refresh's marks take) leave the selected
      session selected and do not revive a hidden batch target
- [x] test: a close with no recency selects a member, never a hidden neighbor
- [x] test: members absent after an undoable close return when the sessions come back; an equal `set` schedules no
      `tree.changed`
- [x] run `cd agtermCore && swift test` filtered to the touched suites

### Task 2: Control API, CLI and read-back

**Files:**
- Modify: `agtermCore/Sources/agtermCore/ControlProtocol.swift`
- Modify: `agtermCore/Sources/agtermCore/ControlDispatcher.swift`
- Create: `agtermCore/Sources/agtermCore/ControlDispatcher+SidebarProjection.swift`
- Modify: `agtermCore/Sources/agtermCore/ControlActions.swift`
- Modify: `agtermCore/Sources/agtermCore/ControlActionsDefaults.swift`
- Modify: `agtermCore/Sources/agtermCore/ControlTree.swift`
- Modify: `agtermCore/Sources/agtermCore/ControlProjection.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+ControlTree.swift`
- Modify: `agtermCore/Sources/agtermCore/CatalogRoot.swift`
- Modify: `agtermCore/Sources/agtermCore/HtmlBridge.swift`
- Create: `agtermCore/Sources/agtermctlKit/SidebarProjectionCommands.swift`
- Modify: `agtermCore/Sources/agtermctlKit/MiscCommands.swift` (registration only)
- Modify: `agterm/Control/ControlServer.swift` (exhaustive fallback switch)
- Modify: `agterm/Control/ControlServer+AppCommands.swift`

- [x] `sidebar.projection.set|show|delete` dispatcher-first with `--window` resolution; `sidebar.mode` takes `window`,
      and its `toggle` from a projection returns to Workspaces
- [x] `ControlActions` methods with defaults, the overload for `setSidebarViewMode`, the exhaustive switch,
      the headless refusal, and the page bridge exclusion for `sidebar.mode` in its own set (not `windowless`, which
      means "refuses any window"); the `ControlServer.swift` switch edit stays net-zero
- [x] app adapter resolves the target window's store instead of `library.activeStore`
- [x] `tree` read-back: `activeProjection`, `projections` (live members), session `statusSince`; the row-visibility
      contract doc in `ControlProjection.swift`
- [x] `agtermctl sidebar projection set|show|delete` and `sidebar mode --window`, with usage text
- [x] run the touched `agtermCore` suites

### Task 3: Sidebar rendering, drops and toggles in the app

**Files:**
- Modify: `agterm/Views/WorkspaceSidebar+FlaggedLayout.swift`
- Modify: `agterm/Views/WorkspaceSidebar.swift`
- Modify: `agterm/Views/WorkspaceSidebar+Companions.swift`
- Modify: `agterm/Views/WorkspaceSidebar+RowRendering.swift`
- Modify: `agterm/Views/WorkspaceSidebar+DragDrop.swift`
- Modify: `agterm/Views/WindowContentView.swift`
- Modify: `agterm/agtermApp+Menus.swift`
- Modify: `agterm/AppActions.swift`, `agterm/AppActions+Palette.swift`
- Modify: `agtermCore/Sources/agtermCore/PaletteCatalog.swift`

- [x] one "flagged tree path" predicate (flagged mode with the tree layout, or an active projection) drives
      `flaggedLayout`, `workspaceProjection`, `rendersWorkspaceRows`, `displayedUnseen`, `nestsCompanions` and
      `rowLabel`, so members show under workspace rows and lone companions read `parent › companion`
- [x] forced focus expansion (`WorkspaceSidebar.swift:663`) uses the ordinary-tree predicate; reconciliation
      observes `activeProjection` and the active set, and a switch rebuilds and reveals the selection like a mode
      switch. New code goes in the extensions; if `WorkspaceSidebar.swift` would pass 1000 lines, ask Eugene before
      splitting it
- [x] drops take the full filtered path (`changesView`, on-session targeting, member indices in place of
      `flaggedIndices`); the workspace drag guard and the Finder-drop caller (`WorkspaceSidebar+DragDrop.swift:421`)
      refuse under a projection
- [x] one host-free store method backs the View menu item, palette entries, footer `flagged-view-toggle` and built-in
      `toggleFlaggedView` (whose `AppActions.swift` body becomes that one call): from a projection it returns to Workspaces, stays enabled with zero flags, and its label and
      tooltip read Show All Sessions there; `sidebar mode flagged` is what enters Flagged from a projection
- [x] remote windows: a `RemoteCatalogMirror` reload keeps the store's projections, and a mirrored row shows once its
      session arrives
- [x] `make build`
- [x] ➕ Ctrl-Tab switcher (`SessionSwitcher.begin`) starts at candidate 1 only when candidate 0 is the selected session, else 0, and its `count > 1` guard becomes a check that the chosen index exists, so a hidden selection (projection refresh, Flagged) neither skips the first visible candidate nor blocks a lone one

- [x] ➕ a remote catalog reload that leaves no selection (`RemoteCatalogMirror.selectRow`) picks from what the sidebar lists, the saved row first, before falling back to the whole tree

### Task 4: Docs, skill, cookbook recipe and gates

**Files:**
- Modify: `site/docs.html`, `site/commands.html`
- Modify: `.claude/rules/sidebar.md`, `.claude/rules/control-api.md`
- Modify: `plugins/agterm/skills/agterm/SKILL.md`, `reference.md`, `examples.md`
- Create: `cookbook/recent-projection/README.md`, `cookbook/recent-projection/agt-recent-projection.sh`
- Modify: `cookbook/README.md` (index row)

- [x] docs.html: projections (what they are, per window and in memory, how to return, remote rows from an older origin
      keep this Mac's stamp); commands.html: the three commands, `--window` on `sidebar mode`, the read-back fields, the row-visibility
      contract with the projection term
- [x] rules: sidebar.md (both predicates, guards, rendering path, the contract); control-api.md (commands, read-back,
      in-memory exemption from restore, `sidebar.mode` window targeting and the page bridge lines at 1324 and 1978)
- [x] skill: SKILL.md description trigger ("show only some sessions in the sidebar", "sidebar view") and a section;
      reference.md and examples.md entries, the contract wherever it is quoted
- [x] recipe: a custom command shows the `recent` projection and starts a background updater only when none runs
      for that window and socket, so Recent, Workspaces, Recent reuses the one updater; the updater only `set`s,
      on `status` events and on a timer; a per-window pid file decides whether one runs. Recent counts every
      non-idle status plus idle transitions within the cutoff (`statusSince`). The loop exits when the projection is deleted, its window
      closes or the socket refuses. A HUD reports start, refusal and failure only, never a refresh, falling back to a
      notification that needs no session when the window is gone. Runs on `/usr/bin/jq` 1.7.1; pinned
      minimum version; `Author:` line and index row
- [x] gates: `make test`, `make test-app`, `make lint`, `make test-ios`; revert `agtermCore/Package.resolved`
- [x] ➕ live trial on an isolated Debug instance: fixed the updater's EXIT trap (locals out of scope under `set -u`),
      the leaked `agtermctl events` reader (killed a subshell, not the reader) and the raw JSON in the refusal HUD
- [x] move this plan to `docs/plans/completed/`

## Post-Completion

**Manual verification** (Debug instance with isolated state):
- publish two projections from the CLI, switch between them, return with View ▸ Show All and with `sidebar mode
  tree`; type into a session while a hook republishes the active projection and confirm the selection holds
- run the Recent recipe and watch a session drop out after the cutoff

Smells pre-check: skipped — non-Go project
