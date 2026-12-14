# Teleport session

## Overview

A Claude Code session started on the laptop sometimes turns out to be long work the laptop should not carry.
Teleport session moves that running agent, mid-turn, to another machine from `remotes.conf` (a Mac in Live
sessions mode or an agterm-server Linux host) and back: it stops the agent, carries the git worktree and the
conversation over ssh, and resumes the same conversation in a session attached there.
To the user the session stays where it was in the sidebar, with its name and focus, and keeps going; only
where it runs changes. "Teleport session here" is the reverse: the attached session becomes a local one in
the same place, except when it was a session of a remote window, which has no local place to take.

Two parts:

- **agterm, agent-agnostic:** a read-only `agtermctl remote list` that reports `remotes.conf` and marks the
  entry that is this Mac, and the same self detection in the File-menu host pickers.
- **cookbook recipe `teleport-session`:** all Claude-specific knowledge, two keymap commands
  "Teleport session to…" and "Teleport session here".

The existing pieces move nothing: `zmx attach` and `remote-session-picker` only show a process that keeps
running where it is.

## What the user sees

The governing rule: at every moment the user can tell what is happening, what will happen next, and where the
agent and the work are. Every design choice below serves this walkthrough; a step that would leave the user
guessing is a defect.

1. He presses the "Teleport session to…" key in a session running Claude in a worktree. What can be checked here
   (not Claude, not a worktree, no other host) is checked first; a refusal shows a panel saying why and what to
   do, and Claude keeps running untouched.
2. With two or more hosts, a picker asks where to; each entry says it moves this session there.
3. A progress cover opens over the session and says "checking <host>" while the known blockers there are checked
   (host not ready, path or branch taken, conversation already there). A blocker closes the cover into a refusal
   panel, Claude untouched.
4. The cover names each step: "preparing <host>", "stopping Claude", "copying worktree and conversation",
   "starting Claude on <host>", and says plainly once Claude has stopped. Meanwhile a new session for the host
   appears in the sidebar, unselected: on success it takes the old session's place; on a failure it is removed,
   except when the launch on the host is unknown, when both stay for him to inspect. A check repeated after the
   stop can still refuse; the result panel then says Claude was resumed here only when that resume is
   confirmed. If the resume was refused, it says Claude is stopped and offers a "Resume Claude here" button,
   which is the only thing that restarts it; if something was started in the old session meanwhile, it says
   the session is in use and shows the resume command; if the resume's outcome is unknown, it says so and
   asks him to look at the session before starting anything.
5. On success the cover closes, and the same sidebar spot now holds the session running on the host: same name,
   same place, Claude continuing the same conversation, the peer in its split. A companion lands right after its
   group instead, since a group holds sessions of one machine. A panel says where it came from, what moved, what
   was closed, and anything kept (the old session left open because something was started in it, files kept on
   the host). Focus moves to it only if he is still on that session and window; otherwise focus stays where he
   is and the session's badge lights up.
6. On a failure the cover closes into a panel saying what stopped it, where Claude is now (still running here,
   resumed here, stopped here, unknown, or on the host), and the next step. When the launch on the host cannot be confirmed, the panel names
   the host session to inspect and warns not to start a second copy of the conversation. The panel stays until
   dismissed and raises the sidebar badge.

"Teleport session here" is the same sequence with the sides swapped and no host picker, since the source names
its host. Bringing back a session of an agterm-server window while several local windows are open, a picker
asks which window receives it, before the cover opens; cancelling it changes nothing.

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

**Recipe.** One Python script, `teleport-session.py to|here`, run as a keymap custom command. Both directions run
the same steps with the sides swapped: preflight and landing preparation, stop, recheck, move, launch,
confirm, clean up. Nothing is typed into a pane; agents are stopped with SIGTERM. Transfer is ssh only: git
push and fetch of the branch and two snapshot refs, tar for the transcript.

Decisions made in the brainstorm (Eugene): Claude only; git worktrees only (a main checkout is refused);
interrupt now; ssh-only transfer, no rsync; the git index travels; the split peer is not transferred, a fresh
peer always starts in the far split; `remote list` added to agterm with self hidden in the File-menu pickers;
agterm-server refuses `remote list`; remote-session-picker unchanged; name "Teleport session", with the two
internal "teleported" uses in `control-api.md` reworded to "attached".

Verified by probes in the brainstorm: `claude --resume ID` from another directory finds the transcript by id,
appends to the original file and records the new cwd; SIGTERM to interactive Claude mid-tool exits in about
2 s, kills the tool, does not submit a composer draft, leaves the transcript ending on the `tool_use`, and an
interactive resume shows "No result recorded … Interrupted" and continues.

## Technical Details

**`remote list` read-back.** `{entries: [{destination, label, self?}]}` in file order; `self` omitted when false.
Human form: one line per entry, `destination  label`, `(this Mac)` on a self entry.

**Claude lookup (on the machine running the agent).** Candidates are only registered Claude processes: for each
live process whose environment holds the target pane (`AGTERM_PANE_ID`, plus `AGTERM_SESSION_ID` on an
origin), read its `CLAUDE_CONFIG_DIR` (default `~/.claude`) and keep it only when `<dir>/sessions/<pid>.json`
exists. Drop any candidate that has another candidate among its ancestors at any depth (a `claude -p` the Bash
tool started). Exactly one must remain. Environment comes from `ps eww` on a Mac and `/proc/PID/environ` on
Linux.

**Launcher.** From the pane's `tree` foreground argv, the first element that is not an interpreter (`sh`, `bash`,
`zsh`, `fish`, `env`, `node`, `python*`), reduced to its basename, so `/bin/sh /usr/local/bin/cld …` gives
`cld`. It must match `[A-Za-z0-9._-]+`; none found refuses.

**Peer.** The split's foreground is stopped only when it is the configured peer program; a shell there is left;
anything else (an editor, a server) refuses before anything stops.

**Shell lines.** Every element of a line is free of backslashes and control characters (ids are UUIDs, the
launcher is validated, paths and the peer command are checked), so `shlex.join` output means the same in sh,
zsh and fish. Each remote command runs as `/bin/sh -c <string>` over ssh, environment assignments through
`env`; the string is agterm's own PATH append (`RemoteSession.cliPathPrefix`: the CLI install directory,
`/opt/homebrew/bin`, `$HOME/.local/bin`) as literal sh text, so `$PATH` and `$HOME` expand, followed by the
joined line, since sshd's PATH misses the host's `agtermctl` and the recipe's host tools. The launcher and
peer check runs through the account's interactive login shell (`-lic`), as `session restart` runs its line on
both hosts, and reads a marker line rather than all of stdout, since rc files may print. Each `session restart --command` line is `/bin/sh -c 'cd <worktree> && exec <program…>'`.

**Snapshot.** `snapshot_trees(worktree)` computes, and changes nothing: copy the real index file to a temp path,
`env GIT_INDEX_FILE=<copy> git add -A`, `write-tree` gives content tree C (tracked, untracked non-ignored,
deletions, force-added ignored paths kept); `git write-tree` on the real index gives index tree I.
`publish_snapshot(id, C, I)` is a separate step: `commit-tree` C and I with parent HEAD into
`refs/teleport/<id>/content` and `refs/teleport/<id>/index`. Guards and verification call only
`snapshot_trees`, so a failed comparison never overwrites the published departure refs.

**Transfer.**
- Going out: push `refs/heads/<branch>`, `refs/teleport/<id>/content` and `refs/teleport/<id>/index` to the
  host clone. A branch already there must be free (not checked out) and fast-forward to the pushed HEAD.
- Coming back: fetch the far branch and the two far snapshot refs into `refs/teleport/<id>/far-head`,
  `far-content` and `far-index`, leaving the checked-out branch and the departure refs untouched until Apply.
  With no record, a local branch of that name must be absent or free and fast-forward to `far-head`; it is
  created or moved there before `worktree add`.
- Host refs are deleted once the snapshot is applied there; local departure and far refs are deleted, with
  the record, after a confirmed return.

**Path mapping.** Config lines `TELEPORT_MAP=<host> <local prefix> <remote prefix>`; the entry whose host equals
the chosen destination (on "here", exactly the source's `remoteHost` string) and whose local prefix contains the repository is used. The main checkout's path maps to
the host clone the push goes to; the worktree's path maps to the new worktree path. Both must stay inside the
mapped prefix.

**Departure record.** `$XDG_STATE_HOME/teleport-session/<id>.json` (default `~/.local/state`), written after the stop and before the
transfer, from the frozen state that is sent: branch, HEAD, C and I ids, the transcript's actual path and a
hash over `<id>.jsonl` and `<id>/`, host, local and mapped paths, the far branch and worktree, config dir,
launcher, and whether this run copied the transcript to the host. "To" refuses when a record for the id already
exists, since that is an unfinished trip.

**Preflight, both directions, all before anything stops.**
- Worktree is a linked worktree; no merge, rebase, cherry-pick, revert or bisect in progress; no submodules.
- Companions: the source session has none (local) and the origin has none (`zmx tree HOST`, attached or not).
- "To" refuses a remote row (attached or in a remote window) with a message to use "here" first (approved by
  Eugene: a direct move from one host to another would have to run the recipe on the first host).
- The destination's launcher and peer program are on its PATH in an interactive login shell (`-lic`).
- The destination config dir exists; a missing one would fail after the stop, at the transcript copy.
- Claude's folder trust at the destination path: what the Task 3 probe finds decides the check; a path that would
  stop on the trust prompt refuses before anything stops and names the step Eugene takes. Never answered
  automatically.
- Conversation id at the destination, fresh trip: no transcript for it in any projects directory of the
  destination config dir and no running process with it. Recorded return: exactly the recorded local copy,
  hash matching, and no running process with it.
- Fresh destination path: path absent; branch absent there or free and fast-forwarding.
- Recorded return: the host worktree is the recorded one on the recorded branch; the local worktree is on the
  recorded branch at the recorded HEAD with `snapshot_trees(local)` equal to (C, I); the far HEAD descends from
  the recorded HEAD; no incoming path collides with a local ignored file.

**Landing preparation, before the stop.** `<local window>` is the source's own window when it is a local
window (going out, or "here" from an attached row); for "here" from a remote window's row it is this Mac's one open
window that is not remote, a `pick` among them when there are several (before anything stops, since `window
list` marks only one window active and that one is the remote window), and with none open the run refuses
(a `--window` naming the remote window would send the create to its origin, `session.new` being a structural
command there).
Going out: `session new --remote HOST --window <local window> --workspace <id|root> --no-select --cwd <host
clone>`, the workspace from the far-placement rule below. On a host Mac the window comes first: the one open,
non-remote window in its `window list --json`, or the active one among several (`RemoteOriginWindow.offered`,
passed as `--origin-window`), refused before anything stops when none is active; then its `tree --window`
is read. An agterm-server host has no windows (`--origin-window` is refused there), so its whole `tree` is
read. Then `session split on`; wait for `presentation.state == connected` and a split
surface with `paneID` and `originPaneID`. Coming back: `session new --window <local window> --no-select --cwd <local main
checkout>`, plus `--workspace <id|root>` from the placement rule when the source was a remote window's row, split, wait for the local split `paneID`. This also proves the host's agterm answers and the
window resolves. A creation whose attach fails or whose reply is lost may leave a session on the host with
nothing here to release: Claude keeps running, the panel names the host session id or the uncertainty, and the
create is never sent again. This Mac must run Live sessions, since both directions restart local panes (the source pane
on a failed "to", the landing panes on "here"): the local source pane or the prepared local panes must report
`backedByZmx`. A refusal releases the prepared session when one exists and stops nothing. Releasing means
`session close --terminate` for a prepared attached session (a plain close would leave its host shells
running) and a plain close for a local one; the prepared session has no companions.

**Stop, then recheck.** Recheck that the Claude pid is the pane's foreground job, SIGTERM it and wait (fixed
10 s); then the same for the peer.
- Claude survives: release the prepared session; Claude keeps running and nothing is resumed or moved.
- Claude stopped, the peer survives: nothing is captured while a writer lives; release the prepared session
  and resume Claude at the source.

Then take the snapshot that moves (`snapshot_trees` + `publish_snapshot` going out; the host's on return),
write the departure record going out, and repeat the return guards against the frozen incoming tree before
applying anything.

**Apply.** Fresh path (going out, or "here" with no record using `far-head`, `far-content` and `far-index`):
`git worktree add <path> <branch>`, `read-tree -u --reset C`, `read-tree I`. Recorded return:
seed a temp index with C, `read-tree -m -u C C_far` (two-tree, so host deletions of untracked files apply),
move the branch to `far-head`, `read-tree I_far`, then require `snapshot_trees(local)` to equal
(C_far, I_far).

**Transcript.** `<id>.jsonl` and `<id>/` go by tar over ssh. Going out they land in the destination config dir
(the source's config dir at the same home-relative path, or the same absolute path when it lies outside
home) under the mapped cwd's project folder. Coming back they replace the local copy at
the path the record holds, after its hash is checked again: the old file and sidecar directory move aside to
a backup name, the new ones are extracted in their place, and the backup stays until confirmation. With no
record they land under the mapped cwd's project folder. The shared project folder itself is never moved.

**Launch.** In the prepared session: start the peer with `session restart --pane-id <split> --command <line>`
and wait for it to be the split's foreground program, then start Claude the same way in the main pane with
`<launcher> --resume <id> <continue prompt>`, prefixed with `env CLAUDE_CONFIG_DIR=<destination config dir>` only
when that dir is not the default `~/.claude`: an explicit value also moves Claude's own state file from
`~/.claude.json` into the folder, which would lose the default setup's trust and sign-in state. The README requires
a launcher that passes the environment through. Claude starts last because its first resumed turn may talk to
the peer. The continue prompt carries what Claude cannot see for itself: "This session was moved by agterm's
Teleport session from <source host>:<old path> to <destination host>:<new path>. The conversation, the worktree
(uncommitted and staged changes included) and the git index came with it; paths under <old path> in earlier
messages now live under <new path>. A tool call may have been interrupted; check its effects before retrying it. The
split pane's agent was started fresh and does not know this conversation. Continue where you left off." Host
names and paths pass the Shell lines check like every other element.

**Confirmation.** Within a fixed 60 s: the receiving side shows the id in `sessions/<pid>.json` for a process
whose environment holds the new pane, and the transcript gained the exact continue prompt as a new user
message after the copied history.

**Outcomes.**
- Confirmed going out: select the landing (below), then `session close --window <full> --target <full>
  --expect-companions ''` on the source; the local worktree, refs and record stay for the return.
- Confirmed coming back: select the landing, recheck the origin has no companions, then `session close
  --terminate` on the attached session; once that close is confirmed, remove the host worktree only when its
  branch and HEAD and its `snapshot_trees` still equal what was fetched and no ignored file would be lost,
  remove the host transcript only while its hash still equals what was copied (the copy this recipe made there,
  or a host-born session's original, which would otherwise refuse a later move to that host),
  and delete the local backup, refs and record.
- A confirmed move whose source close fails or has an unknown result, or whose cleanup is skipped, is still a
  move. The result panel on the landing says Claude resumed there, then either that the source closed and which
  files were kept, or that the source is still open or its close unconfirmed. A terminate that may have
  succeeded is never retried.
- Before closing the source after a confirmed move, the recipe rechecks that both its panes are still the
  vacated shells it left (same pane ids, shell foreground, no program started); a changed source is left open
  and the panel on the landing says so, with no resume command, since Claude already runs there. The check
  sees a started program, not a typed draft or a shell builtin.
- Resuming at the source after a failure rechecks only Claude's pane, so a surviving peer neither blocks the
  resume nor is restarted. It restarts that pane with `env CLAUDE_CONFIG_DIR=<dir> <launcher> --resume <id> <recovery prompt>`: "A
  Teleport session move to <host> did not happen; you are still at <path>. A tool call may have been interrupted;
  check its effects before retrying it. Continue where you left off.", and confirms it as a launch is confirmed: the id
  in `sessions/<pid>.json` for a process in that pane, and the recovery prompt as a new user message after the
  transcript's length recorded before the restart. Only that confirmation is reported as "resumed here". A
  refused restart leaves Claude known stopped: the source gets a question dialog (`ask`) saying so, with a
  "Resume Claude here" button that runs the same restart after the same pane recheck, and "Leave it"; only
  that button's answer restarts Claude, a dismissal or a lost answer leaves it stopped
  (approved by Eugene: a view-only panel would make him retype a UUID). A changed pane also leaves Claude
  stopped, but the session is in use, so the panel says that and shows the short resume command (`<launcher> --resume <id>`, with the
  `CLAUDE_CONFIG_DIR` assignment only when it is not the default) instead of a button. A restart whose reply is lost or whose confirmation times out may have started Claude: the panel
  says the outcome is unknown, names the session to inspect, and gives no command.
- A confirmed move whose placement or rename is refused or unconfirmed is a partial success, reported on the
  landing like a skipped cleanup.
- Failure after the stop, known to precede any launch: going out, remove what this run created on the host
  (worktree, refs, transcript copy, each only while it still equals what was sent) and the local refs and
  record; "here" with no record is rolled back the same way on this Mac (worktree, branch it created, far
  refs, transcript); a recorded return restores the local worktree to the departure HEAD, C and I and the
  transcript from its backup, while the applied state is still unchanged. Then release the prepared session
  and resume the agent at the source.
- Unknown launch outcome, verification error after dispatch, or timeout: resume nothing and remove nothing;
  keep both sessions, since the destination agent may be writing.

**Placing the landing.** The landing is the attached session `session new --remote` created ("to") or a local
session ("here"), so after the move the user is already connected to it; no separate attach step. It takes
the source's place: on a confirmed move, before the source closes, `session move --window <local window> --target <landing> --after <source>`
puts it directly after the source in the same workspace (when the source is a row of a local window). A
companion source's landing lands top-level right after its group (`--after` a companion anchors after its
whole group): agterm groups only sessions of one host
(AppStore+SessionMoves.swift:23-28), and the landing always runs on a different host than the source's
parent; the result panel says so. The name
the user saw on the source (`tree` `name`, captured before the stop) is set on the landing with `session
rename`. A flagged source's flag carries over with `session flag on` and its place in the Flagged order with
`session flag move --after <source>` when both are in one window; across windows the flag carries without the
order. A "here" from a remote window has no local place to take and is placed by the far-machine rule below.

**Placement on the far machine.** The new session also lands in the far machine's own tree (the other Mac's
sidebar or the agterm-server host's tree), by best match on names, with no workspace created. Only a unique match in the
chosen destination window counts; an ambiguous name falls through to the next rule, and the result panel
names where the session actually landed. The session is created with `session new --remote
--workspace <id>` for a workspace there named like the source's workspace, else `--workspace root`; never
`--workspace-name`, which creates a missing workspace. When a top-level session there that can take the landing as a companion (one with no `remoteHost` in that
machine's own tree, since an attached session and a local one never share a group, and on a host Mac the
laptop's own attached row often carries the parent's name) is named like the source's parent, the session is created at root and, once it is attached here, moved under that parent with `session
move --parent` run on the host over ssh, so the parent's own companion following cannot attach it first. The parent rule is tried first, then the
workspace rule, then root. The parent move runs after confirmation, beside the rename and the flag, so a
refusal there is a partial success reported on the landing. Coming back, the same rule runs against this Mac's
tree, with the parent move run locally, when the source was a session of a remote window.

**Selecting the landing.** On a confirmed move, before the source closes: `window select` raises the local
window holding the landing (on "here" from a remote window, `session select` alone changes only the local
store), `session select` picks it, and `session focus primary` puts the keyboard on the resumed Claude, since a
new split takes focus. This happens only when, at confirmation, the source window was the active window and the source
session was selected in it; a user who switched sessions or windows mid-move is left where he is, and the
landing posts `notify` so its badge leads him there.

**No surprises.** The user never has to guess what happened, where the agent is, or why something on screen
changed:
- While the run works, a blocking progress cover, a program overlay over the source session, names the
  current step. When the cover cannot open because a program or page of the user's holds the slot, the run
  refuses before anything stops; a HUD in the slot is replaced by the cover. The cover names
  each step and says plainly once Claude has stopped. An overlay owns the keyboard, so nothing typed
  reaches the vacated shell. The stop waits until `tree` shows the cover open. The cover program reads the
  runner's status file and exits by itself when the runner writes its result or its pid is gone (a builtin
  `kill -0`, as `hud.sh` does), so the recipe never closes the overlay slot blindly and cannot close an
  overlay the user opened. Closing the cover does not cancel the move; the cover says so and warns that
  closing it exposes the shell and that anything typed there may be lost when the source closes; the source
  recheck above then catches a program started there. The result panel opens
  after the cover has exited, since a HUD cannot open over a program overlay.
- The prepared session is created with `--no-select` (added to `session new --remote` in Task 1), so focus
  never jumps to a session that may be released.
- A confirmed move posts a panel on the landing: where it came from, the conversation resumed, the worktree
  path, the peer started, and what was closed, removed or kept.
- Every other outcome (a preflight refusal, a released prepared session, Claude or the peer surviving
  SIGTERM, a rollback, an unknown outcome) posts a panel on the source session in plain words: what stopped the
  run, where the agent and the work are now (still running here, resumed here, stopped here, unknown, or running on the host), and
  the next step. Example: "Teleport stopped: ~/dev/agterm-x already exists on the host. Claude is still
  running here; nothing was moved. Check that folder on the host or pick another host." An unknown outcome
  says what was last confirmed, names the destination session to inspect, and warns not to start a second
  copy of the conversation.
- Nothing fails silently. A custom command's output goes nowhere, so the script's top level catches every
  error it raises (an ssh failure, an unexpected reply, a bug) and posts it as a result panel with the step and
  where things stand. With no `agtermctl` to post through (`AGTERMCTL` unset and none on PATH), it shows a
  macOS notification with `osascript` naming Help ▸ Install Command Line Tool. A missing or invalid config, no host left after self is removed, and a host step
  that refused (a host worktree kept because it changed, a rollback item left because it no longer matched)
  each get their own plain sentence. Only the user cancelling the host picker or the local window picker ends without a panel; both come before
  anything stops.
- Panel text stays within the HUD's 256-character message and detail limits. A landing whose selection was
  skipped also posts `notify` on the landing, partial successes included. A failure or unknown-outcome
  panel also posts `notify` on the source session, so the sidebar badge shows it when the user is looking
  elsewhere, and stays until ⌘W closes it or the next run replaces it. A panel that cannot open falls back to
  `notify` with the same text. A success panel hides after a fixed 60 s.

**Recipe config** `$XDG_CONFIG_HOME/teleport-session/config` (default `~/.config`; the departure records
likewise under `$XDG_STATE_HOME`, default `~/.local/state`, so the real run can point both at scratch), `KEY=value` lines parsed, never sourced: one or more
`TELEPORT_MAP`, `TELEPORT_PEER` (peer command, default `codex`). Script basics per CONTRIBUTING: shebang,
executable bit, `AGTERMCTL` from the environment defaulting to `agtermctl`, every local call carrying
`--socket "$AGT_SOCKET"` (calls run on the host over ssh use the host's own default), no personal launcher names, hosts or addresses in code or README. Host-side steps
(lookup, `snapshot_trees`, hashing) run as the same script's subcommands piped to `python3 -c <bootstrap>` over ssh, so
both sides need Python 3.9 or later and nothing platform-specific.

**Security.**
- Untrusted input: the host's process environments, session files, transcript, `tree` and `zmx tree` replies,
  and remote-settable session names and cwds. Ids must match the UUID form, paths stay inside the mapped
  prefixes, the launcher is a validated bare name, and every shell line follows the Shell lines rule.
- Capability: what ssh to a configured host already grants. The transcript carries whatever the agent read,
  secrets included, to the host; returning loads a host-written transcript into a local agent, so the host is
  trusted as much as the account. README Limits states both.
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
- [ ] move this plan to `docs/plans/completed/`

## Post-Completion

**Manual verification**
- Teleport a mid-turn Claude to a second Mac and back with a dirty worktree (edited, staged, untracked, deleted
  files) and a codex peer; check the far session resumes and the return restores exact content and index.
- Bind the two commands in the keymap.

**Separate work**
- Eugene's dot-files chat script reads a process's argv through macOS `KERN_PROCARGS2`, so a Codex peer cannot
  register for chat on a Linux host; a handoff to that repo.

Smells pre-check: skipped — non-Go project
