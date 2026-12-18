# Snooze sessions and companions

## Overview
- Snooze hides one or more sessions or companions for a set time (1 hour, 4 hours, 8 hours, 1 day, 2 days,
  1 week) and brings them back in their original place, under their original parent, when the time runs out
  or on Unsnooze.
- It is for parking work, a companion holding an open decision in particular, without closing it: the
  programs keep running and nothing about the session changes except that the sidebar stops showing it.
- A snoozed session is quiet, shows only while it needs you, or wakes when it needs you, per a wake mode
  with a default in Settings and a per-session override.
- Every surface that shows sessions takes part: the Mac sidebar, menus, palette, Dashboard, optional
  titlebar button, control API and CLI, sessions in a remote window (another Mac's or an agterm-server
  host's), rows attached from another Mac, and the iPhone app.

## Context (from discovery)
- Sidebar visibility: `AppStore.navigableSessions` (`AppStore+Focus.swift`), the outline's
  `workspaceProjection` (`WorkspaceSidebar+FlaggedLayout.swift`), and the flat and plain flagged lists, which
  `WorkspaceSidebar.swift` builds from `orderedFlaggedSessions` (shape, roots, empty state, observation
  reads). Companions are ordinary members of `workspace.sessions` with `parentID`, so filtering keeps each
  session in place; a companion whose parent is not rendered draws at top level
  (`WorkspaceSidebar+Companions.swift`). `AppStore+Snapshot.swift` saves `flaggedOrder` from
  `orderedFlaggedSessions`, so that collection stays whole and the filter runs at the render sites.
- The GUI Dashboard grid already takes its members from `navigableSessions` (`dashboardMRUMembers` →
  `recentSessions`, `AppStore+Recency.swift`); `dashboard --target` resolves from the whole tree
  (`ControlServer+Dashboard.swift`).
- Drag and drop maps the outline's visible slot onto full arrays (`WorkspaceSidebar+DragDrop.swift`);
  `SidebarDrop.workspaceInsertIndex(visibleIndices:slot:)` is the precedent for mapping a visible slot back.
- `session.flag` is the template for a per-session property with a control command and a tree field:
  `ControlDispatcher+SessionFlag.swift`, `AppStore+SessionState.swift`, `SessionMetadataCommands.swift`,
  `ControlProtocol.swift`, `ControlServer.swift`'s exhaustive command switch, `ControlProjection.swift`.
  Remote windows route through `RemoteCatalogActions.swift` (`RemoteOperation`: label, target, server argv;
  `tooOld` refusal), `RemoteOperation+Request.swift`, `AppActions+RemoteCatalog.swift`, `AppStore+Catalog.swift`
  (a mirror applies catalog fields; `false`/`""` against nil is the cleared-versus-absent convention in
  `CatalogFrames.swift`) and `ServerActions+Flags.swift`. Flag is viewer-local on an attached row; snooze is
  not, so it forwards (`AttachedForward.swift`, `ControlServer+AttachedForward.swift`) and travels on the
  presentation stream: the snapshot (`AppStore+Presentation.swift`), deltas (`PresentationFrames.swift`,
  `PresentationFrame+Codable.swift`), the client (`RemotePresentationClient.swift`) and the apply side
  (`AppStore+RemotePresentation.swift`). An attached page root from a Mac takes `observerEffects`, which keep
  only companion membership (`ControlServer+RemotePresentation.swift`). Each hop forwards argv words, so a
  relative duration would be recomputed per hop.
- Selection reaches sessions through `selectSession(` callers and through direct `selectedSessionID` writes:
  restore (`AppStore+Snapshot.swift`), `AppStore+PendingClose.swift`, `AppStore+RecentClosed.swift`,
  `AppStore+SidebarSelection.swift`, `AppStore.swift` (`addSession`, `selectWorkspace`'s first raw session),
  `RemoteCatalogMirror.selectRow`. Close reselection widens through the workspace, everything visible, then
  the whole tree (`AppStore+CloseReselection.swift`). `reselectIfSelectionHidden` has no whole-tree step and
  returns early on a nil selection or an empty visible set.
- ⌘W with no active session falls through `closeActiveSession` to `window.performClose`
  (`AppActions.closeActiveSessionOrWindow`); the detail deck shows "No session selected"
  (`WindowContentView+Detail.swift`).
- Delivery has no single gate: `NotificationManager.swift` (OSC and `notify`), `AppStore+Events.swift`
  (forwards control `notify` to viewers before counting), `ControlServer+SessionActions.swift` and
  `ServerActions+Effects.swift` (status sound), `ControlServer+RemotePresentation.swift` (plays forwarded
  sound), `AppStore+Status.swift` (`attentionSessions`, auto-follow; the bell, attention palette and Dock
  attention submenu read it through `WindowLibrary+Attention.swift`), `PhonePush.swift` (queues before it
  evaluates a target, rechecks before a deferred send). `notifications.md` requires every suppression logged at
  `.notice` and a `result.text` note from a `notify` that delivers nothing.
- Badge totals are sums with no per-session gate: `displayedUnseen(for:)` (`Workspace.unseenCount` in tree
  mode, `WorkspaceSidebar+FlaggedLayout.swift`), `WindowLibrary.totalUnseenCount` (Dock), and a folded parent's
  marker from `companionsByStatus`/`companionsNeedingAttention` (`AppStore+Companions.swift`).
  `effectiveUnseen` only applies the Settings badge toggle to a summed number.
- A held agent question goes back to the agent's terminal when its hold deadline passes (`HeldQuestions.sweep`).
- Settings reach the stores through `SettingsModel.applyWindowSettings(to:)`; enum-like settings are stored
  raw so an unknown value falls back to the default; a pushed setting's read-back is a top-level `tree` field
  (`ControlTree.swift`). `settings.md` requires a `.help` on each new label and a no-scroll check of its tab.
- Time: `SystemWakeObserver.swift` already posts `.agtermScreensDidWake`; `AppStore`'s `progressTicker` with
  `progressNow` is the precedent for a nearest-deadline timer on an injectable clock.
- Titlebar buttons are laid out in `WindowContentView+Titlebar.swift`; `SessionPopoverRow` is private to
  `WindowContentView+RecentSessions.swift`; the bell's keyboard form is the `.attention` `PaletteMode` in
  `Palette.swift`, whose hint area takes a footer line; menu enablement is owned by `PaletteContext`, built
  from the active store (`AppActions+Palette.swift`).
- Phone: `ios/App/Sessions/SessionList.swift` builds the rows, both projections, `waits` (Needs You) and
  `worst` (the host summary); `ios/App/Views/SessionsView.swift` renders them; a push tap resolves through
  `HostSessions.search` and `PushAlert.target`, which fall back to the list for a settled or replaced question.
- `agtermCore` is consumed by `agterm-linux`: new members on public initializers it calls (`SessionSnapshot`,
  `ControlSessionNode`, `CatalogSessionFields`, `PaletteContext`) take default values.

## Development Approach
- **testing approach**: Regular.
- Tests follow the project's Tests section in `CLAUDE.md`, which overrides the template's "tests for every
  task": a test is added only where a named failure would otherwise go unseen, it extends the existing
  suite for that area before a new one is made, it lives in `agtermCore` unless it needs a real view, and it
  runs well under half a second with the clock driven, never waited.
- Each task ends with what it touched building and passing: `cd agtermCore && swift test` when it changed
  `agtermCore`, plus `make test-app` when it changed an app-target file. Revert `agtermCore/Package.resolved`
  after every hosted run before committing.
- Update this plan when scope changes during implementation.

## Testing Strategy
- Core tests in the existing suites (`SnapshotRoundTripTests`, `SidebarDropTests`,
  `AppStoreCloseReselectionTests`, `PhonePushTests`, `RemoteCatalogActionsTests`, `RemoteCatalogMirrorTests`,
  `AttachedForwardTests`, `RemotePresentationClientTests`) plus a new `AppStoreSnoozeTests` for the snooze model
  itself; `ios/Tests/SessionListTests.swift` for the phone partition.
- No new XCUITest. Visible changes are shown running before tests are written: the Mac in Task 5, the phone
  in Task 6.
- Full gates once, in Task 7: `make test`, `make test-app`, `make lint`, `make test-ios`.

## Progress Tracking
- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix
- document issues/blockers with ⚠️ prefix
- update plan if implementation deviates from original scope

## Solution Overview

### State
- Each session stores only its own snooze: an absolute return time and a wake mode. The origin also
  publishes `showing`: the session's OWN episode is running under the mode that governs it.
- A companion's return time is the later of its own and its parent's, so it never shows detached at top
  level. Its mode is its own when it has a snooze of its own, the parent's only when it has none; this holds
  for equal times too.
- Three predicates, kept apart:
  - **visible in the tree**: not snoozed; or showing; or a companion with no snooze of its own whose parent
    is showing; or a parent shown only as context for a companion that is visible on its own or locally held;
    or the local "selected until left" hold. Context is derived after the children, and a context-only parent
    never reveals its other companions.
  - **delivery held**: snoozed and not showing. Context visibility and the local hold never release it.
  - **counts toward badges, attention, Needs You and folded marks**: not delivery held.
- Hidden sessions drop out of `navigableSessions`, the outline projection and the flat and plain flagged lists,
  staying in their arrays, so return lands in the original place. Drops map the visible slot back past
  hidden rows.

### Wake modes
- "Needs me" is one episode: the resulting session status `blocked`, or a held agent question, until both
  clear; `completed` never counts. Both waking modes arm on the next episode, so snoozing a session that
  already waits keeps it hidden.
- Quiet: nothing surfaces. A question held for the phone goes back to the agent's terminal when its hold
  deadline passes, as it does today.
- Show While Blocked: the episode sets `showing` and delivers normally; afterwards the session hides again,
  except where it is selected, until the user leaves it. Answering does not end the snooze, and the original
  return time still applies.
- Wake When Blocked: the episode ends the snooze and delivers normally.

| Case | Show While Blocked | Wake When Blocked |
|---|---|---|
| P snoozed, C hidden only by P; P's episode | P shows; C visible, delivery held unless C is in its own episode | P unsnoozed; C returns with it |
| same; C's episode (P's mode governs C) | C shows; P as context, held | P unsnoozed with every companion hidden only by it |
| C has its own snooze, P not snoozed; C's episode | C shows | C unsnoozed |
| both snoozed; C's episode under C's own mode | C shows; P as context, held | C and P unsnoozed, with P's companions hidden only by it |
| both snoozed; P's episode under P's mode | P shows; companions with their own snooze stay hidden | P unsnoozed; companions with their own snooze stay hidden |

### Selection
- An **explicit open** wakes its target when the target's delivery is held (hidden, a context-only parent, or
  a stale list entry), and wakes a snoozed parent too when the target would still be hidden by it ("Open
  (wakes parent too)"). Explicit opens: any deliberate sidebar click (a context-only parent, or a companion
  visible only because its parent shows), session link, Mac banner click,
  a valid phone push tap, control `session select`, `session.search`, `session type --select`,
  `dashboard --target`, picks in the Snoozed list, palette and Navigate submenu, and picks from lists built
  earlier (⌃P, Ctrl-Tab, Dock menu, Recent popover, bell and attention palette, `visitAttached`), whose entry
  may have been hidden since. Converting a hidden session to a companion is explicit too. The wake lives in
  these callers, never inside `AppStore.selectSession`.
- A remote or attached target is woken by its origin first; a refusal leaves the selection alone.
- Recent Closed reopen returns every reopened session unsnoozed (session, group and workspace entries); the
  snooze is dropped on the reopen path only, since `session(from:)` is shared with restore. Undoing a pending
  close selects a live session, which is an explicit open.
- **Automatic** selection skips hidden sessions: auto-follow, overlay, page and `--follow` follows, focus
  repair, close reselection, `selectWorkspace` (first visible session, else the selection stays where it is),
  mirror reconciliation, history steps, New Companion's parent, restore, and the direct writes in Context.
- `reselectIfSelectionHidden` gains the whole-tree step with hidden sessions removed and a nil result when
  the selection itself is hidden and nothing is left. A snooze change (local, catalog or presentation) repairs
  the selection only when the selected session itself becomes hidden; expiry and clears never touch it, since
  a returning session can change the visible set under a sticky selection in flagged mode. Filter changes keep
  their existing repair, and restore runs it after the expiry sweep.
- **A session created or moved under a snoozed parent** follows the inherited rule (hidden with the parent,
  visible while the parent shows), and automatic selection and follow are always suppressed under a snoozed
  parent, showing or not (`addCompanion`, `session.companion`, `session.companion.page --follow`, Duplicate as
  Companion, `session.new --parent`, control moves). Move Under lists only unsnoozed parents, and a drop on a
  snoozed one is refused, so a GUI move never makes a session vanish later.
- **A window whose sessions are all snoozed** shows "N sessions snoozed" with Show Snoozed… in place of
  "No session selected", and ⌘W does nothing there; the window's close button keeps its confirmation.

### Time
- One nearest-deadline timer per owning store on an injectable `now`, modelled on `progressTicker`, re-armed
  on every change. A sweep runs on fire, restore, `.agtermScreensDidWake` and a clock-change notification.
- Only the origin writes an expiry. A mirror store and an attached row never write one: past the cached
  time the row shows again, and the origin's clear arrives over the catalog or presentation stream. While the
  origin is unreachable the attached row returns at its cached time, Unsnooze and Open on it are refused, and
  its state is taken again from the snapshot on reconnect.
- Return never takes the selection or switches the sidebar view. Snooze, unsnooze and expiry schedule
  `tree.changed`.

### Delivery gate
- `snoozeHoldsDelivery` (delivery held, above) is asked at each delivery point in Context after counting and
  before forwarding, banner, bounce, sound or push; each hold is logged at `.notice`, and `notify` on a held
  session returns a `result.text` note as `bannersOffNote` does. Raw status, unseen counts and events keep
  updating. No replay at return.
- Badge sums filter per session before summing: `displayedUnseen(for:)` in both trees, the Dock's
  `totalUnseenCount`, and the folded marks (`companionsByStatus`, `companionsNeedingAttention`).
- Snoozing drops a pending deferred push, and a held episode is never queued, so a push cannot go out late
  after an unsnooze.

### Remote
- Origin-authoritative everywhere: a remote-window row and an attached row are snoozed at their origin, which
  keeps the time, the mode and `showing` and publishes all three, including clears; every client and the phone
  read them back. The local hold and context visibility are each viewer's own. A request without a mode takes
  the owning Mac's default, Quiet on a Linux server. A host or origin without the operation refuses the
  write; there is no local fallback.
- Attached page roots that follow membership only take the snooze kind too, so a snoozed page root hides here.

## Technical Details
- `SnoozeWakeMode`: `quiet`, `whileBlocked`, `onBlocked`; public names `never`, `while-blocked`, `on-blocked`
  on the CLI, in `tree` and in settings, never renamed once released.
- `SessionSnooze { until: Date; mode: SnoozeWakeMode }` stored as `Session.snooze`; `Session.snoozeShowing:
  Bool` is the origin's episode state, not persisted. `AppStore` predicates: `snoozeReturn(of:)`,
  `snoozeMode(of:)`, `isSnoozeVisible(_:)`, `snoozeHoldsDelivery(_:)`.
- `SessionSnapshot.snoozedUntil: Double?` and `snoozeMode: String?`, also in the attached-row snapshot,
  optional so a file an older build wrote loads with no snooze and an older build ignores them.
- `AppSettings.snoozeWakeMode: String?`, raw like the other enum-like settings, an unknown value resolving
  to quiet; pushed to stores by `SettingsModel`, read back as top-level `tree.snoozeWakeMode`. Settings ▸
  Notifications row "Snoozed sessions": Stay quiet / Show while blocked / Wake when blocked.
- Control `session.snooze` takes `until` (absolute epoch seconds) and/or `wake`:
  - `until` with or without `wake` snoozes or replaces the time; without `wake` a new snooze takes the
    default and an existing one keeps its mode. `until` must be finite and in the future, else refused.
  - `wake` alone changes the mode of a snoozed session and is refused on one that is not snoozed, so an
    expired snooze is never recreated.
  - One absolute `until` lets a batch, local or remote, share one return time.
  - `session.unsnooze` clears; on a companion whose parent hides it, it clears the parent as well (the
    GUI's Unsnooze with Parent). Clearing an unsnoozed session is a no-op.
  - Both use the usual single target/window addressing; batches come from the GUI as one call per session.
- Catalog and presentation fields carry an explicit cleared state, distinct from "field absent", so an
  unsnooze reaches every mirror.
- `ControlSessionNode` gains `snoozedUntil`, `snoozeEffectiveUntil`, `snoozeWake` and `snoozeShowing`,
  absent when not snoozed.
- CLI: `agtermctl session snooze [--for 1h|4h|8h|1d|2d|1w] [--wake never|while-blocked|on-blocked]`, `--for`
  resolved to `until` by the CLI, at least one flag required; a hidden `--until <epoch>` flag, exclusive with
  `--for`, is the transport spelling every hop (remote window, attached row, phone) passes unchanged.
  `agtermctl session unsnooze`. 1d is 24 hours.
- Built-ins: six keyless `snooze_1h` … `snooze_1w` acting on the active session, bindable in `keymap.conf`, and
  keyless `go_to_snoozed`, each with a palette row; enablement through `PaletteContext` terms
  (`hasActiveSession`, a new `hasSnoozed` computed across every open window). `PaletteMode.snoozed` lists every
  snoozed session across open windows (a fifth source-order case for an empty query: soonest first), with
  `listLabel` titles, subtitle window (when several), workspace, mode and return time, and the trailing status
  glyph. Return opens and unsnoozes. ⌥Return opens the actions menu (Unsnooze or Unsnooze with Parent, Snooze
  for ▸, Wake Mode ▸) for the highlighted session, rechecked by id and owning window at invocation. The
  modified Return is consumed before the field's `onSubmit`. Hint line: "Return opens · ⌥Return actions · Esc closes".
- `InterfaceElement.snoozed` (title bar, off by default, "Snoozed sessions"): `moon.zzz` after Recent and
  before the bell, in the same divider group, disabled and dimmed while nothing is snoozed. Popover rows
  reuse `SessionPopoverRow` (moved out of its private scope) with the return time trailing, an Unsnooze
  button on hover, the status glyph, and the context menu Open / Unsnooze / Snooze for ▸ / Wake Mode ▸; a
  companion hidden only by its parent shows Unsnooze with Parent, Snooze Parent for ▸ and Parent's Wake Mode ▸.
- Menus: the row menu "Snooze" / "Snooze N Sessions" ▸ six presets after Flag, for local, remote and
  attached rows; Session ▸ Snooze ▸ six presets for the active session; Navigate ▸ Snoozed (N) ▸ one item per
  session (return time as the key column) ▸ Open / Unsnooze / Snooze for ▸ / Wake Mode ▸, disabled as
  "Snoozed" when empty.
- Phone: `SessionList` builds the workspace tree from tree visibility (so a context parent and a companion
  visible through its parent keep their nesting) and Needs You and `worst` from delivery eligibility, and
  lists every snoozed row soonest first in a folded "Snoozed (N)" section at the bottom, reachable even when
  it is the only section; a showing row stays in Needs You. Long-press on any row: Snooze ▸ six presets. On a
  snoozed row: Open, Unsnooze, Snooze for ▸, Wake Mode ▸. Snooze for sends `--until`, Wake Mode sends
  `--wake` alone, Unsnooze sends `unsnooze`, and Open sends `unsnooze` only when the row's delivery is held, so
  opening a showing session does not end its snooze. A push tap that resolves to the list never wakes; a valid
  tap is an explicit open, and on a showing session it opens without ending the snooze.

## Decisions carried from the draft
Earlier documents: the design page `/tmp/webrev-1eBORm/snooze-design.md` (three approved rounds), the
mockup `/tmp/webrev-1eBORm/snooze-mockup.html` (two approved rounds) and the decisions page
`/tmp/webrev-1eBORm/snooze-decisions.md` (one round).

| Decision | Status | Note |
|---|---|---|
| Six presets, one return time per batch, repeat replaces | kept | one absolute `until` on the wire |
| Session stays in its workspace array, only filtered from view | kept | |
| Companion returns at the later of its own and its parent's time | kept | its own mode when it has one |
| Return takes no selection, switches no view; restart and sleep honored | kept | |
| Snoozed list across open windows, soonest first, live status | kept | |
| Snooze for ▸ in the list, counted from now, keeps the mode | kept | |
| Wake Mode ▸ in the list changes only the mode | kept | control form: `wake` alone |
| Explicit open of a hidden session unsnoozes it | kept | callers, not `selectSession`; parent too when needed |
| Titlebar button, Settings ▸ Interface, off by default | kept | |
| No multi-select in the list | kept | |
| Three wake modes, Quiet default, set in Settings ▸ Notifications | kept | |
| Mode stored at snooze time; setting changes affect new snoozes only | kept | |
| Snooze without a mode takes the owning Mac's default, Quiet on Linux | kept | |
| Parent's mode applies to companions hidden only by it | kept | |
| Accepted gap: a waking default can fire before the mode is changed | kept | `--wake` for scripts |
| Quiet: a held question's timeout keeps running | kept | it then returns to the terminal, it is not lost |
| `--wake` on CLI and API | kept | |
| `--for` on the CLI | kept | the six presets only, as in the design |
| Remote and server sessions origin-backed | kept | attached rows too, unlike flag |
| iPhone full parity, folded Snoozed section at the bottom | kept | soonest first, as on the Mac |
| Navigate ▸ Snoozed (N) submenu with per-session actions | kept | |
| Hover Unsnooze button in the popover | changed | mouse only; keyboard path below |
| Keyboard: Session ▸ Snooze, palette presets, Go to Snoozed… with ⌥Return actions | added | round 2 of the mockup |
| All-snoozed window: note with Show Snoozed…, ⌘W does nothing | added | decisions page |
| Created or moved under a snoozed parent: hidden with it; Move Under lists only unsnoozed parents | added | decisions page |
| Companion's permanent wake under a snoozed parent wakes both | added | decisions page |
| Attached row with its origin offline returns at its cached time, actions refused | added | decisions page |

## What Goes Where
- **Implementation Steps**: code, tests and docs in this repository.
- **Post-Completion**: checks that need a real Mac sleep, a paired phone or a second Mac.

## Implementation Steps

### Task 1: Snooze state, visibility and time

**Files:**
- Create: `agtermCore/Sources/agtermCore/SessionSnooze.swift`, `agtermCore/Sources/agtermCore/AppStore+Snooze.swift`,
  `agtermCore/Tests/agtermCoreTests/AppStoreSnoozeTests.swift`
- Modify: `agtermCore/Sources/agtermCore/Session.swift`, `Snapshot.swift`, `AppStore+Snapshot.swift`,
  `AppStore+AttachedRestore.swift`, `AppStore+Focus.swift`, `AppStore.swift` (clock seam), `AppSettings.swift`,
  `SidebarDrop.swift`
- Modify: `agterm/Views/WorkspaceSidebar.swift`, `agterm/Views/WorkspaceSidebar+FlaggedLayout.swift`,
  `agterm/Views/WorkspaceSidebar+DragDrop.swift`, `agterm/SettingsModel.swift`,
  `agterm/SystemWakeObserver.swift` (clock-change notification beside wake)
- Modify: `agtermCore/Tests/agtermCoreTests/SnapshotRoundTripTests.swift`, `SidebarDropTests.swift`

- [x] `SnoozeWakeMode`, `SessionSnooze`, `Session.snooze`, `Session.snoozeShowing`; return time and mode
      derivation; the visibility predicate with context parents derived after their children; snooze,
      unsnooze, change time and change mode for a batch with one `until`
- [x] filter hidden sessions out of `navigableSessions`, the outline projection and the flat and plain flagged
      lists at their render sites (shape, roots, empty state, observation reads); `orderedFlaggedSessions`
      and the saved order stay whole
- [x] drops map the visible slot back past hidden rows, host-free in `SidebarDrop`, for ordinary, companion
      and flagged moves
- [x] nearest-deadline timer per owning store on an injectable `now`, sweep on fire, restore, wake and clock
      change; mirror stores and attached rows only redraw; `tree.changed` on every change
- [x] persistence in both session snapshots, new public initializer members defaulted; raw
      `AppSettings.snoozeWakeMode` pushed by `SettingsModel`; the top-level `tree` read-back lands with the other
      tree fields in Task 4
- [x] tests: a snapshot without the new fields loads unsnoozed (an older build's file) and a deadline in the
      past at restore returns the session, in `SnapshotRoundTripTests`; a drop into a workspace with a hidden
      row lands where the user dropped it, in `SidebarDropTests`; a companion whose own time ends before its
      parent's stays hidden instead of showing detached at top level, in `AppStoreSnoozeTests`
- [x] `swift test` and `make test-app` pass

### Task 2: Selection never lands on a hidden session

**Files:**
- Modify: `agtermCore/Sources/agtermCore/AppStore.swift`, `AppStore+CloseReselection.swift`, `AppStore+Focus.swift`,
  `AppStore+Snapshot.swift`, `AppStore+PendingClose.swift`, `AppStore+RecentClosed.swift`,
  `AppStore+SidebarSelection.swift`, `AppStore+NavigationHistory.swift`, `AppStore+Companions.swift`,
  `AppStore+SessionMoves.swift`, `AppStore+RemotePresentation.swift`, `AppStore+ReplicaPage.swift`,
  `AppStore+AutoFollow.swift`, `RemoteCatalogMirror.swift`, `LinkPolicy.swift`
- Modify: `agterm/AppActions.swift` (⌘W), `agterm/AppActions+Focus.swift`, `agterm/AppActions+Companions.swift`,
  `agterm/AppActions+Palette.swift`, `agterm/AppDelegate+DockMenu.swift`, `agterm/Ghostty/LinkOpener.swift`,
  `agterm/Views/SessionSwitcher.swift`, `agterm/Views/WindowContentView+Dashboard.swift`,
  `agterm/Views/WindowContentView+Detail.swift`, `agterm/Views/WindowContentView+RecentSessions.swift`,
  `agterm/Views/WorkspaceSidebar+ContextMenu.swift` (Move Under), `agterm/Control/ControlServer+SessionActions.swift`,
  `agterm/Control/ControlServer+SurfaceIO.swift`, `agterm/Control/ControlServer+Dashboard.swift`,
  `agterm/Control/ControlServer+Companions.swift`, `agterm/Control/ControlServer+AttachedRecent.swift`
- Modify: `.claude/rules/sidebar.md`
- Modify: `agtermCore/Tests/agtermCoreTests/AppStoreCloseReselectionTests.swift`, `SnapshotRoundTripTests.swift`,
  `AppStoreSnoozeTests.swift`

- [x] explicit opens (Solution Overview), every deliberate sidebar click included, wake a delivery-held local
      target first, its snoozed parent too when
      needed; Recent Closed reopen drops the snooze on the reopen path for every reopened session
- [x] automatic callers and direct `selectedSessionID` writes skip hidden sessions; `selectWorkspace` takes the
      first visible session or leaves the selection; `reselectIfSelectionHidden` gains the whole-tree step and
      the nil result; a snooze change repairs only when the selected session becomes hidden; restore repairs
      after the sweep; expiry and clears never move the selection
- [x] sessions created or moved under a snoozed parent follow the inherited rule and are never selected or
      followed; Move Under and companion drops refuse snoozed parents
- [x] all-snoozed window: ⌘W does nothing there (`allSessionsSnoozeHidden`); the "N sessions snoozed" note with
      Show Snoozed… lands with the Snoozed palette in Task 5
- [x] the caller audit recorded in `.claude/rules/sidebar.md`, not in a code comment
- [x] tests: snoozing the selected session when it is the last flagged one moves the selection to a visible
      session or to none, and in flagged mode an unflagged selected session keeps the selection when a flagged
      session's snooze expires, in `AppStoreSnoozeTests`; closing the last visible session in a window whose other
      sessions are snoozed leaves no selection, in `AppStoreCloseReselectionTests`; a snapshot whose selected
      session is snoozed restores with a visible selection or none, in `SnapshotRoundTripTests` (input reaching
      the wrong place); a page companion opened with `--follow` under a snoozed parent leaves the selection
      where it was, in `AppStoreSnoozeTests`
- [x] `swift test` and `make test-app` pass

### Task 3: Wake modes and the delivery gate

**Files:**
- Modify: `agtermCore/Sources/agtermCore/AppStore+Snooze.swift`, `AppStore+Status.swift`, `AppStore+AgentAsk.swift`,
  `AppStore+Events.swift`, `AppStore+Companions.swift`, `PhonePush.swift`, `WindowLibrary.swift`,
  `WindowLibrary+Attention.swift`
- Modify: `agtermCore/Sources/AgtermServerKit/ServerActions+Effects.swift`
- Modify: `agterm/Notifications/NotificationManager.swift`, `agterm/Notifications/DockBadgeController.swift`,
  `agterm/Control/ControlServer+SessionActions.swift`, `agterm/Control/ControlServer+RemotePresentation.swift`,
  `agterm/Views/WorkspaceSidebar+FlaggedLayout.swift`, `agterm/Views/WorkspaceSidebar+Companions.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/AppStoreSnoozeTests.swift`, `PhonePushTests.swift`

- [x] episode tracking on the resulting session status plus held questions, armed on the next episode;
      `showing` set and cleared at the origin per the case table
- [x] Show While Blocked re-hides after the episode once the user has left the session, with a context parent
      kept through its companion's hold; Wake When Blocked ends the snooze, waking the parent per the table
- [x] `snoozeHoldsDelivery` asked at every delivery point in Context, each hold logged at `.notice`, `notify`
      returning a note; badge sums, the Dock total and folded marks filter per session before summing;
      delivered banners cleared on snooze; PhonePush drops a pending deferred send on snooze, queues no held
      episode, and keeps its existing hold-ended hook
- [x] tests: a block deferred while the Mac is active, then a quiet snooze, then an unsnooze, then the Mac
      going away with the same block still live, sends no push on the deferred tick, in `PhonePushTests`
      (a late alert for a parked session); a session already blocked at snooze time stays hidden until its
      next episode, and a Quiet parent shown as context for a showing companion still holds its own delivery,
      in `AppStoreSnoozeTests`
- [x] `swift test` and `make test-app` pass

### Task 4: Control API, CLI and remote routing

**Files:**
- Create: `agtermCore/Sources/agtermCore/ControlDispatcher+SessionSnooze.swift`
- Modify: `agtermCore/Sources/agtermCore/ControlProtocol.swift`, `ControlDispatcher.swift`, `ControlActions.swift`,
  `ControlActionsDefaults.swift`, `ControlProjection.swift`, `ControlTree.swift`, `AppStore+ControlTree.swift`,
  `RemoteCatalogActions.swift`, `RemoteOperation+Request.swift`, `CatalogFrames.swift`, `CatalogProjection.swift`,
  `CatalogOperationBook.swift`, `AppStore+Catalog.swift`, `AttachedForward.swift`, `AppStore+Presentation.swift`,
  `AppStore+RemotePresentation.swift`, `PresentationFrames.swift`, `PresentationFrame+Codable.swift`,
  `RemotePresentationClient.swift`, `PresentationHub.swift`
- Modify: `agtermCore/Sources/AgtermServerKit/ServerActions+Flags.swift`, `ServerCommandPolicy.swift`
- Modify: `agtermCore/Sources/agtermctlKit/SessionMetadataCommands.swift`, `SessionCommands.swift`
- Modify: `agterm/Control/ControlServer.swift`, `ControlServer+SessionActions.swift`, `ControlServer+RemoteActions.swift`,
  `ControlServer+AttachedForward.swift`, `ControlServer+RemotePresentation.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/RemoteCatalogActionsTests.swift`, `RemoteCatalogMirrorTests.swift`,
  `AttachedForwardTests.swift`, `RemotePresentationClientTests.swift`

➕ Worked as four review units, each vetted and committed on its own: the local command with the remote-window
operation, the remote-window mirror, attached rows, and explicit opens.

- [ ] `session.snooze` (`until` validated, `wake`, mode-only form) and `session.unsnooze` through protocol,
      dispatcher, `ControlActions`, `ControlServer`'s command switch and the CLI (`--for` presets, hidden
      `--until`); tree fields; top-level `tree.snoozeWakeMode`; new public initializer members defaulted
- [ ] remote windows: `RemoteOperation` cases whose argv carries `--until`, catalog fields including `showing`
      with an explicit cleared state, mirror application in `AppStore+Catalog`, origin-side mode resolution
      (Mac default, Quiet on Linux)
- [ ] attached rows: forwarded to the origin with `--until`, snooze state in the presentation snapshot and
      deltas behind a new hub kind applied by both `remoteEffects` and `observerEffects`, refused by an origin
      without it; no local fallback on either path; offline behavior per Solution Overview
- [ ] explicit opens of a remote or attached hidden row wait for the origin's unsnooze, parent included when
      needed, before selecting, including both session-link paths; a refusal leaves the selection alone
- [ ] tests: a remote host without the operation refuses with a clear error instead of dropping the snooze,
      in `RemoteCatalogActionsTests`, and an origin Mac without it refuses an attached row's snooze, in
      `AttachedForwardTests` (an older peer); a mirror reconnecting during a Show While Blocked episode shows the
      row, in `RemoteCatalogMirrorTests` for a remote window and `RemotePresentationClientTests` for an attached
      row (lost episode state)
- [ ] `swift test` and `make test-app` pass

### Task 5: Mac menus, palette, titlebar button and Settings

**Files:**
- Create: `agterm/Views/WindowContentView+Snoozed.swift`
- Modify: `agterm/Views/WorkspaceSidebar+ContextMenu.swift`, `agterm/AppActions+RemoteCatalog.swift`,
  `agterm/AppActions+Batch.swift`, `agterm/agtermApp+Menus.swift`, `agterm/Views/Palette.swift`,
  `agterm/AppActions.swift`, `agterm/AppActions+Palette.swift`, `agterm/Views/WindowContentView+Titlebar.swift`,
  `agterm/Views/WindowContentView+RecentSessions.swift`, `agterm/Views/SettingsView.swift`
- Modify: `agtermCore/Sources/agtermCore/BuiltinAction.swift`, `PaletteCatalog.swift`, `AppSettings.swift`
  (`InterfaceElement.snoozed`)

- [ ] row menu Snooze ▸ for local, remote and attached selections; Session ▸ Snooze ▸; six keyless built-ins
      with palette rows; `PaletteContext.hasSnoozed` across every open window, defaulted for the fork
- [ ] Navigate ▸ Snoozed (N) and Go to Snoozed… (`PaletteMode.snoozed`) with Return, ⌥Return actions menu and
      the hint line
- [ ] titlebar button and popover per the mockup, Settings ▸ Interface entry, Settings ▸ Notifications picker
      with a `.help` on its label and the tab checked not to scroll
- [ ] the all-snoozed window's "N sessions snoozed" note with Show Snoozed… in the detail deck, in place of
      "No session selected" (moved from Task 2, which keeps the predicate and the ⌘W no-op)
- [ ] build and launch an isolated Debug instance and show the menus, popover, palette, the all-snoozed window
      and Settings to Eugene before any test is written; adjust to his notes
- [ ] `swift test` and `make test-app` pass

### Task 6: iPhone

**Files:**
- Modify: `ios/App/Sessions/SessionList.swift`, `ios/App/Sessions/HostSessions.swift`,
  `ios/App/Views/SessionsView.swift`, `ios/App/Hosts/PushAlert.swift`, `ios/Tests/SessionListTests.swift`

- [ ] the workspace tree follows tree visibility and Needs You and `worst` follow delivery eligibility; the
      folded Snoozed section at the bottom, soonest first, reachable when it is the only section; showing rows
      stay in Needs You
- [ ] long-press Snooze ▸ on any row; Open / Unsnooze / Snooze for ▸ / Wake Mode ▸ on a snoozed row with the
      host commands in Technical Details, refused gracefully by a host without them
- [ ] push tap: a tap resolving to the list never wakes; a valid tap on a hidden session wakes it as the Mac
      banner click does; a valid tap on a showing session opens without ending the snooze
- [ ] show the phone screens to Eugene in a simulator before any test is written
- [ ] tests: `SessionList.build` keeps a quiet snoozed row out of Needs You, the tree and `worst` (a parked
      decision showing on the phone), and keeps a showing companion nested under its context parent instead of
      promoting it to top level
- [ ] `make test-ios` passes

### Task 7: Docs, agent skill, rules and the gates

**Files:**
- Modify: `site/docs.html`, `site/commands.html`, `site/index.html`
- Modify: `plugins/agterm/skills/agterm/SKILL.md`, `plugins/agterm/skills/agterm/reference.md`
- Modify: `.claude/rules/notifications.md`, `.claude/rules/control-api.md`, `.claude/rules/menu-actions.md`,
  `.claude/rules/settings.md`

- [ ] user guide section on snoozing (presets, wake modes, the list, keyboard, phone, CLI) with screenshots;
      the feature on the front page
- [ ] command reference for `session snooze` / `session unsnooze` and the tree fields
- [ ] agent skill: a trigger in SKILL.md's description ("snooze", "park a session") and the commands in reference.md
- [ ] rules: the delivery gate's call sites and badge sums, origin-authoritative routing for both remote shapes,
      the fifth source-order palette case, the new setting and `InterfaceElement.snoozed`
- [ ] full gates: `make test`, `make test-app`, `make lint`, `make test-ios`; revert `agtermCore/Package.resolved`
- [ ] move this plan to `docs/plans/completed/`

## Post-Completion
*Items requiring manual intervention or external systems - no checkboxes, informational only*

**Manual verification:**
- a snooze whose time passes while the Mac sleeps returns at wake, and one passed while agterm is closed
  returns at launch
- a quiet snoozed agent that blocks sends no push to a paired iPhone; the same agent under Show While
  Blocked alerts once and hides again after it is answered and left
- a session on a second Mac, both as a remote-window row and as an attached row, snoozed from either side
  shows the same return time, mode and episode state on both; with the second Mac offline the attached row
  returns at its time and refuses Unsnooze
