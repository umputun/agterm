# Teleport session

## Overview

A Claude Code session started on the laptop sometimes turns out to be long work the laptop should not carry.
Teleport session moves that running session, with the code in its git worktree, to another machine from
`remotes.conf` (a Mac in Live sessions mode or an agterm-server Linux host), or from such a host to this Mac.
It is a one-way move, never a round trip: it copies the worktree and the conversation, closes the old session,
and resumes the same conversation in a new session on the destination with the same panes.

Two parts:

- **agterm, agent-agnostic:** a read-only `agtermctl remote list` that reports `remotes.conf` and marks the
  entry that is this Mac, and the same self detection in the File-menu host pickers.
- **cookbook recipe `teleport-session`:** all Claude-specific knowledge, two keymap commands
  "Teleport session to…" and "Teleport session here", kept small as a base others adapt.

The existing pieces move nothing: `zmx attach` and `remote-session-picker` only show a process that keeps
running where it is.

## What the user sees

1. He presses "Teleport session to…" in a session running Claude in a worktree. With two or more hosts a picker
   asks where to. Everything that can refuse is checked first, on both sides: Claude found, a worktree on a
   branch, a host clone holding the needed commits, the destination path, branch and conversation absent,
   `claude` on the destination's login PATH, agterm there able to take a session. A refusal is a panel saying
   why, and Claude keeps running.
2. A panel says "Teleporting to <host>: this session closes, with everything in it, after the copy." The new
   session is created unselected, with a split when the old one had one; its panes wait for the copy.
3. Claude is stopped with SIGTERM, the worktree and conversation are copied, Claude resumes in the new
   session's left pane, and the split starts the program the old split ran, by name, afresh.
4. The old session closes (Cmd-Z reopens it), the new one takes its name and is selected, and a panel there says
   where it came from.
5. A failure is never quiet: a panel says what stopped it and where Claude is. After a failed copy it gives the
   resume command; when the new session could not be closed or the stop's outcome is unknown, it says which
   session to check instead.

"Teleport session here" is the same with the sides swapped and no picker. ssh always runs from this Mac; the
host never connects back.

## Context (from discovery)

- `agtermCore/Sources/agtermCore/Remotes.swift`: `RemoteEntry`, `parseRemotesConf`, `RemotesFile.load`.
- `agtermCore/Sources/agtermCore/HostIdentity.swift:297-364`: internal `hostName()`, `interfaceAddresses()`
  (drops loopback) and the public bounded `runBounded`.
- `agterm/RemotesWatcher.swift` owns `entries`; `agterm/SettingsModel.swift:537` exposes it as `remotes`;
  `agterm/RemoteLinkObserver.swift` holds the app's only `NWPathMonitor`.
- `agterm/AppActions+RemoteAttach.swift`: `configuredRemotes`, read by `pickRemote` (`:224`) and by
  `PaletteContext.hasRemotes` (`agterm/AppActions+Palette.swift:48`), the one seam for all four pickers and
  their enablement.
- `agtermCore/Sources/AgtermServerKit/ServerCommandPolicy.swift`: default-deny; its test
  `everyCommandIsServedWindowOnlyOrRefusedByDesign` needs each refused command listed in `refusedByDesign`.
- `agtermCore/Sources/agtermCore/ControlProtocol.swift`, `ControlActions.swift`, `ControlActionsDefaults.swift`,
  `HtmlBridge.swift` (`windowless`), `agterm/Control/ControlServer.swift` (exhaustive `Command` switch,
  `waitsOnNetwork` at `:697`).
- `cookbook/session-snapshot/snapshot.sh:30-43`: Claude pid lookup through `sessions/<pid>.json` with the
  ancestor rule; `claude-swap`'s program-position rule for launchers run through an interpreter.
- `cookbook/remote-claude-session/`: prior art for path mapping and host preflight.
- Recipe CI (`.github/workflows/ci.yml` cookbook job): six README headings, Author line, shebangs,
  `ruff check --ignore EXE001` on `.py`, every `test_*.py` run with `python3`, index table both ways.
- Control surface the recipe uses, all existing: `session new [--remote] --window --origin-window --cwd`,
  `session split`, `tree` (`surfaces[].paneID`, `originPaneID`, `backedByZmx`, `remoteHost`, `remoteSessionID`,
  `foreground`, `splitForeground`, `presentation.state`, `parent`), `session restart --pane-id --command`
  (Live panes, agterm-server and attached rows; LINE runs in the login shell's syntax),
  `session close --expect-companions` and `session close --terminate`, `zmx tree HOST`, `pick`, `session hud`.

## Development Approach

- **testing approach**: Regular (code first, then tests in the same task)
- complete each task fully before the next; tests follow this repo's CLAUDE.md "Tests" rules, which override
  the generic per-function test rule: a test only where a named user failure needs one
- update this plan when scope changes

## Testing Strategy

- agtermCore: the self predicate, since it decides which host a picker offers and which one the recipe skips;
  the `refusedByDesign` entry the server policy test requires. No test for `remote list` field echo or wording.
- Recipe: `test_teleport_session.py`, driving the snapshot, apply, guard, rollback and lookup logic on temp
  repositories and fake process tables, with the host side as a second local repository behind the same
  runner interface. Lost or overwritten work is the failure that justifies each case.
- The agterm and ssh orchestration runs once for real at the end of Task 4: "to" and "here" against the repo's
  agterm-server container (the `scripts/remote-window-gate.sh` rig) from an isolated Debug instance on an
  isolated socket. Only the second-Mac trial stays in Post-Completion.
- Gates once at the end: `make test`, `make test-app`, `make lint`, `make test-ios` (agtermCore changes),
  plus the recipe's `ruff check --ignore EXE001` and `python3 test_teleport_session.py`, which no make target runs.

## Progress Tracking

- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix
- document issues/blockers with ⚠️ prefix
- keep the plan in sync with the work

## Solution Overview

**agterm.** Self detection is a pure predicate in agtermCore: an entry is self when its destination host (the
user part ignored), after ssh alias expansion, is a loopback name or address (`localhost`, `127.0.0.1`, `::1`),
resolves to one of this Mac's interface addresses, or equals its host name, LocalHostName or
`LocalHostName.local`, and its port (from `ssh -G`) is one this Mac's sshd listens on
(`HostIdentity.Config.ports`, 22 when unread). A loopback entry forwarded to a container or VM
(`127.0.0.1:2222`, the repo's own agterm-server gate) therefore stays a remote. A public agtermCore gatherer collects the inputs: `hostName()` and
`interfaceAddresses()`, this Mac's sshd ports (`HostIdentity.config`), `ssh -G` and `scutil --get LocalHostName` through `runBounded`, and name resolution
with `getaddrinfo` on a detached thread abandoned after 2 s; entries resolve concurrently, the whole pass
bounded at 5 s, an unresolved destination counting as not self. `RemotesWatcher` runs it off the main thread
when `remotes.conf` loads or changes and when `RemoteLinkObserver` sees the network path change, and
publishes entries and self flags together. `remote.list` is app-global, answered by the Mac serving the
socket with a remote window frontmost included, and joins `waitsOnNetwork` (the `zmx.tree` precedent), so a
reply that waits for a pending first pass never holds the accept thread. agterm-server refuses it (approved
by Eugene: a server host has no `remotes.conf`; recorded beside the command in `control-api.md`).
`session new --remote` also accepts `--no-select` (approved by Eugene): the attached row lands without being
selected, through `RemotePlacement`; the origin already keeps its own selection. It also accepts `--workspace
root|ID` (approved by Eugene), naming the ORIGIN's top level or one of its existing workspaces by id and never
creating one; without it the command behaves as today.
`configuredRemotes` drops self entries, so the pickers and their enablement follow, and a file listing two
Macs opens the other one without asking.

**Recipe.** One Python script, `teleport-session.py to|here`, run as a keymap custom command. The far side runs
the same file's subcommands (`source`, `check`, `stop`, `pack`, `unpack`, `split-program`) through
`python3 -c <bootstrap>` with the source on stdin, over ssh from this Mac only; `pipe()` streams `pack`'s tar
through this Mac into `unpack`, so both directions need no connection from the host.

Decisions (Eugene): Claude only; git worktrees only; interrupt now; one-way, an existing destination worktree is
refused; code travels as an archive, nothing is pushed; keep it minimal, no recovery, merge, undo stages or
departure records; the new session mirrors the old one's panes and agents; `remote list` added to agterm with
self hidden in the File-menu pickers; agterm-server refuses `remote list`.

Verified by probes in the brainstorm: `claude --resume ID` from another directory finds the transcript by id,
appends to the original file and records the new cwd; SIGTERM to interactive Claude mid-tool exits in about
2 s, kills the tool, does not submit a composer draft, leaves the transcript ending on the `tool_use`, and an
interactive resume shows "No result recorded … Interrupted" and continues.

## Technical Details

**`remote list` read-back.** `{entries: [{destination, label, self?}]}` in file order; `self` omitted when false.
Human form: one line per entry, `destination  label`, `(this Mac)` on a self entry.

**Claude lookup.** The process whose environment holds the pane's `AGTERM_PANE_ID` and the session's
`AGTERM_SESSION_ID` (`ps axeww` on macOS, `/proc` on Linux) and is registered in `<config>/sessions/<pid>.json`;
the outermost such pid wins, so a nested `claude -p` is skipped. An attached row uses `remoteSessionID` and
`originPaneID`; a remote window's row its own id and `paneID`.

**Code.** `git ls-files -z -co --exclude-standard`, regular files and symlinks only, nothing under a symlinked
folder; unpushed commits as `git bundle create … HEAD --not --remotes`. The destination clone must hold the
boundary commits (HEAD when nothing is unpushed). `unpack` fetches the bundle into the branch, `git worktree add
--no-checkout`, copies the files and runs a mixed `git reset`, so deletions and untracked files show; staging
does not travel.

**Conversation.** `<id>/` then `<id>.jsonl` last in the tar; `unpack` refuses an archive without the JSONL
before touching the clone, installs the folder, and publishes the JSONL by rename in the project folder
(`<config>/projects/<cwd with non-alnum as ->`), then creates this attempt's ready file, which both landing
panes wait for, so a pane of an abandoned attempt never starts.

**Landing.** `check` creates the empty worktree folder (an empty one is accepted on a retry), so `session new
--cwd <worktree> [--remote HOST --origin-window W] --no-select` opens there, running `$SHELL -lic` with the wait,
`cd`, `[CLAUDE_CONFIG_DIR=…] claude --resume ID <prompt>`; a split restarted with the old split's program by
bare name in the same directory (read from the host's own agterm for an inbound move); then stop, copy, select, rename, `session close
--undoable [--terminate]`.

**Recipe config** `$XDG_CONFIG_HOME/teleport-session/config`: `TELEPORT_MAP=<host> <local prefix> <remote
prefix>` lines, parsed, never sourced. `AGTERMCTL` honored per CONTRIBUTING.

**Security.**
- Untrusted input: the host's process environments, session files, transcript, archive and `tree` replies.
  Ids must match the UUID form, archive members are refused outside the scratch folder or through a symlink,
  and every shell line is free of backslashes and control characters.
- Capability: what ssh to a configured host already grants. The transcript carries whatever the agent read,
  secrets included, to the destination; README Limits states it.
- No new agterm capability beyond reading `remotes.conf`, which the File menu already exposes.

## What Goes Where

- **Implementation Steps**: agterm code, docs and skill; the recipe, its tests and README.
- **Post-Completion**: the authenticated trial against a second Mac, the keymap binding, the
  chat-on-Linux gap in Eugene's own tooling.

## Implementation Steps

### Task 1: `remote list` and self detection in agterm

**Files:**
- Modify: `agtermCore/Sources/agtermCore/Remotes.swift`, `HostIdentity.swift`, `ControlProtocol.swift`,
  `ControlPayloads.swift`, `ControlDispatcher.swift`, `ControlActions.swift`, `ControlActionsDefaults.swift`,
  `HtmlBridge.swift`
- Create: `agtermCore/Sources/agtermctlKit/RemoteCommands.swift`
- Modify: `agtermCore/Sources/agtermctlKit/Commands.swift`
- Modify: `agterm/RemotesWatcher.swift`, `agterm/RemoteLinkObserver.swift`, `agterm/SettingsModel.swift`,
  `agterm/AppActions+RemoteAttach.swift`, `agterm/Control/ControlServer.swift`
- Modify: `agtermCore/Sources/agtermctlKit/Session+New.swift`, `agtermCore/Sources/agtermCore/RemoteSessionCreate.swift`,
  `agterm/Control/ControlServer+RemoteSessionNew.swift`
- Create: `agtermCore/Tests/agtermCoreTests/RemotesTests.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/RemoteSessionCreateTests.swift` (the argv it pins changes)
- Modify: `agtermCore/Tests/AgtermServerTests/ServerCommandPolicyTests.swift`
- Modify: `site/commands.html`, `site/docs.html`, `plugins/agterm/skills/agterm/SKILL.md`, `reference.md`,
  `.claude/rules/control-api.md`, `.claude/rules/menu-actions.md`

- [x] self predicate in `Remotes.swift` and the bounded gatherer in agtermCore, the gatherer under `#if !os(iOS)`
      (`runBounded` is) and its detached thread given a `let` typed `@Sendable () -> Void` (#1145);
      `RemotesTests.swift` covers an IP entry of this Mac, an alias resolving to it, loopback on the sshd port
      (self), the repo's container gate `ssh://agterm@127.0.0.1:2222` (not self) and an unrelated host
- [x] app adapter: `RemotesWatcher` runs the gatherer off the main thread on load, file change and network path
      change, publishing entries and flags together; `configuredRemotes` drops self entries
- [x] `remote.list` command: protocol case, payload `{entries: [{destination, label, self?}]}`, `ControlActions`
      requirement with a default, dispatcher, `ControlServer.swift` switch and `waitsOnNetwork`, `HtmlBridge`
      `windowless`; in neither remote routing list; `refusedByDesign` entry ("no remotes.conf on a server")
- [x] `agtermctl remote list [--json]` with the human form
- [x] `session new --remote --no-select`: CLI and core validation accept it, `RemoteSessionCreate` carries it, the
      viewer's `RemotePlacement` skips selection; commands.html, docs.html and the skill reference say so
- [x] `session new --remote --workspace root|ID`: origin-scoped placement, exclusive with `--workspace-name`,
      `RemoteSessionCreate.arguments` passes it through instead of the name, no `--create-workspace`; docs and skill
- [x] docs: commands.html entry, docs.html (pickers leave this Mac out), skill trigger and reference entry,
      `control-api.md` catalog entry with the approved agterm-server exception and dispatch disposition, the two
      "teleported" lines reworded, `menu-actions.md` single-entry and enablement lines updated for self filtering
- [x] `cd agtermCore && swift test --filter 'RemotesTests|ServerCommandPolicyTests|RemoteSessionCreateTests'` passes

### Task 2: snapshot, transfer and apply engine

**Files:**
- Create: `cookbook/teleport-session/teleport-session.py` (shebang, executable)
- Create: `cookbook/teleport-session/test_teleport_session.py`

- [x] `snapshot_trees`, `publish_snapshot`, fresh-path apply, return apply through the far refs with seeded
      two-tree read-tree and verification, departure record, transcript hash and backup-then-replace
- [x] one runner interface for host and local operations, lines built under the Shell lines rule
- [x] rollback both ways: going out removes this run's host artifacts and the local refs and record; coming back
      restores HEAD, C, I and the transcript backup
- [x] tests: an untracked file deleted on the host disappears locally on return; a force-added ignored file
      survives; staged v1 with working v2 round-trips; a local edit, a local commit or a branch switch after
      departure is refused with nothing changed; a host edit after preflight is caught by the post-stop recheck;
      a far branch that does not descend from the departure HEAD is refused; an incoming path over a local
      ignored file is refused; a host worktree edited after the fetch is kept; a local transcript appended after
      departure is refused untouched; a retry after a pre-launch rollback passes preflight in both directions; a
      first import with no record creates the local branch from `far-head` and lands the far content and index; a
      host commit whose trees equal the fetched ones still keeps the host worktree
- [x] `ruff check --ignore EXE001` and `python3 test_teleport_session.py` pass

### Task 3: Teleport session to

**Files:**
- Modify: `cookbook/teleport-session/teleport-session.py`, `test_teleport_session.py`

- [x] probe in a throwaway companion: `claude --resume` in a directory Claude has never seen, never answering a
      trust prompt; record what decides it and write the trust preflight check from that. Ran on this Mac (same
      Claude version as the second Mac): ssh logins on the second Mac cannot reach its keychain, and the live build
      refuses a remote companion. Result: an untrusted folder stops on the trust question; trust in a parent folder
      covers it; trust lives in `~/.claude.json` for the default config dir, `<dir>/.claude.json` otherwise
- [x] Claude lookup, launcher rule, peer rule; refusal of a remote row and a main checkout
- [x] host choice from `remote list` minus self, `pick` only for two or more; path mapping; one ssh preflight
      covering every "Preflight" item for the destination; landing preparation
- [x] stop, recheck, publish, push, apply, transcript, launch, confirmation and the outcomes
- [x] placement: the landing in the source's place (group and Flagged order included) and the best-match
      placement on the far machine
- [x] the "No surprises" rules: blocking progress cover, `--no-select` preparation, selecting the landing,
      result panel or `notify` fallback for every outcome
- [x] test: the lookup picks Claude under a shell and a wrapper, skips a Bash-tool `claude -p` grandchild, and
      refuses two unrelated matches (the wrong process means the wrong conversation moves)
- [x] `ruff check --ignore EXE001` and `python3 test_teleport_session.py` pass

### Task 4: Teleport session here, README and gates

**Files:**
- Modify: `cookbook/teleport-session/teleport-session.py`
- Create: `cookbook/teleport-session/README.md`, `cookbook/teleport-session/screenshot.png` (the cover and a
  result panel, from the real run)
- Modify: `cookbook/README.md` (index row, group "Agent status and workflows", author @umputun)

- [x] source resolution: an attached row needs `remoteSessionID` and `originPaneID`; a remote-window row uses its
      own session id and `surfaces[].paneID`; the host Claude matched on session and pane together
- [x] with-record and no-record preflights, local landing preparation, stop on the host, recheck, fetch, apply,
      transcript, launch, confirmation and the outcomes, under the same "No surprises" rules
- [x] README with the six headings and `Author: [@umputun](https://github.com/umputun)`: Requirements "agterm X or
      later" with what shipped in it (`remote list`, `session new --remote --no-select` and `--workspace`), a
      launcher that honors `CLAUDE_CONFIG_DIR`, Live sessions on this Mac and on a host Mac, Python 3.9 or
      later, git, tar and ssh on both sides, Claude signed in on the host under the same config dir, a host
      clone; the screenshot embed right under the Author line as CONTRIBUTING asks; Setup with the config and
      the keymap lines, saying the config and record paths follow `XDG_CONFIG_HOME`/`XDG_STATE_HOME` from
      agterm's own environment, not the shell's rc files; Usage walking through what the user sees, as in "What the user sees"; Limits in plain sentences: it kills the running tool mid-call, stops the split's agent and its conversation
      (a fresh one starts on the far side), closes the source
      session, ends the host session, removes the host worktree, removes the host transcript,
      replaces the local transcript; it carries the transcript to the host and trusts it on return; worktrees
      only, Claude only; ignored files (`.env`, `node_modules`, build output) and LFS objects do not travel
- [x] real run setup: the agterm-server container (`scripts/server-container.sh`) provisioned with git, Python 3,
      tar, a clone of a scratch repository and uniquely named stub launcher and peer (never `claude` or `codex`,
      which an interactive login shell's rc files could resolve to the real programs) that write
      `sessions/<pid>.json` and append the prompt to the transcript, named through the launcher rule and
      `TELEPORT_PEER`; the same stubs on this side under a scratch `CLAUDE_CONFIG_DIR`, with `XDG_CONFIG_HOME`
      and `XDG_STATE_HOME` pointed at scratch, all three passed to the Debug instance with `open -n --env`
      (a custom command inherits the app's environment), `AGTERMCTL` set to the Debug binary's full path, and
      the two commands in `<stateDir>/config/keymap.conf`, run with `keymap run --socket <isolated>`, so nothing
      touches `~/.claude` or the real recipe config and records; reached as `ssh://agterm@127.0.0.1:2222` through the gate's own key
      and ssh wrapper (`scripts/remote-window-gate.sh`), never Eugene's keys or Claude credentials
- [x] real run: "to" and "here" with a dirty scratch worktree against that container from an isolated Debug
      instance on an isolated socket, never the live one; this is a simulated-agent trial, and the
      authenticated Claude trial stays in Post-Completion; show Eugene the cover, the panels and the landing
      running before the PR
- [x] `make test`, `make test-app`, `make lint`, `make test-ios`; revert `agtermCore/Package.resolved` if a hosted
      run rewrote it
- [x] `ruff check --ignore EXE001` on the recipe and `python3 test_teleport_session.py` pass
- [x] move this plan to `docs/plans/completed/`

### ➕ Task 5: one-way minimal rewrite

Eugene judged the round-trip recipe of Tasks 2-4 overblown; it was replaced, keeping Task 1.

**Files:**
- Modify: `cookbook/teleport-session/teleport-session.py`, `test_teleport_session.py`, `README.md`,
  `cookbook/README.md`

- [x] one-way move per "What the user sees" and Technical Details; departure records, snapshot refs, merge,
      recovery and confirmation removed
- [x] the new session mirrors the old one's panes: Claude left, the split's program by name on the right
- [x] tests: the worktree and conversation arrive as they were (edited, untracked, deleted, ignored excluded,
      no leak through a tracked path turned folder, unpushed commit, branch); an existing destination is refused
      before anything stops; the lookup skips a `claude -p` grandchild
- [x] real run against the agterm-server container from the isolated Debug instance, both directions, and an
      existing destination refused with Claude left running
- [x] `make test`, `make test-app`, `make lint`; `ruff check --ignore EXE001` and the recipe tests on macOS and
      Linux

## Post-Completion

**Manual verification**
- Teleport a mid-turn Claude to a second Mac with a dirty worktree and a codex peer, and another from a host to
  this Mac; check the far session resumes with its split.
- Bind the two commands in the keymap.

**Separate work**
- Eugene's dot-files chat script reads a process's argv through macOS `KERN_PROCARGS2`, so a Codex peer cannot
  register for chat on a Linux host; a handoff to that repo.

Smells pre-check: skipped — non-Go project
