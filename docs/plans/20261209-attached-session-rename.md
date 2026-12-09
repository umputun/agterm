# Two-way rename for attached sessions

## Overview

A session attached into a normal Mac window from agterm-server or another Mac
(`session new --remote`, `zmx attach`, Attach Remote) takes the origin's name once, at attach, and keeps it.
A rename on the origin never reaches the Mac, and a rename on the Mac stays local.
Discussion https://github.com/umputun/agterm/discussions/1195 asks for the origin's rename to reach the attached session.

After this change one name lives on the origin: a rename on any attached Mac is sent to the origin, and the
origin's manual name comes back to every Mac attached to that session, the way rows in a remote window
already share the origin's names through the catalog.

It also fixes a defect: attach copies the origin's resolved label (`displayName`, the folder or title of an
unnamed session) into the Mac session's `customName`, which outranks the terminal title, so an unnamed
origin session stays pinned to its attach-time folder name. #991/#993 fixed the same thing for remote windows.

## Context (from discovery)

- attach seeds the name: `agterm/Control/ControlServer+Zmx.swift:309` (`addSession(name: remote.name)` seeds
  `customName`); `remote.name` is the origin's `ControlSessionNode.name` = `displayName`
  (`AppStore+ControlTree.swift:67`, served by agterm-server through `ServerActions.swift:114`).
- `Session.displayName` (`Session.swift:628`): `customName` first, then page identity, terminal title, folder.
- presentation stream: frames in `PresentationFrames.swift` and `PresentationFrame+Codable.swift`; hub
  `PresentationHub.swift`; viewer `RemotePresentationClient.swift` (`originKinds`, `originSupports`);
  viewer store side `AppStore+RemotePresentation.swift` (`applyRemoteContext`, `sendToOrigin`,
  `withdrawRemoteReplicas`); app wiring `ControlServer+RemotePresentation.swift:37`.
- upstream frames handled on the origin: agterm-server `AgtermServerKit/ServerStreams.swift:175`, Mac origin
  `agterm/Control/ControlServer+Ask.swift:205`.
- rename entry points: `AppStore+Naming.swift:7` (`renameSession`, called by the server's
  `ServerActions+Sessions.swift:46`), control `ControlServer+SessionActions.swift:335`, sidebar
  `SidebarRenameController.swift:142` (remote-window rows go through `performRemote`).
- saved attached sessions: `AttachedSnapshot.swift` (`sessionName` = the attach-time origin label),
  `AppStore+AttachedRestore.swift`, `ControlServer+AttachedRestore.swift:66`.
- remote-window rows (`AppStore+Catalog.swift`) also carry a binding, with `sessionName` set to the row's
  UUID string; their names come from the catalog and must not change here.
- template: PR #634 (context mirror, `mirroredContext` / `effectiveContext`), PR #993 (manual name sent apart
  from the resolved label, absent field for an older peer, `""` for none).

## Development Approach

- **testing approach**: Regular (code first, then tests).
- complete each task fully before moving to the next; small, focused changes.
- every task includes new or updated tests for the code it changes, success and error paths.
- all tests must pass before the next task starts.
- update this plan when scope changes during implementation.
- protocol stays at version 1: a new kind an older peer does not know is skipped, as #634 did.

## Testing Strategy

- core tests (`cd agtermCore && swift test`): frame codec, hub publish, viewer client, store naming,
  restore migration, rename routing.
- hosted app tests (`make test-app`, targeted with `-only-testing`) only where app-target code changes:
  the control rename path and the sidebar refusal.
- no XCUITest: the sidebar edit path itself does not change, only where the name goes.

## Progress Tracking

- mark completed items with `[x]` immediately when done.
- add newly discovered tasks with a ➕ prefix, blockers with ⚠️.
- keep the plan in sync with the work.

## Solution Overview

Decisions (Eugene, decision document for #1195, 2026-12-09):

| Decision | Choice |
|---|---|
| Which name wins | two-way: a Mac rename goes to the origin; the origin's manual name shows on every attached Mac |
| Origin that predates this change | keeps today's attach-time label, and a Mac rename stays local as today |
| Saved attached session whose name equals its attach-time origin label | counts as copied: it gives way to the origin's confirmed name |
| Saved attached session with a different name | stays a local alias until the next rename on the Mac, which goes to the origin and drops it once accepted |
| Mac rename the origin cannot take (stream down, this Mac only mirrors while another presents) | refused, with the reason |
| Backlog item for the frozen name | none: this change fixes it |

The origin sends its session's manual name (`customName`, `""` when it has none) as a new `name` frame and a
`name` snapshot field. The viewer keeps it in `Session.mirroredName`, which `displayName` reads after a local
name and before the terminal title. A rename on the Mac of an attached terminal session becomes an upstream
`rename` request; the origin applies it through `renameSession`, answers the sender with the result, and
publishes the new `name` frame to every subscriber. Nothing changes on the Mac until the origin accepts.

## Technical Details

**Eligibility.** Only an attached terminal session takes part: a presentation binding that is not
`catalogOwned` and terminal content. Page roots and page companions keep today's naming on all three paths
(applying a name, renaming, restoring). Remote-window rows keep their catalog naming.

**Names on the viewer.**
- `Session.mirroredName: String?` holds the origin's last confirmed manual name: nil when none was ever
  confirmed, `""` when the origin's session has no manual name, a value otherwise. It is updated and saved even
  while a local name hides it, and kept across a stream drop (dropping it would flip the label on every
  reconnect). Saved as optional `originName` in `AttachedSnapshot`; a snapshot without it reads as nil.
- `displayName`: `customName` → non-empty `mirroredName` → page identity → terminal title → folder. No
  fallback to the attach label is added: attach still seeds `customName` with the origin's label, so an older
  origin keeps today's label, a blank rename there still clears it to title and folder, and restore keeps it.
- the copied label gives way once a name is confirmed: when `mirroredName` becomes non-nil (from the stream or
  from a saved `originName` on restore), a `customName` equal to the binding's attach-time `sessionName` is
  dropped. A different `customName` is a local alias and stays. An unnamed origin session then follows the
  Mac's own terminal title (which comes through the attached pty) or the Mac-side folder.
- an origin that turns out older (its hello lacks `name`, or the binding is a pre-stream one) retires a saved
  `mirroredName` to nil, so a stale name from a later build is not shown forever.
- the older-origin promise covers sessions attached while the origin is older: they keep the copied label.
  A session whose copy was already dropped by a newer origin that is later rolled back shows automatic naming
  (the Mac's terminal title or folder), the same as an older-origin blank rename; it is not restored to the
  attach label.
- that retirement needs an origin that still speaks the stream. One rolled back past the stream never connects, so
  the restored session keeps its cached name and refuses renames as not connected until it is attached again.

**Rename on the viewer.** One async store-side entry used by `session rename` and the sidebar:
- local rename, as today: the session is not eligible; the binding is pre-stream (`connection == .unsupported`);
  or the stream is connected and the origin's hello did not agree the `name` capability.
- refused "the origin of this session is not connected": the stream is connecting or failed.
- refused "another Mac presents this session": connected and capable, but this Mac is neither the presenter
  nor a lead of one of its panes (the rule `sendToOrigin` already applies).
- otherwise send `rename {id, name}` and wait for `renameResult {id, name, error}` with a bounded timeout.
  The client's result handler commits a matching accepted result in stream order, before waking the caller:
  it sets `mirroredName` to the returned canonical name (sanitized and trimmed by the origin, `""` for none,
  same-value renames included), drops the local alias and saves; a `name` frame that follows still applies on
  top. Rejected or no answer in time: the alias stays, nothing else changes from the call, and the caller gets
  the reason ("the origin did not confirm the rename"); independent `name` frames and the next snapshot keep
  applying, since the origin may have committed a rename whose result was lost.
- `ControlActions.renameSession` becomes async so the control call can wait; agterm-server's conformance stays
  immediate. `session.rename` joins `ControlServer.waitsOnNetwork` (as `session.paste` did), so a rename
  waiting on an origin runs on the network worker and never holds the serial socket loop; the target is
  resolved as it is for `session.paste`. The sidebar starts the rename in a task and shows a refusal through
  the existing refusal notice.

**Origin side.** One negotiated capability, `name`, covers the `name`, `rename` and `rename.result` kinds. `rename` is accepted
only from the presenter or a pane lead, the rule the existing upstream frames use; a frame dropped during a
close or undo grace gets a `renameResult` error, not silence. `renameSession` sanitizes as today, publishes
`name` on a real change, and the result carries the session's manual name after the call.

## What Goes Where

- **Implementation Steps**: code, tests and docs in this repo.
- **Post-Completion**: a manual check against a real agterm-server host and between two Macs.

## Implementation Steps

### Task 1: Origin publishes its manual name and answers renames

**Files:**
- Modify: `agtermCore/Sources/agtermCore/PresentationFrames.swift`
- Modify: `agtermCore/Sources/agtermCore/PresentationFrame+Codable.swift`
- Modify: `agtermCore/Sources/agtermCore/PresentationHub.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+Naming.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+Presentation.swift`
- Modify: `agtermCore/Sources/AgtermServerKit/ServerStreams.swift`
- Modify: `agterm/Control/ControlServer+Ask.swift`
- Modify: matching tests in `agtermCore/Tests` (no hosted harness drives `receivePresenterFrame`; the Mac handler is a thin call into `applyPresenterRename`, covered in core)

- [x] add `name` (downstream), `rename` (upstream) and `renameResult` (downstream, to the sender) kinds and the
      optional `name` snapshot field; negotiated as the one `name` capability, whose snapshot field a viewer without it never gets, and cut to a length a frame always fits
- [x] `renameSession` publishes `name` on a real change; the snapshot carries the manual name
- [x] agterm-server and the Mac origin apply `rename` from the presenter or a pane lead and answer with
      `renameResult`, an error for a frame they cannot apply
- [x] tests: codec round trips and an older peer skipping the kinds, snapshot with and without `name`, publish on
      change only, accepted rename with the canonical name, same-value rename, refusal from a mirror-only sender
- [x] run core tests - must pass before task 2

### Task 2: Attached terminal sessions show the origin's name

**Files:**
- Modify: `agtermCore/Sources/agtermCore/Session.swift`
- Modify: `agtermCore/Sources/agtermCore/RemotePresentationClient.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+RemotePresentation.swift`
- Modify: `agtermCore/Sources/agtermCore/AttachedSnapshot.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+AttachedRestore.swift`
- Modify: `agterm/Control/ControlServer+RemotePresentation.swift`
- Modify: matching tests in `agtermCore/Tests`

- [x] add `Session.mirroredName` and the `displayName` order above
- [x] apply the `name` frame and snapshot field to eligible sessions only, kept across drops and saved as
      `originName`, with `tree.changed` on a shown change
- [x] drop a copied `customName` once a name is confirmed, at apply and at restore; retire a saved name when
      the origin turns out older
- [x] tests: display order per state, frame and snapshot apply, kept across a drop, saved while an alias hides
      it, restore with and without `originName`, copied versus different saved names, an unnamed origin
      following the title, an older origin keeping today's label and blank-rename clear, a rolled-back origin
      leaving automatic naming, page sessions and remote-window rows unchanged
- [x] run core tests - must pass before task 3

### Task 3: A rename on the Mac goes to the origin

**Files:**
- Modify: `agtermCore/Sources/agtermCore/ControlActions.swift`, `ControlDispatcher.swift`
- Modify: `agtermCore/Sources/agtermCore/AppStore+Naming.swift` or `AppStore+RemotePresentation.swift`
- Modify: `agtermCore/Sources/AgtermServerKit/ServerActions+Sessions.swift`
- Modify: `agterm/Control/ControlServer+SessionActions.swift`
- Modify: `agterm/Views/SidebarRenameController.swift`
- Modify: matching core and hosted tests

- [x] the async entry decides local, refused or sent as in Technical Details; the client commits a matching
      result in its frame handler before the waiter resumes
- [x] `session rename` and the sidebar rename use it; `session.rename` runs on the network worker; the sidebar
      shows a refusal through the existing notice
- [x] tests: accepted rename drops the alias and shows the canonical name; blank sends `""`; rejected and
      unanswered change nothing; pre-stream and older origins rename locally; connecting, failed and
      mirror-only are refused with their reasons; control read-back after the call; result A then name B leaves
      B; a timed-out rename keeps the alias; a second socket command answers while a rename reply is withheld
- [x] run core tests and the targeted hosted tests - must pass before task 4

### Task 4: Docs, verification and gates

**Files:**
- Modify: `.claude/rules/control-api.md`
- Modify: `site/docs.html`
- Modify: `site/commands.html`
- Modify: `plugins/agterm/skills/agterm/reference.md`
- Modify: `plugins/agterm/skills/agterm/SKILL.md` (only if its rename or remote section states the old rule)
- Modify: `ARCHITECTURE.md` (only if it lists what the stream mirrors)

- [ ] every surface listing what the stream mirrors includes the name; `session rename` says where an attached
      session's rename goes and when it is refused
- [ ] verify each decision in the table above against the code and tests
- [ ] gates once: `swift test`, `make test-app`, `make lint`, `make test-ios` (agtermCore changes);
      revert `agtermCore/Package.resolved` before committing
- [ ] move this plan to `docs/plans/completed/`

## Post-Completion

**Manual verification:**
- agterm-server in `scripts/server-container.sh`: attach an unnamed session (follows its title), rename on
  the server (the Mac follows), rename on the Mac (the server and a second attached Mac follow), clear the
  name, stop the server and rename on the Mac (refused), relaunch the Mac (last name shown, then live).
- an older agterm-server build: the attach-time label stays and a Mac rename stays local.
- Mac origin: the same rename both ways between two Macs.
