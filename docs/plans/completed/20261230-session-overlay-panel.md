# Show a whole session in an overlay panel

## Overview
- `agtermctl session overlay open --session ID` opens a floating panel over the target session and shows another
  session in it, with one pane or both, on whichever Mac leads the target session.
- Today a session can be shown in one place only: selecting it leaves the page or session the user was in.
  The first caller is agterm-hub, whose terminal button then opens a task's session over the hub page, also on
  another Mac that shows the hub.
- The panel never moves the shown session's own surfaces.
  It attaches to the running panes a second time through zmx: directly on the same Mac, over ssh from another one.
- The look is the approved picture: the floating overlay frame of today, two terminals and the split divider inside it.

## Context (from discovery)
- Overlay slot: `agtermCore/Sources/agtermCore/Session.swift` (overlay fields, `topmostSurface`),
  `Session+OverlayVisibility.swift`, `Session+HtmlOverlay.swift` (`teardownOverlaySlot`), `AppStore+Panes.swift`
  (`openOverlay`, `releaseOverlay`), `AppStore+PendingClose.swift` with `AppStore+RemoteOverlay.swift`
  (`releaseLeavingSession`), `agterm/Views/WindowContentView+Detail.swift` (`overlayPanel`),
  `WindowContentView+Zoom.swift`, `SplitRatioAccessor.swift` (tied to `Session`).
- Lead: `ZmxLead.swift` (`ZmxLeadBook`, `followsRemotely`), `AppStore+OpenWork.swift` (`place`),
  `AppStore+RemotePresentation.swift` (`originLeads`), `agterm/Ghostty/PaneLead.swift`,
  `agterm/agtermApp+PaneReattach.swift`, `agterm/Views/PaneLeadCover.swift`, `agterm/Commands/KeyboardMonitor.swift`,
  `agterm/Control/ControlServer+PaneLead.swift`.
- Attach: `RemoteSession.swift` (`attachCommand`, `attachPaneCommand`), `agterm/Ghostty/ZmxClient.swift` (`endpoint`),
  `AppStore.daemonProbe`.
- Links and pastes: `GhosttySurfaceView+Input.swift` (`linkClickRemoteSession`), `OverlayReplica.swift`
  (`overlayRunsOnOrigin`), `ControlServer+PasteTransfer.swift`.
- Remote hand-over: `AppStore+RemoteOverlay.swift`, `RemoteOverlays.swift`, `PresentationHub.swift`, `PresentationFrames.swift`,
  `RemotePresentationClient.swift`, `agterm/Control/ControlServer+RemotePresentation.swift`,
  `agtermCore/Sources/AgtermServerKit/ServerActions+Overlay.swift`.
- Command: `ControlProtocol.swift` (`ControlArgs`), `ControlDispatcher+Overlay.swift`, `ControlActionsDefaults.swift`,
  `agtermctlKit/SessionCommands.swift`, `AppStore+ControlTree.swift`.
- Rules: `.claude/rules/control-api.md`, `menu-actions.md`, `libghostty.md`, `zmx.md`, `tests.md`, `local-builds.md`.
- Four files this touches are within 15 lines of the 1000-line limit: `AppActions.swift` (998), `AppStore.swift` (994),
  `ControlServer+SessionActions.swift` (993), `SessionCommands.swift` (985). New code goes into extension files, and
  `focusSessionPane`, `resizeSplit` and `setSplitFocus` move to one where they have to grow.

## Development Approach
- **testing approach**: Regular (code first, then tests in the same task)
- The Tests section of `CLAUDE.md` replaces the usual "every task adds tests": a test is added only for a failure a user
  would suffer and nothing cheaper shows. Each task lists the ones that qualify.
- Run only the tests a task touches; the full gates run once in the last task.
- Complete each task before the next, and update this file when scope changes.

## Progress Tracking
- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix, blockers with ⚠️ prefix

## Solution Overview

**The panel is a third covering occupant of the session-wide slot**, beside a program and a page.
It keeps the slot's size, hide and show, ⌘W, close, backdrop and teardown.
New is a second surface in the slot and a value that says what is shown.

```swift
public struct SessionPanel: Equatable, Sendable {
    public struct Pane: Equatable, Sendable {
        public let id: UUID
        public let sourcePane: UUID
        public let source: PanelSource
    }
    public let session: UUID
    public let name: String
    public internal(set) var panes: [Pane]
    public let axis: SplitAxis
    public var ratio: Double
    public var secondFocused: Bool
}

public enum PanelSource: Equatable, Sendable {
    case local(daemon: String)
    case remote(row: UUID, origin: RemoteBinding.Origin, daemon: String)
}
```

- `Pane.id` is the panel pane's own lead identity: fresh per open, kept across re-attaches, never the shown pane's.
  `sourcePane` is the shown pane's identity on this Mac, or on the origin for a panel handed to another Mac.
- `Session.sessionPanel` holds the value. The first pane uses the existing `overlaySurface`, the second a new
  `overlaySplitSurface`; `focusedOverlaySurface` picks between them.
- `programOverlayActive` stays true for a panel, since focus, zoom, copy, text and font ask it about a terminal in the
  slot. `overlay result` and progress ask about a program and exclude a panel. Duplicate as Companion stays refused
  under a panel, as under a program.
- Rejected: a hidden `Session` outside `store.workspaces` (taking the lead and reconnecting resolve a session's store
  and silently do nothing without one), and a program overlay running two commands (a job is one program, one surface,
  one exit code).

**Lead.** `GhosttySurfaceView.leadIdentity` is the pane id for a panel surface and `UUID(paneToken)` for every other.
Every lead reader takes it: all of `PaneLead`, `disconnectedRefusal`, `KeyboardMonitor.Presses` and the
`session.lead --pane-id` lookup; `PaneLead.roleChanged` finds a panel's store through its target, or the tree would not
report the change. A panel surface carries no `AGTERM_PANE_ID`, so it never receives mail or status.
Each pane attaches with a claim, so opening the panel moves the size and the keyboard to it.

**Attach.** The guarded `env ... zmx attach` words of `attachCommand` move into one function both transports use.
Locally it is quoted with `ZmxClient.endpoint`; over ssh the panel uses `attachPaneCommand` with its lead and
`awaitsDaemon: false`. A missing daemon ends the attach, never starts a shell.
On a lost link that command reports it by title and waits; the report reaches `PaneLead.linkLost`, which closes the panel.

**One rule for how a pane leaves.** A pane whose attach ended leaves the panel, the other takes the whole panel, and the
panel closes with its last pane. That covers a closed pane, a restarted one and an exited shell, as Eugene chose on
2026-12-30; a restarted pane shows again on the next open. A lost ssh link closes
the whole panel at once. Nothing reconnects.

**Another Mac.** The origin sends `overlay.session` to the viewer that leads the target, under a new capability kind of
the same name. The frame names panes by UUID and carries no host, path or command: the viewer takes host and endpoint
from the target row's own binding and derives each daemon name from the UUID.
The slot on the origin is a `RemoteOverlaySlot` marked as a panel, with no job.
`overlay.session.state` then carries what changes meanwhile: the shown panes holding a question and, with `--title-bar`,
the names and context of the shown session. The viewer applies its own Interface settings to them.

## Technical Details

**Command**
- `session.overlay.open` gains the argument `session`. An older agterm drops it and answers
  `session.overlay.open requires a command`, so nothing opens by mistake.
- The dispatcher sends it to a new synchronous `ControlActions` method, `openSessionPanel(_:window:options:)`, with a
  refusing default in `ControlActionsDefaults.swift` so agterm-linux keeps building.
- `--session` resolves like every session target, across all open windows; `--window` scopes the target only.
  The usual `no such session` and ambiguous-prefix errors apply.
- The command runs on the agterm that receives it, also for a target or a session attached from another host.
- It takes `--size-percent`, `--width`, `--height` and `--follow`. With no percent the dispatcher uses 95, so the panel
  always floats, and `--width` or `--height` alone is accepted with `--session`. `overlay resize --full` still works.
- `--title-bar` (Eugene's request on 2026-12-30, with the panel running) adds a bar with a close button and the shown
  session's title. The title is `TitlebarLabel` itself in its one-row form, so names, context, host and the Interface
  settings are the window title bar's, never a second rule. Without it the panel has no bar. It needs `--session`.
- `--block` is a CLI loop and is refused there; every other refusal is the dispatcher's or the host's.

| Case | Answer |
| --- | --- |
| a command, a page source or any other open flag with `--session`, `--pane`, `--wait`, `--cwd` and `--background-color` included | `session.overlay.open: --session takes only a size, --title-bar and --follow` |
| `--title-bar` without `--session` | `session.overlay.open: --title-bar requires --session` |
| the target itself | `session.overlay.open: a session cannot be shown over itself` |
| a page session, or a pane to show that is not running in zmx or not attached right now | `session.overlay.open: that session has no running Live panes to show` |
| slot taken, or taken and hidden | `overlay already open`, `overlay hidden` (as today) |
| the viewer lacks the capability | `session.overlay.open: the Mac showing this session is too old to show a session panel` |
| the viewer would need a third host | `session.overlay.open: a session attached from another host can be shown only on this Mac` |
| agterm-server with no Mac connected | `no connected Mac to show the overlay` |

The last one differs from a program on purpose. A program without a viewer waits for one with its job; a panel has no
job, so it is refused and never offered to a later viewer. A HUD in the slot yields to the panel, as to a program.

**What is shown.** The panes the session itself shows (`Session.renderedPanes`): both of a shown split, the focused one of
a hidden split. Only those panes are checked, before the slot is taken, so a refusal leaves the caller its fallback.
A local pane needs zmx backing and a running daemon from `daemonProbe`, since a daemon can outlive the switch to ordinary
shells. A pane attached from another host needs a live attachment here: a reported zmx role, and not ended, held or
waiting. Attaching to one its host has not started yet could end the host's own new pane. Neither check uses ssh, so the
command cannot hold the control socket.
Axis and ratio start as the session's; dragging the panel's divider changes the panel alone. The scratch, overlays, questions and message panels of the shown session are not part of the panel.

**Other commands on a panel shown on this Mac**
- `overlay close`, `resize`, `hide`, `show`, `toggle`: as for a program.
- `overlay copy`, `overlay text`: the focused pane; a covered one answers `PaneLead.coveredRefusal`.
- `surface zoom`: the whole panel, both panes and the divider.
- `overlay result`: `session.overlay.result: a session panel has no result`.
- `session focus` in every form, the pane focus actions and ⌃1/⌃2: the panel's panes while the panel is the visible cover.
  `session resize` moves the panel's divider then. With one pane, `session focus` and `session resize` answer
  `panel has one pane` and the keys do nothing. They work in a zoomed panel too, the one pane focus zoom allows.
  Menu and palette titles follow the panel's axis; Close Split keeps asking about the session's own split.
- `session lead --pane-id` takes the lead of a panel pane by the id the tree reports.

**The same commands on the origin, for a panel on another Mac.** `overlay close` and `resize` work. `hide`, `show`,
`toggle`, `copy`, `text`, `session focus` and `session resize` answer `overlay is shown on another Mac`, and nothing under
the panel changes; `--pane` still addresses a pane's own overlay. On an agterm-server origin the last four keep the
refusal they have there for every session. The user on the viewing Mac can hide, focus and resize there.

**Read-back.** The target's tree node gets `overlaySession`: `session`, `panes` (each `left|right`, `id`, `lead`), `focused`,
`axis`, `ratio`. `overlay` stays true. An origin whose viewer shows the panel lists it in `remoteOverlays[]` with `session`.

**A panel on this Mac is not another Mac.** The shown session's own pane becomes a follower, which routing reads as
"used elsewhere". `ZmxLeadBook` therefore records which pane on this Mac each panel pane shows, and one predicate,
`leadsHere(pane:)`, is true when the pane or a panel of it here leads. Three places use it: `followsRemotely` (new
questions and pages), `AppStore+OpenWork.place` (work already open, so a question on another Mac comes home) and
`originLeads` (so the origin of an attached session keeps routing its work here). `role(pane:)` keeps the real follower
role for the cover, input and the tree. The record goes with the panel pane, and a panel handed to another Mac has none.
The cover of a pane led by a panel here says "In use in a panel on this Mac". A covered panel pane says "In use elsewhere".

**Typing in the panel counts as typing in the shown session.** Its keys clear the shown pane's status and the session's
unseen mark under the same settings as its own pane. The pane is found by identity at each key, so a promotion is followed.
The first key hands back a question held for the phone, looked up by the shown session and its pane, not the panel's id.
For a panel on another Mac the viewer sends each key's kind (typed, submit or interrupt, never the key) in an
`overlay.session.typed` frame, and the origin applies its own rules.
The first-key rule holds there too: a key that hands back a held question reaches no program. The viewer must know of the
hold before the key, since a Mac left idle with the panel open counts as away until that key. `overlay.session` therefore
lists the shown panes holding a question, `overlay.session.state` updates that list for the slot when it changes, and the
typed frame has a hand-back kind.
A panel surface is sessionless like every overlay, so it raises no second notification, title, directory or progress report.

**Links, pastes and `localhost` belong to the pane's source.** `linkClickRemoteSession` answers a panel pane from
`PanelSource`: nil for a local daemon, else `row`, the shown row when it is attached from another host and the target row
when the panel was handed over. The pooled ssh connection is leased from the same row. As in a program overlay, a
relative path and an `agterm://session` link do nothing.

**Security.** The caller names a session it can already type into, so the command adds no reach.
The untrusted input is the frame from an origin: UUIDs, an axis, a ratio and sizes, each decoded into its type and
clamped. `RemoteSession.validate` still checks host, endpoint and daemon name before ssh. A typed report is accepted only
from the viewer owning that slot and for a pane the slot shows, and can only clear marks on that session.

**Running cost.** One zmx or ssh connection per pane while the panel is open, and on another Mac one small frame per key on
the link that is open already. Nothing is polled.

**Lifecycle rules**
- A report, link loss or exit counts only from the surface now in that pane, matched by surface or nonce, never by the
  pane id alone, so the late exit of a replaced surface never closes the panel.
- Every way out forgets the panel panes in `ZmxLeadBook`, releases the pooled connections and tears down both surfaces:
  close, last exit, link loss, window close, a failed open of the second pane.
- Closing the target closes the panel at once in `releaseLeavingSession`, before the undo period, or an invisible
  session would keep the lead. Undo brings the target back without the panel.
- Closing a shown session of this Mac keeps its panes running through its undo period, so the panel ends when they do.
- A shown row attached from another host ends nothing there when it goes, so the panel closes with the row: closed,
  detached or gone with its window, whichever window the panel is in. Otherwise its ssh would keep the lead for good.
- On the origin, a rejected, unsent, closed or orphaned panel slot is removed directly. `surfaceGone` waits for a job
  to end, and a panel has none, so the slot would stay taken for good.
- The viewer closes the panel when the target's presentation stream drops. Its ssh is independent and would otherwise
  keep the lead with no way for the origin to close it.
- A panel stays on the Mac it opened on when the target's lead moves, like a program overlay.
- Swapping or promoting the shown session's panes changes nothing: a daemon keeps its name.

**Remote exceptions**
- iPhone: approved with the design. Support would take a panel view on the phone, a terminal channel per pane, and focus,
  lead and teardown there. With the phone leading the target, the panel opens on the Mac; an agterm-server host with only
  a phone connected refuses it as with no Mac.
- A session attached from a third host, when the panel is shown on another Mac: the viewer would need its own ssh access
  and host name for that host, which the origin cannot know. On the Mac that has it attached it works.
  Approved by Eugene on 2026-12-30.
- Hide, show, toggle, copy, text, pane focus and moving the divider from the origin's command line, listed above. Support
  would take a request and an answer frame for each. Approved by Eugene on 2026-12-30.
- A click on a file path in a panel pane whose program runs on another host plays the alert sound and opens nothing; one on
  this Mac shows the file in Finder as in a program overlay. The path names a file on that host, so Finder here would look
  for the wrong one. Support would send the click to that host and open the file over the panel's target, which has its
  slot taken. Approved by Eugene on 2026-12-30.

## Implementation Steps

### Task 1: Panel model, attach and lead on the same Mac

**Files:**
- Create: `agtermCore/Sources/agtermCore/SessionPanel.swift`, `agterm/agtermApp+SessionPanel.swift`
- Modify: the overlay slot, lead, attach, link and paste files listed in Context
- Modify tests: the existing `agtermCore` suites of the overlay store, `ZmxLead` and open work

- [x] model and store: `SessionPanel`, the second surface, open, a pane leaving, close; every teardown path, the soft
      close of the target and the end of an attached shown row cover both surfaces
- [x] attach: shared guarded argv, local and ssh launch of a panel pane, the running check of the panes to show
- [x] lead: `leadIdentity` at every reader, claim on open, re-attach inside the panel, link loss closes it, `leadsHere` at
      its three callers
- [x] source rules: links, pastes, `localhost` and the leased connection by `PanelSource`; typing clears the shown
      session's marks and hands back a held question
- [x] test: the late exit of a replaced panel surface keeps the panel, and a pane that ends leaves the other in place
- [x] test: with another Mac attached, a new question of a session shown in a panel here stays here, and one already open
      there comes back
- [x] test: each pane of a panel names the row whose host runs it, so a pasted file never goes to the wrong machine
- [x] test: a panel over a session in one window closes when the attached row it shows goes away in another
- [x] run the touched tests

### Task 2: Command, view and focus on the same Mac

**Files:**
- Create: `ControlServer+SessionPanel.swift`, `WindowContentView+SessionPanel.swift`, `SessionPanelBar.swift`,
  `ControlSessionPanelNode.swift`, `Session+OverlaySession.swift`
- Modify: the command files listed in Context, `WindowContentView+Detail.swift`, `WindowContentView+Zoom.swift`,
  `SplitRatioAccessor.swift`, `PaneLeadCover.swift`, `agterm/agtermApp+Menus.swift`, `PaletteCatalog.swift`,
  `ControlServer+SurfaceIO.swift`, `TerminalZoom.swift`, `agterm/SettingsModel.swift`, `agterm/Commands/ActionRunner.swift`,
  `AskDialogView.swift`, `DashboardCover.swift`, `AppStore+ReplicaPage.swift`, `AppStore+Progress.swift`,
  `Session+OverlayResult.swift`

- [x] command: `session` argument, the 95 percent default, refusals, `ControlActions` default, `agtermctl` option, tree
      read-back, `session lead --pane-id`
- [x] view: one or two terminals in `overlayPanel` and in terminal zoom, `SplitRatioAccessor`
      taking the key path of the ratio it drives, the cover view split out of `PaneLeadCover`, cover titles
- [x] each panel terminal host is keyed by its pane's `hostRevision`, so a takeover mounts the new surface, and a factory call
      after the panel left starts no attachment
- [x] focus and one-surface sites: `topmostSurface`, `focusTarget`, ⌃1/⌃2, menu and palette, `session focus` and `resize`,
      font keys, copy, text, zoom, theme reload, progress, dashboard cover, custom commands, terminal questions
- [x] ➕ `--title-bar`: argument, read-back, the bar over the panel floating, full and zoomed
- [x] show Eugene the running panel in an isolated Debug instance and apply what he wants changed
- [x] run the touched tests

### Task 3: Panel on another Mac and from agterm-server

**Files:**
- Modify: the remote hand-over files listed in Context, `AppStore+RemotePresentation.swift`, `ControlServer+Ask.swift` and
  `ServerStreams.swift` for the owner callbacks, `ControlServer+SessionPanel.swift`
- Modify tests: the existing suites of `RemoteOverlays`, `PresentationHub` and `ControlServerRemotePresentationTests`

- [x] frames `overlay.session`, `overlay.session.state` and `overlay.session.typed`, their capability kind and codec, the Mac viewer advertising it
- [x] origin: one core booking shared by the Mac and agterm-server, recipient and capability checked before the slot is
      taken, refusals, direct slot removal, resize and close through the existing frames, applying a typed report
- [x] viewer: build both attaches from the target's binding, lease and release its connections, report the close, close on
      stream loss, report typing, swallow the key that hands back a held question
- [x] ➕ `--title-bar` on another Mac: the frame carries the parts `TitlebarComposition` takes, and a change of one
      reaches an open panel
- [x] test: a rejected open, a closed panel and a lost viewer each free the origin's slot for the next open
- [x] test: with a question held in the shown session, the first key in a panel on another Mac hands it back once (the
      key itself is dropped by the existing `HeldQuestionKey` path; a real hold needs a paired phone, so not run on screen)
- [x] test: an older viewer gets the refusal and nothing opens on the origin
- [x] run the touched tests; check end to end between two isolated instances on this Mac, joined by a stand-in `ssh`,
      and with an agterm-server origin in a container over real ssh

### Task 4: Documentation and acceptance

**Files:**
- Modify: `.claude/rules/control-api.md`, `.claude/rules/menu-actions.md`, `ARCHITECTURE.md`, `site/docs.html`,
  `site/commands.html`, `plugins/agterm/skills/agterm/SKILL.md` and its reference

- [x] contract, refusals, exceptions and limits in `control-api.md`; the surface ownership in `ARCHITECTURE.md`
- [x] user guide, command reference and the agterm skill, with a trigger in its description; a screenshot in the guide
- [x] acceptance, on screen: one and two panes, both axes, typing with a raw-mode reader during resizes, lead taken back
      from each side, ⌘W, hide and show, zoom, a pane and a session ending, closing the target and undoing it, a dropped
      link, a panel over a page in the left pane
- [x] `make test`, `make test-app`, `make lint`, and `make test-ios` on its own
- [x] move this plan to `docs/plans/completed/`

## Post-Completion
- agterm-hub switches its terminal button to this command after the agterm release that carries it, in its own repo.

Smells pre-check: skipped — non-Go project
