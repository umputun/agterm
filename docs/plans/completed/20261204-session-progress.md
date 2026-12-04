# session.progress control command

## Overview

- Add `session.progress`, a control command that sets and clears a terminal's OSC 9;4 sidebar progress bar for
  callers that cannot write into the pane: an agent's tool shell, agterm event hooks, background jobs, and the
  detached children of an overlay job.
- CLI: `agtermctl session progress set|pause|error|indeterminate [PERCENT] | clear [--pane SLOT] [--pane-id ID]`.
- The command writes into the same `ProgressBook` entry the program's own OSC uses (last writer wins, 15 s
  lifetime per write), so read-back is the existing tree `progress` field and `progress` event.
- Remote parity: a Mac origin mirrors API writes to its viewers on the presentation stream, a viewing Mac writes
  locally, an overlay job's write reaches the Mac presenting it, and agterm-server supports the command.

## Context (from discovery)

- Progress core: `agtermCore/Sources/agtermCore/AppStore+Progress.swift` (`reportProgress`, `clearProgress`,
  `shownProgress`, `progressNodes`, `progressSlot(forToken:)`), `PaneProgress.swift` (`ProgressBook`, lifetime,
  clear reasons), `TerminalSurface.swift` (`progressToken` = `paneToken` for panes, own token for overlays),
  `Session.swift` (`paneToken(for:)`, `paneRole(forToken:)`, `focusedPane`, `activeSurface`).
- OSC wiring and the `progress-style` gate live in the app: `agterm/agtermApp+Progress.swift`,
  `agterm/Ghostty/GhosttyApp.swift` (`progressStyle`), `agterm/SettingsModel.swift` (`clearProgressIfDisabled`).
- Command pattern to follow: `session.info` across `ControlProtocol.swift`, `ControlDispatcher+SessionMetadata.swift`,
  `ControlActions.swift`/`ControlActionsDefaults.swift`, `agterm/Control/ControlServer+SessionInfo.swift`,
  `agtermctlKit/SessionMetadataCommands.swift`, and its tests (`ControlDispatcherSessionMetadataTests`,
  `SessionMetadataCommandsTests`, `MockControlActions`, `agtermTests/ControlServerSessionInfoTests`).
- Presentation stream: `PresentationFrames.swift` (body kinds), `PresentationFrame+Codable.swift`,
  `PresentationHub.swift` (`supportedKinds`, `publish`, `send(_:toOwner:)`, `isConnected`, `supports`),
  `RemotePresentationClient.swift` (snapshot and live apply through effects), `AppStore+RemotePresentation.swift`
  (viewer apply, `closeReplicaOverlay` job lookup), `AppStore+SessionState.swift` (origin publishes `info`),
  `AppStore+RemoteLayout.swift` (`addOriginSplit`, scratch replacement).
- Disposal sites that clear through a surface today: `AppStore+Panes.swift` (`clearPaneOwnedState`, split close,
  primary promotion); agterm-server restart reuses the identity: `AgtermServerKit/ServerActions+Restart.swift`.
- agterm-server: `AgtermServerKit/ServerCommandPolicy.swift` (default-deny `served` list), `ServerActions*.swift`.
- Overlay jobs: `agterm/Control/ControlServer+OverlayJobs.swift`, `AppStore+RemoteOverlay.swift`.

## Development Approach

- **testing approach**: Regular (code first, then tests in the same task)
- complete each task fully before moving to the next; every task ships its tests
- while working, run only the tests the task touches (`swift test --filter ...`,
  `xcodebuild ... -only-testing:agtermTests/<Class>/<test>`); the full gates run once in the last task
- revert `agtermCore/Package.resolved` after any `xcodebuild` hosted run; it is never part of this change
- probes only on an isolated Debug socket, never the default one
- update this plan when scope changes; prefix discovered tasks with `added:` and blockers with `blocked:`

## Testing Strategy

- core: `agtermCore` unit tests for dispatcher validation, the store write/read/clear paths, presentation frame
  codec, hub negotiation, viewer apply, and the server store
- CLI: `agtermctlKitTests` for argument parsing and the built request
- app: hosted `agtermTests` for the app action (progress-style refusal, routing) and the job route
- no XCUITest: nothing visual changes; the bar is the shipped one

## Solution Overview

Decisions are settled (design reviewed with codex over three rounds, picked by Eugene on 2026-12-04):

- Pane targets are keyed by pane identity (A2): a pane slot needs a live pane identity, not a realized surface.
- Overlay slots need a realized program surface and use its `progressToken`.
- `set` requires PERCENT; `pause`/`error` take an optional one; `indeterminate`/`clear` refuse one; out of range is
  refused, not clamped. A clear uses the existing `remove` reason.
- While `progress-style = false` the command is refused: `progress bars are off (progress-style = false)`.
- A command on a viewing Mac against an attached row writes locally there (B1), like status/context/info.
- An overlay job handed to another Mac: the origin forwards the write to the presenting Mac by job id; the origin
  tree does not list it (approved read-back exemption).
- agterm-server supports the command through the same identity-keyed store.

### Decisions carried from the draft (`/tmp/progress-api-design.md`)

| decision | status | note |
|---|---|---|
| own wire command `session.progress` | kept | an older app fails to decode a new name instead of dropping a field |
| dispatcher-first validation in `agtermCore` | kept | a bad call changes nothing and is never forwarded |
| defaulted refusing `ControlActions` requirement | kept | agterm-linux still builds |
| percent per verb (set required, pause/error optional, others refused, no clamp) | kept | Eugene's pick |
| `--pane` takes `TerminalZoomSurface` names | kept | same names as the read-back `progress[].pane` |
| strict `--pane-id`, no `Session.paneAddress` reuse | kept | codex finding: its fallback could hit another pane |
| default pane `left`; examples pass `--target "$AGTERM_SESSION_ID"` | kept | `--target` defaults to `active` |
| A2 identity-keyed pane targets | kept | Eugene's pick |
| identity-based clears at replace, split close, promotion, server restart | kept | codex finding |
| one book entry shared with program OSC, last writer wins, 15 s per write | kept | |
| clear reason `remove` | kept | no new enum case |
| refuse while `progress-style` is off | kept | Eugene's pick |
| `progress` frame per accepted API write, `remaining` at send, no coalescing | kept | hub sink drops stalled viewers |
| frame pane = origin pane identity, scratch daemon identity for a scratch | kept | matches only the scratch written for |
| snapshot carries current entries with remaining lifetime, any writer | kept | |
| viewer caps `remaining` at `ProgressBook.lifetime` | kept | a bad origin cannot pin a bar |
| last-received-wins per Mac, documented | kept | two unsynchronized transports |
| receiving Mac's `progress-style` gate on frames and snapshots | kept | read in the app effects, not copied into core |
| stream end clears nothing | kept | expiry covers it |
| `progress` kind negotiated for broadcasts and held deltas | kept | `publish` does not filter today |
| shownProgress picks slot first, `focusedPane` under page/scratch precedence | kept | merged #1166 precedence kept; codex finding |
| no republish at mount | kept | dropped the earlier nudge: it extends deadlines and drops queued percents |
| B1 viewer-local write on attached rows | kept | Eugene approved the remote gap |
| job route by job id + owner, `isConnected` then `supports` then `send` | kept | `send` unchanged |
| origin read-back exemption for handed-over jobs | kept | Eugene approved |
| agterm-server supported (A2) | kept | |
| `surface:<id>:<slot>` addressing from the handoff | dropped | same information as `--pane` slot names, two vocabularies |
| `AttachedForward` for viewer-side commands (B2) | dropped | one ssh exec per call |

## Technical Details

- `ControlCommand.sessionProgress = "session.progress"`; `ControlArgs` carries `mode`, `percent`, `pane`, `paneID`
  (reuse existing fields where they already exist).
- Dispatcher builds a validated value (state + optional percent, or clear) before any action runs.
- Pane resolution for this command: nonempty `paneID` → the slot whose live token or pane identity matches, else
  `unknown pane id: <id>` (even with `--pane`); otherwise `--pane` slot, default `left`. Pane slot → its live pane
  token (realized surface token, or daemon-backed identity); a structural UUID with no running pane is refused.
  Overlay slot → realized program surface's `progressToken`, refused without one (`no terminal in <slot>`).
- Write: `reportProgress(.update(...) | .remove, token:, session:)`. Result: ok with `result.pane`.
- `progress-style` gate stays in the Mac adapter, read when it runs, as OSC does: the command action and the
  app's presentation effects (live frames, snapshots, job frames) read `GhosttyApp.progressStyle`.
  `SettingsModel.clearProgressIfDisabled` keeps owning the clear on reload. No copy in `AppStore` (it would need
  seeding in every store `WindowLibrary.makeStore` builds); agterm-server has no switch.
- Reads (`shownProgress`, `progressNodes`) use the slot's book token with no liveness probe: the pane identity
  (`paneIdentity`, `splitPaneIdentity`, a Live scratch's client/daemon identity), including an attached replica's
  mapped identity before mount, and an ordinary local scratch's realized surface token (its UUID lives only in the
  surface environment, there is no `scratchClientIdentity`, so it never has a pre-mount report).
- Liveness applies to command writes only: on a Mac, the owned-identity plus `daemonProbe` rule `AppStore.livePanes`
  uses (`AppStore+Messages.swift`), without its mail bookkeeping; headless, `paneToken(for:)` over
  `daemonBackedPanes`. An attached replica has no locally owned daemon, so a write to one needs its realized surface
  (B1); mirrored frames are applied by the presentation path, not this check.
- `ProgressBook.report` gains a lifetime parameter (default `lifetime`) for mirrored writes.
- Presentation body `progress`: `{pane: String (origin identity), state: String?, percent: Int?, remaining: Double}`;
  `state == nil` is a clear. Job-addressed variant for §7: `{job: String, state?, percent?, remaining}`.
  Snapshot field `progress: [PresentationProgress]?`, optional on the wire: `PresentationSnapshot` uses synthesized
  Codable and an older origin omits the key, which a required field would turn into `bad frame` and a disconnect.
  The job frame goes only to a PROGRAM reservation (`RemoteOverlaySlot.page == nil`); a handed-over page is refused.

## What Goes Where

- Implementation Steps: code, tests and docs in this repo.
- Post-Completion: manual checks across two Macs and an agterm-server host.

## Implementation Steps

### Task 1: Identity-keyed progress in the core store

**Files:**
- Modify: `agtermCore/Sources/agtermCore/AppStore+Progress.swift`
- Modify: `agtermCore/Sources/agtermCore/PaneProgress.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+Panes.swift`
- Modify: `agtermCore/Sources/AgtermServerKit/ServerActions+Restart.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/AppStoreProgressTests.swift`, `PaneProgressTests.swift`

- [x] `shownProgress` picks the on-top slot first from observed state (program overlay, merged page/scratch
      precedence, then `focusedPane`), then reads that slot's token; pane slots read by identity
- [x] `progressNodes` reads pane slots by identity, so a surfaceless pane with an entry is listed
- [x] replace, split close, primary promotion and the server restart clear by the retiring pane identity before it
      leaves the slot
- [x] `ProgressBook.report` takes an optional lifetime
- [x] reads use the slot's book token with no probe (pane identity, mapped identity before mount, ordinary scratch
      by realized token); the restart path is covered by fixing `clearPaneOwnedState`, which
      `ServerActions+Restart.swift` already calls
- [x] tests (seed book entries directly): focused shown right pane with an entry and no surface while the left
      surface exists shows the right bar before and after mount with the same expiry; a hidden Live split listed in
      `progressNodes`; each disposal site clears a surfaceless entry; ordinary scratch read by its realized token;
      lifetime parameter; existing progress tests still pass
- [x] run `swift test --filter Progress` - must pass before task 2

### Task 2: session.progress command, local path

**Files:**
- Modify: `agtermCore/Sources/agtermCore/ControlProtocol.swift`, `ControlActions.swift`, `ControlActionsDefaults.swift`
- Create: `agtermCore/Sources/agtermCore/ControlDispatcher+SessionProgress.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+Progress.swift` (command write + strict resolution)
- Modify: `agtermCore/Sources/agtermctlKit/SessionMetadataCommands.swift` (or a new `SessionProgressCommands.swift`)
- Create: `agterm/Control/ControlServer+SessionProgress.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/MockControlActions.swift`
- Create: `agtermCore/Tests/agtermCoreTests/ControlDispatcherSessionProgressTests.swift`
- Create: `agtermCore/Tests/agtermctlKitTests/SessionProgressCommandsTests.swift` (if a new CLI file)
- Create: `agtermTests/ControlServerSessionProgressTests.swift`

- [x] protocol command, args and dispatcher validation (verbs, percent rules, slot names, strict `--pane-id`)
- [x] `ControlActions` requirement with a refusing default; core write through the resolved token
- [x] app action: target resolution, write liveness rule, `progress-style` refusal read from
      `GhosttyApp.progressStyle`, `result.pane`
- [x] CLI subcommand with help text naming `$AGTERM_SESSION_ID` and `$AGTERM_PANE_ID`
- [x] tests: dispatcher table for wire arguments only (each verb with and without percent, out of range, unknown
      slot name) and that dispatch calls the action; store or hosted action suite for target-dependent rules
      (unknown pane id with and without `--pane`, overlay slot without surface, hidden Live split with a running
      daemon accepted, structural UUID refused); CLI parsing; hosted e2e set/refresh/clear read back through `tree`
      and the `progress` event, OSC and API sharing one entry, refusal while progress-style is off
- [x] run the touched core, CLI and hosted tests - must pass before task 3

### Task 3: Mirror API writes from a Mac origin to its viewers

**Files:**
- Modify: `agtermCore/Sources/agtermCore/PresentationFrames.swift`, `PresentationFrame+Codable.swift`
- Modify: `agtermCore/Sources/agtermCore/PresentationHub.swift` (kind, negotiated publish incl. held deltas, snapshot)
- Modify: `agtermCore/Sources/agtermCore/RemotePresentationClient.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+Presentation.swift` (snapshot built here for both origin kinds)
- Modify: `agtermCore/Sources/agtermCore/AppStore+RemotePresentation.swift`, `AppStore+Progress.swift`
- Modify: `agterm/Control/ControlServer+RemotePresentation.swift` (`remoteEffects`: apply + progress-style gate)
- Modify: `agtermCore/Tests/agtermCoreTests/PresentationFramesTests.swift`, `AppStoreProgressTests.swift`
- Modify: `agtermTests/ControlServerRemotePresentationTests.swift` (or the nearest existing remote presentation suite)

- [x] `progress` body and optional snapshot field; kind added to `supportedKinds`
- [x] origin: each accepted API write to a pane slot publishes one frame (identity, scratch daemon identity,
      `remaining` at send), only to viewers whose hello lists the kind, held deltas included
- [x] viewer: map through `RemoteBinding`/`originScratch`, write under the mapped local identity even before the
      surface exists, cap `remaining` at the lifetime, drop unmapped panes; the app effect applies the progress-style
      gate to live frames and snapshots
- [x] a command on a viewing Mac against an attached row writes locally (B1); no forward
- [x] added: closing or replacing an attached row's hidden scratch with no local surface clears its local client
      token before dropping the mapping (`AppStore+RemoteLayout.swift` clears only the origin daemon id), so a
      pre-mount scratch report cannot expire late onto the replacement's slot
- [x] tests: codec round trip; an old snapshot fixture without the `progress` key decodes; a same-value API refresh
      sends a live frame though `published` stays put; negotiated publish skips a viewer without the kind; snapshot with
      remaining lifetime; viewer apply before mount; cap; unmapped pane dropped; gate off drops; stale snapshot
      applies last-received-wins
- [x] run the touched tests - must pass before task 4

### Task 4: Route a handed-over overlay job's write to its presenter

**Files:**
- Modify: `agtermCore/Sources/agtermCore/AppStore+RemoteOverlay.swift` (the shared program-job route, used by the
  Mac origin here and by agterm-server in Task 5)
- Modify: `agterm/Control/ControlServer+OverlayJobs.swift` (Mac call site), `ControlServer+RemotePresentation.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+RemotePresentation.swift`, `RemotePresentationClient.swift`
- Modify: the job/overlay hosted and core test suites beside them

- [x] origin: an overlay slot holding a PROGRAM reservation (`page == nil`) resolves to its current job id and owner;
      a page reservation is refused; `isConnected`, then
      `supports`, then `send` the job-addressed frame; answers ok (queued), `the viewer showing this overlay is gone`,
      or `the Mac showing this overlay is too old for this`
- [x] presenter: match the job in `overlayReplicas` across slots before touching its surface; no match, no-op
- [x] tests: each answer; page reservation refused; presenter matches session-wide and pane overlays; wrong job
      ignored; origin tree lists nothing for the reservation
- [x] added: a job already ended under its held surface is refused as a local held overlay is, and a frame the
      presenter's stream drops answers the viewer-gone refusal; the route sits in `writeProgress`, so
      `ControlServer+OverlayJobs.swift` needed no change
- [x] run the touched tests - must pass before task 5

### Task 5: agterm-server support

**Files:**
- Modify: `agtermCore/Sources/AgtermServerKit/ServerCommandPolicy.swift`, `ServerActions*.swift`
- Modify: `agtermCore/Tests/AgtermServerTests/` (the suite covering served commands and `ServerStreamsTests.swift`)

- [x] list `session.progress` in `served`; server action resolves panes by identity (no surfaces), no gate
      (done in Task 2: `ServerCommandPolicyTests` requires every command classified, so the listing and the plain
      pane write could not wait; `ServerActions+Progress.swift`, `ServerActionsProgressTests.swift`)
- [x] the server's overlay slot calls Task 4's shared program-job route before the no-surface refusal (the server starts these
      jobs in `ServerActions+Overlay.swift`)
- [x] server publishes the same `progress` frame to Mac viewers of its rows, and its tree/events report the entry
- [x] tests: served command writes, reads back, expires; restart clears through `clearPaneOwnedState`; frame
      reaches a subscriber; server-side overlay progress dispatch reaches the job's owner
- [x] added: no server code beyond Task 2 was needed; `ServerActions.setSessionProgress` calls `store.writeProgress`,
      which carries Task 3's publish and Task 4's job route, so this task is the server-side tests
- [x] run the touched tests - must pass before task 6

### Task 6: Docs, verification, wrap-up

**Files:**
- Modify: `site/commands.html`, `site/docs.html` ("Progress bars"), `plugins/agterm/skills/agterm/SKILL.md`,
  `plugins/agterm/skills/agterm/reference.md`, `.claude/rules/control-api.md` (Progress, Public catalog, Remote
  sessions, agterm-server exception rewritten for API writes)

- [x] user docs: command, verbs, percent rules, 15 s refresh requirement, `--target`/`--pane-id` examples for hooks
      and agent shells, remote behavior (viewer-local writes, job overlays)
- [x] skill: SKILL.md description trigger and section pointer; reference.md entry
- [x] control-api.md: write path, identity keying, frame contract, ordering, job route and its read-back exemption,
      server support; catalog list (no count anywhere)
- [x] `EventFormatter.human` unchanged (confirm the existing line covers API writes)
- [x] gates once: `cd agtermCore && swift test`, `make test-app`, `make lint`; revert `agtermCore/Package.resolved`
- [x] probe on an isolated Debug socket: set, refresh, clear, expiry, refusal with progress-style off
- [x] move this plan to `docs/plans/completed/`

## Post-Completion

**Manual verification:**
- two Macs: origin hook writes reach a viewer; a viewer's local write shows only there; reconnect replays with the
  remaining time; a job overlay's detached child drives the presenter's bar
- agterm-server host: `agtermctl session progress` over ssh shows on the Mac viewing that row

Smells pre-check: skipped — non-Go project
