# OSC 9;4 progress on the session row

## Overview
- Programs such as package managers, builds and some agents report progress with OSC 9;4 (ConEmu).
  libghostty parses it and raises `GHOSTTY_ACTION_PROGRESS_REPORT`, which agterm ignores today.
- Show the report on the session's sidebar entry as a thin bar under the name, read it back as a
  `progress` field on the session's tree node, and emit a `progress` event on state changes.
- Remote panes need no new transport: an OSC sequence reaches a viewer in the pane's bytes and its own
  libghostty raises it, as OSC 9/777 already do (`control-api.md`, "Only a `notify` command is mirrored").
  Local, attached-Mac and agterm-server panes all report on the Mac that shows them.

## Context (from discovery)
- libghostty at the pin (`GHOSTTY_REV` 83fb9562, v1.4.0):
  - `ghostty_action_progress_report_s` carries `state` (remove, set, error, indeterminate, pause) and
    `progress` (-1 when absent, else 0-100).
  - Core forwards every report and ignores `progress-style` (bool, default true). The apprt checks it.
  - Upstream's macOS app clears a report 15 s after the last one, and a full reset (RIS) sends `remove`.
- `agterm/Ghostty/GhosttyCallbacks.swift`: the action switch, with no progress case.
- `agtermCore/Sources/agtermCore/Session.swift`: `paneIdentity`, `splitPaneIdentity`, the local scratch
  identity; `AppStore+Panes.swift` swap and split promotion move identities and surfaces together.
- `agterm/agtermApp.swift` `replacePane` retires a view without a close; `PaneLead.linkLost` can start a
  reconnect before the pane exits.
- `agtermCore/Sources/agtermCore/ControlEvents.swift`: `ControlEventKind` and `ControlEventPayload`;
  `agtermctlKit/EventCommands.swift` prints the human form.
- `agtermCore/Sources/agtermCore/ControlProjection.swift`: `ControlSessionNode`.
- `agtermCore/Sources/agtermCore/AppSettings.swift`: `InterfaceElement` with its sidebar section.
- `agterm/Views/SidebarRowViews.swift`, `WorkspaceSidebar.swift` (row diff key at :104, row config at :560).

## Decisions
- **Look**: a 2 pt bar under the session's name inside the row, as approved on the mockup (option B):
  - track `#3b3d47`;
  - fill width = percent, in the accent color for set, red for error, amber for pause;
  - indeterminate is an animated segment;
  - error or pause with no percent (`9;4;2`, `9;4;4`) fills the whole track in red or amber;
  - the right side (agent glyph, badge) is unchanged.
  - Hovering the row shows the pane and the report ("left: 42%", "right: error", "scratch: in progress");
    the accessibility value is the same text. The report carries no command label, so none is shown.
- **Split session**: the row shows only the focused terminal's report and hides the bar when that
  terminal has none (Eugene's pick; no fallback to another pane). The focused terminal is the visible
  scratch pane while scratch is shown, else the session's selected main or split pane, the
  `onScreenSurface` rule (`Session.swift:975`), not `focusedPane`, which knows only left and right.
  An inactive session uses the same rule on its remembered state.
- **Settings > Interface**: a new sidebar `InterfaceElement` case `sessionProgress`, visible by default.
  It hides only the row bar; the tree field and events keep reporting.
- **`progress-style = false`** in ghostty.conf drops reports and clears every stored one (reason `disabled`).
- **No manual clear command**: expiry and the clear reasons below cover stale display.
- **agterm-server exception** (approved by Eugene in a direct question): the server's own socket has no
  progress field or event, since no libghostty reads the PTY there, and a fresh attach shows nothing until
  the next report. Both are documented; parity would need a zmx patch at the PTY owner.

## Development Approach
- **testing approach**: TDD for the host-free model (tests first), tests in the same task for app wiring.
- Complete each task fully before moving to the next; all tests must pass before the next task.
- Update this plan when scope changes during implementation.

## Testing Strategy
- Swift Testing in `agtermCore` for state, precedence, expiry decisions, clear reasons, transitions,
  projection, event payload and human formatting.
- Hosted AppKit tests (`scripts/test-app.sh`, `-only-testing` while working) for the callback path, the
  row bar, the interface toggle and the tree read-back.

## Progress Tracking
- Mark completed items with `[x]` immediately; add new tasks with ➕ and blockers with ⚠️.

## Solution Overview
- `agtermCore` owns the model: per-pane progress keyed by stable pane identity, the row value, event
  transitions, coalescing decisions and the tree projection.
  The app target is the side-effect adapter: the callback, the timer, clear hooks and drawing.
- Each report resets its pane's 15 s deadline, even when the visible value is unchanged.
  The deadline lives outside observed state, so a repeat writes nothing the sidebar observes.
- Observed writes are equality-gated, and percent-only changes reach the row at a bounded rate, so a
  producer reporting hundreds of times a second cannot drive the outline at that rate.

## Technical Details
- `ProgressState`: `set`, `error`, `indeterminate`, `pause`. `PaneProgress { state, percent: Int? }`.
- Session storage maps pane identity to `PaneProgress` (observed) and pane identity to deadline (not
  observed). Program overlays do not take part: main, split and scratch terminals do.
- `ProgressClearReason`: `remove` (explicit `9;4;0` and a terminal full reset, which libghostty sends as
  the same remove at this pin), `expired`, `exited`, `closed`, `replaced`, `link-lost`, `disabled`.
- Event transitions per pane, carried on the wire as `transition`:
  - `started`: first report of set or indeterminate;
  - `resumed`: set or indeterminate after pause or error;
  - `paused`: pause, first report or not;
  - `error`: error, first report or not;
  - `cleared`: the pane's report removed, with `reason` and no `state`.
  - Set and indeterminate count as one running state, so a switch between them or a percent-only change
    emits nothing; error to pause emits `paused`, pause to error emits `error`.
- Tree: `progress` on `ControlSessionNode`, an optional array of `{pane, state, percent?}` with `pane` in
  the existing left/right/scratch vocabulary, absent when no pane reports.
- Event payload: `pane`, `transition`, `state` (resulting, absent on `cleared`), `percent`, `reason`;
  `EventFormatter.human` prints `progress <session> <pane> <transition> [<state>] [<percent>%]
  [reason=<reason>]`.
- Coalescing: at most one percent-only publication per pane per 100 ms, leading and trailing, so the
  latest value is published at the trailing flush during continuous reports and a busy producer never
  starves. It runs before the observed write. State changes (set and indeterminate included, which emit
  no event but change the bar), clears and focus changes publish at once. A queued percent is dropped
  when a newer report publishes a state change, when its report clears, when its surface is replaced, and
  when a newer percent equals the published value: the trailing flush never overwrites a newer state. The tree reads
  the published value, the same one the row shows.
- Callback: copy the struct, hop to main, resolve the surface's session and pane identity, and drop the
  report when that surface is no longer the pane's current one. The expiry check does the same.

## What Goes Where
- Implementation Steps: code, tests, docs in this repo.
- Post-Completion: manual checks against a real build and a remote host.

## Implementation Steps

### Task 1: Progress model, projection and event in agtermCore

**Files:**
- Create: `agtermCore/Sources/agtermCore/PaneProgress.swift`
- Create: `agtermCore/Tests/agtermCoreTests/PaneProgressTests.swift`
- Create: `agtermCore/Sources/agtermCore/AppStore+Progress.swift`
- Create: `agtermCore/Tests/agtermCoreTests/AppStoreProgressTests.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore.swift`, `AppStore+ControlTree.swift`, `AppStore+Panes.swift`,
  `AppStore+RemoteOverlay.swift`
- Modify: `agtermCore/Sources/agtermCore/ControlProjection.swift`
- Modify: `agtermCore/Sources/agtermCore/ControlEvents.swift`
- Modify: `agtermCore/Sources/agtermCore/AppSettings.swift`
- Modify: `agtermCore/Sources/agtermctlKit/EventCommands.swift`
- Modify: matching test files in `agtermCore/Tests/`

- [x] write failing tests: C-state mapping (percent -1 and out-of-range clamp), apply/clear per pane
      identity, the transition each apply or clear yields, equality gate, deadline refresh without an
      observed write, row value for the focused terminal (scratch shown, split, inactive session, idle
      focused pane hides the bar), 100 ms leading and trailing coalescing with drop on clear; set 10% published, set 20% queued, then
      pause 60% leaves pause 60% after the trailing flush; the same for set to indeterminate; a newer
      percent equal to the published one drops the queued value
- [x] implement `PaneProgress`, `ProgressState`, `ProgressClearReason` and the Session storage and
      transitions to pass them
      ➕ storage is a token-keyed `ProgressBook` on `AppStore` (Session.swift is at the file-length limit);
      the core teardown sites (split close, primary promotion, scratch close, pane restart, session leave)
      clear it as `closed`/`replaced`
- [x] write failing tests for the `progress` tree field (absent, one pane, split with scratch) and make
      them pass in `ControlProjection`
- [x] add `ControlEventKind.progress`, the payload fields and the human line, test-first, including every
      clear reason
- [x] add `InterfaceElement.sessionProgress` in the sidebar section, visible by default, with its test
- [x] `cd agtermCore && swift test` passes

### Task 2: App wiring, row bar and Settings toggle

**Files:**
- Modify: `agterm/Ghostty/GhosttyCallbacks.swift`
- Modify: `agterm/Ghostty/GhosttyApp.swift` (read `progress-style`, re-read on config change)
- Modify: `agterm/agtermApp.swift`, `agterm/AppStore+Panes.swift` or their current homes (replace,
  restart, held exit, close, link-loss clears)
- Modify: `agterm/Views/SidebarRowViews.swift`, `agterm/Views/WorkspaceSidebar.swift`
- Modify: the Settings > Interface view
- Modify: hosted tests in `agtermTests/` and a control UI test for the tree read-back

- [x] add the `GHOSTTY_ACTION_PROGRESS_REPORT` case with the current-surface guard, gated on
      `progress-style`; disabling clears every pane with `disabled`; the 100 ms coalescer sits before the
      observed write
- [x] run the 15 s expiry per pane, guarded against a replaced surface; clear on replacement or restart,
      held child exit, close and link loss, each with its reason, and emit the events
      ➕ also clear the paths that bypass app `replacePane` and `closeScratch`: the remote scratch reconnect
      through core `replaceScratchSurface` (or at `remoteScratchStopped`), and catalog primary
      reconciliation retiring a surface directly, before the slot changes so the event names the pane;
      resolve the callback's store through the visible-store lookup so a soft-closed session's surface
      cannot refill the book
- [x] draw the 2 pt bar under the name per the approved look, with indeterminate animation, the full red
      or amber track for error and pause without a percent, tooltip and an accessibility value; add progress to the row's diff key without driving reloads per report
- [x] wire the `sessionProgress` toggle into Settings > Interface
- [x] hosted tests: a report sets the bar and the tree field, `remove` and expiry clear it, a swap keeps
      it with its pane, a replaced surface's late report is dropped, the toggle hides only the bar
      (expiry and the swap are pinned host-free in `AppStoreProgressTests`; a real `/bin/sh` surface
      pins the libghostty callback in `GhosttyCallbacksTests`)
- [x] targeted `-only-testing` runs pass; revert `agtermCore/Package.resolved`

### Task 3: Docs, skill, and the gates

**Files:**
- Modify: `site/docs.html`, `site/commands.html`
- Modify: `plugins/agterm/skills/agterm/SKILL.md`, `plugins/agterm/skills/agterm/reference.md`
- Modify: `.claude/rules/control-api.md`, `.claude/rules/notifications.md`, `.claude/rules/sidebar.md`

- [ ] docs.html: the row bar, `progress-style`, the Interface toggle, the server exception and the
      fresh-attach gap; commands.html: the tree field and the `progress` event with its reasons
- [ ] skill: a `when_to_use` trigger ("watch a build's progress") and the event and field in reference.md
- [ ] rules: the progress ownership and clear-reason contract once in control-api.md, cross-referenced from
      notifications.md and sidebar.md
- [ ] verify every Overview and Decisions item is implemented
- [ ] run `swift test`, `make test-app`, `make lint` once; revert `agtermCore/Package.resolved`
- [ ] move this plan to `docs/plans/completed/`

## Post-Completion
- Manual: in a Debug instance, `printf '\e]9;4;1;42\e\\'`, then states 2, 3, 4 and 0, a split with both
  panes reporting while focus moves, and a 15 s silence.
- Manual: an attached agterm-server pane and an attached Mac pane reporting progress on the viewer.

Smells pre-check: skipped — non-Go project
