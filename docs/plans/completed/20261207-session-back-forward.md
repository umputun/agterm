# Session back/forward navigation

## Overview
- Browser-style Back and Forward over the sessions a window has shown: Cmd-[ steps back to the session
  you came from, Cmd-] returns, and repeated Back walks the path in order instead of flipping like
  Ctrl-Tab's most-recently-used list.
- Fills the gap Ctrl-Tab leaves when chasing something across three or four sessions: Ctrl-Tab reorders on
  every visit and has no Forward.
- Reachable from Cmd-[ / Cmd-], the Navigate menu, the palette, optional title-bar buttons and
  `agtermctl session go --to back|forward`.
- History is per window (per `AppStore`), session-level, in memory only. No cross-window history: Back never
  raises another window.

## Context (from discovery)
- Selection: `AppStore.selectSession` (`agtermCore/Sources/agtermCore/AppStore.swift`), 41 call sites across
  the app, core, and `AgtermServerKit`; close and workspace-removal reselection write `selectedSessionID`
  directly.
- Ctrl-Tab order: `RecencyStack` + `AppStore+Recency.swift`, pushed by `recordRecency()` inside
  `selectSession`, so it records agent selects too. This plan leaves the Ctrl-Tab order unchanged.
- Navigation pattern: `SessionNavigation` + `AppStore.navigateSession`, shared by `AppActions+Navigation.swift`
  (menu/palette, calls `noteUserActivity`) and control `session.go` (`ControlDispatcher`,
  `ControlServer+SessionActions.goSession`).
- Visible scope: `navigableSessions` (`AppStore+Focus.swift`) covers flagged and focused views.
- Read-back: `ControlTree` top level (`ControlProjection.swift`), built live per window like `sidebarMode`.
  `ControlWindowNode` is avoided because `window.list` serves a cache that no selection change refreshes.
  agterm-server already refuses `session.go` as "moves what a Mac shows" (`ServerCommandPolicy`), so the
  server needs no change.
- Keys: `BuiltinAction` default chords; Cmd-[ and Cmd-] are unbound among the built-ins, and a menu chord
  claims a key before any Ghostty default on it (`keymap.md`).

## Decisions
- Recording is opt-out and classified by the initiating action, not by the store method: a selection records
  unless something other than the user's own GUI action started it. Not recorded: every control command
  that selects (`session.select`, `session.go`, `workspace.select`, `workspace.go`, the search and inject
  paths in `ControlServer+SurfaceIO`, remote-catalog actions driven from `ControlServer+RemoteActions`),
  auto-follow, remote presentation follow, attached-forward selection, close and workspace-removal
  reselection, and the hidden-selection repair `reselectIfSelectionHidden` (restore and filter/flag changes).
  Shared helpers carry the caller's intent through both immediate and deferred paths: the remote catalog's
  `selectWhenShown` records for GUI New Session, Duplicate and New Companion in a remote window, as their
  local counterparts do. `agtermctl session select` typed by hand counts as automatic; the socket cannot
  tell the user from an agent.
- A GUI reopen (Recent Closed) or undo of a close records like any user move, whether the session is
  rebuilt (direct `selectedSessionID` writes in `AppStore+RecentClosed`/`AppStore+PendingClose`) or still
  live (`selectSession`). The same actions driven by control do not record.
- Browser-like history (Eugene's pick over the strict rule): each user move records the session left and the
  session reached, so Back returns to what was on screen before the move, even if an agent put it there.
  Unrecorded moves add nothing on their own. There is no seeding: restore A, click B gives [A, B], and a
  new, remote or pruned-empty history fills from the first user move.
- A visit is decided against the actual selection before the action: reselecting the current session
  records nothing. Recording happens at the mutation that changes the selection, from the selection it
  replaces in the store it lands in: `selectSession`, `addSession(select: true)` and the rebuild writes of
  reopen/undo each take `recordsHistory`. So GUI creation records the real transition once even when the
  window is resolved after an SSH wait (an attached row's New Companion and Duplicate as Companion), and
  the GUI's follow-up `selectSession` of the same id is a no-op. Control callers pass `false`.
- A session that leaves the tree is pruned from history at that moment, including the start of a soft
  (undoable) close and `removeWorkspace`, so an undo or reopen of the same id gets only a fresh entry.
- Back and Forward skip closed sessions and sessions outside `navigableSessions`, without widening the view.
  With no reachable target the action is disabled (menu/palette) or answers `ok: false` (control).
- Browser truncation: a recorded move after Back drops the forward entries. Fixed cap of 50 entries, not
  configurable.
- No mouse side buttons: a mouse-capturing program owns its clicks.
- No persistence across relaunch: a new window or a relaunch starts with empty history.
- Control surface extends `session.go --to back|forward` rather than adding commands: `goSession` already
  exists on `ControlActions` (a public protocol the `agterm-linux` fork implements), so no new protocol
  requirement, `Command` case, or server-policy entry is needed.
- Title-bar Back and Forward buttons, mockup approved: right after the sidebar toggle and before the title,
  in normal (48px) and compact (30px) modes, with the sidebar shown or hidden. Hidden title bar mode has no
  buttons. One Settings > Interface toggle for the pair, `InterfaceElement.backForward`, hidden by default.
  When shown, a button that cannot act stays visible and dimmed by hand, as the sidebar footer's toggles
  are, because the explicit `chromeText` foreground defeats SwiftUI's disabled dimming. "Cannot act" is
  a pending picker plus `canNavigateHistory`; terminal zoom and the dashboard swap in their exit-only title
  bars, which omit the Back/Forward pair. Interface toggles
  have no control command; the buttons run the same action as the menu, which `session.go` covers.
- Settings > Interface is full at 540x750: the Quick Terminal Size picker moves to the General tab
  (Eugene's pick), as the flagged-layout picker did, so the 15th title-bar toggle fits.

## Development Approach
- **testing approach**: Regular (code first, then tests in the same task)
- complete each task fully before moving to the next; every task ships its tests
- run only the touched tests while working: `cd agtermCore && swift test --filter <Suite>`, and
  `-only-testing:<Target>/<Class>/<test>` for hosted/UI tests
- run each gate once, at the end: `swift test`, `make test-app`, `make test-ios`, `make lint`
- revert `agtermCore/Package.resolved` after any `xcodebuild` run before committing
- update this plan file when scope changes during implementation

## Testing Strategy
- host-free Swift Testing in `agtermCore/Tests/agtermCoreTests` for the history type, the store recording
  seam, navigation, the wire values, dispatcher, and tree read-back
- `agtermctlKitTests/CommandsTests` for the CLI `--to` values
- one XCUITest in `agtermUITests/ControlSessionGoUITests.swift`: Cmd-[ / Cmd-] move the selection through
  the real key path (this also proves no Ghostty default swallows the chord), and the menu items' enabled
  state follows history

## Progress Tracking
- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix
- document issues/blockers with ⚠️ prefix

## Technical Details
- `NavigationHistory` (new file `agtermCore/Sources/agtermCore/NavigationHistory.swift`), a value type:
  `entries: [UUID]`, `index: Int`, cap 50.
  - `record(to:from:)`: no-op when `to == from` or `from` is nil (a window's first shell, or a session
    created into an empty window, is placement, not a move); otherwise drop entries after `index`, append
    `from` unless it is already the current entry, append `to`, move `index` to the end, trim from the
    front past the cap.
  - `backTarget(current:valid:)` walks down from `index` (from `index - 1` when `entries[index] == current`);
    `forwardTarget(current:valid:)` walks up from `index + 1`. Both return the first id in `valid` that is
    not `current`, with its position, so a step always moves the visible selection. Unreachable entries
    are skipped but kept, so they come back when the view widens.
  - `move(to position:)` sets `index` without touching entries. `remove(_ id:)` prunes every entry of a
    closed session. When the current entry survives, `index` follows it to its new position (A→B→C→D,
    B closes in the background, a script selects X: Back goes to D). When the current entry is removed,
    `index` becomes the number of survivors before it minus one, so the cursor stays between the same
    survivors. `index == -1` means no current entry: `record` and `backTarget` treat it as such, Back is
    unavailable and Forward starts at entry 0 (A→B→C, Back twice to A, a script selects X, A closes:
    Back unavailable, Forward goes to B).
- An unrecorded selection leaves the history untouched. Back from a session reached that way goes to the
  history's current entry.
- `AppStore`: a `navigationHistory` property (observable, so menu enabled state updates);
  `selectSession(_:sidebarSelection:recordsHistory: Bool = true)` records from the selection it replaces;
  `addSession(..., select: true, recordsHistory: Bool = true)` and the reopen/undo rebuild writes record the
  same way;
  `canNavigateHistory(_ direction:)`;
  `navigateSession(.back/.forward)` selects the target with `recordsHistory: false`, then moves the index.
  The selection still pushes Ctrl-Tab recency, because it is a real visit.
  Pruning happens in `removeSession`, `removeWorkspace`, and at the start of each pending (soft) single,
  batch and workspace close.
- `SessionNavigation` gains `back` and `forward`, wire values `back` and `forward`.
- `ControlTree` gains top-level `canGoBack: Bool?` and `canGoForward: Bool?`, built live from the window's
  store; `goSession` answers `ok: false` when back/forward has no reachable target instead of returning
  the unchanged selection.
- `BuiltinAction` gains `sessionBack = "session_back"` (Cmd-[) and `sessionForward = "session_forward"` (Cmd-]),
  titled Back and Forward in the Navigate menu and the palette.

## What Goes Where
- **Implementation Steps**: code, tests and docs in this repo
- **Post-Completion**: manual checks in a Debug instance

## Implementation Steps

### Task 1: History model and store navigation in agtermCore

**Files:**
- Create: `agtermCore/Sources/agtermCore/NavigationHistory.swift`
- Create: `agtermCore/Tests/agtermCoreTests/NavigationHistoryTests.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+Recency.swift`
- Modify: `AppStore+Focus.swift` (`reselectIfSelectionHidden`), `AppStore+AutoFollow.swift`,
  `AppStore+RemotePresentation.swift`, `AppStore+RecentClosed.swift`, `AppStore+PendingClose.swift`,
  `RemoteCatalogMirror.swift`, `RemoteCatalogActions.swift`, `AppStore+ReplicaPage.swift`, the workspace
  select/go store paths, plus any other site the audit finds
- Modify: app-side control callers: `ControlServer+SessionActions.swift`, `ControlServer+WorkspaceCommands.swift`,
  `ControlServer+SurfaceIO.swift`, `ControlServer+RemoteActions.swift`, `ControlServer+AttachedForward.swift`
- Create: `agtermCore/Sources/agtermCore/AppStore+NavigationHistory.swift`,
  `agtermCore/Tests/agtermCoreTests/AppStoreNavigationHistoryTests.swift` (store tests; `AppStoreTests.swift` is near its limit)

- [x] add `NavigationHistory` with `record(to:from:)`, truncate, cap, back/forward
      target search that skips ids outside a valid set, index move and id removal
- [x] add `back`/`forward` to `SessionNavigation` and its wire init; handle them in `navigateSession` using
      `navigableSessions` as the valid set; return nil without selecting when no target exists
- [x] add `recordsHistory` to `selectSession` and to the shared paths that select on a caller's behalf
      (remote catalog `selectWhenShown` immediate and deferred, workspace select/go, Recent Closed reopen,
      undo), recording the direct `selectedSessionID` writes of a GUI reopen/undo
- [x] creation records at `addSession(select:)`; GUI paths keep the default and control paths pass `false`:
      `AppActions` New Session, Open Directory and Duplicate, the workspace row menu and "+" helper in
      `WorkspaceSidebar+ContextMenu`, New Companion and Duplicate as Companion (`AppActions+Companions`,
      `AppStore+Companions`), an attached row's companion attach (`ControlServer+RemoteCompanions`,
      `ControlServer+Zmx`, recording in the store resolved after SSH), and remote-window creation through
      `selectWhenShown`
- [x] prune history in `removeSession`, `removeWorkspace` and at the start of every pending close
- [x] audit every `selectSession` caller and every direct `selectedSessionID` write, classify each by its
      initiating action, and list the classification in the commit message
- [x] check the `agterm-linux` fork (clone to `/tmp`, `fork:true` search) for exhaustive switches over
      `SessionNavigation`; note the result in this plan
      - result: the fork has no switch over `SessionNavigation`; its `Palette.swift` `paletteRun` switch over
        `PaletteCommand` has no `default`, so Task 3's new palette commands need a fork follow-up there
- [x] tests: `NavigationHistoryTests` (record appends from and to, reselecting the current session is a
      no-op, from equal to the cursor entry is not duplicated, truncation after back, cap trim, Back and
      Forward both skip the current id and unreachable entries, removal before/at/after index); store tests
      (user select records, an automatic select alone records nothing, restore A then click B then Back
      lands on A, A then a script moves to X then click C then Back lands on X then A, A→B→C then Back twice
      then script to X then close A leaves Back unavailable and Forward on B, A→B→C→D then B closes in
      the background then script to X then Back lands on D, a new window's first shell records nothing, A→B→C then Back then
      script to C then Forward skips C, A→B→C then Back then GUI New Session D drops C, the restore/filter
      repair does not record, a filter narrowed after Back keeps Forward once it widens, Back skips a closed
      session and a session hidden by flagged view without widening, a soft close then undo of the same id
      gets a fresh entry only, GUI reopen records both rebuilt and live, back/forward still push Ctrl-Tab
      recency)
- [x] run `swift test --filter NavigationHistoryTests` and the touched `AppStoreTests` - must pass

### Task 2: Control API and CLI

**Files:**
- Modify: `agtermCore/Sources/agtermCore/ControlDispatcher.swift` (error text lists `back|forward`)
- Modify: `agtermCore/Sources/agtermCore/ControlProjection.swift`, `AppStore+ControlTree.swift`
- Modify: `agterm/Control/ControlServer+SessionActions.swift` (`goSession`)
- Modify: `agtermCore/Sources/agtermctlKit/SessionCommands.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/ControlDispatcherTests.swift`,
  `ControlProtocolTests.swift`, `agtermCore/Tests/agtermctlKitTests/CommandsTests.swift`

- [x] accept `--to back|forward` in `session.go` dispatch and the CLI help; `goSession` answers `ok: false`
      with a clear error when history has no reachable target
- [x] add top-level `canGoBack`/`canGoForward` to `ControlTree`, built live from the window's store
- [x] tests: wire parsing, dispatcher success and no-target error, tree encode/decode with the fields,
      tree read-back right after a store-level user selection, CLI argument pass-through
- [x] run the touched suites - must pass

### Task 3: Keys, menu, palette, title-bar buttons, actions, end-to-end

**Files:**
- Modify: `agtermCore/Sources/agtermCore/BuiltinAction.swift`
- Modify: `agtermCore/Sources/agtermCore/PaletteCatalog.swift`
- Modify: `agterm/AppActions+Navigation.swift`, `agterm/AppActions.swift` (dispatch), `agterm/agtermApp+Menus.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/` keymap and palette catalog tests
- Modify: `agtermCore/Sources/agtermCore/AppSettings.swift` (`InterfaceElement.backForward`: title-bar section,
  `hiddenByDefault`, label, symbol), `agtermCore/Tests/agtermCoreTests/AppSettingsTests.swift`
- Modify: `agterm/Views/WindowContentView+Titlebar.swift`
- Modify: `agterm/Views/SettingsView.swift` (Quick Terminal Size into the General tab),
  `agtermUITests/SettingsUITests.swift`
- Modify: `agtermUITests/ControlSessionGoUITests.swift`

- [x] add `session_back`/`session_forward` with Cmd-[ / Cmd-] defaults, palette rows, and Navigate menu
      items after the session stepping group, enabled through `canNavigateHistory`
- [x] `AppActions` back/forward: `noteUserActivity`, `navigateSession(.back/.forward)`, then the same
      focus/reveal handling as `navigatePlain`
- [x] title-bar pair after the sidebar toggle in both sidebar states, shown only when
      `InterfaceElement.backForward` is on, hand-dimmed and disabled on a pending picker plus
      `canNavigateHistory` (zoom and dashboard bars carry none), tooltips through
      `helpHint` with the actions' chords, accessibility ids `back-button`/`forward-button`
- [x] move the Quick Terminal Size picker to the General tab; the Interface and General no-scroll checks in
      `SettingsUITests` pass with the new toggle in place
- [x] show Eugene the rendered title bar and both Settings tabs in a Debug instance (normal and compact)
      before writing their tests
- [x] tests: keymap default chord and round-trip, palette catalog rows and enabled state, `AppSettings`
      hidden-by-default set includes `backForward`, the XCUITest driving Cmd-[ / Cmd-] and the title-bar
      buttons once enabled, checking selection via `tree`, plus `session go --to back` read-back of
      `canGoBack`/`canGoForward`
- [x] run the new XCUITest with `-only-testing` - must pass

### Task 4: Docs, acceptance and gates

**Files:**
- Modify: `site/docs.html` (navigation section, key table, Settings > Interface list with a screenshot of
  the pair, the quick terminal's Size now under Settings > General), `site/commands.html` (`session go` values,
  tree top-level fields)
- Modify: `plugins/agterm/skills/agterm/reference.md` (and `SKILL.md` if the navigation section lists
  `session go` values)
- Modify: `.claude/rules/settings.md` (Interface tab capacity note, Size in General),
  `.claude/rules/control-api.md` (tree top-level read-back list), `.claude/rules/menu-actions.md`
  (history rule: browser-like, the unrecorded call sites, creation paths)

- [x] document Back/Forward, the rule in user terms (Back returns to the session you were on before your
      last move; agent and scripted selects add no steps of their own), per-window scope, no persistence,
      the title-bar buttons and their Interface toggle
- [x] verify every Overview and Decisions item is implemented
- [x] run gates once: `cd agtermCore && swift test`, `make test-app`, `make test-ios` (agtermCore changed),
      `make lint`
- [x] revert `agtermCore/Package.resolved`, move this plan to `docs/plans/completed/`

## Post-Completion
*Informational, no checkboxes*

**Manual verification** in an isolated Debug instance:
- A→B→C by sidebar click, Cmd-[ twice lands on A, Cmd-] twice back on C
- an agent `agtermctl session select` mid-path adds no step; after the next click, Back returns to the
  session the agent left you on
- title-bar buttons: enable in Settings > Interface, check dimmed state, normal and compact modes
- flagged view on: Back skips an unflagged entry without leaving the view
- a remote window (attached from another Mac) navigates its own history

Smells pre-check: skipped — non-Go project
