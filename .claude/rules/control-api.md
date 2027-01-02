---
paths:
  - "agterm/Control/ControlServer*.swift"
  - "agterm/Control/ControlTargetResolver.swift"
  - "agtermCore/Sources/agtermCore/ControlProtocol.swift"
  - "agtermCore/Sources/agtermCore/ControlResolve.swift"
  - "agtermCore/Sources/agtermctlKit/*.swift"
  - "agtermCore/Sources/agtermctl/main.swift"
  - "agterm/CLIInstaller.swift"
  - "agterm/AgentHooksInstaller.swift"
  - "agterm/SkillInstaller.swift"
  - "agtermCore/Sources/agtermCore/CLIInstall.swift"
  - "agtermCore/Sources/agtermCore/AgentHooksInstall.swift"
  - "agtermCore/Sources/agtermCore/SkillInstall.swift"
  - "agtermUITests/Control*.swift"
  - "plugins/agterm/skills/agterm/**"
---

## Control API

- `agtermctl` drives app/store actions over a local Unix socket. One-shot commands and polled
  `events.read` are in scope; terminal-output streaming is not.
- `agtermCore` owns protocol types, target/socket resolution, and host-free dispatch.
  `ControlServer` owns the socket and app-side effects; blocking accept/read runs off-main and requests
  hop to the main actor. SwiftPM `agtermctlKit` owns ArgumentParser and `SocketClient`.
- New commands are dispatcher-first (#78). `ControlDispatcher` owns parsing, validation, error text, and
  response shape; `ControlActions` supplies resolution and effects. Nil falls through only for unmigrated
  commands. Never add validation to the fallback switch.
- Every change needs protocol types, dispatcher and app action, and CLI. State writes also need tree/window
  read-back.
- An action whose only effect is a system-pasteboard write gets no control command. The socket never
  writes the user's clipboard — `session copy` returns the selection so it does not have to,
  `session paste` reads it as input — and returning the value instead duplicates what `tree` carries.

## Installation and agent integrations

- Xcode's CLI phase builds Release, copies/signs `agtermctl`, then deep re-signs the app; shallow signing
  fails with `agterm.debug.dylib`. The Help installer links into `/usr/local/bin`, directly or through one
  admin prompt. Host-free `CLIInstall` owns paths/quoting; app code owns filesystem/auth.
- Agent Hooks installation copies generic, Claude, Codex, agy, Copilot, Pi, OpenCode, and shell assets under
  `~/.config/agterm/agent-status`, baking the bundled CLI. Marker merges are idempotent and preserve
  unrelated config; unreadable config is never treated as absent.
- Every generated status hook carries `AgentHooksInstall.statusHookTimeout` (5 s); Claude Code and Codex
  otherwise wait 600 s, holding the agent's step on a stalled socket. A re-run adds it to a Claude entry
  that matches the generated command byte for byte and has no `timeout`; a re-run regenerates the
  Codex hook definitions and keeps the tables Codex wrote after them, inside the end marker.
- Claude maps prompt/tool work to `active --blink`, Stop to `completed --auto-reset`, Interrupt to idle, and a
  permission request to blocked. `PermissionRequest` fires as the prompt opens.
  `Interrupt` (2.1.335) covers a cancel with no key in the pane; an Esc sent with `session type` was measured.
  A remote client's cancel and a permission stop also fire it, read from the binary, which also skips it while the
  remote flag `tengu_jolly_tulip` (default on) is off.
  A queued prompt or an automatic notification turn can start right after it, so its idle can land after that
  turn's active; the row then reads idle until the turn's next status write.
  Claude Code 2.1.100 and older ignore a whole `settings.json` that names an unknown event, so the merge writes
  `Interrupt` only when `claude --version` read at install time says 2.1.101 or later
  (`AgentHooksInstall.claudeReadsUnknownHookEvents`); an unread version skips that entry alone, reported in the one
  Claude line, not as a warning. The Mac reads it through its own login-shell probe (`ClaudeVersionProbe`), apart
  from the OpenCode one so a stalled `claude` costs no other agent's paths; agterm-server runs it from PATH.
  2.1.101 to 2.1.334 skip the event and run the other hooks; 2.1.334 also warns on stderr at every start.
  `Notification[permission_prompt]` waits about six idle seconds and stays for the sandboxed network
  prompt, which `PermissionRequest` skips. The main thread's PostToolUse clears a prior block because there is
  no answer event; a subagent's cannot, being `--if-idle`.
  `agterm-claude-status.sh` reads the hook payload (non-terminal stdin, 2-second bound, plutil key paths on macOS and
  jq on Linux, picked by `$OSTYPE` because a Linux `/usr/bin/plutil` may be GNUstep's, which has no `-extract raw`):
  an event carrying `agent_id` adds `--if-idle` to `active`, and a Stop whose `background_tasks` lists a
  running subagent, workflow or shell posts `active --blink` in place of `completed`, dropping the caller's flags
  so `--auto-reset` cannot idle the row. Anything else, an unreadable payload included, posts argv.
  `AGTERM_CLAUDE_IGNORE_SHELLS=1` (exactly `1`) in Claude's environment drops shells from that running set; it is a
  hook-local knob because the hook decides before the status reaches the app, and agterm-server has no settings to read.
- `agterm-claude-question.sh` is Claude's `PreToolUse` hook for `AskUserQuestion` and execs `agtermctl agent-question`
  (hidden), whose stdout is the hook's decision; empty output leaves the question to Claude. With no `agterm-phone:` line
  in `$HOME/.ssh/authorized_keys` the script exits before the worker walk, and `agent-question` checks the parsed file again
  before it reads the payload (bounded in size and time). It opens each question and a
  review with `ask.agent` under one 3500 s deadline (hook timeout `questionHookTimeout`, 3600 s), so it answers at once
  when the question cannot be held. It posts `blocked` itself after the first admission, since no status hook runs while it
  holds. It is the one generated Claude entry outside `claudeHooks`: the merge finds it by its script path and leaves
  every other `PreToolUse` entry alone. Esc in Claude's terminal SIGTERMs it, and Claude records the question declined.
  Claude Code writes the `tool_use`, and the text before it in that response, to `transcript_path` only after the hook
  returns (measured on 2.1.341), so the hook cannot read the question's preamble there.
- `agent-owner.sh` holds the worker walk the Claude, Codex, agy and Copilot adapters source
  (Codex after its watcher entry, before any token or status write); its `is_agent` list must keep every
  hook-driven agent and the `AGTERM_AGENT_RE` default.
- agy (installed only when `~/.gemini/config` exists) maps PreInvocation to `active --blink`, PreToolUse on
  `ask_question|ask_permission` to blocked, and Stop to completed, or `active --blink` while `fullyIdle` is false
  unless `AGTERM_AGY_IGNORE_BACKGROUND=1`. agy parses every hook's stdout as JSON, so the adapter prints its reply
  first. Measured on 1.5.16: PreToolUse's `allow` leaves the tool to agy's own permission prompt (the bundled hooks
  reference says it auto-approves; it does not), SessionStart fires only with the first prompt, Esc and exit fire no
  hook, and a daemon server leaves `fullyIdle` true. Measured on 1.5.20: a subagent's hooks run in the root's
  process with their own `conversationId`, no parent field, and `lastUserInput` the empty string, so every
  `active` such an event posts adds `--if-idle`. `fullyIdle` is per conversation: a child's Stop arrives `true`
  while the root is mid-turn, yet is often the only final event after the root's last Stop said `false`, so it
  still completes, over a same-pane blocked too.
  A command approval prompt and the trust prompt fire no hook.
  The approval prompt reaches agterm through agy's `statusLine` command instead (`agterm-agy-status.sh statusline`),
  merged into `~/.gemini/antigravity-cli/settings.json` only beside merged or current hooks, since only their Stop
  completes the turn after an approved prompt. Measured on 1.6.1: agy runs it on each state change, not on a timer,
  with `tool_confirmation_pending: true` while the dialog is open; approval sends `working`, a denial `working` then
  `idle`, and Esc `idle`, with no hook for either. A per-pane marker (`pending`, then `resumed`) lets the adapter post
  blocked once, active on approval and idle after a denial (an explicit `idle` only, once resumed); a main-agent invocation or any Stop that posts retires it so a late idle
  cannot replace completed, and a subagent's Stop is dropped while it is `pending`. A user's own command is kept as
  one quoted argument the adapter runs with the same stdin after its status work, passing output and exit status;
  `AgentHooksInstall.Agy.wrappedOriginal` recognizes only the exact generated form; any other command naming the
  adapter, and a disabled status line, is left alone.
  The named hook `agterm-status` is replaced only when every command in it is
  `AgentHooksInstall.Agy.isAdapterCommand`: our adapter's or the cookbook's path plus one action.
  To capture agy hook payloads, no agterm instance is needed: agy also loads `<workspace>/.agents/hooks.json`,
  so a logger hook there, run with every `AGTERM_*` variable unset (the installed adapter then exits on
  its `AGTERM_SESSION_ID` check), records real payloads. `agy -p` covers subagent and Stop cases; an
  approval prompt needs an interactive companion with auto mode cycled off (shift+tab).
- Copilot CLI (installed only when `~/.copilot`, or `COPILOT_HOME` resolved like `CODEX_HOME`, exists) gets
  its own `hooks/agterm-status.json`, rewritten only while every hook in it is our adapter plus one action.
  The adapter reads the payload as the Claude one does and maps prompt and finished tools to `active --blink`
  (`--if-idle` with `agentId`),
  `notification[permission_prompt]` to blocked, the main agent's `agentStop` to completed, and `sessionEnd` to idle
  unless its reason is `complete` (`-p`). It prints nothing: stdout is parsed as hook output.
  Measured on 1.0.116: a subagent fires its own `agentStop`, and Autopilot answers `ask_user` itself and fires
  `elicitation_dialog` after the tool's postToolUse, so questions stay unmapped.
  A subagent's permission `notification` carries no `agentId` (1.0.117), so only the answering key or the main
  agent clears its block.
  A cookbook `copilot-status-hooks.json` identical to the published recipe is moved to `.bak`.
- Codex maps SessionStart idle; prompt/pre/post tool active; Stop ending `?` blocked, otherwise completed.
  SessionStart with `source: compact` reports nothing and leaves the watcher: Codex compacts in the middle of a
  turn and continues it with no new UserPromptSubmit.
  Those first four report nothing for a null `transcript_path`: Codex's ephemeral memory consolidation
  thread fires them but never a user Stop, so they would leave the pane active.
  `PermissionRequest` is insufficient under Auto Review, so a pane watcher reads `session.text` and blocks
  only for visible approval/question UI. Remove stale issue #193 `codex-notify.sh` values, not comments or
  foreign notifiers.
  Measured on Codex 0.179.0: hooks from a `spawn_agent` subagent carry `agent_id`, the main agent's omit it.
  A subagent's normal end fires `SubagentStop`, never `Stop`; an interrupted one fired neither, so a running
  count can stick.
  By default, a background subagent finishing after the main Stop triggers no further main-agent hook.
  A subagent's approval prompt still opens in the main TUI then.
  So events with an `agent_id` are dropped, not counted, and not posted with `--if-idle`: a visited completed row
  goes idle, and the next subagent tool call would make it active with nothing to clear it.
  A subagent's `PermissionRequest` is the exception: with no main turn running it starts a watcher that clears to
  completed, otherwise the main turn's watcher covers it and clears to active.
  The remaining gaps are listed in `site/docs.html#status-codex`.
  Measured on Codex 0.180.0: while an approval is open, a parallel tool's PostToolUse waits until it is answered.
  The default alternate screen keeps the prompt visible while the transcript scrolls; only `--no-alt-screen`
  scrolls it out of view.
  To log payloads, run `codex --no-daemon --dangerously-bypass-hook-trust` with a logger in
  `-c hooks.<Event>=...` and every `AGTERM_*` unset.
- TOML merging refreshes the managed hook definitions and keeps the tables after them. Leave foreign markers, existing
  user hooks, and invalid TOML untouched; show manual instructions for the last two. Require `/hooks`
  review for command-hook changes.
- Every install-result alert line stays ONE LINE and embeds no generated block; two or three sentences on
  that line are fine. `NSAlert` sizes itself to fit
  `informativeText` with no scroll and no height cap, so embedding the hooks block grew the window past the
  bottom of the screen (#430) — the block's long `command =` lines wrap several times each in that narrow
  column. The two manual-merge cases open `site/docs.html#codex-hooks-manual` through a second button
  instead, `informativeText` being plain unselectable text that renders no link. Keep the button second so
  OK stays the default and Return still dismisses. That docs section carries a copy of `codexHooksBlock`
  and drifts from it silently.
- Install Pi only when `~/.pi/agent` exists. Start is active; settle only after retries, compaction, and
  queued continuations. Pi exposes no reliable blocked event, so never infer it from prose.
- Install OpenCode only when its config exists; v1 exports only `AgtermStatusPlugin`, as the legacy loader
  treats every export as a plugin. Busy/retry is active; asked permission/question is blocked
  until every pending request is answered, then active.
  Latch a busy terminal error across sibling idle. Skip abort; defer ContextOverflow until idle unless busy
  resumes. Ignore deprecated `session.idle`.
- OpenCode v2 uses a separate dependency-free CLI entrypoint, `plugins/agterm-v2/tui.js`, with its own marker.
  Install the detected major, offering a choice or skip when unknown.
  Status follows the client's selected session and descendants; lifecycle details live in the plugin and its tests.
- Preserve unmarked Pi/OpenCode files and require restart or reload. Host-free `AgentHooksInstall` owns
  merge, marker, backup, and optional-agent policy.
- Skill installation targets every existing Claude/Codex skill root, creating Claude only when neither
  exists. Refuse an unmarked `SKILL.md`. The sole source is `plugins/agterm/skills/agterm/` with
  `SKILL.md`, references, examples, cookbook, troubleshooting, and `scripts/show-image.sh`. The whole
  directory copies verbatim, so a new file ships automatically — but the loader opens only what `SKILL.md`
  routes to, so a file added without a `description`/`when_to_use` trigger and a body pointer is dead
  weight.
- `show-image.sh` opens a PTY overlay and emits chunked kitty APC/base64. Pinned Ghostty has no OSC-1337
  or sixel, agent stdout escapes controls, and tool shells lack `/dev/tty`. Resolve relative to the loaded
  skill; hardcoded install paths and `${CLAUDE_PLUGIN_ROOT}` fail across app/plugin copies.
- Bundle the leaf at `Contents/Resources/agterm`. Claude uses array
  `skills: ["./skills/agterm"]`; Codex uses string `skills: "./skills/"`; the marketplace shapes differ.
  Keep plugin root `plugins/agterm` to avoid copying the roughly 21 MiB repository.
- Release bumps all three manifest versions and stops for commit because caches key on version.
  App-installed and plugin skills may coexist as `agterm` and `agterm:agterm` with undefined precedence.

## Transport and addressing

- Resolve socket from `AGTERM_CONTROL_SOCKET`, then `<AGTERM_STATE_DIR>/agterm.sock`, then Application
  Support. CLI `--socket` overrides. Explicit short paths avoid Unix `sun_path` near 104 bytes. Use 0600.
- Each connection sets `SO_NOSIGPIPE` and a 5-second receive timeout. Close on non-EINTR read failure,
  including EAGAIN. Start is idempotent and logs bind failure without blocking launch.
- While `listener` is set, `ControlServer` holds a `userInitiatedAllowingIdleSystemSleep` activity, so the app
  never naps while it serves. A napped app runs at priority 4, and under CPU load its idle accept and main
  threads waited 23-40 s for a core (#1108); no request-side change helps, since the clamp is process-wide.
  The display and the system still sleep on idle. Measured on Debug builds, a napped instance and one holding the
  activity drew a 20 Hz full-screen redraw at the same 1.1% CPU and idled within noise (1.0% and 0.9%).
- `agtermctl events` branches on the connect errno: once it holds a cursor it retries `ECONNREFUSED`
  with that cursor, bounded by `EventStreamState.retryBudget`, and treats every other failure as fatal.
  A change to what a refused or absent server returns must keep that path in step.
  `reference.md` owns the user contract.
- `ControlServer.init` takes an exclusive non-blocking `flock` on `<socketPath>.lock`, and start refuses
  to bind while another process holds it. A second instance on the SAME state directory never gets here:
  it exits at launch on `StateDirectoryLock` (CLAUDE.md), so this lock separates only instances on
  different state directories sharing one socket.
  Ownership is decided at INIT, not at start: the launch window's
  surfaces are built during the initial render pass and snapshot `AGTERM_SOCKET` into the pty environment,
  while start runs from the scene's `.task` afterwards, so deciding there would hand the first shell the
  owner's live socket. Start retries acquisition for the instance refused while the owner was still alive,
  guarding on the held fd first — flock is per open file description, so re-opening a file this process
  already locked conflicts with itself. Nothing on disk distinguishes a live socket from a
  force-quit leftover, and unlinking a live one strands its owner: it keeps its listening fd, never
  learns, and only a restart recovers it. Do NOT probe with `connect` instead — on Darwin a live listener
  whose backlog is full refuses with the same `ECONNREFUSED` a socket nobody listens on returns, so one
  stalled client parking the serial accept loop would make a running instance read as stale. `flock` is
  also atomic against two instances launching together, and the kernel drops it on a force-quit, which is
  the case the unlink covers. Never unlink the lock file: the next instance would lock a fresh inode and
  exclude nobody.
- A refused instance advertises `<socketPath>.unavailable` through `resolvedSocketPath`, so its shells and
  `{AGT_SOCKET}` carry a path nothing serves instead of the resolved default, which would point them at
  the other instance, where an untargeted command would land. Do NOT omit the variable instead: `agterm-agent-status.sh` drops `--socket` when it is absent and
  `agtermctl` then resolves that same default, so an unset value routes agent status onto the live app.
  `refused` clears on a later successful acquire, since `start()` re-runs per window scene and the owner
  may have quit. Its `stop()` returns early without unlinking, leaving the owner's socket intact.
- One newline-delimited JSON request and response uses each connection, capped at 1 MiB. Unknown commands
  return structured errors. Mutations may return `result.id`; trees use `result.tree`.
  A decode failure reports the `DecodingError`'s CONTEXT `debugDescription`, not `localizedDescription`, so
  the error NAMES the rejected `cmd`. A caller that cares preflights with `agtermctl version`; no command
  adds a version handshake of its own. A server carrying this code names a LATER unknown command, so it
  diagnoses skew forward — never the newest command against a server that predates it. Read the context,
  never the error:
  `DecodingError.debugDescription` is macOS 26.4+, so at the 14.0 deployment target `String(describing:)`
  degrades to a reflection dump that hides the sentence inside `DecodingError.Context(...)`.
- An unknown ARGUMENT is not symmetric with an unknown command. `ControlArgs` is synthesized `Codable` with
  no `CodingKeys`, so a server that predates a field drops it and runs the command without it, answering ok:
  there is no "unknown field" error and no way to ask. A new field that only narrows or decorates is fine
  that way. One that changes WHERE a mutation lands is not: give it a read-back so a caller can see what the
  server did, rather than leaving the two outcomes indistinguishable. A read-back is any observable read, not
  necessarily a response field: `session.paste --pane` is covered by `session.text --pane`, its documented
  read-back command, as `session.type` and `font.*` are, and `result.pane` is carried by `session.restore`,
  `session.text` and `session.type` for the token reason below, and by `ask.open` for its resolved pane anchor. Since `agtermctl` ships inside the
  bundle, the CLI that sends a field and the app that reads it are the same build, so the exposure is a
  stale RUNNING process across an upgrade, not a mismatched install. Only an app predating `result.pane`
  omits it from a successful `session.restore`; treat absence as UNKNOWN, never as the default pane.
- `agtermctl --json` prints the server's line unchanged: `SocketClient.send` returns a `SocketReply`
  carrying the bytes beside the decoded `ControlResponse`, and `formatResponse` is human-only. Re-encoding
  the decoded struct drops every field the CLI build does not model (#625), so no CLI path prints JSON from
  the model; the pick/ask `--no-block` id object, their result payloads, `events`' per-event lines and
  `session wait`'s `{id, status}` object are the deliberate exceptions, each printing its own nested object
  rather than the response.
- Human output shows IDs only for created session/workspace/window, retains them in JSON, uses
  `result.affected` for session counts and for `zmx.prune`'s killed-daemon count, and reserves
  `result.count` for diagnostics/search.
  A command that reuses `count` for something else must carry its own `result.text`, which the shared
  formatter prefers over every count spelling; `restore.capture` does, or its pane total would print as
  "N diagnostic(s)".
- A window's top-level sessions live in its root container (`Workspace.isRoot`), stored last and shown first;
  `AppStore+Root` owns the helpers. `root` (`ControlWorkspaceNode.rootTarget`) addresses it wherever a workspace is
  expected, and `active` resolves to it through `currentWorkspaceID` like any container. Workspace-only commands resolve
  through `ControlTargetResolver.resolveNamedWorkspace` and refuse it with `AppStore.rootRefusal`, by literal, id,
  prefix or `active`, never substituting a named workspace; `workspace.focus` and `workspace.flag` act on it. A remote
  window refuses a catalog-marked root for those commands before forwarding (`RemoteOperation.namedWorkspace`).
  `zmx.tree` marks a root session `workspaceRoot`, so a viewer places it with `--workspace root`, and
  `session.remote.new` from a root destination asks the origin for `--workspace=root`, which an older origin refuses.
- Targets accept active, case-insensitive UUID, or unique prefix. Batch targets resolve within the first
  target's store, deduplicate, and fail atomically. Preserve the first target in the legacy top-level field
  so old servers degrade to it rather than active.

## Public catalog

The public commands, which no surface states a COUNT of: a total is stated nowhere and pinned by nothing, so
adding one is an edit to this list and the surfaces that document the command itself, never a synchronized
renumbering. Do not reintroduce a count anywhere.

- `action.run` takes only `args.name`, an exact Action raw value. It checks enablement and returns on acceptance
  so the socket never waits for a modal action to finish. The Mac palette checks enablement again on the next
  main run-loop turn, outside the serial main queue so a modal can still service other requests.
  The HTML bridge refuses it for all pages and panels. `agtermctl act` sends it.
  `agtermctl call` accepts public wire commands with an optional target and JSON args. A command that hands
  off its socket also needs a stream case in `Call.run` so the CLI relays frames after printing the reply.
- `tree`, `events.read`
- `workspace.new`, `.rename`, `.delete`, `.select`, `.go`, `.move`, `.focus`, `.filter`, `.flag`, `.collapse`,
  `.expand`, `.tint`
- `session.new`, `.duplicate`, `.remote.new`, `.companion.new`, `.companion.page`, `.companion.duplicate`, `.companion.convert`, `.companion.move`, `.companion.promote`, `.companion.page.attach`, `.page`, `.collapse`, `.expand`, `.close`, `.close.checked`, `.terminate`, `.select`, `.rename`, `.reveal`, `.move`, `.type`, `.split`,
  `.split.close`, `.split.close.pane`, `.swap`, `.lead`,
  `.scratch`, `.focus`, `.resize`, `.go`, `.copy`, `.paste`, `.paste.text`, `.selectall`, `.text`, `.search`, `.status`,
  `.flag`, `.snooze`, `.unsnooze`, `.tint`, `.info`, `.progress`, `.seen`, `.restore`, `.restart`, `.background`, `.overlay.open`, `.overlay.close`, `.overlay.resize`,
  `.overlay.reload`, `.overlay.navigate`,
  `.overlay.result`, `.overlay.submit`, `.overlay.copy`, `.overlay.text`, `.overlay.page`, `.overlay.call`, `.overlay.job.run`, `.overlay.page.serve`, `.overlay.hide`,
  `.overlay.show`, `.overlay.toggle`, `.overlay.follow`, `.overlay.search`, `.overlay.changes`, `.overlay.files`, `.overlay.wrap`, `.overlay.expand`,
  `.hud.open`, `.hud.update`,
  `.hud.close`
- `surface.zoom`, `surface.cursor`, `dashboard`, `pick.open`, `pick.result`, `pick.cancel`,
  `ask.open`, `ask.agent`, `ask.result`, `ask.cancel`, `question.answer`, `question.presence`
- `review.open`, `.show`, `.note`, `.answer`, `.submit`, `.cancel`, `.result`, `.move`, `.later`
- `quick`, `quick.type`, `quick.text`
- `msg.send`, `msg.read`, `msg.ack`
- `insert`, `insert.submit`
- `sidebar`, `sidebar.mode`, `sidebar.flagged-layout`, `sidebar.density`, `sidebar.workspace-weight`, `sidebar.expand`,
  `sidebar.collapse`, `sidebar.width`, `sidebar.panel.open`, `.reload`, `.close`, `.collapse`, `.expand`, `.height`,
  `sidebar.projection.set`, `.show`, `.delete`, `notify`
- `font.inc`, `font.dec`, `font.reset`
- `window.new`, `.list`, `.select`, `.go`, `.close`, `.rename`, `.delete`, `.resize`, `.move`, `.zoom`,
  `.fullscreen`, `.minimize`, `.remote.open`, `.remote.dismiss`, `.remote.reconnect`
- `session.detach`, `session.reattach`, `workspace.detach`, `workspace.reattach`: a remote window's rows only
- `session.reconnect`
- `keymap.reload`, `keymap.list`, `keymap.run`, `keymap.run.pane`, `hooks.reload`, `hooks.list`, `browser.clear`, `browser.links`, `config.reload`, `theme.set`, `theme.list`,
  `restore.capture`,
  `restore.clear`, `restore.mode`, `version`, `update.check`, `remote.list`
- `recent.list`, `recent.open`, `recent.clear`, `session.undo`
- `zmx.list`, `zmx.screen`, `zmx.prune`, `zmx.kill`, `zmx.kill.pane`, `zmx.reset`, `zmx.tree`, `zmx.attach`, `zmx.attach.group`, `zmx.present`
- `catalog.subscribe`, `catalog.op`: served by agterm-server, and by a Mac in Live sessions mode for the window the
  stream's hello or the op's `--window` names, or for every window to a hello with `windows` (`ControlServer+MacCatalog`);
  an `opID` request never reaches a Mac's remote route

`terminfo install` is a CLI-only command with no protocol counterpart, one of the local-only exemptions from the
protocol/dispatcher contract: it runs `infocmp` and `ssh` locally and never opens the socket, so there is
nothing for the app to dispatch or read back. `TerminfoInstall` in `agtermCore` owns the argv and the
pipeline; the CLI owns the typed option surface, deliberately narrower than ssh's so `-G`, `-N`, `-n` and
`-f` cannot fake a success or hang the install.

`clipboard set` is the second. It prints an OSC 52 write into the caller's own pane through
`zmx print <ZMX_SESSION>`, run from the `zmx` beside the CLI, and never opens the socket. The socket still
never writes a clipboard: the write arrives in the pane's bytes, so every attached terminal applies its own
`clipboard-write` policy, and a session attached from another Mac gets the text on the Mac showing it.
`TerminalClipboard` in `agtermCore` owns the sequence, the size bound and the daemon resolution.
It takes no target: the daemon is the one zmx named in the pane's environment, so quick and overlay
terminals and a scratch outside Live sessions, which have none, are refused, and a name `ZmxSupport.isDaemonName` rejects is too.
`zmx print` reads no reply and exits 0 on a dropped connection, so exit 0 confirms neither receipt nor a
pasteboard write. It also injects between two 4096-byte pty reads, where the program's own escape sequence
may be unfinished: the OSC 52 still parses whole, and the interrupted sequence is cut short.

`server install` is the third, macOS-only. It installs the agterm-server release matching the app over ssh
and a download, and opens no socket. `ServerInstall` in `agtermCore` owns the asset naming, the checksum
rules and the argv on `TerminfoInstall`'s connection surface; `ServerInstaller` in the CLI runs the steps
over injectable effects, and no archive bytes are sent to the host until the tarball's sha256 matches the app's
`agterm-server.sha256`. A bad destination is refused in `run`, not `validate`, so every refusal exits 1.

`paste receive` is the fourth. It stages a paste bundle on the host whose program a pasted file must reach,
run by the viewing Mac or iPhone over ssh (`RemoteSession.pasteReceiveCommand`); [[libghostty]] owns the bundle and
staging contract. `session.paste` is in `waitsOnNetwork`, since a paste into a remote pane waits on that copy.

`keymap check FILE` is another. It runs `parseKeymap`, the app's only source of keymap diagnostics, on the named
file and never opens the socket, so a candidate file can be checked with no app running. Unlike `KeymapStore.load`,
a missing file fails: the path was named, so a typo must not read as a clean keymap.

`phone pair|list|remove` and the hidden `phone redeem` are another. They read or edit this user's `~/.ssh/authorized_keys` through
`AuthorizedPhones` and open no socket.
`phone pair` issues a confirm invite: redeem writes a `#agterm-confirm:` request row sshd ignores, prints its digits as the
first line, and holds the one ssh connection until `confirm`, `decline` or the request's deadline, since repeated logins
trip OpenSSH's PerSourcePenalties. The Mac's Add Phone sheet issues plain invites; the sheet is its confirmation.

`phone upgrade --key KEY`, hidden and run only by the iPhone app, gives that key's managed line `AuthorizedPhones.options`
under the same lock and answers `changed` or `current`; an unmanaged key is refused.
Those options forward only to loopback; a TCP reverse listener stays on loopback unless sshd's `GatewayPorts yes` widens it.
A Unix-socket listener is not limited by `permitlisten` (OpenSSH leaves streamlocal unchecked); the key's shell can bind one anyway.
The parser accepts both options fields, and no read rewrites a line.
`phone push --key KEY [--clear]` belongs to the same group; only the iPhone app runs it, over its own connection.
`PhonePushBook` owns `phone-push.json` in the state directory (`standard` resolves it as the CLI and both hosts do):
relay registrations keyed by the phone key's base64, 0600, replaced by rename under a shared lock file. A key that is
not a managed phone is refused, and `reconciled` drops keys no longer in `authorized_keys` at each send, so
`phone remove` ends alerts with no second write. `phone list --json` reads `push` from the book.
`PhonePush` owns the episode rule: an episode runs from a session's first held question or first turn into `blocked`
until it has no hold and is not blocked, and alerts at most once, when the store builds a `Target` (live
session, no phone has the pane open) both before and after the host's `paneQuiet`, for the same pane.
A session that alerted less than `PhonePush.repeatQuiet` ago stays quiet unless the target holds a question other than
the one last alerted; a muted episode retries when a hold arrives in it, and only an alert the relay accepted for a phone
starts the quiet period, while one still in flight mutes plain blocks and
the same question.
`paneQuiet` and the Mac's pane check count an attached Mac as viewing only through `view.report`: its tick reports the origin panes it
shows while in use, repeated every `viewRefresh` and honored for `PresentationHub.viewLife`, since an attached Mac keeps
every row's stream and daemon open.
Delivery also waits on `PhonePush.away`, and hold admission uses the same check (`ControlServer.macsAway` on a Mac): the host's own `macInUse` on a Mac (`MacActivity` with the
`macIdleMinutes` setting, read on every check), and on both hosts
`PresentationHub.viewerInUse`, the `inUse` a desktop viewer's `view.report` carries whatever it shows (repeated while
true, sent false on the change, ignored from a phone). An alert held back that way is attempted again every `awayCheck`
while its episode runs, rebuilding the target. No question is held while a Mac is in use, whichever session it shows:
it stays in Claude's own terminal with no handback wait. The accepted cost is a question left in Claude when the user
walks away before answering; it never becomes a phone card. A blocked alert
lives `blockedLife` at APNs, a question's until its deadline. An `unregistered` answer clears that registration only
while the book still holds it (`clear(_:sent:)`). Triggers are agterm's own status and holds, never an agent's name.

`session wait` is not an exemption but a client-side composite, like `overlay open --block`: it
opens the socket only for existing reads (`events.read`, `window.list`, `tree`), so there is no
`session.wait` command and nothing new to read back. It cannot be a server command: the inline accept loop
would hold the very status writes it waits for. It anchors the cursor BEFORE reading the tree, so a status
set between the two is replayed. A restored completion is silent, so a wait including `completed` also matches
a status event whose `previous` is `completed`, and re-reads its window's tree after a batch holding that
window's `tree.changed`, once the batch's own events are handled. It resolves `--target` client-side with `ControlResolve.resolve`, the
server's own rule. `SocketClient` has no receive timeout and `runBlocking` waits indefinitely, so
`SessionWaitWatchdog` enforces `--timeout` from a timer that exits 124 even while a send is blocked; a
deadline check in the poll loop alone cannot.

`debug.appearance` is a private `Command` case, absent from the list above, read by `RestoreCommandUITests`.
It reads `lastAppliedIsDark`. Refuse it outside XCUITest; provide no CLI or skill entry.

## Organization commands

- `workspace.delete` deletes the last named workspace too, leaving the root, and never shows the GUI alert.
- `session.close.checked` requires full `target` and `args.window` UUIDs and `args.expectCompanions`
  (an empty array expects none). Its separate opcode makes old servers refuse it.
  `AppStore` checks the group's parent links on the main actor before closing it. Duplicate UUIDs of group members
  in that window and any pending companion close the operation would finalize cause a refusal. The command never forwards to
  another host or takes a catalog receipt. Read back removals through `tree` and `result.closed`.
  agterm-server serves it too, with its catalog id as the window. Both hosts set `CatalogVersions.checkedClose`, which
  the phone reads from a fresh snapshot before it offers Close Session.
- `session.close` keeps legacy one-target hard close. Repeated targets are atomic and deduplicated; one
  unique target remains the legacy hard path. Multi-target close follows `closeGraceUndoEnabled`, creates
  one grouped undo/reopen record, and returns actual `affected`; selecting any recent group member restores
  the group and selects that member.
  `undoable` opts a single target into the same grace,
  falling back to the hard close when the setting is off.
  Every ok reply to a request with `undoable: true` carries `result.undoable`,
  the only way to tell the two apart;
  an older server drops the field and hard-closes a single target.
  `ControlActions` keeps the two-argument forms,
  and the defaults of the `undoable:` overloads refuse an undoable request
  rather than quietly hard-closing it.
  Every undoable reply carries `result.undoID`, the pending-close record `session.undo` takes, except a forwarded
  `session.terminate` of an attached row: the origin's id stays in `WindowLibrary.attachedUndos` for ⌘Z in the
  window that asked, and adding it to the aggregate reply would be a new wire contract. Past the grace it
  answers `AppStore.closeNoLongerUndoable` and never reopens, which stays `recent.open`'s job.
  `recent.*` and `session.undo` go to a server window's server only when `--window` names it; the bare forms stay this
  Mac's, so a script never reaches a server it did not name.
- `session.move` accepts exactly one placement intent:
  - `--to up|down|top|bottom` reorders one session in its workspace.
  - workspace relocates and appends.
  - `--after`/`--before` resolves an anchor across the store, carrying destination workspace.
  Relative placement uses host-free `SidebarDrop.resolveRelative`; batches use tree-order remove-first
  `resolveSessions`. Reject batch `--to`. Count only actual moves. A one-member batch uses singular behavior.
- Sidebar batch Flag computes one uniform value: flag all unless all are already flagged. This is not
  equivalent to repeated toggle; scripts read state then loop on/off. Batch Clear Status needs no batch command,
  but it is not repeated `session.status idle`: that ends only its writer pane's activity, while Clear Status
  ends every pane's. Mark for Attention is `session.status
  completed` on the targets `tree` reports idle; it skips the rest, so it is not an unconditional write.
- `workspace.move --to up|down|top|bottom` reorders relative to the target. Drag remains the precise
  between-row surface. `active` resolves through `currentWorkspaceID` (reference.md Addressing owns the
  order), so repeated moves may target a different workspace; use an ID to keep one target.
- `workspace.go --to next|prev` steps the CURRENT workspace through the named `visibleWorkspaces`, wrapping, and
  routes through `selectWorkspace`, so it lands on the target's FIRST session and inherits the
  empty-workspace reveal. Relative like `session.go`, so it takes no target; `workspace.move` is the
  neighbouring verb that reorders instead. Returns the workspace id it landed on. Collapse state is NOT a
  term — a folded workspace is stepped into like any other, and issue #435 assumed otherwise. Errors with
  `no other workspace to navigate to` where there is nowhere to step: flagged mode, no visible workspace, or
  one already current (a sole focused workspace is still entered while it has a session and the selection is elsewhere
  or absent; `canStepWorkspaces` owns the rule). Read back through `tree` selection; the GUI twins are `previous_workspace`/`next_workspace`.
- `session.split` drives the addressed session, not active-only `AppActions.toggleSplit`. `--axis
  vertical|horizontal` selects left/right or top/bottom; omitting it preserves an existing split's axis
  and defaults a new split to left/right. Off hides and retains the shell; `session.split.close` and the
  split shell's own exit are what tear it down.
  `split` reports SHOWN, so a hidden split reads false;
  `hasSplit` reports the pane existing at all and is present exactly when `splitRatio`/`splitFocused`
  can be. Callers asking "does this session have a split" read `hasSplit`, and `agtermctl tree` tags the
  hidden case `(split hidden)`.
- `session.split.close` is the teardown verb, its own command rather than a fourth `ControlToggleMode`
  value, which is shared with `session.scratch`/`sidebar` and cannot express close (a hidden split is
  already `off`). Idempotent: a session with no right pane answers ok. The palette's Close Split is the
  GUI twin, a row gated on `hasSplit` without a key binding.
- `session.split.close.pane` (CLI `session split close --pane-id`) closes the pane a token names, its own command because an
  older app would drop the token and close its right pane. `AppStore.closePane` refuses unless the pane is one of two, so
  it never closes a session; a named primary is finalized first and `promoteSplit` moves the other pane up. Read back
  through `hasSplit` and `paneID`.
- `session.swap` exchanges the two terminals' physical positions and primary/split roles. Require
  `hasSplit`, not `isSplit`, so hidden splits work; briefly poll a missing surface slot, then return
  `session not realized`. Focus follows the terminal, while axis and ratio stay with the layout. Pane
  metadata, overlays, status ownership, creation identity and wait policy move with their terminal.
  This command is deliberately not idempotent: every successful call reverses the order, and two calls
  restore the prior model and snapshot. It remains valid under zoom and dashboard. Read the new primary
  through `cwd`/`title`/`foreground`/`restoreCommand`/`commandWait`, and the other side through
  `splitCwd`/`splitForeground`/`splitRestoreCommand`/`splitCommandWait`; split title remains unexposed.
- `session.restart` replaces one LIVE pane's shell in place: `killConfirmed` on its daemon, then
  `agtermApp.replacePane` with the command a `session.new --command` pane spawns, so the pane identity, the
  daemon name and the `AGTERM_*` environment stay. The old surface's exit is claimed right after the kill,
  before the first suspension, or the dead client would close the pane during the wait that follows.
  The kill hangs up the old foreground program (next bullet); a restart then waits a second and SIGKILLs
  what is left of that job through `ZmxClient.forceEnd`, since it replaces the program. The new shell
  starts only after that, so it cannot meet a port or lock the old program still holds. Background and
  disowned jobs of the old shell are not ended. A restart that stops AFTER its kill, because the old
  program outlived SIGKILL or the surface could not be rebuilt, runs `handlePaneExit` on the old view and
  says the pane was closed: its exit is claimed by then, so nothing else would ever close a pane left
  without a shell. A session soft-closed during the restart has ITS pending close made final for the
  same reason, since undo would restore that dead pane; `finalizePendingClose(ofSession:)` leaves batch
  mates and every other record undoable. Three refusals come BEFORE the kill: a session no longer in an
  open store (by identity, since a Recent Closed reopen is a new object under the same ids and daemon name), a
  process table that cannot be read (the old program could not be tracked), and a realized old pane whose zmx client
  reported no lead role within `restartWaits.attach`. A sleeping display is not one: `spawnFirst` creates the
  surface for a view outside any window, which libghostty did with the display asleep for 60 seconds (measured),
  unlike the deck's creation in #416. A new view that still fails to create its surface is destroyed and the pane
  closed, so nothing stays armed to run the line at a later wake.
  The attach refusal exists because a pane's launcher attaches with a bare `zmx attach`, which creates the daemon
  when none exists: a kill before that attach lets it recreate a bare one, which the restart's own client then
  joins without running the line. The leader and the role are read in the same pass, with no suspension before the
  kill, since a view can mount during the wait; a terminal started against a daemon predating lead reports (0.32)
  cannot report, so it is refused until Reset Live Sessions recreates the daemon. An unrealized old pane is retired
  right after the kill, so a layout or spawn grant during the waits cannot start it. An unreadable process
  table counts as "still running" for the wait, never as the program's end.
  `replacePane(spawnFirst:)` gives the new view the old one's frame and creates its surface BEFORE the old
  surface is freed. libghostty routes a queued child-exit by surface address, so a surface created after
  the free can land on that address and take the old child's exit, which closed the pane (measured: the
  event carried the old shell's run time). The same call spawns a pane the deck does not lay out, since
  libghostty creates a surface for a view outside any window. The reply waits up to 10 s for a new
  leader pid read per daemon from the kernel (the leader-scan bullet below, #1055). Past that it answers unverified, and a follow keeps the pane's restart hold and
  publishes the respawn once the shell shows up, within 60 s of the launch. Holds are counted, one per restart, so a
  refused retry releases only its own. A later restart's confirmed kill, the pane closing, a parent respawn
  (`primaryRespawns`) or, on the server, a recorded exit ends the follow without publishing; a confirmed pane is
  listed running ahead of the inventory (`OriginConfirmations`). A held new pane is confirmed only after `exec`:
  `CommandRestore.isHeldCreation` reads the parked creator's argv, which also makes `paneForeground` nil inside the
  hold. agterm-server announces the respawn as soon as the new daemon is attachable, before `exec`, since a viewer's
  attach is what releases it; the Mac publishes after confirmation. A confirmed reply carries `result.restart` (`paneID`, `oldPid`, `newPid`); they are shell pids, the program
  reads back as `foreground`. With no `command` the host replays the pane's foreground program: the
  argv `tree` reports, read through `ForegroundProcess.observed` from a fresh leader scan, filtered by
  host-free `RestartReplay.resolve` and launched through `attachCommand(replaying:)`. It starts in that
  process's own working directory, never `session.cwd`: the shell-reported cwd can be stale before the
  first prompt. A process that IS the daemon leader and a shell is refused, to prevent replaying the
  hosting wrapper. Everything is decided
  BEFORE the kill, because `attachCommand` answers a rejected argv with a plain shell. The source is never
  `initialCommand` or a restore pin: after `restart --command B` the creation line still says A. The
  receipt's `replayedArgv` is the read-back, present only on a replay; a blank `command` is an error so an
  unset shell variable cannot turn into one. Addressing is `--pane-id` or `--pane left|right`, one required; an unresolved
  token is refused even beside `--pane`, unlike `session.restore`. Non-live and scratch panes are refused; a server
  window's row goes to its server as `RemoteOperation.restart`, and a row attached from another host to its origin
  (Remote sessions), which then publishes the respawn as `ownerRespawned` does, through `publishRespawn`. A confirmed receipt (`result.restart`) for a pane the window lays out ends with `leadRestartedPane`'s claiming
  attach on both routes: the old attachment can still report leader, so its role proves nothing about the new shell. It clears the pane's status, ask, HUD, pane overlay and captured command through `AppStore.clearPaneOwnedState`
  and leaves `initialCommand` and restore pins alone. Control-native, with no menu item. It leaves the
  accept thread like `zmx.tree`, because the shell it starts calls this socket while the reply is pending.
- Every daemon kill in `ZmxClient` hangs up the shell's FOREGROUND JOB, and nothing else. `zmx kill`
  signals the shell's own process group; a pane's creation command (`session.new --command`, a restart line)
  runs in a group of its own and was measured surviving `session.close` and `zmx.kill` as an orphan, while
  a program typed at the prompt died. Before a kill `hangups` reads the terminal's foreground group
  from the process table, and a kill zmx CONFIRMED sends that group SIGHUP at once, with no timer, so it
  also lands during app termination and before panes mount. A stale-socket or failed kill sends nothing.
  This is what a closed terminal does: `nohup`, `disown`ed and other background jobs are never signalled,
  and a foreground program that ignores hangups survives a close. Do not widen it to the shell's process
  tree. `ProcessSweeper` is nil by default because a test's fake leaders name real pids.
  A stopped job that catches SIGHUP keeps it pending until continued, so `ProcessResume` waits, off the main
  thread and bounded, for the captured shell (pid and start time) to exit, then sends SIGCONT to the job
  members still stopped. A quit can end the process before that pass runs. agterm-server's close, prune,
  `zmx.kill` and restart do the same.
- Runtime leader reads never run `zmx list`, which probes daemons one at a time, so a few stalled ones time out
  every pane's answer. The tree, companion duplicate, restart's old and new shell, and the foreground job of a pane
  or session kill read `ZmxClient.sessionLeaderPIDs` on the Mac (each daemon socket's peer pid,
  `ZmxDaemonForeground.leaders`) and `ServerPanes.daemonShells` on agterm-server (one `/proc` pass,
  `ProcDaemon.leaders`, since a Linux socket's peer pid names the process that called `listen`), where `zmx.kill`'s
  leader comes from it too. `zmx.list`, `zmx.tree`, prune, the reset and launch reap, the Mac's `zmx.kill` inventory
  and the server's observer keep the listing, since they need client counts, unclaimed daemons and unreadable rows;
  the reap, reset and server prune also hang up the foreground jobs of the leader pids that listing read.
- `session.scratch` is a third login shell with on/off/toggle; in Live sessions mode it is the daemon
  `Session.ScratchDaemon` names, saved and restored hidden, claimed, reaped and reset like a pane's, and
  ended by its shell's exit or `--command`; a requested-Live fallback keeps it for the next Live launch. It spawns lazily, survives
  hiding, recreates after exit, and renders as a full translucent cover below overlay. It has no session
  link but a weak watermark one; its PWD reaches only `Session.scratchCwd`, never the row's cwd or title.
  A local scratch seeds that field with its start directory, so `AGT_SESSION_PWD` and
  `AGT_SESSION_HOST` agree.
  GUI surfaces are Command-J, titlebar, View, and palette.
  Showing never selects; `--follow` does, as on `overlay.open`. An unselected session's scratch still
  spawns, the deck mounting every session, and takes no focus: `deckActive` gates the grab.
  `ControlActions` keeps the four-argument requirement and defaults the `follow:` overload to it.
- `session.focus primary|split|left|right|top|bottom|other` requires an existing split and works shown or
  hidden. The pane is positional; read `splitFocused`. Over a session panel it and `session.resize` act on the panel (see its bullet).
- `session.resize` accepts exactly one absolute ratio or one relative
  `--grow-left|right|primary|split|top|bottom` delta, defaulting an unset ratio to 0.5. Require a split,
  clamp through store limits, persist, then post the object-scoped live-divider notification. Hidden split
  stores for next show. Return clamped ratio as `%.3f`; read `splitRatio`.
  The fraction is of the pane area BELOW the titlebar band, not the full split height, so an even ratio
  renders even in every toolbar mode. Only a drag captures the live divider; `session.resize`, the
  double-click reset and the first-layout seed set the value directly. A shown split therefore always
  reports a ratio, so absence means no split or one never shown, never "at the default".
- `session.go --to next|prev|next-visible|prev-visible|first|last|next-attention|prev-attention|back|forward|N` operates on current selection in
  the placement store, wraps within filtered scope, and returns selected ID. It has no target.
  `back`/`forward` step the window's `navigationHistory` instead, never wrap, and answer `AppStore.navigationError`'s
  no-target text at either end; [[menu-actions]] owns what records.
  `N` is a 1-based place in `navigableSessions`, so a collapsed workspace's sessions count; past the end
  is `AppStore.navigationError`, never a wrap. The
  attention steps include `active` while the window's `attentionIncludesActive` tree field is true.
  They never cross windows; `attentionNavigationAcrossWindows` in the tree describes GUI navigation only.
- `session.snooze` takes `until` (finite, future epoch seconds) and/or `wake`; `wake` alone is refused on a session
  without a snooze of its own, so an expired snooze is never recreated. `session.unsnooze` on a companion its snoozed parent
  hides clears the parent too. Both act per window: a remote-window row is saved in `RemoteWindowViewState.SessionView`,
  an attached row in its snapshot, and neither reaches the server or origin, which keeps alerting. agterm-server serves
  both for its own sessions, which is how the phone snoozes a server's session. The catalog's `CatalogSessionFields.snooze`
  (`SnoozeWire`) is present on every session, since `showing` travels without a snooze of the session's own; the
  phone tells a host predating snooze by its refusal of `session.snooze`.
  Read back the node's `snoozedUntil`, `snoozeEffectiveUntil`, `snoozeWake`, `snoozeShowing`; [[sidebar]] owns
  which callers wake a snoozed session.
- `notify` requires body, defaults title and session, skips OSC focus suppression, increments unseen, and
  posts under the session's control slot (see [[notifications]]). When banners are disabled, return `ControlNotify.bannersOffNote` (#286); delivered
  requests omit text. Read through `unseen`.

## Session creation and duplication

- `session.new` chooses one mutually exclusive destination:
  - workspace ID/prefix/active;
  - exact-trimmed workspace name, optionally create-or-reuse;
  - `--after`/`--before` anchor, which supplies workspace and insertion index.
  Reject both anchors, placement plus workspace, name plus ID, create without name, and missing name without
  create. Insert indices are clamped.
- Outside Live sessions `--command` becomes raw libghostty `config.command`, which on macOS runs under
  `login` as `/bin/bash --noprofile --norc -c "exec -l <command>"` (`Exec.zig` at `GHOSTTY_REV`). Quotes,
  expansion, redirection, pipes, and globs work; wrap a command list in `sh -c` or `zsh -lc`. GUI launch PATH lacks
  `/opt/homebrew/bin`; missing binaries exit 127, so use absolute paths or a login shell.
- `initialCommand` persists and reruns only when restored-command support is enabled; fresh sessions always
  run it. Captured foreground takes precedence. Promoting a split survivor clears the exited pane's initial
  command.
- `--no-select` neither changes selection/recency/focus nor reveals a newly created workspace into an
  applied focus set. Foreground creates add their new workspace to the set instead of disabling filtering.
  Do not overload the opposite-polarity `ControlArgs.select`.
- `session.duplicate` atomically creates a plain login shell after the source in the same workspace from
  `focusedCwd`. Copy no name, command, pane, status, flag, font, or background state. The new tree node is
  the read-back. Source `tree.cwd` remains primary, so it can differ from the focused cwd copied.

## Companions

- Creation is its own wire command, `session.companion.new`, never a flag on `session.new`: an app predating
  companions drops an unknown `ControlArgs` key and would run the plain command, while an unknown command
  fails to decode and mutates nothing. The CLI maps exactly that decode error, the `invalid request:` text
  naming the command, to `the running app is too old for companions`; every other error passes through.
- The target is the parent, a companion meaning its parent. The dispatcher refuses workspace and placement
  fields rather than dropping them, and reuses `creationTint`. The reply carries `result.parent`.
  A remote parent's companion is created by its origin: `ControlServer.createRemoteCompanion` runs the origin's
  `agtermctl` through `RemoteSession.controlCommand`, whose outer quoting every login shell reads alike, polls the
  origin's `zmx tree` until the new id is attachable, then attaches it under the row through `attach(_:placement:)`.
  Meanwhile every follower on that host and zmx endpoint waits (`holdCompanionFollow`), a first list still baselined,
  since the parent can join another group; a failure marks the child handled under every followed row there.
  Creation is never retried or done locally; a created but unattached companion is named in the error. The three
  creation commands are in `waitsOnNetwork`, local ones included; `session.companion.convert` is local only and is not.
- A remote parent's page companion is the origin's page. `session.companion.page.attach` hands out one view through
  the host's `PageAttachmentBook` (`ControlServer.pageAttachments`, `ServerStreams.pageAttachments` on agterm-server):
  a per-claim token, claimed through `claimPageServe` into a `PageServeStream` in companion mode, kept by claim.
  A claim, an expired token, an unanswered reply or EOF ends only that view,
  never `endRemotePage`; `HtmlOverlayReleases.onServedRelease` at the page's final release ends every view, so a
  soft-closed page keeps serving through undo. URL pages get the same channel for lifetime only (no bridge), and a
  loopback URL is refused at both ends. A markdown page row's offer and channel carry its link grant; a viewer before
  v0.41 cannot decode a markdown source and fails that attach, accepted rather than negotiated. `zmx tree` lists a page companion with no panes when its parent is listed; the
  Attach Remote picker hides those rows, and `zmx attach` places one only under the single row bound to its parent.
  A top-level page is a group root: listed with no panes and its `companions`, offered by the picker, and attached by
  `zmx attach` or `zmx.attach.group` as a top-level replica row (`addReplicaPageRoot`) in the destination workspace,
  rechecked (or created for `--create-workspace`) after the ssh wait. Its binding carries the origin's host, endpoint and name with an empty
  daemon map; `attachedParentRows` matches a later companion on its session id and endpoint.
  A terminal companion attached alone joins that row the same way (`attachedParentRows`), in the row's own workspace,
  and stands alone when no row or several match.
  The viewer row binds the origin page session, so New Companion on a page companion's row makes a sibling there
  and on a page root's row a companion under that root. `HtmlReplicaLink`
  keeps the page's own reload and navigation on the viewer's copy; every other bridge request goes to the origin.
  A channel ending while the viewer row is soft-closed finalizes that row, and a page root's parked companions with it
  (`finalizePendingClose(ofSession:)`), so Undo never restores a view of a page that ended.
- A Live parent respawned on its origin carries its viewers across. `handlePaneExit` reads the daemon's cached leader
  before `closePrimaryPane` respawns, `ControlServer.ownerRespawned` waits for a different live leader under the same
  name, then counts the respawn in `respawnGenerations` and publishes `pane.respawn`; the snapshot carries every count
  with `originEpoch`, absent from an older origin. `RemoteRespawnBook` joins counts and held exits per LOCAL pane: a
  snapshot seeds a baseline only once, a held exit reattaches through `PaneLead.reconnect` once the count passed it.
  Every remote attach, a network reconnect or takeover included, starts an attempt in `replacePane` pinned to the latest
  count, and only its role report moves the baseline, to that count. Three attaches ending before a report leave the exit
  prompt; the remote tick prunes entries no open or soft-closed row owns. Never prune on the row-hidden callback: a
  soft close emits it before registering its pending record, and the prune would drop state Undo restores.
- `session.collapse`/`.expand` persist through `AppActions.setSessionExpanded`, then post
  `.agtermSetSessionExpanded` (see [[sidebar]]). Read back `parent` and `collapsed` on session nodes.
- `session.close` answers `result.closed` with every id it closed, from the group computed before the close,
  deduplicated; a parent close also sets `affected`. A single-target close also answers `recentID`, the Recent Closed
  entry it wrote (the soft close's too, written at close time), which `recent.open` takes; a batch and a row Recent
  Closed does not keep answer none. A companion leaving its group through
  `session.move` is `ControlServer.companionMoveError`, which points to `--parent`; an ordinary no-op move stays ok.
- `recent.open` names `parent session is not open or in Recent Closed` only when
  `WindowLibrary.recentClosedItemLacksParent` says so; other restore failures keep their own error.
- A page companion is created by its own wire command, `session.companion.page`, for the same older-app
  reason as `session.companion.new`; it never touches the parent's own overlay slot.
- `session.page` creates a top-level page session, its own wire command for the same reason, with the CLI
  too-old text `the running app is too old for page sessions`. `AppStore.addPageSession` places it after the
  anchor's whole group with the anchor's local focused cwd (`--cwd` stays the file grant) and shares `addPage`,
  open and refusal included, with `addPageCompanion`. An anchor attached from another Mac only places it; on a
  remote window's row, `session.page` and `session.companion.page` are created by its server
  (`RemoteOperation.newPage`, forwarded with an operation id). The reply is `id` and `pageID`; the read-back is
  `content: "page"` with no `parent`. `ControlServer.forwardedPages` keeps each forwarded page's host for the app's
  lifetime, so `overlay.result --page` reads the server's outcome after the window is gone, and an overlay close of a
  server page row is forwarded as `session.close`. A server page row has a presentation stream as a terminal row does,
  opened by `catalogRowAdded` and by `attachRemotePage` for a headless origin, so its GUI asks and picks reach the Mac;
  `openPresentation` admits it with no daemon, and `Session.openAsk` takes only a GUI ask on a page session. A page
  root attached from another Mac opens only a membership observer (`RemotePresentationClient(observer:)`, Remote
  sessions): that Mac shows the page's asks in its own window.
- `session.companion.duplicate` is its own wire command for the same older-app reason.
  `ControlServer.duplicateCompanion` plans every pane through `ForegroundProcess.replayObservation` and host-free
  `DuplicateReplay` from one fresh leader scan before creating anything; `AppStore.duplicateAsCompanion` then
  stores each program as `initialCommand`/`splitInitialCommand`, so it runs as a `--command` pane does, ungated by
  restore mode. It allocates the split's pane id first, rewrites the source's session id, pane ids and their zmx
  daemon names in both commands to the copy's, and only then opens the split: an argv carrying its own pane identity, as a codex started with
  `shell_environment_policy.set.AGTERM_SESSION_ID` does, otherwise addresses the source. Outside Live the command runs on the GUI PATH, so a program not started by absolute path is copied by
  the path it was started from: the first entry of its own PATH (read from the same `KERN_PROCARGS2` blob as its
  argv) resolving to the `proc_pidpath` image, else its first executable entry (a version manager's shim re-execs
  under the bare name), or its directory, launched unresolved, since the image alone turns `vimdiff` into plain vim.
  macOS withholds a platform binary's environment, so with no PATH read the system directories are searched and
  the image is the fallback. A bare name whose image is gone, as after an upgrade removed it, starts its own PATH's
  first executable entry, and with no PATH read it is refused. Otherwise nothing executable refuses the pane; the restart checks see the path and image. An argument with a backslash is refused: libghostty's bash and fish's Live
  `eval` read it differently. Only a `foregroundShell` becomes a plain shell; a daemon-leader shell program is refused.
- `session.companion.convert` is its own wire command for the same older-app reason, with a CLI too-old text of its
  own. `AppStore.convertToCompanion` is the one seam the GUI and control share: a fresh `addSession` at the target's
  slot, then the target and its companions re-pointed at it, keeping every `Session` object. `ConvertRefusal.message`
  is the refusal text both surfaces show. A row attached from another host is converted by its origin, which creates
  the parent there, and the viewer attaches that parent at the row's slot and moves the row under it (`AppStore.nest`);
  a server window's row is converted by its server (`RemoteOperation.convertCompanion`), as Duplicate as Companion is.
- `session.companion.move` is its own wire command for the same older-app reason
  (CLI `session move --parent P [--index N]`, too-old text `the running app is too old for companion moves`). `AppStore.moveCompanion` is the seam
  the sidebar drop, Move Under and control share; `canMoveCompanion` and `CompanionMoveRefusal` own the refusals, and
  `index` is the slot among the new parent's companions counted without the mover, clamped, nil appending. A top-level
  mover brings its contiguous group, as Convert to Companion does. Each side moves the group it holds: the owner its own
  members, the initiating viewer the rows it shows under the mover, so groupings already diverged stay diverged.
  A server window's row is moved by its server (`RemoteOperation.moveCompanion`), the GUI slot mapped past this Mac's
  detached rows by `companionIndex` while a control `index` passes through in the server's terms; a server refusing `--parent` or the command is a final too-old answer for this
  operation only. A row attached from another host is checked here, moved on its origin appended, then placed here
  at the slot (`AttachedFollowUp.moveUnder`); a move under its own parent stays a local reorder. Another Mac attached
  to that origin attaches the moved row under the new parent's row only when it shows it nowhere yet; a row it
  already shows keeps its old grouping until it reattaches, the stream carrying membership, never grouping.
  Read back `parent` and the session order.
- `session.companion.promote` is its own wire command for the same reason (CLI `session move --top-level [WORKSPACE |
  --after X | --before X]`, too-old text `the running app is too old for companion promotion`); a plain `session.move` on a
  companion keeps `companionMoveError`. `AppStore.promoteCompanion` is the seam (`CompanionPromotion`, the former parent an
  allowed anchor). A server window's row goes to its server: a sidebar gap becomes a before/after anchor among the shown rows
  and an append stays a workspace (`promotionPlacement`), so rows this Mac detached stay ahead of it. A row attached from
  another host goes to its origin only when its parent shares that origin (`companionPromoteRoute`), then is placed here
  (`promoteHere`); an origin answering `not a companion` already has it top-level, and the row is still placed. Every
  promotion of a remote row reaches `remoteRowPromoted` through `onRemoteRowPromoted`: a Mac page root gets its membership
  observer, and a terminal row baselines the list its stream already sent, which a nested row never does. A confirmed
  origin promotion seeds an empty baseline first, since a reconnect clears that list. Read back `parent` and order.
- `PageSessionRefusal` is the one pre-dispatch guard, run by `ControlServer.pageCompanionRefusal`, a remote window's
  route and agterm-server's `pageRowRefusal`, covering the socket and a page's bridge.
  It judges `surface.zoom`/`surface.cursor` only for an explicit target, since their `active` means the
  window's zoom target, and never refuses a zoom hide, which stays idempotent.
- `AppStore.htmlPagePlace` says where a page UUID sits: a page row's `base`, a `sessionCover` or a `pane`.
  Ask it, not `pane == nil`, whether closing the page closes a row, and ask again after any wait.
  The store refuses a cover or split on a page row even before its page arrives.
- A page row has no terminal: route by `Session.terminalIdentity`, nil there. `paneIdentity` stays non-optional for
  agterm-linux and answers a page row with an identity nothing resolves.
- `AppStore.closeOverlay` on a page session closes the session before slot teardown; the strip X and ⌘W go
  through `AppActions.closeSession`, so they keep the close confirmation and the grace-period undo.
- A local page row is saved with a `PageSnapshot` (file, URL or markdown file, its options) once its page is placed, so the
  save inside `addSession` leaves it out and `addPageCompanion` saves after the open; a replica row never is.
  It writes no pane identity, and `persistedClaims` and `PaneIdentityInventory.upgrade` skip it as
  `locallyManagedPaneIdentities` does. `openRestoredPages` reopens it after its group is placed, in every
  restart mode and on a Recent Closed reopen, with no source check: a failed load is the row's failed state.
  A markdown row's link grant is not saved but computed again from its path, as a fresh open of it would.
- A saved `page` key that does not decode, in any shape, restores as `HtmlSource.unreadable`: a page row in the
  failed state with no pane identity, saved back as `{"unreadable": reason}`, never shared with another Mac.
  An absent or null page value restores a terminal.

## Surface input, output, and search

- `session.type --pane` accepts `primary|left|top`, `split|right|bottom`, or `scratch`; omission defaults
  to primary for compatibility, not focused/on-screen. Read-back and the stable invalid-value error use
  canonical `left|right|scratch` names. The spelling is parsed ONCE, in the dispatcher, and the host takes
  a `StatusPane`: `session.type`, `session.text` and `font.*` go through `parseSurfacePane`, so the aliases
  resolve for a raw socket client too, and they keep their own `invalid pane: <value>` rejection while
  `session.status`/`.restore` keep the pinned one. Never match a pane spelling in the app target.
  Hidden live scratch is addressable; missing panes error. Main alone bounded-polls (12 × 30ms) a newly
  unrealized session, with or without `select`, so `session.new --no-select` plus an immediate type does
  not race the mount+layout gap (#349). The probe precedes every sleep, so a realized session pays nothing
  and `select` moves selection only when the surface was not ready. `right`/`scratch` still fail fast.
- A restored pane still waiting on its launch spawn permit (a replaying launch paces spawns) is expedited
  by every command that must act on a live surface: `session.type` (left before its poll, right before
  the inject), `session.search`, `session.paste`, `session.selectall` and `font.inc/dec/reset`. Reads never
  do: `session.text`, `session.copy` and `surface.cursor` answer `session not realized` or
  `surface not realized` and leave the pane queued. No command sets that state, so there is no read-back
  beyond `realized` and the tree's `(not realized)` tag, and both describe the MAIN pane only: a queued
  right pane shows nothing, so an empty tree is no proof the queue drained. The pacer's `onDrain` debug
  log is the drain signal.
- `injectText` resolves only `surface`/`splitSurface`/`scratchSurface`, so like `session.text` every `--pane`
  addresses the pane UNDER a covering overlay: the keystrokes run in the hidden shell, unseen until it closes,
  while the call answers ok. This is the intended behavior, not a gap — the panes are the session's durable
  input surfaces and stay drivable whatever is drawn over them, so a cover never has to be torn down to keep
  automation running. Reads are the asymmetric half by design: `overlay.copy`/`overlay.text` exist because an
  overlay's output is otherwise unobservable, while its program is the caller's own and needs no second way in.
  Do not add a write twin, and do not make a covered `session.type` fail — a caller would lose the pane it
  still legitimately addresses.
  A remote pane whose attach stopped or still waits for its daemon is different: nothing is left to read the input, so `session.type`, pastes and
  drops are refused (`disconnectedRefusal`), ahead of the lead cover's refusal, which taking the lead would not clear.
- `insert` is not that twin: it never reaches a pty. It types into the editor the user is looking at, a page's
  focused field, a review's open note or an ask's, named by page or ask id with a concrete `--window`, and only while that window is key,
  the named page or ask is on top and its own editor holds first responder; anything else is refused with nothing
  typed. It goes through `insertText:`, so the page sees ordinary input events and no text enters script source.
  A refusal sent after `insertText:` when delivery could not be confirmed answers `result.insert = "unconfirmed"`,
  and the CLI exits 2 for it and for a failure once the whole request body is written (the server dispatches a
  complete body that ends at EOF without its newline), 1 for any refusal before. It runs on the Mac that draws the page or ask, so `remoteRoute` leaves it
  local and agterm-server refuses it as a window command. A one-shot edit, so it adds no tree field and the reply is
  the read-back; what the field does with its value still reads back where it lands, as a text page's Find query
  does in `htmlOverlays[].text.search.query`.
- `insert.submit` (CLI `insert --submit`) is `insert` into a page and then a Return key press in the same field.
  In a review's note, reply or answer it is ⌘↵, which saves that one text; Return there only adds a line.
  An editor takes ⌘↵ only as a key equivalent, so the press offers it to the window that way first, as `NSApplication` does.
  It is a command of its own because an older app drops an unknown field and would type without submitting.
  It takes a page only, never an ask: Return in a one-line ask answers it with its highlighted button.
  The Return goes out only after the text is confirmed and the window, page and focus checks passed once more.
  When those fail, the reply is `ok: false` with `result.insert = "unsubmitted"` and the CLI exits 3, so a caller never
  sends the text again; an unconfirmed text stays `unconfirmed` and gets no Return.
  The events go through the window, in the same turn as the focus check: a key handed to the editor itself skips
  SwiftUI's `onKeyPress`, with which a native text page's file filter picks a file.
  WebKit sends a key no element took back through `NSApp`, and [[keymap]] says what becomes of it;
  a Return in a focused page field never came back (macOS 27.3).
  Ok means Return was pressed and says nothing of the page's reaction: the page may close or navigate on it, so a
  read-back would report a submitted text as failed.
- `session.type` ok means the keystrokes were queued to the pty, not that the shell read or ran them (#350).
  Nothing is lost in between: libghostty's write mailbox blocks instead of dropping, messages queued before
  the io thread starts are drained once the subprocess is up, and no code path flushes pending tty input.
  A NUL never reaches that path: `ghostty_input_key_s.text` is NUL-terminated and libghostty slices at the
  first zero, so `session.type`/`quick.type` reject text carrying one with `text must not contain a NUL
  byte` rather than typing the run up to it, sending its Return, and answering ok (#455).
  A caller needing execution polls `session.text`, which is what the e2e marker idiom does.
  `ghostty_surface_key`'s bool reports consumption, not delivery, so checking it would add no readiness.
- `inject` emits Ghostty key events and Return keycode 36 for newline/CR/CRLF. Never replace it with
  `ghostty_surface_text`, whose bracketed paste suppresses Return and can expose `\e[200~`/`\e[201~`
  markers under rapid use.
- The final Return of a payload that ends in a line ending and has text before it is held back
  `KeystrokeSegments.submitGap` (10 ms), on both routes: `inject`, which `session.type` and
  `quick.type` share, blocks the main thread for it, and
  `coveredType` sends the text and the Return as two acknowledged `zmx type` calls (#679).
  Claude Code reads a Return arriving in the same burst as a long text run as pasted content and does
  not submit.
  The gap is blocking, never scheduled: a deferred Return can be overtaken by another injection or a keystroke.
  It is one fixed gap per call, so do not scale it by length or add one per line.
  A receiver classifying one long line or a multi-line payload as a paste is the caller's to work around
  by sending shorter pieces; pacing inside agterm would block the main thread per piece on both routes.
  Limits: Returns inside a multi-line payload stay back to back and still read as paste in such a program;
  a writer on another Mac can land between the two daemon calls;
  a failed second daemon call answers an error with the text already typed and is never retried,
  since the daemon queues before it answers and a timeout does not prove the Return was dropped.
- `session.copy` returns the addressed main selection without touching clipboard; empty is `no selection`,
  and an unrealized pane is `session not realized` — `readSelection` cannot tell the two apart, and copy is
  select-all's read-back, so both name that state the same way. It stays on the PANE while an overlay covers
  it, so a selection made inside one is `session.overlay.copy`'s, not this command's.
  `session.paste` and `.selectall` run Ghostty bindings through one arm. `session.paste` takes `--pane`
  so its `session.text` read-back can name the same pane; the dispatcher parses it into `StatusPane`
  (`session.status`'s `parsePane`, so the role and position aliases resolve and a raw client gets the same
  pinned rejection) and the arm takes the parsed value, never a spelling. `.selectall` stays on main, its
  `session.copy` read-back having no pane either. Omitted, and for select-all always, the pane is
  `Session.addressableSurface`, never focus-aware `activeSurface`, so select-all and copy share one pane.
  It is `surface` alone, as is an explicit left pane, by `--pane` or `--pane-id`, and `font.*`'s, so main-pane input
  never reaches the split terminal; a promoted split survivor is already `surface`. Read paste through text and
  select-all through copy.
- `session.paste.text` (CLI `session paste --stdin`) is its own wire command, never a `text` field on
  `session.paste`: an older app already decodes `args.text` and would ignore it, pasting the clipboard instead.
  It goes through `bindingSurface` plus `--pane-id` (`Session.paneAddress`), then `insertPasted`, which is
  `ghostty_surface_text`: bracketed when the program set mode 2004, no paste-protection prompt, and selected control
  bytes, including ESC, BS, DEL, Ctrl-C, Ctrl-Z, Ctrl-U and Ctrl-W, replaced with spaces by libghostty's paste encoder, so
  the text cannot close the bracket; other C0 bytes and tab pass through, and LF becomes CR without mode 2004.
  `insertPasted` returns nothing, so the arm checks `isRealized` after the expedite. Not in `waitsOnNetwork`:
  it copies nothing. agterm-server refuses it (`ServerCommandPolicy`) by approved exception: only the daemon's
  terminal knows mode 2004, so parity needs a zmx patch. Read back through `session.text --pane-id`.
- Keep standard SwiftUI Edit routing. `GhosttySurfaceView` implements Copy/Paste/Select All and validation;
  focused text fields retain their behavior, terminal Cut stays absent. Do not replace the combined
  pasteboard command group. Remove the separate Undo/Redo group because Command-Z belongs to Reopen Closed
  Item; assert menu-item absence.
- Paste validation (`hasPasteOffer`) must call the same URL/string branches as paste, plus the PNG/TIFF probe
  the offer reads. Type-only probes disagree for Finder URLs and declared-without-data pasteboards. Short-circuit on the first usable URL and share `urlText`;
  validation must not materialize thousands of files. This has manual named-pasteboard coverage because
  sandboxed XCUITest exposed no app-side types during an 8-second Finder-URL poll. Poll general pasteboard
  after external writes.
- Fixed Edit shortcuts use AppKit-produced characters. Retain Ghostty
  `super+key_c/v/a` keycode fallbacks for non-Latin layouts and disabled menu items; there is no AppKit
  Latin fallback. `keyDown` takes ⌘V for the paste seam first ([[libghostty]]). Paste requests are not
  OSC 52 reads and must not prompt.
- `session.text` defaults to `onScreenSurface`: covering scratch, then focused pane. Explicit left/right/
  scratch addresses that pane, including hidden scratch. Default reads viewport; `--all` includes
  scrollback; `--lines N` returns last content lines after trimming blank grid rows. All and lines are
  exclusive; N must be positive and dispatcher-validated. Blank returns empty success; API failure errors.
  An UNREALIZED pane answers `session not realized`, not `failed to read surface buffer`, whether its slot
  is empty or holds a view whose libghostty surface never came up — one state to a caller, and the reading
  never happened. `failed to read surface buffer` is left to a real read failure on a realized surface.
  `quick.text` keeps its own vocabulary and still reports that string for an unrealized quick surface.
  Output is plain text because pinned Ghostty exposes no styled-cell read.
  `--pane-id` accepts a stable surface token and resolves it against live slots before `--pane`.
  This is the read path for a long-running watcher whose baked `AGTERM_PANE` spawn role may be stale
  after promotion or swap.
  `onScreenSurface` is pane-vs-scratch only, so every `--pane` and the default alike read the surface
  UNDER an overlay; the covering program is `session.overlay.text`.
- `session.search` selects and realizes the target, then searches its focused surface. Text opens/updates;
  to next/prev navigates; close ends; no arguments opens empty UI. Poll async SEARCH_TOTAL and return count
  plus `searchDisplayText`. Search fields are ephemeral and shared with the GUI.
- `quick.type`/`quick.text` mirror session input/read for the frontmost single quick surface, with no
  window/target/pane. Poll up to 12 times at 30ms after quick show; distinguish not open, not realized,
  read failure, and no open window. Hidden previously shown quick remains addressable (#170).
  Text is type's read-back.

## Overlay, zoom, dashboard, pick, and ask

- Overlay open runs one shell-wrapped program in a nonpersisted per-session surface. Size nil is full;
  1...100 is floating; values outside that range are refused. Optional color uses shared validated
  `#rrggbb` surface config and window opacity.
  Background target runs without selection; `--follow` selects. `--wait` retains Ghostty's exit prompt.
- `--pane left|right` on open/close/result scopes the overlay to ONE split pane, leaving the sibling live.
  Slots are independent and always full-pane: reject `--pane` with `--size-percent` and on `overlay.resize`.
  Refuse a pane the deck does not lay out (`pane not visible`) and an occupied slot
  (`pane overlay already open`). Omitting `--pane` keeps the session-wide overlay byte-for-byte.
  Promotion moves the right pane's overlay into the left slot without rebuilding its surface, so that
  surface's callbacks resolve their pane through `Session.paneOverlayRole(of:)`, never a captured one.
  Read back `paneOverlays`, ordered left, right, scratch.
- `--pane scratch` is the third pane slot, on `PaneSplit`'s scratch `Pane`, which a swap or promotion leaves alone.
  Hiding the scratch unmounts both and keeps the overlay's surface; `releaseScratchPane` ends the overlay, its viewer
  reservation and the pane together when the scratch closes, while a reattach in place keeps them.
  An omitted `--cwd` is the scratch's directory; `--pane right` still starts in the left pane's.
  `topmostOverlayPane` answers which pane overlay is in front; `focusedOverlayPane` stays split-only.
  HUD, ask, review and `--error-pane` refuse scratch through `OverlayPane(splitControlName:)`.
  Remote routing goes by the Live scratch's identity and only to a viewer with the `overlay.scratch` kind, since an
  older one knows the scratch and no slot over it; the phone lacks the kind. A non-Live or hidden scratch takes the local route.
- A pane overlay opened while the session slot holds a program or page (`PaneOverlay.holdsSessionCover`)
  draws above it: `Session.sessionSlotShown` is false while such a holder is shown on a laid-out pane, and the
  visible predicates, the deck panel and the local read-back follow it. It is derived, never written into
  `overlayHidden`, which stays the user's: a mutated bit was wiped by every hand toggle and put the cover back
  on top. Holds drop only when the cover closes or its slot is torn down, so a later cover wins as the newer.
  A replica page's `PresentationPageState.hidden` stays the raw bit: the origin's toggles decide on it, and an
  effective value would make every origin toggle send show.
- `session.overlay.hide|show|toggle [--pane]` set a per-slot hidden bit (`Session.overlayHidden`,
  `PaneOverlay.hidden`, which travels with the struct through swap and promotion) on program and page slots only.
  Bare scope is every such slot of the session; toggle hides all when any is shown, else shows all. A HUD, an
  ask and a remote PROGRAM reservation are not hideable: an empty scope answers `no overlay`, a reserved one
  `overlay is shown on another Mac`. A page shown on the presenting Mac is in scope: the request goes to that
  Mac and the reply does not wait for it (Remote sessions owns the sequence rule). Opening into a hidden slot is refused `overlay hidden`, a HUD open
  checking the session slot; a terminal click over a hidden clicked page is the one replacement (link bullets below). Close or replace clears the bit; metadata updates and a `--wait` exit keep it.
  Occupancy predicates keep their meaning for lifecycle, results, `--block`, page lookup and reservations;
  focus, zoom, layout, deck gates, dashboard covers and font routing read the visible layer in
  `Session+OverlayVisibility` (`coverOverlayVisible`, `programOverlayVisible`, `htmlOverlayVisible`,
  `fullOverlayVisible`, `paneOverlayVisible`, `visibleCover`). Never spell either inline. A hidden panel stays mounted at opacity 0
  with no hit testing or first responder, so a page or program is never rebuilt. Refocus keys on
  `visibleCover`, which changes only when what owns the keyboard changes. ⌘W skips hidden slots.
  Read back `hiddenOverlays` (`session`, `left`, `right`, `scratch`) and `htmlOverlays[].hidden`; a real transition
  emits `tree.changed`.
- A session panel (`overlay.open --session`, `Session.sessionPanel`) is a third covering occupant of the session-wide
  slot, showing another session's rendered panes through a second zmx attach each; the shown session's own surfaces are
  never moved. `programOverlayActive` stays true for it; `overlay.result`, progress and anything else asking about a
  program exclude it.
  - `args.session` is dropped by an older app, whose `requires a command` answer opens nothing.
  - `SessionPanel.Pane.id` is the panel pane's own lead identity, fresh per open; `sourcePane` is the shown pane's.
    `GhosttySurfaceView.leadIdentity` is the former for a panel pane, and every lead reader takes it, never the pane token.
    A panel surface carries no `AGTERM_PANE_ID`, so it receives no mail or status.
  - The shown pane becomes a follower, which routing would read as another Mac's lead. `ZmxLeadBook.leadsHere(pane:)`
    counts a panel here as this Mac; `role(pane:)` keeps the real role for the cover, input and the tree.
  - A pane whose attach ended leaves the panel, which closes with its last pane; a lost ssh link closes it at once.
    Nothing reconnects. An exit counts only from the surface now in that pane, so a replaced surface's late exit is dropped.
  - Closing the target closes the panel before the undo period, or an invisible session would keep the lead. A shown
    row attached from another host closes it with the row, since nothing ends on that host.
  - Keys typed in it clear the shown session's status and unseen mark and hand back its held question, as in its own pane.
  - Links, pastes and `localhost` belong to `PanelSource`. A file path from another host plays the alert sound: Finder
    here would look for the wrong file, and the slot a page would open in is taken.
  - `--title-bar` draws `TitlebarLabel` in its one-row form, so the title never has a second rule.
  - While the panel is the visible cover on this Mac, `session.focus` and `session.resize` act on its two panes, whether or not
    the session has a split. They answer `panel has one pane` for one pane, save nothing, and read back through `overlaySession`.
  - Read back `overlaySession`. Remote sessions below has the panel on another Mac.
- Both full and floating use one always-present `overlayPanel` in `sessionDetail`'s overlay preference
  layer. Gate content inside its `GeometryReader`; never change the `sessionDetail`/HSplitView shape or
  pane modifiers on overlay state.
  Full is translucent/chromeless and hides panes; floating is opaque/framed over visible panes with an
  internal click catcher. Value-only resizing must not reparent the Metal surface.
- Handle `GHOSTTY_ACTION_SHOW_CHILD_EXITED`. Return true for immediate close, false for wait; process-exit
  handling must be idempotent. Use bounded first-responder retries and refocus underlying surface on close.
- `OverlayCapture.shellLine` requires a nonempty `AGTERM_OVL_CMD` before writing any status to `AGTERM_OVL_CODE`.
  A pane host must still own its opening at mount time, before creating or reusing a surface.
  Read/delete during surface teardown before callbacks are cleared. `overlay.result` returns exit code,
  still-running, or no-result. CLI `--block` polls returned session ID, rejects `--wait`, prints no process
  output, and exits with captured status.
- `overlay.resize` requires an open overlay and a valid percent, `--full`, or point sizes; mutate the same
  surface host. Read `overlaySizePercent`, gated by overlay-active because nil means either full or absent.
- `--width`/`--height` (`Session.overlayPoints`) override the percent per axis for a floating program or page.
  `OverlayPointSize.panelSize` is the one sizing function: `OverlayPanelStyle` lays out with it and the tree's
  `overlayWidth`/`overlayHeight` read back through it from `hudPaneFrames.detail`, so the two cannot disagree.
  Only point axes take the 80% cap, applied after a page's strip is added; a percent axis keeps 1...100.
  Units are native points on every transport, the page bridge included; a page scales by its own zoom.
  Refused on a HUD and on a slot this Mac shows for another Mac, which the origin sizes. A slot handed to the
  presenting Mac carries its points in the request and resize frames only to a presenter listing
  `overlay.points`, an older one getting the percent alone; the presenter caps them against its own detail
  bounds. `resizeRemoteOverlay(_:sizePercent:points:)` resolves a resize against `RemoteOverlaySlot` the way
  `resizeOverlayInPoints` does locally and sends the whole result, because the presenter replaces its size. The
  exception is a picture the presenter sized itself (`RemoteOverlaySlot.presenterSized`): a point-only resize sends
  just its axes with `merge`, the presenter merges them into its fitted size, and any other resize ends that.
  The origin's tree reports `remoteOverlays[].sizePercent` only: the panel's points are known on the presenter.
- `overlay.copy`/`overlay.text` read the COVERING surface, which `session.copy`/`session.text` cannot reach
  (#434) — those address the pane the overlay hides, so a selection made in the overlay reads as
  `no selection` and `--pane right` returns the shell underneath. Both take the overlay family's own
  `--pane`, never the shared `left|right|scratch` one: widening that would let `session.status`/`.restore`
  reach a `StatusPane` that has no overlay case, over persisted state. `ControlServer.overlayReadSurface`
  resolves both, so an empty slot (`no overlay`) and a filled one whose surface has not come up
  (`overlay not realized`, naming the cover rather than borrowing `session not realized`) cannot mean
  different things on one command than the other. A HUD is refused ahead of both with
  `OverlayHudError.noRead`: it paints the app's own message, and `overlayActive` alone cannot tell it from
  a caller's program. `overlay.text` validates `--all`/`--lines` through the same `parseBufferExtent` as
  `session.text`, before the pane, so identical flags produce the identical first error. These are reads,
  so they add no read-back field.
- `agterm.emit` sends only the `page` kind from a trusted session file page's main frame. A remote viewer
  uses `page.emit` inside a bridge frame. Acknowledge only after the origin records the event. Take the
  page and instance IDs from the local view or origin's stream and the location from the current slot.
  Keep page-authored names and data in the payload.
  The data must round-trip inside an entire `events.read` batch, including explicit null.
- `session.overlay.call` addresses a registered method by full page UUID in `target`. Accept only `method`
  and `params` in the envelope. Missing or null `params` becomes `{}`. Keys inside `params` are application data, even `opID`,
  `window` and `targets`. The shortcut is `agtermctl call "${page}:group.method" --args JSON`. A successful
  call carries the handler's JSON in `result.value`, including explicit null. Never retry a lost reply.
  Only the local socket can call a trusted local session file page's main frame with JavaScript enabled.
  `tree` lists the loaded page's registered names in sorted order under `htmlOverlays[].methods`.
  Read the current document's registrations without creating a web view and omit the field when none are callable.
  Refuse replica routing, panels, URL pages, native reviews and calls from either HTML bridge world.
  On a scripted HTML session replica, `agterm.expose` resolves to a no-op remover without registering
  or forwarding anything, so the script can finish initializing after a move.
  Bind a call to the current document and registration. Pass data through WebKit arguments to a fixed
  dispatcher. Leave the accept loop free while waiting. The handler may call `agterm.request` itself.
  `callAsyncJavaScript` in the page's own world passes it a user gesture, so a handler can write the clipboard.
  A local page can already do that through a command it sends, which is why this is accepted for local pages only.
  On a replica the commands run on the origin host while the gesture belongs to the viewer, so before calls reach replicas,
  every call moves to the pending-reply delivery of `HtmlOverlayFileDrop`, which passes none; file drops stay on it.
- `session.overlay.page` reads a file or URL page's main frame (`HtmlOverlayPage.readDocument`): one
  `callAsyncJavaScript` in the `agterm-read` world, which runs no page code and so passes no user gesture on, returning
  address, title and body together so `page` names the document read. Only where it renders: a slot with
  `remoteOverlays[].page` (another Mac or the phone) is refused, never relayed, since the page carries that
  device's logins; agterm-server refuses it by design. The read is bounded at 5 s because the serial accept loop waits
  on it, and a body over `ControlPageDocument.maxBytes` is refused rather than cut. A read, so no read-back field.
- `session.hud.*` puts a passive message panel in the SESSION-WIDE overlay slot rather than adding a cover,
  so the Command-W ladder, `coverHidesActiveSession`, `searchTarget`, and session-close teardown are
  unchanged. It is control-native: no menu item, chord, or palette entry, a deliberate exemption from
  [[menu-actions]]'s shared-action-seam rule because there is nothing here for a human to invoke by hand.
- The panel is SwiftUI (`DesktopHudPanel`, `HudPanelContent`, shared with the phone) with
  `.allowsHitTesting(false)`, so it has no terminal surface, pty or first responder. Passivity is that plus
  deck exemptions, none reading the raw slot: `gates.overlaid`, the floating click catcher,
  `backdropWashActive`, the scratch's focus gate and the cover-only key for the overlay-close refocus. The
  deck gates read the visible layer (the hide bullet above); `OverlayPanelStyle` resolves the backdrop and
  `overlayPanel`'s shown gate drives hit testing. The HTML bullet below says which read the cover predicate
  and which the program one.
  A ⌘-click on a HUD opens a link with no hit test: `HudLinkClick`'s app-wide monitor finds the
  `HudLinkMarker` under the pointer and follows its target through `LinkOpener` with origin `.hud`, honoring
  the user's `link-url`, `link-osc8` and `link-previews`. It grabs no focus. The monitor also raises and drops
  the pointing hand while ⌘ is held over a link. It claims nothing under a terminal ask drawn over the panel,
  nor under chrome that marks itself with `HudClickCover`: the search bar and the window modals
  (`WindowContentView.chromeCovered`), which are SwiftUI drawn over the deck and invisible to the monitor.
  Keying the refocus on the raw slot instead yanks focus out of a search field or a rename on every
  close. Never spell it inline; two spellings will disagree. `OverlayPanelStyle` resolves
  every per-occupant parameter, so the modifier chain stays constant and only values flip. `overlayPanel`'s
  `.id` carries `Session.overlaySlotGeneration`, or a replacement keeping `overlayActive` true never re-runs
  `makeNSView` and `updateNSView` hits a torn-down view.
- The visible-layer predicates govern focus routing too: `Session.topmostSurface`, `focusTarget(wantSplit:)`,
  `onScreenSurface`, `AppActions.searchTarget`'s scratch rung, and the scratch factory's `suppressAutoFocus`.
  A raw `overlayActive` read at any of them treats the passive HUD as a cover and takes focus or a buffer read
  away from the pane under it.
- An HTML page (`Session.htmlOverlay`, `PaneOverlay.html`) is a third occupant: it covers and owns input
  like a program but has no terminal surface, zoom target or exit status. `programOverlayActive` excludes
  it; `coverOverlayActive` (program or page) is occupancy and `coverOverlayVisible` the input-exclusion
  question. Cover sites, reading the visible twin: `gates.overlaid`, the click catcher, `backdropWashActive`,
  the scratch focus gate, the overlay-close refocus key (`visibleCover`), `suppressAutoFocus`,
  `searchTarget`'s scratch rung, `DeckPaneGates.coverActive`, and zoom's `uncovered`/`paneVisible`; the tree
  `overlay` field and the remote overlay's local-hold check read occupancy. Program-only sites: zoom's
  `.overlay` and pane-overlay arms read the visible program and pane checks; `TerminalView.viewOnly` follows
  the occupant's interactivity, a hidden program staying interactive behind its own hiding gates; and
  `overlay.result`'s running check reads occupancy.
  Under a page `topmostSurface` and `focusTarget` return nil, never the hidden pane, and zoom's
  `resolveTarget` returns nil. The font commands follow the page too: ⌘+/⌘−/⌘0 route to it when
  `AppActions.htmlPageOwnsKeys` says so, and `font.*` when `Session.htmlOverlay(over:)` finds a page; both step the page's
  own factor (`HtmlPageKind.isText`, [[settings]]), read back as `htmlOverlays[].zoom`, never the terminal the page hides.
  `dropUnrealizedPaneOverlays` never drops a page, which has no surface to
  realize. Every path that empties a slot holding a page fires `HtmlOverlayReleases` once: `closeOverlay`,
  `closePaneOverlay`, `teardownPaneOverlay`, and `Session.teardownOverlaySlot` at session, workspace,
  pending-close and window teardown. The app's `HtmlOverlayRegistry` keys web views by the page's id, which
  travels inside the slot value, so swaps, promotion and the soft-close window move the page intact.
- A page's source is `HtmlSource`: a file with its grant, or a URL (`--url`, absolute http/https, no
  `--cwd`). The dispatcher parses it once and the host gets `options.page`; the tree reports `file` or
  `url`. A URL page is pinned to its ORIGINAL origin (`HtmlOrigin`, default ports equal): same-origin main
  frame loads clicked or not, which is what lets dev-server redirects and client routing work, any
  http(s) subframe loads unless the page is chromeless, which keeps subframes on its origin too, and a
  redirect elsewhere during an unclicked load is refused. A clicked link's
  redirect reaches the policy as `.linkActivated` (WebKit reuses the triggering action), so it is handled
  like the click and the retained page stays `loaded`. `HtmlOverlayPage.loadPending` makes every
  load in flight (explicit, or started by the page) end `loaded` or `failed`: a policy cancel of its main
  frame reports `navigation blocked: URL` and the `WebKitErrorDomain` 102 that follows is ignored. An
  unreported 102, WebKit dropping a response it cannot show, restores `loaded` over a document the web
  content process still shows, and fails a load that never committed.
  A cancel (`NSURLErrorCancelled`) does the same when no other load follows it, which is a page's own `window.stop()`.
  A failed page shows its error in the panel and keeps the keyboard; its keys are in the Esc bullet below.
- A page gets its own `WKWebsiteDataStore.nonPersistent()`, set before the web view exists, so browser
  storage lives exactly as long as the overlay and is shared with no other. `NSAllowsLocalNetworking` in
  Info.plist lets plain http reach local addresses (not only loopback, and for file pages too), and its
  `localhost` exception domain adds `*.localhost`; public http stays subject to ATS.
- A URL page opened with `--persistent` (`HtmlOverlay.persistent`, read back as `persistent`) uses ONE saved
  store shared by every such page, `WKWebsiteDataStore(forIdentifier:)`. File pages and a program refuse the
  flag. `BrowserProfile` keeps the store's UUID in `<stateDir>/browser-profile`, created on first use:
  WebKit files the data under `~/Library/WebKit/<bundle id>/WebsiteDataStore/<UUID>`, outside the state
  directory, so the id file is what keeps two state directories apart, and a fixed id would hand every
  instance one jar. Only a MISSING file creates an id. An unreadable or malformed one is an error and is left
  alone, because a new id would orphan the store holding every login; the open is then refused and never
  falls back to an in-memory store.
- `HtmlOverlayRegistry` owns the saved store. The open adapter asks `persistentStoreFailure()` before it
  accepts a persistent page and builds the page before replying, so the page counts as open from the moment
  the open answers ok; every other page is still built when a view first asks for it.
- `browser.links` sets or reads `AppSettings.linkOpenMode`
  (`browser` | `overlay` | `overlay95` | `overlay75` | `overlay50`), app-global like `browser.clear`;
  the numbered modes open the page at that `sizePercent` (`LinkOpenMode.overlaySizePercent`).
  No mode reads, and the reply's `text` is the effective mode either way. It writes through
  `SettingsModel.setLinkOpenMode`, the Settings picker's setter. Read back as top-level `tree.linkOpenMode`.
  Poll-only: no event reports a change, and nothing is restored but the setting itself.
- A URL page opened with `--browse` (`HtmlOverlay.browse`, read back as `browse`) may take its main frame to
  any HTTP(S) origin; without it the origin-pinned policy stands. Its identity, reported `page`, Open in
  Browser and Copy Link never follow `webView.url`, which names a pending load while the old document is
  still shown: the page takes its address at commit, reports its SOURCE until the first commit, and accepts
  a later URL change only when it stays on the shown origin. That protects the ORIGIN only: a pending load on the same origin still shows in the reported
  `page`, as it does for every other page. A blank document is named `about:blank`. New-window requests stay confirmed-external and a URL page still gets no bridge.
- A clicked terminal link follows `LinkPolicy.route` through `LinkOpener.shared`, which the app points at
  the setting and at `ControlServer.openLinkOverlay`. `route` sends plain http to the overlay only for a
  host ATS exempts (unqualified, `.local`, `*.localhost`, a loopback, private or link-local IP literal): the store would
  accept any other and the load would then fail, with no refusal for the browser fallback to act on.
  `*.localhost` goes to the browser on macOS 14 and 15, which may need DNS or `/etc/hosts` to resolve it.
  Explicit `--url` is not narrowed. That opens `--url --browse --js --navigation
  --persistent` on the click's owning session at the mode's `sizePercent` (full size for `overlay`), without
  selecting it, and returns false, sending
  the link to the browser, when a HUD is up on the session, when its window has a zoomed terminal, or when
  `openSessionOverlay` refuses. The HUD and zoom checks come first because the store would ACCEPT those
  opens: one closes the HUD for good, the other shows nothing. A HUD, a program overlay and the quick
  terminal never route to the overlay.
- The six click paths mark their pages `HtmlOverlay.clicked` (read back as `htmlOverlays[].clicked`; the
  dispatcher never sets it, presentation frames never carry it), and a click replaces the session-wide page
  only when it is marked and its `overlayHidden` bit is set: `AppStore.releaseHiddenClickedPage`, which also leaves a
  slot `pageBelongsRemote` hands to the presenter; only a forwarded click replaces that one (below). The read-back's
  `hidden` is `overlayOutOfSight` and a remote page
  keeps its marker, so `clicked` plus `hidden` does not by itself mean the next click replaces it. Each path releases after every check that could still refuse its
  open (the probe, the HUD and zoom recheck, the saved store for a web link), so a refused click keeps the old
  page. A shown page, a hidden program and any CLI page keep the browser fallback.
- libghostty also detects plain paths and hands them over as typed: absolute, `~/`, or a relative path it
  resolved because it exists. `LinkPolicy.isBarePath` takes them literally, never URL-parsed, so `%`, `#`
  and spaces stay in the name. A local path, bare or `file://`, with an `imageExtensions` extension routes to
  `ControlServer.openImageLink` (the same HUD and zoom guards) and is revealed when that refuses; one with a
  `markdownExtensions` extension routes to `ControlServer.openMarkdownLink` the same way, at the mode's size, 95 in
  browser mode (`Route.markdown` carries it), one with a `DocumentPage.extensions` extension routes to
  `openDocumentLink` the same way, one with a `PdfPage.extensions` extension routes to `openPdfLink` the same way,
  and one `TextPage.isEligible` accepts routes to `openTextLink` the same way; any other local path is revealed. A pane of a session with `remoteHost` is `.remotePane`: its bare, relative and
  `file://` paths (any host) name files on the far Mac and route to `.forwardRemote`, which reveals nothing here; every
  other local route from it is `.ignore`. Its scratch is `.scratch` while that shell is local; one running on the
  row's origin (`Session.originScratch`) is `.remotePane`, and its click names the origin's scratch identity, which
  `forwardedClickPane` resolves with the scratch's cwd (`PaneObserver` tracks it on agterm-server).
- A forwarded click (`ControlServer+RemoteLinkClick`, `+ForwardedClick`) travels as `link.click` only while this Mac
  presents the session, or leads the clicked pane on an origin taking `lead.report`, and the origin agreed the `link.click` kind (`RemotePresentationClient.originSupports`), with the
  ORIGIN's pane identity (`AppStore.linkClickRequest`). The origin resolves it with that pane's cwd and opens only page
  routes, through the five click helpers in forwarded mode: the zoom check is skipped, the sender's token captured
  at receipt is rechecked after every probe, `openHtmlOverlay` refuses `.local` instead of opening on the origin, and
  `openRemotePage` replaces a hidden clicked remote page only after every other check passed. Refusals return
  `link.refused` only to that sender; the reason travels as a `RemoteLinkRefusal` raw value and is worded
  on the presenting Mac. A
  refusal there opens a HUD hiding after `remoteAttachErrorSeconds`, or plays the system alert when a HUD other than
  that refusal panel is already up (`openHud` would replace it), a cover or zoom would hide it, or a hidden page of this
  Mac's own holds the slot (only a hidden replica page is the origin's to replace); the click itself refuses on the
  same terms before anything is sent, except a click booked for a snapshot (below). A mirrored HUD replaces that panel while it is still the
  one the refusal opened (`remoteLinkRefusalHuds`), since nothing would show it again. The click is a
  gesture with no control command: its page reads back as the replica page on the session node.
- A forwarded click an `open` rule may take is booked: it carries `click` and the matching `openers`, only to an
  origin listing `link.snapshot`. The origin offers `link.snapshot {click, token, name, size}` to that viewer
  before its page check, else opens the page as before, and every refusal names the click. The token claims one
  read of the offered name through `session.overlay.page.serve`, outside page ownership: no reservation, reoffer
  or page loss. The viewer keeps the click-time rules under its presentation connection id, renewed on start
  and `.failed`, so a reload or a new stream cannot change or answer the click; only the path that retires the
  click from `RemoteOpeners`' book reports or launches. Under a HUD, cover or zoom a booked click goes
  `snapshotOnly`, which forbids a page fallback, so the click cannot replace the panel. The origin, the viewer's
  offer check and `OpenerStaging` share one size limit, `LinkPolicy.snapshotBytes`: the page's cap, or 64 MB for a
  file no page shows. The last two also share the name check, `LinkPolicy.isSnapshotName`.
  The origin reads from the file it opened to measure, up to the offered size, so a path replaced or deleted since does
  not matter. Device and inode cannot tell a replacement: ext4 reuses an inode at once. `SnapshotOfferBook` ends an
  unclaimed offer, and a channel that asks for nothing, after the claim window.
  `OpenerStaging.stage` puts `com.apple.quarantine` on a copy no page shows, and one that cannot be quarantined is
  reported as a failed copy and runs no rule.
- ⌘⌥ on a path in a remote pane, detected or OSC 8, saves the file (`ControlServer+RemoteSave`). The click goes as
  `link.click` with `save`, only to an origin listing `link.save`; the Mac refuses for an older one itself. The origin
  answers with `link.snapshot` for any regular file up to `LinkPolicy.saveBytes` (64 MB), else with `link.refused`,
  never with a page. `RemoteOpeners` books it beside the rule clicks and takes one offer on the same terms. The copy is
  staged as a rule's is, then `NSSavePanel` opens as a sheet on the clicked window, showing the path as clicked and the
  host; nothing is written outside the staging folder before Save, and Cancel removes the copy. The staged copy and the
  saved file always get `com.apple.quarantine`, whatever the type; without it nothing is saved. A progress panel stays
  until the copy ends. A failure always names its reason: a panel over the row, recorded in `remoteLinkRefusalHuds`,
  or, when that panel would go unseen (`guiTargetShown`, `remotePanelCovered`, `RemoteSave.showsPanel`, an ask over the
  row or a window's dialog), a sheet on the clicked window while that passes `isVisible`, else a notification. A row
  closed during the copy notifies directly. Quit says nothing.
- A web link to a loopback host (`HtmlSource.namesLoopback`: an exact host or a `*.localhost` name),
  clicked in a program running on another host (a remote pane, a scratch on
  its origin, an overlay running an origin job: `linkClickRemoteSession`), opens the local end of a forward to that
  host, never this Mac's loopback. `LinkOpener.loopback` asks `ControlServer.forwardLoopback`, and the browser or
  overlay opens once the forward answers, with path, query and fragment kept. A `*.localhost` name stays in the URL
  while both ssh ends use `localhost`, since ssh need not resolve it. `LinkForwards` shares one forward per
  host and port: on a remote window's pool until the window closes, else in its own ssh until the last attached row
  using it is released. Each waiting click opens its own address, a row that goes away gets nothing, and a failed
  forward is refused on the row as `RemoteLinkRefusal.forwardFailed`, which never travels. It is no
  `LinkPolicy.Route` case, since the agterm-linux fork switches over `Route` exhaustively.
- Session links use `LinkPolicy.sessionLink`: exactly `agterm://session/` (case-insensitive prefix) plus a
  36-character hyphenated UUID (either case), with no suffix, query, fragment, credentials, port or encoding.
  The raw string is checked, not URL components, so even an empty port is refused.
  A plain-text link reaches it through `scripts/ghostty-patches/0004`, which adds `agterm://session/` to
  libghostty's URL pattern: Codex renders an `agterm://` Markdown link as plain `label (url)` text, and ghostty's
  `link` setting cannot be set.
  The `.selectSession` route precedes remote forwarding in every link-open mode, from pane, remote pane and
  scratch only; quick terminal and program overlay clicks are ignored, as for the link-open overlay.
  `WindowLibrary.sessionLinkTarget` takes the namespace from the clicked pane's binding: local shells use local
  ids, mapped remote panes, catalog-owned scratches and a scratch running on its origin use the origin host and
  endpoint, and local splits use local ids; a scratch on any other row uses local ids.
  A remote pane click with no binding or no clicked pane, a mapped pane whose binding has no origin endpoint,
  and ambiguous origin matches select nothing.
  `Session.showsOriginSession`, shared with `attachedParentRows`, matches that origin identity.
  A catalog row that arrived already ended has no origin, so the link alone also matches it on host and session id.
  A scratch-only catalog row takes its origin from its scratch, without making it a reattachable pane.
  `followSessionLink` uses gated `raiseAndSelect`: unknown or closed rows, zoom, dashboard and pending pickers
  refuse; otherwise it raises the window and selects normally, focusing without an attention reveal or confirmation.
  ⌘⌥ does nothing; ⌘⇧ selects like ⌘.
  Both forwarded-click receivers refuse `.selectSession` with `.notAPage`; neither selects on the origin.
  There is no control twin: `session select` and `window select` already cover selection, read back through
  the existing selected/frontmost tree fields.
  HUD links are deferred because a mirrored HUD carries no origin; their disposition stays ignored.
- Release registers `agterm` with Launch Services (`AGTERM_URL_SCHEME`); Debug declares `agterm-debug`, which
  nothing opens, so a Debug build never takes the clicks. A Release product under any checkout's DerivedData
  registers `agterm` too and can be the one macOS picks. `AppDelegate.application(_:open:)` runs file URLs
  first, then keeps the batch's last `LinkPolicy.sessionLink` as one pending link with its own request and 10 s
  monotonic deadline. `AppActions.openSessionLink` accepts a UUID naming exactly one open row in this instance,
  with no translation of origin ids (a catalog row reuses its origin's id, so that one matches).
  It applies the same gates and raises unconditionally, since `raiseAndSelect` skips the active window, which may
  be minimized. It returns false while the row or its window is loading; a link that arrived before launch finished
  also waits for every open window's `WindowRegistry.isPresented`.
  No control twin: `open agterm://…` is the CLI and selection reads back as before.
- libghostty keeps a `:line[:column]` suffix in the path it hands over and resolves a relative path only when that
  exact path exists, so `./main.go:42` arrives raw. `LinkPolicy.locations` lists the candidates for such a link, the
  literal path first so a file named with a colon wins, then the path without the suffix. libghostty keeps a sentence's
  trailing `.`, `?`, `!` or `;` too, so a path ending in one also lists up to three spellings with one character
  removed at a time (`trimmedSpellings`), each split for a suffix the same way; a relative link is joined to
  the clicking pane's session cwd before any scheme parse, and a first segment with a colon is never a directory, so
  `http://localhost:3000` stays a web link. A local scratch passes its own cwd; a remote window's scratch, whose
  directory is the server's, and the quick and overlay terminals pass none. Every candidate has
  passed `guardedLocalPath` (absolute, no `//`, no automount root) and a remote pane offers none, so a refused path
  is never stat'ed. `LinkOpener` checks them off the main actor and routes the first that exists; with none on disk
  the link keeps its typed route.
- `LinkPolicy.ClickIntent` reads the chord. ⌘⇧ asks for the browser as before; ⌘⌥ reveals the file a local route
  names, after that guarded routing (`Route.localFile`), from any origin, HUD panels included, and leaves a web link
  to its web route; under mouse capture the chord is ⌘⌥⇧. libghostty matches a link only on ⌘ alone, so `linkMods`
  drops Shift or Option for the hover, the press and an undragged release. Every drag event keeps Option, and so does
  a reveal release after any drag event (`linkPressDragged`): libghostty redraws a rectangle selection from the mods
  of the release's position report while the button is down. A dragged ⌘⇧ release stays normalized, Shift setting no
  shape. Accepted: a ⌘⌥ click that sends any drag event reveals nothing, and when the program captures Shift it
  receives ⌘⇧ for a ⌘⌥⇧ click, since the Option strip is not undone. The chord is a gesture modifier with no control
  twin: `overlay open --text` and Finder reveal are already reachable, and a script saves a remote file with `scp`. `wantsBrowser` stays public for the
  agterm-linux fork's caller.
- An image page (`HtmlSource.image`, `--image`) is an about:blank HTML string whose picture its own
  `StagedPageSource` serves once through the page's scheme handler, at an address that names the load, so it gets no
  file grant, theme or bridge, and the bytes never become base64; a presented session shows it on the presenting Mac
  as a content page (Remote sessions). `ImagePage.html(data:mimeType:)` keeps the data-URI form for agterm-linux. `BoundedFile.read` opens the path once and judges that
  descriptor (`fstat`): a symlink is measured at its target, and a non-regular file, an offloaded iCloud
  placeholder or one over 64 MB is refused before a byte is read. Only a PNG, JPEG, GIF or WebP signature
  (`ImagePage.mimeType(sniffing:)`) reaches ImageIO, and a header over `ImagePage.maxPixels` is refused, since
  a 560 KB PNG measured promising 144 MP. A click and a page build read off the main actor: a click rechecks the
  HUD, zoom and slot after the read and opens through `openImageOverlay`, never the synchronous probe again,
  and a page drops a read that a close or newer reload overtook (`textLoad`). The control path stays
  synchronous, its caller already holding full control, so a file on slow storage stalls the app there.
  With no size given the panel is sized once from `ImagePage.points` against the session's
  `hudPaneFrames.detail` at its window's backing scale; a later window resize does not refit. SVG is excluded
  because it is a document that can carry script.
- On the Mac `NativeTextPage` draws every text and markdown page, a replica's included, without WebKit. What the
  bullets below say of `text.js`, `render.js`, `TextPage.html`, `HtmlPageSchemeHandler` and `TextPageBridge` is the
  iPhone's side; the model fields, refusals and reports are shared, except that only the Mac searches a markdown page
  and lists its headings (`markdown` in `textSearchPage` and `textFilesPage`).
  - A markdown page reports those as `htmlOverlays[].markdownView.search` and `.files`; `session.overlay.changes` stays
    diff-only.
  - `MarkdownDocumentRead` is the one read of every markdown load: it checks the link grant again each time, with
    symlinks resolved only on the origin host.
  - `LogFollower` drives a `LogRenderer`. The Mac adds appended lines in place and lays the whole tail out again when it
    cannot (syntax colors, a rewritten file, an unfinished escape). A pause withdraws a tick's update not yet shown.
  - Only user scrolling changes following automatically.
  - A wide markdown table scrolls in place; `MarkdownTable`, `NativeTableText` and `NativeTableContainer` own how.
    A table inside a card's own text never scrolls.
  - Scrolling a table has no control command: it changes nothing but the view, and `session.overlay.search` brings a match
    in a hidden column into view.
- A markdown page (`HtmlSource.markdown`, `--markdown`, wire `markdownFile` since `markdown` is the HUD's flag) is
  built from text like an image page: no file grant, no bridge, but it is themed. `MarkdownProbe`
  reads the file through `BoundedFile` (the descriptor check `ImageProbe` shares) and embeds pictures that
  `MarkdownPage.imageReferences` contains in the file's folder after resolving symlinks, each canonical file once
  (`MarkdownPage.Embedded`), within a total byte and pixel budget. The renderer, bundled markdown-it and
  highlight.js plus `render.js` (`MarkdownAssets`), runs as a user script in its own content world with page
  JavaScript off; its image rule emits only app-embedded data URIs, so no authored source reaches WebKit, and on a
  page without a link grant it strips every link but http(s) and fragments, since `about:` passes the navigation
  policy. The click and the control path check only the descriptor; a page without a grant reads pictures at load,
  under the shared `textLoad` counter, and a link page reads each document through its scheme source instead.
- A markdown page with `--navigation` carries `HtmlOverlay.markdownLinks`, a `MarkdownLinkGrant` (canonical file and
  folder) computed by the app at open, nil when that folder is `/` or home, which also drops navigation. A clicked
  `.md` always asks for it. Render.js then keeps relative `.md`/`.markdown` hrefs, and the page loads through
  `HtmlPageSchemeHandler` at `agterm-page://<page-id>/<path>`, so WebKit owns history and scroll. The policy allows
  only that page's own host with a markdown path lexically inside the root; `MarkdownPageSource.linkSource` judges
  every read again with `MarkdownPage.linkedDocument` and reads at the normalized request, so pictures and links share
  one base. A link that fails after the first commit keeps the shown page `loaded` with no error.
- A text page (`HtmlSource.text`, `--text` with `--line`, wire `textFile` and `line`) is built from text too and
  themed, but has no links at all: its arm of `HtmlNavigationPolicy` runs before the shared new-window and `about`
  exits and allows only a main-frame `about:blank`. `TextProbe` reads through `BoundedFile` and refuses invalid UTF-8
  and NUL bytes in the check as well as the load, so a binary click is revealed. `TextPage.html` holds the escaped text
  in a hidden `div` (a parser drops a newline after `<pre>`, shifting every line) under a CSP that loads nothing;
  `text.js` writes it through `textContent`, and highlight.js's escaped value, chosen by the app's extension and
  basename map up to `maxHighlightBytes`, is one of two `innerHTML` sinks; the other is a diff page's rows, built from
  the page's own `escape` and highlight.js spans reopened per row. Markdown, HTML and SVG are not text
  pages. `--text` is taken literally, never suffix-parsed; read back `htmlOverlays[].text` with the file, the mapped
  language and the requested line.
- A document page (`HtmlSource.document`) is a clicked `.html` or `.htm` file, never a CLI page: terminal output
  named it, so it gets no file grant and no bridge, and page JavaScript stays off; it takes a file page's theme
  defaults, so a file looks the same clicked or opened with `--html`. `--html` without `--cwd`
  would bridge it, since the tagged-control adapter runs in its own world whatever the page's JavaScript setting.
  `DocumentProbe` reads it through `BoundedFile` off the main actor and the page loads that text with no base URL,
  so relative assets do not load. Subresources bypass `HtmlNavigationPolicy`, so `DocumentPage.page` puts a CSP that
  loads only `data:` and inline styles right after the doctype (a meta ahead of it forces quirks mode), and the page
  loads only once `DocumentRules` has installed a rule list blocking every network scheme: WebKit checks preconnect and
  DNS-prefetch hints against rule lists, never the CSP. A refused compile fails the page. Clicking a link may still
  connect to its host before the browser prompt, which Cancel cannot undo; no request or ping is sent. Browser hand-off is refused: the browser would run its scripts. A presenter is handed one only when it lists
  `page.document`, and page-serve refuses its bridge requests. Read back `htmlOverlays[].document`.
- A PDF page (`HtmlSource.pdf`, `--pdf` or a clicked `.pdf`) is WebKit's own PDF view as the main frame: `PdfPage.read`
  judges one descriptor (regular file, 64 MB, `%PDF-` on the bytes read) off the main actor, and `StagedPageSource`
  serves those bytes once as `application/pdf` at `agterm-page://<id>/pdf/<load>`. It gets no file grant, no bridge and
  no page JavaScript, loads only after `DocumentRules` installs, and `HtmlNavigationPolicy` admits only its own
  unactivated `/pdf/` load, ahead of the shared `about:` exit, so a link reaches the browser prompt or nothing. Browser
  hand-off is refused (`pdfInOverlay`): the browser would run the document's scripts. The PDF view's own "Open with"
  menu item and hover button still hand the file to the default PDF app, a deliberate pick like a Finder double-click.
  Every page but `--html` and `--url` sets `allowsLinkPreview` false, since a Force Click preview loads a link without
  the prompt. Esc closes it as a viewer. The margin follows the
  terminal theme through the web view's appearance; the pages stay white. A presenter is handed one only when it lists
  `page.pdf`. Read back `htmlOverlays[].pdf`.
- **A Files page** (`--folder`, wire `folder`, action `open_files`) is `HtmlSource.files`: a tree with one preview page beside it.
  The page's owner, `FolderOwner` on the machine the folder is on, answers every `FolderRequest`, the same way for a page here and
  for one served to another Mac or iPhone.
  - Untrusted input is file names, contents and a viewer's requests. Each request names its root, which must be the opened folder or
    a worktree git lists for it, and each read is resolved on the owner: nothing outside the root, no `.git`, no symlink leading out.
  - git can run a program named in the repository's own config, so only the user's key or a command opens the page: a ⌘-click on
    a folder still opens Finder, and `HtmlBridge` refuses a folder in `session.overlay.open` and `review.open`.
  - A command shows exactly the DIR it is given. Only `open_files` looks for one: the pane's checkout, or the linked worktree of the
    same repository a program of the pane works in, whichever program that is.
  - Marks, dots and the diff share one comparison: the merge base with `refs/remotes/origin/HEAD` against the disk, else `HEAD`.
  - The next refresh starts 2 s after the last one ended, or ten times its duration when longer, and only while the page is on screen.
  - The preview's reports are the page's own, so `search`, `wrap`, `files`, `changes` and `expand` act on it unchanged. A command
    that finds the user has picked another file meanwhile answers `the page was changed meanwhile`.
  - `<state>/files.json` keeps the open folders, the selected row and whether ignored files show by repository, for the newest 100, written after a user's change only.
  - Used on an attached session, `open_files` sends `folder.open` over the presentation stream under a clicked file's rule: this
    Mac presents the session or leads the pane. `page.folder` covers it and the page, `page.review.folder` a folder review.
    A viewer without them is never sent either; a review waits for one that has it.
- A log page is a text page with `HtmlOverlay.textLog` (`--tail`, `--follow-file`, wire `tail`/`followFile`, or a plain
  click on a `TextPage.isLog` file). The request and the live `logState` ride the model, not `HtmlSource`, so
  `presentationSource`, replicas and the fork's `.text` matches are untouched, and the CLI can change following before a
  view exists. `TextPageBridge` owns the page side of every text page, a replica's included, whose reads go over its
  page channel, so `HtmlPageWebView.swift` keeps only hook lines; its `LogFollower` reads a log page's file:
  one `fstat` per second while following and on screen, a
  `LogTail` snapshot only when the stamp moved, its own read sequence and pause epoch (never `textLoad`), and a
  document build that holds ticks until `text.js` reports ready.
  `setTextLogFollowing` emits `tree.changed`, `setTextLogReport` never, so ticks wake no hook.
  `textLogRefusal` refuses a log page `pageBelongsRemote` hands to a presenter not listing `page.text`, which would
  show it static; a clicked log there opens as the plain page.
  `session.overlay.follow` sets following and answers `following` or `paused`; it is not `--follow`, which selects.
- A text page searches itself (`session.overlay.search TEXT | --to next|prev|close`), separate from `session.search`,
  which searches a terminal. The query lives on the model (`HtmlOverlay.textSearch`) with a `searchRevision` every
  change of the query bumps; the page reports matches and current under that revision and `setTextSearchReport` drops any other,
  emitting nothing. A query set before the view exists runs when it loads and survives rebuilds; a step is a one-shot
  push to the loaded page, refused `page not loaded` before it, and answers `N of M`. The page's own field writes the
  same model, and the bridge marks the revisions that field produced, so their pushes never overwrite its typing.
  An empty slot and a program keep the slot lookup's own refusals, and any other page is refused `no text page`,
  a markdown page on the iPhone as unsupported.
  A slot `pageBelongsRemote` hands to the presenter runs the action there (Remote sessions); a store asked directly
  refuses it `remote page`. Read back `htmlOverlays[].text.search`, omitted with no query.
- A plain `.diff`/`.patch` page (`TextPage.isDiff`) steps between its changes (`session.overlay.changes --to next|prev`).
  `TextPage.html` marks it `data-diff` outside the highlight cap, since a full-context patch is the large case. The page
  parses changes from hunk counts, so headers between hunks never count, and posts `{count, current}` on ready and each
  step into `HtmlOverlay.textChanges` (`setTextChangesReport`, never emitted); a fresh read clears it first, and a theme
  rebuild passes the current change back as `data-change`. A step is a one-shot push like a search step.
  Read back `htmlOverlays[].text.changes`, omitted until the page reports.
  Under the cap `data-files` carries `TextPage.diffLanguages`, and the page highlights each hunk's two sides whole in
  its file's language, with the marker column kept in the text at zero width; added and removed runs get bands at
  any size. A patch with no unified hunk keeps the `diff` grammar. `text.language` stays `diff`.
- A diff page jumps between its files (`session.overlay.files --go N|PATH`, the bar's file button, `f`).
  `TextPage.diffSections` owns the file index and `data-sections` carries it at any size, so the page never parses
  headers itself; a CR ends a line, as the HTML parser makes it one before the gutter counts lines.
  The page resolves a jump's target from that index, so no Swift catalog can disagree with the document loaded. A pick makes the file's first change current,
  and that change stays the step's origin while the view is where the pick left it; a step reports the file it reached.
  A rebuild from the same text keeps that origin and a pinned file only while the view is still where they were left
  (`agtermTextNavigation`, then `data-entered` and `data-file`); a fresh read keeps neither.
  The page posts `{count, current, path}` on ready and whenever the file in view changes, from the scroll handler
  itself (an animation frame never runs off screen), into `HtmlOverlay.textFiles` (`setTextFilesReport`, never
  emitted). The remote action needs `page.files` beside `page.text`; an older presenter is never sent it.
  No command lists the files: a long list outgrows the 1024-character reply. Read back `htmlOverlays[].text.files`.
- A text page wraps long lines (`session.overlay.wrap on|off|toggle`, the bar's Wrap button, `w`).
  `HtmlOverlay.textWrap` lives per page, starts off (on for a review of text or a diff) and is never persisted; a rebuild carries it as `data-wrap`.
  The bridge records the page's toggle in the model, and `TextPageBridge.apply` pushes every model change back, so a control
  call crossing a click leaves both on the model's value. Refusals are `textSearchPage`'s.
  Every row is one line box of the same height, so `text.js` places line starts from each line's ending newline
  and the end from the code element's last fragment: a diff marker's zero-size rect is empty. The gutter,
  target, diff and change bands all read those rows. A toggle reports a log page's offset, which a rebuild reopens at.
  Read back `htmlOverlays[].text.wrap`, omitted while unwrapped.
- A static `.jsonl`/`.ndjson` page lays its records out (`session.overlay.expand on|off|toggle`, the bar's Expand
  button, `e`). Language `jsonl` maps to the `json` grammar through `TextPage.grammar(forFile:)`, which a log page,
  a diff's `data-files`, `TextPageBridge.updateLog` and the Mac's `NativeTextDocument` share. `HtmlOverlay.textExpand` is per page and never persisted.
  Unlike Wrap it replaces the text: `JSONLines.format` reindents each record from its own tokens within the 4 MB
  page budget, and `data-records` maps file lines to shown rows for the gutter and the `:N` band. The page only asks;
  `TextPageBridge.apply` rebuilds on a model change, reopening at the file line under the bar (`data-top`, never
  the pixel anchor) with the search field's focus and caret, and replays a change that lands while the document
  waits for its ready. A log page is refused (`.log`): its follow shift and search restore count file lines.
  The remote action needs `page.expand`; `PresentationTextState.expand` is sent only when true and read as off
  when absent. Read back `htmlOverlays[].text.expand`, omitted while collapsed.
- A static `.csv`/`.tsv` page uses the same expand state for its columns (`DelimitedText.format`), and opens with it on:
  `HtmlOverlay.init` sets it for a local page, and a replica takes the origin's seed, so one from an older origin opens raw.
  A presenter needs `page.table` for it: without that kind the seed carries no expand and the remote action is refused.
  The layout pads with spaces and marks the first row bold with an SGR code, so both renderers draw it unchanged.
  Several file lines can share one shown row there (a quoted line break), unlike JSON Lines, so code reading
  `records` must accept repeated starts.
  The first row stays in view: `NativeTextHeader` on the Mac, `startHeader` in `text.js`. Whatever reads or sets the
  view's top there counts the rows it covers (`firstUncovered`, `headerHeight`; `covered`, `cover`).
  `NativeTextDocument.fitCells` widens characters drawn from a fallback font to whole columns; the web page does not.
- `browser.clear` removes all website data from the saved store and keeps its id. App-global: a target or
  `--window` is refused. It answers ok without creating anything when no profile exists, and replies only
  after WebKit reports the removal done. It is refused with `N persistent page(s) still open` while any
  page built on the store is registered, soft-closed ones included, since an open page holds its login in
  memory and writes it back. While a removal runs, a persistent open that reaches the app is refused with
  `browser storage is being cleared`, as is a second clear: a page's bridge request, a view building its
  page, or a socket request when the clear came from a page. A socket request sent during a SOCKET-issued
  clear is not refused. The accept loop serves one connection at a time, so it waits and runs once the
  clear is done, on the emptied store. Deliberately no tree read-back, no event and no menu item: the store
  has no per-window state, and the reply is the result. Not solved here: an external login (OAuth, SSO, a
  popup) leaves the pinned origin, cookies ignore ports so `localhost` apps share them, a cookie with no
  expiry is not promised to outlive the app, and clearing does not sign anyone out on the server.
- `--cwd DIR` is WebKit's read grant. Without it the page is loaded from its TEXT with no base URL:
  WebKit reads a single-file `allowingReadAccessTo` as the file's whole folder, so the file-alone default needs no file URL at all, and a `--cwd` naming the
  file itself is refused, as are `/` and the home directory.
- A FILE page's default style is the terminal theme (`HtmlOverlayTheme`): a zero-specificity `:where(html)`
  rule for scheme and text color, injected at document start. Its background is NOT in CSS: the file web view
  draws no canvas (`drawsBackground`, the one private key) and the panel paints the theme or
  `--background-color` behind it, so an authored `html` or `body` background still fills the canvas.
- Every page's rule, a URL page's included, defines `--agterm-background`, `--agterm-foreground`,
  `--agterm-sidebar-background` and `--agterm-color-0..15` (`GhosttyApp.terminalPalette`, slots kept, an invalid
  entry omitted). The sidebar's is the theme background with the Sidebar Tint, never `--background-color`; a phone
  gets it in `PresentationAppearance`, or its own session list's color in its own look. A URL page gets
  only those variables and keeps the browser's opaque canvas, because a web app styled against a white canvas
  turns unreadable over the theme backing. On the Mac that canvas is off for a new page's first frames
  (`HtmlDrawnHandler`): it follows the macOS appearance, not the theme, and would flash white on light macOS.
  Inject the rule at document start in a dedicated content world.
  Do not evaluate theme scripts in a live authored document, only in a review's own: page callbacks can inherit evaluation's user gesture.
  Reload file pages only when their computed theme changes, its sidebar color aside; URL pages receive new
  variables on their next load, and so does every page but a review when only the sidebar color changed.
  The appearance notification also fires for unrelated settings.
- A page's own JavaScript is off unless opened with `--js` (`HtmlOverlay.javascript`, read back as
  `javascript`): `allowsContentJavaScript` is set on the configuration before the web view exists, and
  nothing enables it later. User scripts and native `evaluateJavaScript` still run, so the theme survives,
  and a test cannot use evaluation to show page script ran; tests that need page script open with it on.
- A page's `window.close()` closes its overlay: `HtmlOverlayPage.webViewDidClose` calls `closeHtmlOverlay`,
  so the outcome is `dismissed`. On a page row it calls `HtmlOverlayRegistry.closePageSession` instead, which
  `ControlServer` sets to `AppActions.closePageSession`, since the row can hold terminal companions. Only a
  picker pending in the page's own window refuses it; the page keeps the request and `retryPageCloses` runs it
  when that picker resolves. An accepted request is spent, so an Undo remount or a cancelled confirmation does
  not close again.
  A URL page can thereby dismiss an overlay without a prompt, and `--js` is the only gate. The callback names no frame, so a same-origin subframe's `top.close()` closes the
  overlay too, unlike a bridge request. WebKit may refuse the call, as it does after `history.pushState`.
  The close is deferred one task because releasing the page clears the delegate WebKit is calling through.
  A session in an undoable close has no slot to find, so the page keeps the request and `apply` finishes
  it at the next mount.
- An Esc a page leaves unhandled reaches its view's `cancelOperation` (`HtmlOverlayWebView`, `NativeTextBody`), which
  never passes it up the chain (#753, full screen) and reports it to `AppStore.escapeHtmlOverlay`: a page on top of a terminal session runs its
  `HtmlOverlay.escapeAction`, close for an `HtmlPageKind.isViewer` page and `--esc close|hide` for a URL page. Any other
  page owns Esc for its forms. WebKit also returns an Esc that closed a native dialog or popover, so unless
  the page cancels the key, one press can dismiss both. A page row is its session, so its open refuses `--esc`. `onCancel` is set only where
  there is an action, and the repeat gates read that. `PresentationPage.esc` carries it unnegotiated: an older presenter
  leaves Esc with the page, and the phone ignores it. Read back `htmlOverlays[].esc`. WebKit's reply is
  asynchronous, so either action also requires the web view to still be its window's first responder, with no palette open there,
  since a page can take focus back from one. AppKit sends ⌘. as
  the same cancel, so `text.js`'s layers take both chords. A page with `onCancel` drops a repeated cancel before WebKit (Esc in
  `keyDown`, ⌘. in `performKeyEquivalent`), because a flag read at `cancelOperation` would describe a later event.
  Once the page closes or hides, later repeats reach whatever takes focus. It is a gesture over `overlay.close` and
  `overlay.hide` with no control twin.
  A failed page (`HtmlOverlayWebView.loadFailed`) routes its keys itself: WebKit with no web content process claims
  every key equivalent and drops every key, and a document kept under the error is not what the user sees.
  Key equivalents go to the menu, which finds the stock Edit items disabled, a bare Esc and a focused `⌘.` go
  straight to `onCancel`, and every other key is dropped with its release. A failed page matches `⌘.` by the
  character produced with Command held and consumes `cancelOperation:` without closing. The page stays the drag target and
  refuses every drop, so none reaches the terminal behind it. The document gets no key, edit or drop, and neither
  cancel reaches the window's `cancelOperation:`.
  A replica page behind its loading screen (`awaitsFirstContent`) follows the same rules, except that a web page leaves
  its Paste item to WebKit's validation, so an accepting page still reports its file refusal. No paste reaches the document.
  A key held while the page appears stays dropped until its next fresh press.
- `--ctrl-tab` (`HtmlOverlay.ctrlTab`, kept only with `--js`) lends Ctrl-Tab and Ctrl-Shift-Tab to the focused page.
  WebKit returns a press the page leaves unhandled as `selectNextKeyView:` or `selectPreviousKeyView:`, the commands macOS
  binds to the chord, and `KeyboardMonitor.returnCtrlTab` then runs the session switcher.
  The answer is asynchronous, carries no event and can come after Control went up; the first one then switches one session
  and any later one is dropped, or a second would switch straight back.
  A cancelled press never comes back, so presses sent are not counted. Accepted: two unused presses a busy page answers
  only after the release move one session, not two.
  Any other fresh key, an opening menu or a window losing key ends the loan, so a late answer never switches behind a newer action.
  An open switcher or palette, a failed page, one with no finished load and one out of sight keep the key with agterm
  (`AppStore.takesCtrlTab`).
  `PresentationPage.ctrlTab` is unnegotiated, as `esc` is. Read back `htmlOverlays[].ctrlTab`.
- `--page-keys-first` (`HtmlOverlay.pageKeysFirst`, kept only with `--js`) sets `ctrlTab` too and gives the focused page
  the primary shortcuts first ([[keymap]]) once it is loaded and in sight (`AppStore.takesKeysFirst`); an open switcher or
  palette is checked for Ctrl-Tab only. Equally unnegotiated.
  A rendered review sets it without `--js` and without `ctrlTab`.
- A synthetic `a.click()` reaches the policy exactly like a real click (`.linkActivated`, button 0, no
  flags), so every hand-off the page starts goes through `HtmlBrowser.confirm`, a nonblocking sheet with
  Cancel as default; nothing in control dispatch waits on it. One pending prompt per page, a decline silences the
  page until a native key or mouse event reaches its view, and closing, hiding or detaching the view ends
  the prompt without opening. Open in Browser (toolbar or `navigate browser`) is an explicit request and
  skips the prompt; it opens with the default browser app, never the file type's app, which could run it.
- The panel has an app-drawn identity strip (`HtmlOverlay.identity`: the file shown or the origin)
  that the page cannot cover or retitle, with the close button; `--navigation` adds the buttons. The page
  title comes before it as a separate view that yields width first; the iPhone's bar puts the identity in small
  text under the title. Only a titled page on loopback or the local network (`HtmlOverlay.isLocalSite`) shows no
  identity there; a dashboard cover always shows it. Agents reading the title from `tree` must treat it as
  untrusted. `--chromeless` (`HtmlOverlay.chromeless`) drops the strip.
  A URL page's strip is the only statement of whose content it is, so a URL page may drop it only on an
  exact loopback host (`HtmlSource.isLoopback`: 127.0.0.1, ::1, localhost, never a range or alias, shared by
  the CLI and the dispatcher; the remote paths use the wider `namesLoopback`), never with `--browse`, and its
  frames are then held to its own origin by
  `HtmlNavigationPolicy`. A loopback port can still forward remote content, so this narrows what the page
  can show, never proves who wrote it. It is refused with
  `--navigation`, whose buttons live in the strip, and closes through the Command-W ladder,
  which must win over a `--js` page that cancels every keydown.
  Page views refuse drags and pastes
  carrying files unless opened with `--accept-files` (the accepting-page contract, under the presenter rules);
  `--file-drops` (`HtmlOverlay.fileDrops`) leaves a file DRAG to WebKit, contents included, never a paste or a file
  promise. `HtmlOverlay.init` keeps it only on a js, chromeless, non-browse page at an exact loopback host, and
  `showReplicaPage` drops it from a page that came without a forward, whose address would name the viewing Mac's own
  server. `PresentationPage.fileDrops` is unnegotiated: an older presenter and the phone show the page and refuse the
  drop. The tree reports how the page was opened, not what its presenter supports.
  WKWebView's paste commands exist only at runtime, so they are overridden by selector, and its context-menu
  Paste, which bypasses them, is retargeted in `willOpenMenu` to the same decision.
- Reload is `overlay.reload --current` (bare `overlay.reload` loads the original source).
  Back/forward/browser/finder share `overlay.navigate` with the toolbar, even without `--navigation`.
  Finder reveals the current file via `pageURL`; browser opens the original file or current HTTP(S) URL.
  Finder refuses URL sources without side effects.
  Copy Link is a URL-page toolbar action only: it copies `browserURL` to the pasteboard.
  Scripts read the current address from `tree`'s `htmlOverlays[].page`.
  `HtmlSharing` isolates Finder and clipboard effects for hosted tests.
  A page the placement rule hands to the presenting Mac is shown there (Remote sessions); one already open stays local.
- A FILE page drives the control API from its own content; `site/docs.html#page-bridge` owns the user
  contract. Pages are self-authored and trusted like a program overlay, which already inherits
  `AGTERM_SOCKET`, so there are no permission tiers; a URL page gets none of it. Two surfaces, one path:
  `HtmlOverlayBridge.adapterScript` handles `data-agterm` tags in its own content world, so it runs with
  page JS off, and `--js` adds the page-world `agterm.request`. Both reach `HtmlOverlayPage.handleBridgeRequest`,
  which refuses frames, resolves the page where it sits NOW through `htmlOverlaySlot`, builds the request
  with `HtmlBridge` and dispatches through `HtmlOverlayRegistry.dispatch`, the closure `ControlServer` sets
  to its own `dispatch` so the window cache refreshes and unmigrated commands still reach the app switch.
  Each admitted request calls its reply closure exactly once; a page its command closed never sees it.
- `HtmlBridge` speaks the wire protocol only (`{cmd, target, args}`, dotted names, typed fields) and
  fills only what a page left out: its session for session-targeted commands (the `session.` names bar
  `new`, `remote.new`, `go`, `undo`, `close.checked`, `overlay.job.run`, `overlay.page.serve` and `overlay.result` with a `page`, plus `notify`,
  the `font.*` trio, `keymap.run`, `keymap.run.pane` and a non-GUI `ask.open` or `ask.agent`), its pane
  for its own overlay commands, its window as `target` for the window-object commands and as `args.window`
  otherwise. An explicit target, `active`, window or batch resolves as over the socket; `zmx.attach`,
  `zmx.attach.group`, `dashboard`, `recent.open` and `session.flag clear` (`clearsFlags`: clear ignores its target, so it
  would reach the frontmost window) keep their ids and get the page's window when they name none, and `hooks.*`, which
  refuse any window, and `browser.clear`, `browser.links`, `recent.list`, `recent.clear`, `update.check` and `remote.list` get none.
  `sidebar` reads no window, so a page drives the frontmost one; `sidebar.mode` does too unless the page names one
  (`HtmlBridge.frontmost`), while `sidebar.projection.*` get the page's window.
  A `sidebar.panel.open` carrying `allWindows` gets no window either; an explicit one stays for the dispatcher to refuse.
  A sidebar panel page builds through `request(from:panel:)`: its session default is its window's selected session
  at request time, refused `no selected session in this window` with none, never another window's; its untargeted
  `session.overlay.close` and `.reload` become `sidebar.panel.close` and `.reload` for its window (that reload loads the
  panel's file, dropping `current`), and its other own-overlay commands are refused `a sidebar panel has no overlay slot`.
  `zmx.present`, `zmx.reset`, `catalog.subscribe`, `session.overlay.job.run`, `session.overlay.page.serve`,
  `session.companion.page.attach` and `sidebar.panel.attach` are refused: a stream hand-off and post-reply work do not fit one request and reply.
  `session.overlay.page` is refused too: a file page shown on another Mac would read a page rendered here.
  So is `session.overlay.call`: only the local socket calls into a page.
  `insert` and `insert.submit` are refused as well: a page must not type into another editor.
  So is `action.run`: it acts on the Mac's current selection, which can be another session than the page's.
- The theme, markdown renderer, adapter and helper scripts install as ONE set: removing user scripts removes them
  all, so a separate install would lose the adapter or the renderer at the next theme change. Theme styling
  (`styled`) and the bridge (`bridged`) are separate eligibilities: a markdown or text page wears the theme with no bridge. Release unregisters the handlers;
  reload keeps them.
- `HtmlPageOutcomes` keys every page's selector outcome by page id, outside the slot, so a caller blocked
  on a page reads it after the page and its session are gone. A successful open registers `pending`;
  `session.overlay.submit` records `submitted` before closing; `HtmlOverlayReleases.release` records
  `dismissed` for a page still pending, before `onRelease`, which the registry keeps sole ownership of.
  A soft close stays pending through the grace period. The open reply carries `pageID` and tree
  `htmlOverlays` nodes carry `id`; `session.overlay.result --page` reads the outcome, and the CLI's
  `--html --block` polls it with pick's exit codes.
- One slot, asymmetric replacement: a second `hud.open` replaces the first, `overlay.open` closes a HUD and
  proceeds, and a HUD over a RUNNING program is refused `overlay already open`. `overlay.close`, Command-W,
  and session close tear a HUD down. `overlay.result` refuses with `OverlayHudError.noResult` because
  `overlayActive` alone would answer the misleading "overlay still running", and `overlay.resize` takes a
  percent but refuses `--full` (`OverlayHudError.fullResize`), which would cover the session it describes.
- `--hide-after SECONDS` takes the panel down by itself; omitted or 0 leaves it up, which is what every HUD
  did before. `0...HudSpec.maxHideAfter` (86400 seconds), REJECTED rather than clamped, by one predicate
  (`HudSpec.isValidHideAfter`) the CLI and the dispatcher share — the ceiling is the scheduler's own, since
  `seconds * 1_000_000_000` into a `UInt64` traps on a large enough Double, and `armHudAutoHide` clamps to it
  as well so a raw-socket caller cannot reach that conversion past a validation that drifted. Each SUCCESSFUL open or update restarts the
  full interval and an omitted value cancels it, which is `hud.update`'s replace-whole-spec rule rather than
  an exception to it; a rejected write never touches timer state, so the panel on screen keeps the deadline
  that came with it. The clock is elapsed lifetime, not viewing time: it runs while the session is
  unselected, its pane hidden or its window minimized, and expiry closes the panel without selecting
  anything. `ControlServer.armHudAutoHide` owns it, carrying a per-session REVISION because `updateHud`
  must not bump `overlaySlotGeneration` (that identity re-creates the surface), so the revision is what makes
  a superseded callback inert. Cancellation hangs off `Session.onHudDiscarded`, which `discardHudBody` calls,
  so every teardown routing through it — `closeOverlay`, session and workspace teardown, pending-close
  finalization, window teardown — takes the timer with the panel. A SOFT close is the one place that closes a
  panel early: `AppStore.closeTimedHud` takes down a TIMED HUD before its session leaves the tree, since an
  expiry could not resolve it there and undo would restore a panel whose time was up; a panel with no
  auto-hide keeps the undo behaviour it always had. `tree`'s `hud.hideAfter` reads back the CONFIGURED
  seconds, 0 for persistent, never a countdown.
- `hud.open` and `hud.update` accept `--pane` plus `--pane-id` with `session.restore`'s resolution rule: a
  live stable token wins over the role fallback, while an unknown token without a fallback errors. The
  resolved pane identity is stored, so swap and promotion move the HUD with its shell. A hidden target keeps
  the HUD alive but unmounted; destroying the target closes it. Open refuses a pane the deck does not render.
  Omission keeps the existing session-detail coordinate space. This is still one last-writer-wins HUD.
  `ControlActions` retains the original session-wide methods and defaults the placement-carrying overloads
  to them, so an `agterm-linux` conformer owes no source change until it adopts pane placement.
- Zoom narrows on the same predicate: `isActive`'s shared `uncovered` and its `.scratch`/`.overlay` arms,
  `isAvailable`'s `.overlay` arm, `isVisible`, and `paneVisible`. Widen `uncovered` and narrow the `.overlay`
  arm together or no case is active and the documented-unreachable `?? .primary` fallback runs. The explicit
  `surface:<id>:overlay` address is REFUSED for a HUD, and no overlay surface node is listed beside it.
- A HUD sizes each axis separately, through `HudLayout.panelSize` into one `HudPanelSize` that travels
  store-to-deck: width from the box's columns, height from its rows. One percent across both made every
  panel as tall as it was wide, which is a square box around two lines of text, so `OverlayPanelStyle`
  carries `widthFraction`/`heightFraction` and only a PROGRAM overlay sets them equal. A pane-scoped HUD
  takes both dimensions, its anchor offsets, and the edge margin from the deck pane host's live bounds.
  The pane hosts publish those bounds in the session detail coordinate space. Never derive them from
  `splitRatio` or the terminal surface frame: the ratio is observation-ignored and the surface moves on zoom.
- `--size-percent` reaches the WIDTH alone, on open and on `overlay.resize`, and the height takes no caller
  override. Every HUD width passes `HudLayout.clampSizePercent(_:for:)`: 10...80, or up to 100 for a `sticky`
  spec off center, which owes no edge margin. The height is capped at 80 and has NO minimum floor. A plain
  message wraps at `HudLayout.maxColumns`; markdown wraps there while the app measures the width and at the
  full text width once a caller set one, by `--size-percent` or `overlay.resize`.
- The height is held in POINTS, capped once in `HudLayout.panelSize`; that one value drives the frame, the
  paint grid's rows and the derived `heightPercent`. Nil only over an unmeasured pane, where the percent
  path still answers.
- `ControlServer.refreshHud` is the one remeasure path, reached through `Session.onHudGeometryChange` from
  the deck's geometry trigger, a pane realizing its surface, a config reload, and directly from
  `overlay.resize`. It is not an update: spec, pane scope, slot generation and the auto-hide deadline stay.
  The deck trigger observes the bounds the panel is laid out in, never the panel's own size.
- Measure and paint from `Session.effectiveHudSpec`, never the stored spec: it carries the width
  `overlay.resize` forced (`hudResizedWidthPercent`, cleared by the store's open and update), without
  which a geometry change undoes the resize.
- A session-wide HUD is measured from `hudPaneFrames.detail`, and from the terminal views only until the deck
  reports it: zoom and the dashboard move those views to another host. It is measured and drawn with the target
  pane's own primary face (`GhosttySurfaceView.primaryFont`) at `liveHudFontSize`, or the settings font family
  before that pane realizes; never `currentFontSize`, which is nil under
  `window-inherit-font-size = false`; `HudAppearance` keeps that face per session, since an embedded font
  cannot be reopened by name. `ControlServer.windowPadding` is the panel's fixed inset.
- `sticky` zeroes `OverlayPanelStyle.edgeMargin`; `center` ignores it. `frame` false zeroes the radius,
  the border and the box's blank rows while `framed` stays true, since that flag is also the opaque backing.
- `HudPosition` is the nine anchors of a 3x3 grid, spelled exactly as `BackgroundWatermark.Position` so
  `--position` means one thing across `session.background` and `session.hud`. The bare `top`/`bottom` it
  shipped with stay ACCEPTED as aliases for the middle column, and `HudPosition.parse` is the one entry
  point that resolves them — dispatcher, CLI validation and `init(from:)` all take it, so no path accepts a
  name another rejects. They NORMALIZE: the read-back reports the canonical anchor, which is what makes them
  aliases rather than a second vocabulary. Rejections and CLI help list `acceptedNamesList`, never the
  canonical set alone, for the same reason `HudSpinner` lists `none`. `verticalBand`/`horizontalBand` split
  an anchor into its row and column so `OverlayPanelStyle` runs one offset over each axis.
- An unmeasured pane splits the fallback: width takes `maxSizePercent` (nothing is known to fit), height
  takes `minSizePercent` (80% of a pane is a cover, not a message). `OverlayPanelStyle` falls back the same
  way for a HUD whose height has not been measured yet.
- `HudSpinner` owns the spinner: one case per style, each carrying its own FRAMES and tick interval, which
  `HudPanelContent` animates with a `TimelineView`. Frames must be single scalars that render one column, since
  `spinnerWidth` reserves exactly two cells.
  The CLI keeps `--spinner` as the on switch for `HudSpinner.defaultStyle` and adds `--spinner-style`,
  which implies it; both resolve client-side, so `ControlArgs.spinner` always carries a style name or
  nothing and the dispatcher validates one thing. `noneName` is ACCEPTED by both, not just the socket —
  refusing it in the CLI would fail a value `tree` had just handed the caller — and beats a bare
  `--spinner` beside it. Rejection messages list it through `acceptedNamesList`, never the styles alone.
- `backgroundColor` and `fontSize` are creation fields: `AppStore.updateHud` carries the open's values
  forward (`HudSpec.holdingCreationFields`), so `hud.backgroundColor` never names a color the panel does not
  paint. `textColor` is not, so `hud.update` recolors text in place, and the CLI's `update` takes
  `--text-color` but no `--background-color`.
- Read back `ControlSessionNode.hud` with BOTH shares, `sizePercent` and `heightPercent`, `sticky` and
  `frame` (always present, absent keys decoding to false and true), `overlay` false
  and `overlaySizePercent` omitted beside it, plus `textColor` (omitted when the panel keeps the terminal
  foreground, and tracking the LATEST update unlike `backgroundColor`);
  `position` and `spinner` always report the effective value, defaults included — `spinner` names the STYLE
  and spells a static panel `HudSpinner.noneName`, which the dispatcher accepts back as "no spinner" so a
  caller can round-trip what `tree` gave it. `pane` names the targeted identity's current role and is omitted
  for session-wide placement.
- Every overlay slot change emits `tree.changed`: a program, page, pane overlay or HUD opening or closing,
  and a remote reservation taken or freed. Schedule it only on a real change, from the store method that
  made it. `hud.update`, a remeasure and a refused open emit nothing, or a hook on the kind loops.
  Split close, promotion, a pane swap and the unrealized-overlay cleanup signal a pane slot they empty
  or move, a remote reservation's included.
  Session, workspace and window removal do not: `session.closed` and the window close already do.
- `Session.discardHudBody` is the one place HUD state is dropped, and every store teardown runs it (close,
  ⌘W, session/workspace/window teardown), so its timer and its publication to viewers go with the panel.
- `HudLayout.nativeRows` lays the rows out at the panel's measured size and clips them on both axes
  (`HudMarkdown.fitted`). `HudLayout.box` only decides the size; `nativeLayout` falls back to it when nothing is
  measured.
- `--markdown` (`HudSpec.markdown`) renders standard markdown through Foundation's `.full` parser in
  `HudMarkdown`, with no dialect of its own: a single LF inside a paragraph is a soft break, lists always
  render tight because the parser does not say which a list was, and trailing all-empty table rows and an
  all-empty header are lost because the parser emits nothing for them. The dispatcher allows LF and TAB in a
  markdown message only, through its own check, leaving the shared `containsControlCharacters` untouched,
  and caps it at `HudSpec.maxMarkdownLength`; the renderer replaces control characters the parser decoded
  from entities. The dispatcher also refuses a markdown message that renders nothing visible
  (`HudMarkdown.rendersVisibleText`).
  A link renders as its label, underlined only when `LinkPolicy` accepts its target, and `Run` carries `link`
  through wrapping and clipping, so each row's piece opens it. In markdown, Foundation's parser links bare
  `http://`, `https://` and `ftp://` URLs, `www.` hosts and email addresses itself, its target normalized
  (`http://` or `mailto:` added, characters percent-encoded), so link and text can differ.
  `HudMarkdown.linkPattern` finds what is left, and bare URLs and rooted paths in plain text; it is modelled on
  libghostty's URL and path branches but not a copy: relative paths are not detected, and a bare slash command
  such as `/help` is not a path.
  A link loses its target when the row or column budget cuts its visible text, a label included, since a
  click opens the whole target; a complete copy elsewhere keeps its own.
  A table renders framed in box-drawing borders with a header rule only when the header has cells, and a
  thematic break spans the widest other row. Text wraps as the width bullet above says and table rows stay
  intact. The spinner glyph sits on the first row; the others are indented by the gutter.
- `--font-size` (`HudSpec.fontSize`, `HudSpec.fontSizeRange`) is open-only, like `--background-color`;
  update rejects it. `Session.hudFontSize` records the EFFECTIVE creation
  size, resolved before measuring and stored by `AppStore.openHud` after a replaced HUD's teardown clears it,
  and every later measurement (update, `overlay.resize`, geometry refresh) uses it, so a session zoom never
  changes the cell a HUD is measured with. `hud.fontSize` reads back the request, omitted when inherited.
- Layout counts cells in `HudLayout.cellCount` (Unicode scalars, precomposed first), not display columns, so a
  double-width glyph takes more room than counted and SwiftUI truncates the row: accepted, not fixed.
- `surface.zoom show|hide|toggle` reparents exactly one surface below a slim titlebar. Explicit IDs are
  `surface:<session-id>:<left|right|scratch|overlay|overlay-left|overlay-right|overlay-scratch>`, including hidden live
  panes. The active target is the single case `TerminalZoomSurface.isActive` accepts: the session overlay,
  then the shown scratch's own overlay, the scratch, the focused pane's own overlay, then that pane. Those
  predicates are mutually exclusive and total, resting on `Session.focusedPane`, so widening one without
  narrowing its neighbour silently picks the wrong surface.
- `surface.cursor` reports a zero-based COLUMN and nothing else, nested as `result.cursor.column` so a `row`
  could join it additively; the human form is the bare integer and must stay one value. libghostty exports no
  cursor accessor, so the column is solved for: `ghostty_surface_ime_point` gives the cell midpoint including
  an unknown padding term, and reading the viewport's top-left cell MEASURES that term as
  `ghostty_text_s.tl_px_x`, which cancels. Verified exact under asymmetric `window-padding-*` with
  `window-padding-balance`, across font sizes, on both split panes and on a hidden background session.
  There is NO row, and the vertical twin is not a near miss to be finished later: `tl_px_y` is the text
  BASELINE against an IME point at the cell bottom, and `adjust-font-baseline = 30` was measured reporting
  row 5 for a caret on row 4 while the column stayed right — a silent off-by-one, so a row waits for a real
  accessor. Use `TerminalZoomSurface.surface(in:)`, never a second inline switch over the six slots.
- It shares `surface.zoom`'s target vocabulary AND its gates, which is not cosmetic: `active` must consult
  the window's `TerminalZoomRegistry` target BEFORE the store's focused pane, or zooming a nonfocused pane
  reads the hidden one; and both paths must pass `TerminalZoomController.isTargetValid`, or a guessed
  `surface:<id>:overlay` reads a HUD the tree omits and zoom rejects. `quick` gates on
  `QuickTerminalController.isVisible`, not on `currentSurface()`, which `hide()` deliberately keeps alive.
  All three shipped as bugs once.
- It is a pure read that adds NO tree field, a deliberate exception to the state-command read-back rule
  (it sets no state) and to the temptation to project it: `ghostty_surface_read_text` allocates and takes the
  renderer lock, so paying it per live and hidden surface on every tree poll is the wrong trade.
- `quick` is the one target that names no window surface: it grows the quick-terminal PANEL to fill its
  screen. `setSurfaceZoom` routes it before resolving a window, so it takes no `--window` and never reaches
  `resolveSurfaceZoom`; it is refused `surface not available: quick` while the panel is hidden, and an
  omitted `--target` never resolves to it. See [[windows]].
- Host-free `TerminalZoomController` owns mode/state. Zoom must not change ratios, focus, sidebar, or pane
  visibility; deck slots remain constant and focus reporting is suppressed. Opening closes palette/search;
  banner reveal and Command-W exit. Font remains live. Reject search-open while zoomed, but keep hides
  idempotent even if the target vanished. Zoom neither closes nor blocks the quick terminal any more — the
  panel floats above every window instead of being hosted by one, so `quick show` is no longer refused with
  `terminal zoom active`. Read
  top-level live `zoomedSurface`; surface node active/visible describes pane state, not zoom.
- `dashboard` opens explicit IDs or `--mru`, or closes. Font-size and auto-size are exclusive; close accepts
  no IDs/MRU/font; open needs IDs or MRU; fixed size must be finite positive.
  Closing an open grid focuses its window's selected session; with no grid open, close leaves the keyboard alone.
- A split expands to primary and split `DashboardMember`s, unless the id carries a `:left`/`:right` suffix
  (#331) selecting one pane. Host-free `DashboardTarget` owns that grammar: split on the FIRST colon,
  accept `primary`/`left`/`top` and `split`/`right`/`bottom` case-insensitively while readback stays
  `left`/`right`; reject `scratch`/`overlay` and a pasted `surface:<id>:<pane>`. The dispatcher rejects bad grammar outright; a
  well-formed ref naming no pane (`:right` without a split) is a soft miss joining `unresolved`.
- Resolve targets in order and deduplicate by session+pane, then cap panes app-side at
  `DashboardLayout.maxCells` 9. Append dropped-pane text to unresolved text with `;`. Guard emptiness on the
  EXPANDED members, never the resolved ids: with pane refs they diverge, and opening on an empty set clears
  zoom and silently closes a live dashboard. MRU takes up to nine valid terminal recency entries in the
  window's `navigableSessions` scope before expansion and errors when that scope has none.
- `AppStore.promoteSplit` moves a split survivor into the primary slot, so `DashboardController`
  `promoteSplitMember` rewrites that session's `.split` cell to `.primary` from `onSplitPromoted`, set in
  `WindowLibrary.makeStore` for local and remote windows alike. Reconcile cannot do this: `closeSplit` and a promotion
  leave identical `hasSplit == false` state, and only the store knows which happened.
- Dashboard is per-window and view-only; GUI Command-Shift-G/menu/palette toggles MRU auto-size.
  Arrows navigate ragged `ceil(sqrt(n))` grid, Enter closes then selects/focuses exact pane, Esc closes.
  It is reciprocal with zoom. Read live `dashboardMembers`, highlighted member, applied font size, and
  `auto|fixed|untouched` mode. See [[libghostty]] for reparent, input gates, and transient font.
- `pick.open` accepts 1...1000 unique ID items with nonempty labels, or an empty list when `allowCustom`
  is set, which makes it a text prompt. Absent items return `pick.open requires items`; an empty list
  without `allowCustom` returns `pick.open requires at least one item`.
  Optional subtitle/prompt/query/custom/follow; `query` prefills the field so the picker opens filtered.
  Optional `selection` (CLI `--select ID`, its own field because `ControlArgs.select` is the Bool behind
  `session.type --select`) must name a supplied item, refused `pick select must name an item id`
  otherwise, an `allowCustom` empty list included (without `allowCustom` the at-least-one-item guard
  answers first). The palette seeds its highlight from it ONCE, against the first
  filtered list, so a `query` prefill that hides the item leaves the first visible row; later query
  edits keep the reset-to-zero behavior. Consumed at open like `query`, so it has no tree read-back: the
  result's `id`/`index` report what was picked. A far-down row must be scrolled into view
  before Return.
  Reject duplicate IDs and control characters host-free; `prompt` and `query` stay unvalidated free text.
  Optional item `status`/`statusColor`/`statusShape` take `session.status` values and are checked the same
  way, without echoing the rejected value. App-built items skip that check, so `ControlPickItem.indicator`
  turns an unknown status into idle and an unknown shape into the Settings one.
  Picks share the window modal slot with GUI asks. Terminal asks use separate session slots.
  A background window is raised only when `follow` is set.
- Caller-supplied rows match on their label and their hidden `search` text (`pickRank`). Subtitles are displayed
  but never searched, so consequence text cannot filter a safe row out and leave a destructive one preselected.
  A session-bound pick using `search` goes only to a presenter listing `PresentationHub.pickSearchKind`
  (`pick.search`), through `supports(pick:owner:)` at every hand-off; an older one would drop the field and offer a
  different row for the same query. `ZmxLead.takesInstead(.pick)` checks only `pick.request`, so a headless server can
  pick an older lead, and the pick then waits for a capable viewer. An empty query
  preserves caller item order; a prefilled `query` re-ranks and drops that order. The palette trims
  whitespace and newlines before deciding, so a blank `query` counts as empty — `fuzzyScore` consumes a
  newline the trim would otherwise keep, scoring every row 0 and losing the order to the A→Z tie-break.
- Global picker ID pins result/cancel to its owner across frontmost changes; explicit window must match.
  Results are pending, picked with ID/label/index, custom with query, or cancelled. Cancel is idempotent
  after terminal state. Tree exposes `pickPending`.
- Selection/custom/Esc/Command-W/window close resolve. App termination may race polling. Retain eight
  finished pick results per controller; on unregister move them into a 32-entry app-wide oldest-first store so
  deletion does not lose a pending poll.
- CLI reads JSON array when stdin begins `[`, otherwise nonblank lines become ID=label. Blocking poll is
  100ms for one second, then 500ms; print bare result JSON; exit 0 picked/custom, 2 cancelled, 1 failure.
  `--no-block` prints picker ID JSON; result/cancel are one-shot commands.

- `ask.open` accepts a nonblank `title`, optional `message`, and 1...6 `buttons` with unique ids and
  nonempty labels; a plain ask requires them, a form synthesizes them when omitted. Title, message, and labels reject control characters, except line feeds in a message of up to `PendingAsk.maxMessageLines`. Optional button `hotkey` is
  one ASCII letter, unique case-insensitively and stored lowercase.
- `defaultButton` and `destructiveButton` name supplied ids and cannot name the same button.
  Default seeds the highlight; otherwise the first non-destructive button is selected, or the first
  button if it is the only choice. On a plain button ask Tab/Right/Down move forward, Shift-Tab/Left/Up
  move back, and wrap. Return chooses the highlight; a letter hotkey chooses directly. Outside clicks leave
  the dialog open.
- A form adds a text field (`input` line|multiline, optional `value` prefill and `placeholder`) or a choice
  list (`choices` of 1...50 `{id, label, subtitle?}`, `multiple` for checkboxes, `checked` ids, radio at most
  one), never both; `ControlDispatcher+Ask` owns the validation messages. Without caller `buttons` a form gets
  `ok`=OK (default) and `cancel`=Cancel. `cancelButton` names a button that resolves `escaped` with no payload,
  as Esc does, and may also be the default; it defaults to `cancel` only for the generated pair.
  Other answers add `text` (whitespace kept) or `selected` (caller order; radio exactly one, checkboxes any),
  except as the `other` row below changes it.
  A list's optional `other` placeholder adds one free-form row after the items, its text in the draft's `text`:
  `AskDraft` owns the transitions (non-blank edit selects, blank deselects, and blanking the SELECTED row of a
  radio list restores the pick it took over from; blanking retained text of an unselected row leaves the pick
  alone) and `AskChoiceForm.isBlank` the blankness rule. Its answer keeps caller ids in `selected` and adds the
  raw `text` only while the row is selected, so a radio answer is one id or text, never both. The row's editor
  holds the keyboard only while the cursor is on it (`KeyCatcherView.editorActive`); there Space is text, Up
  returns to the item above, and Down clamps on the last row.
  Input asks reject hotkeys. The field takes focus at open; Tab/Shift-Tab move the button highlight, one-line
  Return and multiline Command-Return answer; no key answers or dismisses while the editor composes, though
  `ask.cancel` and owner teardown still resolve. Lists use Up/Down for the item cursor, Space to toggle,
  Tab/Left/Right for buttons. `value`, edits and remote answers are held to 64 KiB UTF-8 and to
  `AskInputForm.hasForbiddenControls` before the change happens, so a refused edit or paste loses nothing; that
  rule is what keeps `fitsFrames`' twice-escaped answer reservation sound. A multiline field sizes to its laid-out text, wraps included, from five to fifteen lines;
  a list or field too tall for the pane scrolls between the pinned title and buttons, and when even those do not
  fit, the whole panel scrolls. Drafts live on the slot owner, survive hiding and layout changes, and are not
  tree state; a remote handback restarts from the initial values.
  The hotkey key resolves through `AskNavigation.resolvedHotkey`, the keymap's per-layout `chordKey` rule
  (#769): an ASCII-capable layout matches the typed letter, any other the US-layout letter at that position.
- Optional `style` is `terminal` (default) or `gui`; invalid values return `unknown style`.
  Style selects ownership, default placement, and appearance. It has no separate read-back field.
- Optional `align` is `left`, `center`, or `right` (default). It aligns the whole button block, including
  the vertical fallback, in both styles. Invalid values return `unknown align`; it has no read-back.
- Both styles fit their content, capped at 90 percent of the anchor width and 72 cells.
  Narrow layouts wrap labels and use the vertical button fallback.
- Optional `width` fixes the panel width to an integer percentage of the anchor, 10...100, in either
  style. It replaces automatic sizing and has no read-back. Invalid values return `width must be 10 to 100`.
- Terminal buttons use padded labels and a dim fill from the theme foreground at low opacity.
  The active button uses solid foreground fill with background-colored text. Colors come from the theme.
- GUI style uses the picker's material, corner radius, and appearance handling, with system fonts,
  a headline title, secondary message, and native push buttons in a row. The active button is
  prominent in the accent color; destructive is tinted red and becomes prominent red when active. System colors only, so light and dark follow the picker.
- A terminal ask occupies `Session.askPending`, one per session, independently of the HUD/program
  overlay slot. A second terminal ask in that session returns `ask already pending`.
  A GUI ask occupies `PickController.pendingAsk`, sharing the window modal slot with pick. Terminal
  asks can coexist with GUI asks and picks. GUI asks participate in the shared window modal gates.
- Without `target`, terminal style uses the selected session in the requested window. An explicit
  unselected session is accepted without changing selection; its ask is hidden and pending.
  Terminal `pane`/`paneID` selectors can omit `target`. GUI style without `target` centers over the
  window's terminal area, excluding the sidebar. An explicit GUI target must be selected in its window;
  GUI pane selectors require it. Zoom/dashboard reject anchored GUI opens.
- A pane must be laid out by its session at open, independently of session selection. A live pane token
  overrides the role; an unknown token uses the supplied role or errors without one. `follow` raises
  the owning window without selecting another session. `ask.open` echoes the resolved role in `result.pane`.
- A terminal ask covers only its session or pane. It takes keys when that region is laid out, its
  session and covered pane are selected, and its window can receive input. GUI asks, picks, palettes,
  sidebar rename, and the quick terminal take priority. Active text editors retain input until they resign;
  palette dismissal ends editing before focus restoration. Clicking the covered region focuses its dialog;
  answering an unfocused ask does not pull focus.
- Terminal asks draw above program overlays, pane overlays, and the HUD within their region.
  A pane ask drops its shade over a shown session-wide program or page (`Session.askShadesFrame`).
  A session-wide ask draws above the scratch; a pane ask hides under it. Zoom and dashboard hide terminal
  asks without resolving them. Deselecting a session or hiding its pane also keeps the ask pending.
  Hidden asks own no input and return when their region is displayed. Geometry follows resize and the
  captured pane identity through swaps and survivor promotion.
- Terminal asks cancel synchronously before session close (hard or soft, single or batch), workspace
  removal (hard or soft), destruction of their exact target pane, window close/removal, or app termination.
  Undo restores the session without its ask. A session-wide ask survives a sibling pane closing while
  the session remains. GUI asks cancel on window teardown or anchor loss, including session deselection
  or loss of the anchored pane's identity or rendered role.
- Esc and Command-W dismiss the ask that owns input with `escaped`; while its editor composes, Command-W is
  consumed without resolving or closing anything behind it. `ask.cancel` and owner teardown
  return `cancelled`. Result/cancel use the exact global ask id; an explicit window must match its owner,
  including for retained results. Cancelling a retained finished result is a successful no-op.
- `ask.agent` (CLI `ask open --agent-question`) is `ask.open`'s arguments for an agent's own question, its own command so
  an older host refuses it and opens nothing. Terminal style with a pane only. `AppStore.openAgentAsk` holds it in
  `HeldQuestions` for the phone list (`CatalogQuestion` on the row) while a phone is paired and nobody is at a Mac,
  the rule phone alerts follow: neither this Mac nor an attached Mac is in use (`ControlServer.macsAway`) and, on a
  Mac, the hub counts the pane unviewed (`PresentationHub.viewed`); on agterm-server no client is attached to its
  daemon; and no phone has it open (`question.presence`). Otherwise `not presented`, nothing held.
  The reply's `token` goes with the call's next question, which is held by the same rule; a token the book never
  issued is refused. A phone
  answers with `question.answer`, through `question answer --pane-id`, which reads the answer as JSON on stdin so its
  text never reaches the host's argv. A hold is handed back, so the hook abstains and the agent asks in its terminal, when
  a Mac comes into use, on agterm-server when a terminal attaches to the pane, on a Mac's first key in it (`HeldQuestionKey`, which swallows that key), when a phone
  opens the pane, the session closes, the last phone is removed, the deadline passes, or the hook stops polling for
  `HeldQuestions.pollGrace`. The admission checks run again on each host's 2 s sweep. An attached Mac's keys reach the pty
  through zmx, so the host sends the held panes to viewers listing `question.held` (`PresentationHub.publishHeld`,
  the snapshot's `heldPanes`), and that Mac's first key in one sends `question.handback` instead of reaching the agent;
  the host acts on it only for a pane it holds in that viewer's session.
- `AskRegistry` indexes both live owner types. Open the owner's slot before registering the id, and retain
  the result before clearing the slot. Pending requests are never evicted. Finished results keep their
  owning window in one 32-entry cache across both styles, ordered by resolution. `PickRegistry` retains
  pick results separately.
- Blocking CLI output is `{"result":"answered","id":"yes","label":"Yes","index":0}` (plus `text` and/or
  `selected` for a form), `{"result":"escaped"}`, or `{"result":"cancelled"}`; index follows caller order.
  Exit 0 means answered, including a No button; exit 3 means escaped, exit 2 means cancelled,
  and exit 1 means failure. `--no-block` prints `{"id":"…"}`.
  One-shot `ask result` also prints `pending` and exits 1 for it.
- A session node exposes its session-slot ask as `ask: {id, pane?, remote?, replica?}`: a local terminal
  ask, or a handed-over ask of either style (see Remote sessions); `pane` is the current left/right role
  and is omitted for session-wide placement. Top-level `askPending` identifies the window's pending GUI ask.
  Each field is omitted when its slot is empty; forms add no tree field. App shutdown can interrupt polling.
  Ask emits no events; result and tree polling are its explicit event exemption.

## Reviews

- A review is agterm's own data: `ReviewRegistry` is its only writer, in `<state>/reviews/<id>/` (user-readable only), on the
  host that owns the session. It holds a copy of the document and its pictures, the cards and one `ReviewDraft` whose
  `revision` counts edits. A write the disk refuses stays in memory and reads `unsaved`; a submit is refused until it is saved.
- It fills an overlay slot as `HtmlSource.review(id, title:, format:)`. Text, markdown and diffs are `NativeReview` over
  `NativeTextPage`; `--render`, and every format on the iPhone, is the page in `agterm/Resources/review/`, driven by
  `ReviewPageBridge`. Both use `ReviewModel`, so a rule about editors, answers or endings belongs there and in no view.
- Notes on a rendered page float and move nothing by default, since room for every note would put side by side columns out of line.
  `data-agterm-noted` and `--agterm-note-height` let the page's own CSS make it, and pages rely on both names.
- Read-back: `htmlOverlays[].review`, with `text` or `markdownView` beside it as a page of that viewer has.
- An anchor is a line range, or path, side and range in a diff, never a shown row. `ReviewPlaces` finds the row.
- A review of a diff is laid out by `ReviewDiff` (one file at a time, no git headers), an ordinary diff is not: a change to
  one never reaches the other by itself. A line a card or note is on is never left out of the shown changes.
- Going to another file of a diff saves the open note first and stays when that is refused; `session overlay changes` and
  `files` do so on every review the native viewers draw.
- **A folder review** (`review open --folder DIR`) is a Files page with a review over it. An anchor has a `path` and no side.
  The tree is live; a file with a card or a note is copied into the review as its writer saw it, and always shows that copy, called
  "copy" in the bar, on every screen. `ReviewFiles` keeps the copies with the review, up to 64 MB, and `ReviewVersions` says which version a
  screen shows. A note names the version it was written on; a command's note goes on the copy, else on the version being
  edited or awaiting confirmation, else on the file as it is then.
  An editor already open on another version keeps its text and is told. Diff is off while an editor is open, and takes no notes.
- A markdown review has no line numbers and an ordinary viewer's numbers stay in text and diffs; Eugene's pick, 2026-12-26.
- A review ends in four ways only: a submit, a cancel, its session or pane gone for good, its window deleted. Hidden,
  moved, unclaimed, a closed window, a detached row, a quit and a lost viewer keep it open. Its place names its window, by
  which it is restored, cancelled and found. A viewer's `pageClosed` never ends it.
  `overlay close` cancels one over its own session, `overlay submit` is refused.
- **Over another session** (`review.move`): `Entry.place` stays the owner's, and `Entry.visit`, in memory only, is where it shows.
  Whoever places, sizes or hides a review reads `shownAt`; whoever asks whose it is reads `place`.
  Everything that takes the visited slot away brings the review home still open (`bringHome`), and nothing there cancels it but the
  user's Cancel. Visitors are found by session, never by slot, since one may still be on its way.
  `review move`, `review later`, `overlay close` (`closeVisit`) and a viewer's Later or close ask the screen for its text and are
  refused without it. Only a slot or session taken away is forced, and that records the loss.
  On a viewer it leaves through the page's own channel (`ReviewRequest.later`, `.close`), which names no session. The origin's
  word to take the page down can overtake its answer there, so a closing page waits for its own request first.
- A view can still draw an overlay that has left its slot. It gets its page from `viewPage`, which keeps none for such an overlay:
  one built there ran unseen and took a moved review from the page that showed it.
- **Gone for good on another host** is never read from a missing row, since the host may still undo the close.
  A server window waits until the session has been missing longer than the undo time, then pings: the `ack` proves nothing
  sent before it brings the session back (`RemoteCatalogMirror.closeQuestion`). A lost connection starts the wait again.
  A terminated attached row keeps its reviews in `WindowLibrary.attachedReviews` until its undo expires, or a minute after an
  undo made here ended without a row for it, and whichever row attaches the origin session again takes them.
  A refused undo counts the same: the host answers so too when another screen undid it, or when its save failed.
  An undo made on the host itself is not seen here, so it keeps them only when the session is attached again before that.
- A command applies to the draft as it is unless it names a revision; an edit from a screen carries the revision it saw and is
  refused as stale. A submit first flushes the screen that shows the review, and a flush that fails refuses the submit.
  Its `--answers` are checked on a copy of the draft and go straight into the saved answer, so a refusal leaves none.
- An open editor writes by itself (autosave, a flush, a move) only text typed since it last wrote, so a command's change to
  the same item stands; the user's own Save or Submit puts his text back over it.
- The session reads `blocked` while a review is open. That is derived in `agentIndicator`; rules that decide or rewrite a
  status use `reportedIndicator`, so no hook, clear or restore removes it.
- **On another screen** it needs the viewer capability `page.review` and follows the pane's lead like a page. It then
  shows on the screen leading its pane, the primary one for a session-wide review; one opened by a command on a viewing Mac over
  another host's session stays there. The editor queues changes within half a second, for the page's own serve stream
  (`ReviewChannel`). A move waits until the current screen has saved its open editor, a refused save calls it off, and the next screen's first read waits for the last text of the one before
  (`ReviewScreen.part`). An edit not yet
  confirmed may be lost when its screen disconnects; the next one warns unless the one before said all its text was sent.
  The device it was typed on remembers that too (`ReviewLosses`), since the host's mark may be used up before it reconnects.
- Commands on a viewing Mac that name a review it showed go to the origin (`runRemoteReview`), after its end too, except
  `review.move`, which is refused.
- **Security.** A review page has no general page bridge, and that bridge refuses `review.*` and an overlay submit or
  close aimed at a review. The bundled page's script runs in its own content world with page JavaScript off, and messages count
  from the main frame only. A rendered page loads once into a sandboxed frame: no script, no nested frame, every
  network load blocked by rule (embedded data still shows), every later navigation refused; without the rules it is not shown. Card text and markdown are escaped.
- `by` tells a screen's submit from `review submit`. It is no proof: a program on the socket can imitate a viewer.
- **A review agterm died opening is held** (`HeldReviews`, one empty file per review in `<state>/opening-reviews/`, on the Mac that draws it,
  remote reviews included). `HtmlOverlayRegistry.page(for:)` writes the mark before any viewer is built, so a new viewer is covered by itself.
  At the next start `HeldReviewPage` stands in and touches nothing of the text; `session overlay reload` and Open Again are the same step,
  and the failed load state with its error is the read-back.
  The mark goes only after the page has been open for a while, since drawing follows `loaded`, a folder's first file and a remote
  diff's whole files come later still, and a hidden page is never drawn. A quit clears the marks of its run and keeps the holds.
  A crash or kill in that time holds innocent reviews too, one click each.
- A size set with `overlay resize`, and whether it is hidden, are written with `ReviewRegistry.setPanel`: saved with a
  review over its own session, kept in memory for one over another.

## Status, notifications, and flags

- `session.status` accepts idle/active/completed/blocked, blink, auto-reset, optional sound, `#rrggbb`
  color, fixed shape set, and pane. Build a fresh indicator so omitted overrides clear.
  `ifIdle` makes a write on a non-idle row `StatusWriteResult.skipped`: ok, no change, stamp, event or sound.
  It is checked before pane precedence and records no pane activity.
- Validate sound before mutation and target playback. `default`/`beep` beeps; named system/custom sounds
  use cached `NSSound`. Without per-call sound, entering blocked may play configured default once;
  repeated blocked does not. Explicit per-call wins via `AgentStatus.effectiveSound`.
- Resolving an uncached name runs off the main actor, so `setSessionStatus` is async and suspends there.
  It binds the target BEFORE that await, so a slow lookup racing a selection change cannot redirect
  `active`, and `unknown sound` still outranks a missing target.
  On resume it revalidates liveness: a session whose window closed or that moved stores mid-resolution is
  rejected rather than written. Pane ownership and `wasBlocked` are read at the mutation, never across it.
  A configured blocked default resolves after the write and cannot delay or reject it.
  The accept loop still waits: `handleConnection` runs inline and parks on `runBlocking`, so a cold lookup
  delays later commands. That is the price of answering `unknown sound` in the response, not an oversight.
  Lookups use their own serial queue, never `playQueue`, so one slow name cannot hold up playback.
- Validate color and shape before mutation. [[notifications]] owns the shape set;
  derive validation/help from `StatusShape.allCases`. Idle accepts but does not render shape.
  AppKit and SwiftUI resolve through shared color/symbol helpers.
- `ControlEventPayload` and `EventFormatter.human` must include every override; human status prints color
  and shape. Tree reports state, pane, true blink, per-call color, and per-call shape only while non-idle.
  It reports `statusChangedAt` whenever it exists, including idle.
- `statusChangedAt` is `Session.statusChangedAt` as epoch seconds — a plain `Double`, since
  `ControlProtocol.swift` imports no Foundation. It shares the `ControlEvent.ts` clock so a poller can
  compare the two, and `setAgentIndicator` stamps it BEFORE the unchanged-indicator early return, which is
  what makes every set, including idle and repeated values, refresh the age. Automatic and manual clears
  also count. The timestamp is retained for a restored or promoted completion. See [[notifications]].
- Pane is left/right/scratch, nil meaning left. It controls pane-scoped keystroke clearing and GUI
  blocked/completed reveal. Control attention navigation changes selection only.
- Pane also decides PRECEDENCE, and every write but an `ifIdle` skip is accepted. `Session.paneActivity` keeps the
  last `active` each pane posted; any other status from that pane ends it. While a session is blocked, a write
  from another pane that is not itself `blocked` changes only that pane's activity: the block stays, unstamped,
  with no event, and its sound still plays. A hook's `active` must not erase the other pane's block. `blocked`
  from a second pane replaces (it is a real second request), and `idle` is NOT exempt (the bundled hooks emit it
  unprompted from their own pane). Otherwise a pane's completed or idle shows another pane's retained `active`,
  left, right, then scratch, so one agent's turn end cannot idle a row while another works. A single-pane session
  behaves exactly as before. `session.type` into the owning pane clears the block like a keystroke, an empty
  payload excepted. Two simultaneous blocks still collapse to one; see [[notifications]].
- Every path that ends a pane's status falls back the same way (`showRemainingActivity`): a keystroke clear
  (`AppStore.clearStatus(by:)`, which an interrupt in ANY pane uses to drop that pane's activity, forwarded to the
  origin when the row is bridged), teardown, promotion (the split's activity moves left), swap, a parent respawn
  (left and right dropped, scratch kept) and a selection auto-reset (only the shown pane's). Manual Clear Status
  and any idle `setAgentIndicator` drop every pane's, so a direct clear (agterm-linux's) leaves no cancelled work.
  A live origin status replaces an attached row's local activity, a local completed or idle from a pane the
  origin's active does not stand for leaves that active shown, and losing the stream shows the local activity left.
  `StatusWriteResult.refused` is never returned and stays only so agterm-linux's match on it compiles.
- `activePanes` on the session node reads back the panes in `paneActivity`, `[]` when none, so a caller can
  tell a pane's turn end from the row's. An attached row showing its origin's status reports the origin's list
  (`PresentationStatus.activePanes`), omitted when that origin sends none.
- `Session.paneAddress` owns `--pane-id` resolution for `session.text`, `session.type` and
  `session.restore`: a live token wins over `--pane`, an empty one counts as absent, and an unknown one
  without an explicit `--pane` answers `unknown pane id: <id>` rather than reaching a pane the caller
  never named. `session.status` alone keeps the plain role fallback. `session.text` and `session.type`
  report the pane they acted on as `result.pane`, the default-pane paths included.
- `session.type --pane-id` carries the token into the main pane's realize wait and re-resolves it before
  every probe. A pane that moved is typed into where it is, and one that is gone answers the unknown-id
  error, so a swap or a close during the wait cannot hand the keystrokes to another terminal.
- `surface.cursor --pane-id` takes a SESSION target (`active` or an id) and the token picks the pane.
  A surface id or `quick` beside it is refused, an unknown token always errors since there is no role to
  fall back on, and `result.id` is the resolved `surface:<session>:<position>`. `ControlActions` keeps
  the two-argument requirement and defaults the overload to refuse a token by name.
- Each tree surface node carries `paneID`, the live surface's token, omitted for a slot whose surface
  carries none (an overlay, or a pane whose surface is not created yet). A Live split hidden since a relaunch reports
  its identity while its daemon runs (the mail predicate): `msg` and `zmx.kill.pane` take it, and
  `Session.paneRole(forToken:)` resolves a surfaceless slot by its identity, so a command needing a surface
  refuses it rather than answering `unknown pane id`. `paneToken(for:)` keeps the daemon gate, the server's
  mail predicate. A token that matched a primary with no surface never falls back to the split.
- `session.status --pane-id` (#199) falls back to the role for an absent or unknown token and adds no
  read-back field: it reports only the resolved `statusPane`.
- Auto-reset clears both session entered and session left. Status renders on selected sessions too.
- `session.flag on|off|toggle|clear` is idempotent; clear ignores target and clears the store.
  Read `flagged`. `move` takes exactly one of `--before`/`--after`, checked in `ControlDispatcher+SessionFlag`,
  and any other mode refuses them; the app resolves the anchor in the target's store only, requires both
  flagged, and answers ok for an unchanged order. Read top-level `flaggedOrder`.
- `workspace.flag on|off|toggle` sets every session of the target workspace to one value through
  `AppStore.applyWorkspaceFlag`, the row menu's Flag All Sessions seam. `toggle` keys on
  `allSessionsFlagged`, the batch rule above, not a per-session invert. Read each session's `flagged`.
- `session.seen` clears unseen without selection/focus/status or persistence. Read nonzero `unseen`.
- `session.tint` and `workspace.tint` take mode `set` (a `TintValue`: a `TintColor` name or a `#rrggbb` hex stored
  lowercase, optional `tintOn` parts) or `clear`, which
  refuses a color or parts. `ControlDispatcher+SessionMetadata` parses both and the creation `tint`/`tintOn` on
  `session.new`/`workspace.new` before any action runs, so a bad value creates nothing. A set without parts keeps
  the row's own, else icon; `SidebarTint.recolor`/`place` own that rule for the CLI, the row menu and the palette.
  A workspace tint never colors its sessions. Persisted, never copied by duplicate, local to this Mac except on a
  remote window's row, where the server keeps it as a catalog field, as it does the flag; a server predating those
  fields leaves both on the Mac.
  `ControlActions` keeps the tintless `createSession` and `createWorkspace`; each tint overload's default refuses a tint.
  Hex is control-only: the row menu shows it as a checked Custom entry and has no picker. The agterm-linux fork
  calls the `TintColor` forms of `SidebarTint.init`, `recolor`, `AppStore.setTintColor` and `ControlTintUpdate.set`,
  so each keeps that signature beside a non-optional `TintValue` overload, which leaves a `nil` argument unambiguous.
  `session.info` markup keeps `TintColor`, names only.
  Read `tint`/`tintOn` on session and workspace nodes, omitted when untinted.
- `session.context set TEXT|clear` sets what a session is FOR, shown in the title bar. Read `context`.
  `set` requires `text`, `clear` forbids it, and the mode is required, so a raw client sending both or
  neither is refused. The server trims outer spaces and rejects a blank result, over 256 UTF-8 bytes, or
  any control character or line/paragraph separator (U+2028/U+2029 included); a rejected call leaves the
  previous value standing, so `clear` is the ONLY route to unset. Persisted, surviving relaunch and
  restore, and never inherited by `session.duplicate`. A set or clear that CHANGES the value saves, and
  emits `tree.changed` when the shown value changed; re-setting the same value does neither. The tree's
  `context` is the shown value: an attached row also shows its origin's context, and the Remote sessions
  section owns that rule.
- `session.info set TEXT|clear` sets one line drawn under the session's sidebar row ([[sidebar]] owns the
  drawing). `set` takes optional `markdown` and `hideAfter`; `clear` refuses all three and is the explicit
  clearing form. Each successful set replaces the whole value: an omitted `markdown` means plain text and an omitted
  `hideAfter` cancels an earlier expiry. `SessionInfo.make` validates and parses in the dispatcher, so a
  rejected set changes neither the line nor its deadline. The 512-byte cap is on the SOURCE, markup
  included. Visible text must be one non-blank line with no control character, checked after entities
  decode. Foundation drops an unknown `^[...]` attribute key and the fragment renders unstyled; lexing
  the source to refuse it would mean a second parser beside Foundation's.
- `hideAfter` reuses the HUD's validation and ceiling. Every successful set calls
  `ControlServer.armInfoAutoHide`: a positive duration restarts the interval, even with identical text,
  because the expected caller refreshes its line to keep it alive; zero or omission cancels it.
  It carries a per-session revision like `armHudAutoHide`. The clock is elapsed lifetime and
  runs while the display setting hides the line. `Session.onInfoDiscarded` cancels it at session, workspace
  and window teardown. A soft close drops a timed line in `AppStore.closeTimedInfo`, so undo
  never brings back a line whose time ran out.
- The line is runtime-only: never snapshotted, absent after relaunch, not copied by duplicate. A set
  does not save. It emits `tree.changed` only when the effective value changes. Read back `info` (the
  source), `infoMarkdown` and `infoHideAfter` (configured seconds, never a countdown), all omitted
  when there is no line, and populated from `effectiveInfo`.

### Progress

- OSC 9;4 arrives as `GHOSTTY_ACTION_PROGRESS_REPORT`; the C callback copies it into a `ProgressReport` and
  queues main, which calls the view's `onProgress`. `agtermApp.wireProgress` drops a report whose session no
  open store shows or whose surface no longer holds one of its slots, so neither a replaced surface's late
  report nor a soft-closed session's brings back a cleared one. The slots are `TerminalZoomSurface`'s six
  (panes, scratch, the session and pane overlays); a HUD is never wired.
- `ProgressBook` keys reports by `TerminalSurface.progressToken`, which follows the surface through a swap
  or promotion: the pane token, or for an overlay a per-surface token of its own. A pane with no surface (a hidden
  daemon pane written to, a mirrored report applied before mount) is keyed by the identity its surface will carry,
  through `Session.progressToken(of:)`, so pane teardown resolves the slot's token through it or
  `clearPaneProgress`, surface or not. An overlay never gets an
  `AGTERM_PANE_ID`, which would make it a mail and status recipient.
  Only `published` is observed; deadlines and queued percents are not, so a producer reporting
  hundreds of times a second cannot drive the outline. A percent-only change publishes at most once per
  100 ms per pane, leading and trailing; a state change, a clear and a focus change publish at once.
- Every path that drops a surface clears its token with one `ProgressClearReason`, or the bar outlives its
  pane: `remove` (`9;4;0`, and a full reset, which libghostty sends as the same remove), `expired`
  (`ProgressBook.lifetime`, 15 s after the last report, Ghostty's own figure), `exited` (`onExitHeld`, an overlay's
  held exit included, `respawnPrimaryPane`, `markSessionEnded` and a remote scratch's own exit; `handlePaneExit`
  otherwise reaches a close, promotion or reattach),
  `closed` (`releaseLeavingSession` for a hard or soft close, workspace removal and window close,
  `releaseScratchOwnedState` for a scratch close and `dropScratchDaemon`, `AppStore+Panes` split close and
  promotion, `closeOverlay`, `closePaneOverlay`, a pane overlay torn down with its pane, `dropOriginScratch`),
  `replaced` (`replacePane`, a scratch reattach, a restart, a catalog replacement, a
  catalog page replacing a program in its row), `link-lost` (`ControlServer+RemoteReconnect`, a remote scratch
  through `PaneLead.linkLost`) and `disabled`
  (`SettingsModel.clearProgressIfDisabled`, `progress-style = false`, which also drops new reports).
  A `cleared` event whose surface already left its slot names the slot it last reported from.
- Read back `progress` on `ControlSessionNode`, the published value per slot. The row shows only
  `AppStore.shownProgress(of:)`, the report of the terminal on top with no fallback to another one:
  `Session.progressSlotOnTop`, `topmostSurface`'s order read from observed slot state, since an overlay surface is not
  observed, or under a shown page the scratch while it stays visible (a floating page; a full one hides it), else the
  focused pane. A shown program overlay that never reported therefore hides the covered
  pane's bar (Eugene's pick), and a hidden one leaves it.
  `InterfaceElement.sessionProgress` hides the row bar alone; the tree and the event keep reporting.
- The `progress` event's transition treats set and indeterminate as one running state, so a switch between
  them or a percent-only change emits nothing; `EventFormatter.human`'s line is owned by `site/commands.html`.
- OSC from remote panes needs no transport: the sequence reaches a viewer in the pane's bytes and its own libghostty
  raises it, as OSC 9/777 do. agterm-server is an approved exception for OSC: no libghostty reads the PTY there, so
  its tree and events carry only API writes, and a fresh attach shows a program's bar only at its next report.
  Parity would need a zmx patch at the PTY owner. An overlay handed to another Mac as a job reports on the
  viewer only: the origin has no surface for it, so its tree and events never list that overlay (approved by
  Eugene), and its row keeps the uncovered pane's report.
- agterm-server holds a `--wait` pane inside the daemon's shell (`ZmxReplayScript.renderHolding`), which no exit event
  marks, so the server accepts writes to a held pane and its bar lasts until expiry; a Mac's held surface refuses
  through `childExitHeld`. Parity would need a hold marker in the three wrappers that the server observes.
- `session.progress` (`AppStore.writeProgress`, shared by the Mac and agterm-server) writes the same book under the
  slot's `progressToken`, so a program's report and a write replace each other. A pane id resolves strictly through
  `Session.paneRole(forToken:)`; overlay tokens are not pane ids. `progressWriteToken` is the liveness rule: a
  realized surface not held at its exit, else a pane whose daemon runs (`locallyManagedPaneIdentities` plus the daemon
  probe on a Mac, the pane token headless); a HUD, a page and an empty overlay slot have none. The Mac refuses while
  `progress-style = false`, since a caller, unlike OSC, can be told; the server has no such setting.
- A write to a pane publishes one `progress` frame (`PresentationProgress`, pane identity, scratch daemon identity,
  raw state, `remaining`) only when the token equals the layout identity, so an ordinary scratch beside a saved
  daemon stays local. OSC gets no live frame, its bytes reaching the viewer, but the snapshot lists every
  mirrored pane's entry (primary, split, a daemon scratch), whoever wrote it. The viewer applies by
  the mapped identity before mount, only while the mapping still names a current slot, capped at its own lifetime,
  last received wins, and after the snapshot's respawn effect, which replaces a pane held at its exit. The app effect
  drops it while `progress-style = false`. A write on a viewing Mac stays local.
- A write to an overlay slot holding a remote PROGRAM reservation goes to the job's owner alone as `job.progress`
  (`sendJobProgress`): a page, an ended job or one no helper has claimed answers `no running terminal`, a missing or disconnected owner and a
  dropped send the viewer-gone error, an owner without the kind `too old for this`. Nothing is recorded on the origin,
  which is this route's read-back exemption beside the job overlay's. The presenter matches the job across
  `overlayReplicas` and writes its realized, non-held surface.

## Message bus

- `msg.*` is dispatcher-only: `ControlDispatcher+Messages` validates, runs the `MessageBus.shared` operation and
  shapes the reply; `ControlActions` only resolves an address to a live pane, lists the `--all` panes and
  reports a queued message. A host without the bus answers `MessagePaneError.unsupported`, which refuses the
  whole command; only `.unresolved` becomes a per-recipient `unknown pane` rejection.
- A live pane is a realized surface with a parseable token, or, in a Live launch, a locally owned pane with no
  realized surface whose daemon the kernel finds (`AppStore.daemonProbe`): the one definition recipients, identities,
  `--all` and the tree's daemon-based `paneID` fallback share; a realized surface's token and `scratchPaneID` stay
  identity metadata, published whatever a probe answers. Such a pane's leader pid is recorded and checked on every mail access, a
  realized surface included, since its attach can still replace the daemon: an unknown probe refuses and drops
  nothing, an absent one (no socket at the pane's name) and a different pid drop the earlier mail first. A primary exit
  promotes a surfaceless split unless its probe is absent. The queued event routes by the recipient's canonical
  session and never re-probes. `ControlServer+Messages` resolves the session across
  every open store with `window: nil`, never the frontmost default, then asks `AppStore.messagePane`.
- An identity is `SESSION:PANE-ID` only and must be a live pane of that session, on send, read and ack alike.
  There is no fallback to a role or the active pane, and a stale or incomplete identity never becomes an
  anonymous send: the CLI sends without one only when neither `AGTERM_*` variable is present.
- Disposal is per site, never by pruning panes that look dead, since close-then-undo cannot be told from a
  live pane afterwards. `releaseLeavingSession` covers every session, workspace and window leaving; the
  other sites are `closeSplit`, `closePrimaryPane` (the departing primary only), `closeScratch`,
  `respawnPrimaryPane` and `session.restart` once the old program is gone, just before the new surface. The
  restart's wait for the old program lets other requests run, so an earlier dispose would hand mail sent
  meanwhile to the new program. A new lifetime boundary needs its own call.
- The `message` event goes out through the recipient's store, once per delivered recipient, so
  `window`/`workspace` are set; it never carries the body. Read back `pendingMessages` on the tree surface.
- `read --ack` removes its batch in one synchronous mailbox operation and answers `acked`. The CLI refuses to
  print unless `acked` names exactly the returned ids, and `--wait` repeats that same read rather than probing
  first, since a probe leaves a gap in which another reader drains the mailbox.
- agterm-server hosts its own bus. A headless store's live pane is a daemon-backed main or split identity or
  the `scratchDaemon`, so an ended row keeps only its scratch, and `markSessionEnded` is one more disposal site.
  A Mac remote row is refused by name: `MessagePaneError.detail` becomes `MessageRejection.detail`
  (`remote session`), a field rather than a new `Reason`, since a client decodes the whole reply.
  Local-to-server messaging is `docs/backlog/local-to-server-messaging.md`.
- Server mail reaches a Mac two ways. Counts ride `CatalogPane.pendingMessages` into `Session.catalogPanes`,
  rebuilt from each catalog entry and never part of the binding, so a count change attaches nothing; a server
  scratch reads back on the session (`scratchPaneID`, `scratchPendingMessages`), since the `surfaces[]` entry
  is a zoom address the server's scratch lacks. Each delivered pane is a `message` presentation frame to every
  viewer of its session, presenter or not, from a server or a Mac origin (`publishMessageQueued`), and the viewer
  emits the event on the row (`emitRemoteMessage`). Every other attached row reads counts from its presentation
  stream: a `mail` frame and snapshot field (`PresentationMail`, keyed by origin pane) replace
  `RemotePresentationState.mail`, and the read maps a local pane through the binding, a scratch through `originScratch`.
  A catalog-owned row keeps the catalog as its only source, so the two streams' orderings never meet in one cache.
  The origin publishes from `PresentationMailRelay`, one main-queue turn after any count-changing bus mutation,
  so no disposal site needs its own hook; the hub sends each viewer only a map that differs from its last.

## Keymap, config, theme, and sidebar

- `keymap.run` starts a custom command by exact name against the addressed session, through the
  palette's `ActionRunner.run` with that session in place of the active one. The parser keeps one
  command per name, so a name is the address; `CustomCommand.id` is minted per parse and never one.
  Ok means the process started: the command is detached, so its exit status is not the reply's, and a
  launch failure is an error carrying the reason.
- `keymap.run.pane` is `keymap.run` in the left or right pane `args.paneID` names, resolved by
  `Session.panePlacement`; a scratch or unknown id is refused. It is a separate name so an app predating it
  refuses the request instead of running in the focused pane; `agtermctl keymap run --pane-id` sends it.
- `keymap.reload` shares GUI reload and returns diagnostic count. `keymap.list` reports:
  resolved built-in actions and override state; live AppKit menu equivalents/menu/title/selector; path;
  custom commands with `repeats` and `errorHud` (booleans), `errorPosition` (canonical, default center), and optional
  `errorPane` (left/right, omitted for session-wide); diagnostics. Human rows show `--repeat` and opted-in error
  options. `repeats` is true, on an action or a command, only while its `--repeat` line kept a leader sequence.
  An action's `chord` is the menu key equivalent alone, so it keeps comparing
  against `menu`. The `alternates` array holds monitor-bound shortcuts and is omitted when empty.
  For pane focus it includes the physical Ctrl-1 or Ctrl-2 fallback in the current layout's spelling
  unless a resolved binding starts with that chord. The human actions column joins the whole set
  with `|`. Both halves are canonical kitty syntax, not
  the file's own spelling — only a custom command's `shortcut` is preserved verbatim. `overridden` compares
  the MENU chord alone, so an action bound only by alternatives reports an override
  exactly when it ships a default chord.
  The two chord sets may differ during deferred rebuild or collision.
  Host-free projection names arrow/return; represent AppKit globe as `fn+` even though grammar lacks it.
- `config.reload` shares GUI/Edit-overlay reload and returns Ghostty diagnostic count. Keymap and config are
  app-global and take no window.
- `hooks.reload` / `hooks.list` refuse a target or `--window` before any action. The user contract (file
  format, stdin/env delivery, queue, failures, reload) lives in `site/docs.html#hooks` and the read-back in
  `site/commands.html`; these are the implementation constraints. Hook identity is kind plus command text,
  never the line number, so `HookScheduler.apply` keeps an unchanged entry's child, queue and counters.
  Only process exit releases a hook's slot: a stdin delivery failure is recorded and bannered on the live
  run and never starts a second child, and `HookProcessRunner` reports `onExit` only after the child has
  terminated AND the `DispatchIO` cleanup handler has closed the write end. The scheduler's `onFailure`
  sink is the only banner source, one per hook until success or reload. `WindowLibrary.onControlEvent`
  fires after the ring append, so hooks and `events.read` see the same events; dispatch never waits on a
  hook, which is what makes a hook's own same-socket `agtermctl` call safe.
- `theme.set` operates on light and dark slots. Name/light aliases conflict; setting light preserves dark.
  Nil/empty means Ghostty built-in, while bare set clears both and disables sync. Dark enables sync,
  seeding missing light from current or Builtin Light; reserved `none` clears dark and sync but preserves
  light. Validate bundled names and return full post-state. Palette commits current appearance slot only.
- `theme.list` returns bundled names and plain or sync state. While syncing, omit plain theme and return
  light/dark. CLI marks active entries and includes `default ghostty`. Theme is app-global.
- `sidebar show|hide|toggle` is per-frontmost-window, persisted and animated from one root value.
  It shares titlebar, View, palette, and Control-Shift-Command-S behavior.
- `sidebar.mode tree|flagged|toggle` acts on `args.window` or the frontmost window through
  `setSidebarViewMode(_:window:)`, whose `ControlActions` default serves a nil window through the old form and refuses
  a named one. Every mode leaves a shown projection; `toggle` from one returns to the tree, even with nothing flagged
  (`AppStore.applySidebarViewMode`, which the GUI toggles share).
- `sidebar.projection.set|show|delete` keep per-window named session lists (`AppStore+Projection`, contract in
  [[sidebar]]). `set` resolves every target against the window's store and stores nothing when one fails; an equal set
  is a no-op with no `tree.changed`. Read back as top-level `activeProjection` and `projections` (live members, sorted
  by name). Projections are in memory only, a deliberate exemption from window restore and the remote view state: a
  script rebuilds them. They run locally against a remote window's store, never routed to its origin, and an
  agterm-server host refuses them (`HeadlessCommandPolicy`).
- `sidebar.flagged-layout flat|plain|tree|toggle` is APP-WIDE: no `activeStore` guard and no window target, since it
  writes the `FlaggedViewLayout` setting through `SettingsModel.setFlaggedViewLayout`, the seam the Settings
  picker uses, whose delta guard skips an unchanged value. `toggle` resolves from the effective setting, leaving `tree` for `flat` and
  either flat form for `tree`, and the response echoes the resulting layout in `result.text`. Read back as top-level `sidebarFlaggedLayout`
  on EVERY tree response, ordinary-tree windows included: `AppStore.controlTree` takes it as a parameter and
  `ControlServer.buildTree` passes the `GhosttyApp` mirror the sidebars render from. The legacy
  `controlTree(foreground:)` overload reports nil, meaning the host supplied none. An outside
  `ControlActions` conformer gets the unsupported-host default.
- `sidebar.density default|compact|toggle` follows the same app-wide contract through
  `SettingsModel.setSidebarDensity`; `toggle` flips between the two, and the read-back is top-level `sidebarDensity`.
- `sidebar.workspace-weight light|regular|medium|semibold|bold` does the same through
  `SettingsModel.setSidebarWorkspaceWeight`; the weight is required, and the read-back is top-level `sidebarWorkspaceWeight`.
- `sidebar.expand` and `.collapse` target optional open window, post object-scoped store notifications, and
  no-op under the flat flagged list. Collapse preserves/scrolls active workspace. GUI forms are frontmost only.
- `sidebar.width <points>` targets an optional open window, unlike frontmost-only `sidebar`:
  it is per-window state and new commands do not inherit that limitation. Clamps to
  `AppStore.sidebarWidthMin...Max` through `clampSidebarWidth`, shared with the drag and the `restore()`
  clamp, and ECHOES the stored width as `result.sidebarWidth`, following `session.resize`, without which a
  clamped request and an honored one both read as bare ok. The echo is the STORED, clamped value, never a
  measured realized width, which a host laying the divider out under its own rounding can differ from. The
  CLI preserves it without fixed-decimal rounding, so a caller comparing request against echo cannot read a
  rounding as a clamp. That comparison is NUMERIC: the echo is the Double's own description, so `300` comes
  back `300.0` and equivalent spellings are not string-equal. Non-finite points are refused CLI-side and dispatcher-side. Read live `sidebarWidth`
  on the tree top level only. `ControlActions` DEFAULTS this arm in a public extension rather than requiring
  it, so a shared-dispatcher host outside this repo owes no conformance change; that does NOT make such a
  host build unchanged, since adding a `Command` case breaks any exhaustive switch over it first.
- `workspace.focus on` replaces/enables; off removes and disables on empty; toggle clears sole applied
  target or replaces/enables; add inserts without changing enabled state. There is no membership toggle.
  Clear Focus loops off over members; `workspace.filter off` only suspends.
- Read membership independently as `focused`. [[sidebar]] owns the row-visibility contract it feeds.
  The control tree stays the unfiltered workspace/session model;
  never filter it to match what the GUI draws.
- `workspace.filter on|off|toggle` targets optional window, changes only enabled state, and refuses to
  enable empty membership. Read live top-level `workspaceFilter`.
- Focus/filter/mode/flag narrowing reselects the most recent visible session. Growing an empty visible set
  may also repair selection; flag clear and no-select creation do not.
- `workspace.collapse`/`.expand` persist model first, then post view-sync notification so hidden sidebar
  state is not lost. Coordinator updates tracked expansion under suppression. Read omitted/true `collapsed`.
- `workspace.new --collapsed` starts collapsed and does not reveal into focus membership. Plain create
  remains visible. On agterm-server no create sets the target: no ordinary command there would clear it again.
  `--after`/`--before` resolve only inside the placement window, as `session.new`'s do.
  Workspace adapters stay in `ControlServer+WorkspaceCommands.swift`.

## Tree and window read-back

- `version` and the tree's `app` are two projections of ONE `AppIdentity`, built once in the app target
  from `Bundle.main` and passed in. Nothing below the app target reads `Bundle.main`: a hosted test would
  see its own host bundle and the projections would drift apart. The same value feeds
  `SurfaceEnvironment`'s `TERM_PROGRAM_VERSION`, so the three can never disagree.
- `app.version` is the comparable number a cookbook recipe's minimum is checked against; `app.commit` is
  diagnostics and never part of that comparison. `app` is the only CONSTANT on the tree top level. It is
  absent from `window.list` because it describes the app rather than a window and duplicating it there
  buys nothing — NOT because a cache would stale it, which cannot happen to a constant. A caller with no
  tree uses `version`.
- `version` alone also carries `result.installed`, the bundle's on-disk version and commit, read through
  `AppIdentity.installed(bundleURL:)` on every request from the URL `ControlServer` was given.
  It parses the plist file because `Bundle` caches its info dictionary and would keep answering the
  running identity after a replacement. Absent means unknown, and equal metadata does not prove equal
  executables. It is deliberately not on the tree: `version` is the build preflight, and a tree copy
  would cost a file read on every poll.
- `version` also carries `result.updates` (`ControlUpdateStatus`) from `UpdateController.status`, Sparkle's
  `automaticallyChecksForUpdates` and `lastUpdateCheckDate` as epoch seconds; a build without a feed omits it.
  It is `update.check`'s read-back. That command is app-global (`ControlDispatcher+Update` refuses a target or
  `--window`) and runs on the network worker. Its initial check is never Sparkle's user-initiated one, whose
  no-update and error alerts are `runModal` and stall the socket until clicked: `UpdateController.checkFromControl`
  asks with `checkForUpdateInformation` (no UI, skipped versions filtered) and opens the window with
  `checkForUpdates` only for a find, whose refetch can still fail with that alert, after `willScheduleUpdateCheckAfterDelay`/`updaterWillNotScheduleUpdateCheck`, since
  rescheduling briefly marks a session running. Busy is `UpdateFlow.phase`, reserved before Sparkle's
  asynchronous start. An idle phase permits a probe only when Sparkle's `canCheckForUpdates` is true and
  `sessionInProgress` is false: both can be true while its permission question is open or a menu check shows
  progress, and Sparkle drops a probe during a session without calling back. An offer counts only from `standardUserDriverWillHandleShowingUpdate`,
  so a background download stays busy. An ok reply names the host (`gethostname`, never `Host.current()`, which resolves over mDNS),
  since a remote pane's socket can belong to another Mac; agterm-server refuses it by policy.
- `agtermctl version`'s `client:` line is HUMAN OUTPUT ONLY. `--json` stays the raw `ControlResponse` like
  every other command; a client-reported path in the protocol would be a field the server cannot vouch
  for. Resolve it with `_NSGetExecutablePath` + `realpath`, never `argv[0]`, and never print it after a
  server error.
- A keymap- or palette-launched process inherits the APP's launch environment, not a surface's, so it has
  no `TERM_PROGRAM_VERSION` (`ActionRunner` merges `ProcessInfo.processInfo.environment` with the
  `AGT_*` context only). That is why a recipe preflight uses `agtermctl version` rather than the variable.

- `splitCwd` reports `cwd(for: .right)` while `hasSplit` is true, shown or hidden. It falls back from
  the last reported split cwd to its restored initial cwd, then the primary effective cwd. Omitted without
  a split or on older servers; it is model read-back, not a fresh process query. `title` stays the raw
  primary OSC title; exposing `splitTitle` is deferred.
- `scratchCwd` reports `cwd(for: .scratch)` while a scratch surface exists, shown or hidden: its last reported
  or start directory, else the primary effective cwd. `closeScratch` clears it with the surface.
- `window.resize` echoes the applied frame size after `setFrame`, rounded to integer points like
  `window.list` geometry, as `result.width`/`result.height`. Human output is `W H`.
- Session nodes include foreground/split foreground argv, idle shell basenames, background spec, overlay
  size, pane overlays, split axis, split ratio, split focus, status fields, flag, unseen, restore pins,
  surfaces, `realized`, `backedByZmx`, `remoteHost`, and `liveAttribution`/`splitLiveAttribution`.
- `foregroundShell`/`splitForegroundShell` name the RECOGNIZED shell HOLDING a pane's foreground, present
  exactly when that pane's `foreground` is absent because a shell holds it.
  For a pane that EXISTS, neither field means agterm could not determine the foreground state — a bare nil
  foreground alone conflated the two, which `cookbook/park-and-resume` documents as a data-loss limit: an
  unreadable pane is parked as idle and replayed as a plain shell. Consult `hasSplit` before interpreting the
  split pair: with no split pane both are absent because there is no pane, and `hasSplit` is itself omitted
  when false. Do not make `hasSplit` always present to compensate.
- The pair is NOT proof of an interactive prompt and must never be treated as permission to type. A builtin
  such as `read` or `vared`, and a shell loop, run inside the shell process, so argv stays the shell's and a
  pane blocked on input is indistinguishable from one at a prompt; libghostty exposes no OSC 133 mark, so agterm
  has no prompt signal to offer instead. This is why the field says `foregroundShell` rather than naming
  idleness. Recognized is `CommandRestore.knownShells` plus `$SHELL`; a shell outside both reports in
  `foreground` like any program, and widening that set is NOT the fix — `paneForeground` is the one
  classifier behind both the tree read and the restore capture, so it would change what restore re-runs too.
  The basename comes from `stripLoginDash(argv)[0]`, in that order: `basename` splits on `/`, so it drops the
  login mark from `-/bin/zsh` but keeps it on the bare `-zsh`.
- `remoteHost` names the machine an attached session comes from and is omitted for a local one. It is
  saved with an attached row and set again at relaunch (Remote sessions owns that), while a remote window rebuilds
  its rows from the server's catalog with both remote fields set.
  `remoteSessionID`, on the node and on `remote.opened` / `remote.closed`, is the origin's id the row shows.
  A remote window's row carries it too, equal to the row's own id; a re-attach hook skips those rows by their
  window's `remote` node, since the window restores them itself.
- `backedByZmx` on a session is true only when every existing primary/split pane is currently backed.
  Primary/split entries in `surfaces` report their own Boolean; scratch and overlays omit it. Older servers
  omit both levels. There is no sidebar indicator.
  A pane hidden since launch has no surface yet and reports its realized sibling's backing, the launch
  disposition it attaches with once shown; otherwise `zmx tree` drops a session with a hidden split (#762).
- `liveAttribution`/`splitLiveAttribution` report the observed responsibility attribution of a local Live
  pane's leader process, probed from `sessionLeaderPIDs`: `supervisor`, `app`, `orphaned` or `unknown`,
  from `SessionHost.place`. Omitted for a non-Live or remote pane; the split field covers a hidden
  split. `liveHostStale`/`splitLiveHostStale` are true for a `supervisor` pane whose host is not the current
  key's, omitted otherwise. `windows.md` owns the host lifecycle behind them.
- `realized` reports the MAIN pane's `TerminalSurface.isRealized`, populated host-free in
  `AppStore.controlTree` (no app closure — `isRealized` is on the protocol) and false for an empty slot, so
  only a server predating the field omits it. It exists because `session.new` answers `ok` for a model
  insert while libghostty refuses to create a surface with the display asleep, leaving a scheduled job's
  session unrealized until the displays wake (#416). It is the main pane because that is what `--command`
  spawns on and what `session.type`/`session.text` address by default; per-pane liveness stays with the
  `fontSize`/`splitFontSize`/`scratchFontSize` triple, so do not add a second per-pane spelling.
  `agtermctl tree` tags the row `(not realized)`, beside `(split hidden)`. Foreground shares the
  restore capture's pid/sysctl/host-free extraction but adds one step the capture must never take.
  libghostty's foreground pid is `tcgetpgrp`, a process GROUP id, and a pane with no job-control shell
  leaves its program in the group led by setuid-root `login`, whose argv `KERN_PROCARGS2` refuses. The tree
  read (`ForegroundProcess.running`) descends to the leader's own CHILDREN, lowest pid first, so a
  `--command` pane reports what it runs while a pipeline sibling under `sudo` and a post-pid-wrap
  grandchild stay out; a group whose leader already exited has no parentage to test, so every survivor
  qualifies. The capture (`.command`) stays leader-only, because a non-nil capture sets `hadForeground`,
  which preempts `initialCommand` in `restorePlan` and would drop the exec path.
- Top-level tree includes idle/auto-follow, attention-includes-active, attention-across-windows, live sidebar visibility/mode/width, workspace filter, quick
  visibility, zoom, dashboard, pick, GUI ask state, and `canGoBack`/`canGoForward` (nil headless: agterm-server
  keeps no history). Prefer live tree sidebar state over cached window list.
  `sidebarSelection` is the multi-selection's read side, nil headless; it has no setter, since the sidebar owns it.
  `sidebarWidth` is tree-only: nothing needs width discovery across windows, which is all the cached
  `window.list` copy would add.
  `quickVisible` and a `quick` `zoomedSurface` are APP-level, so every projected window reports the same
  value for them; the rest stay per-window.
- Window nodes include open/active, open-store sidebar/auto-follow, geometry, fullscreen, zoomed, minimized.
  Closed live fields are omitted. Geometry is top-left display-relative y-down and round-trips move/resize.
- Window list is cached. Refresh after commands and frontmost/sidebar/attachment/move/resize/fullscreen/
  minimize changes. Ignore `Notification` payloads rather than carrying non-Sendable values into main actor.
  Minimized is live-only; restoration always reopens unminimized.
- Exact window behavior, readiness, cache ordering, and GUI interaction are owned by [[windows]].

## Restore commands

- `restore.capture` fills those same captured main/split slots on demand, from every open window's live
  panes, saves immediately, and captures a hidden split only while it is zmx-wrapped and its backing surface
  exists (a Live launch set to rerun next). It is app-global. It reports the slots it
  actually WROTE in `result.count` plus its own `result.text`; counting the slots afterwards instead would
  read a stale split capture as a fresh one. It runs only when `rerun` is configured for the next launch;
  configured `none` and `live` refuse and name that mode. This is the one place the API does not follow
  `session.restore`'s note-and-succeed behavior: see [[settings]] for why the two differ. Unlike a
  `ForegroundAutosave` sample, it keeps a program running outside its pane's directory.
- `restore.clear` clears captured main/split foreground commands across open windows and saves immediately.
  It never clears durable `initialCommand`; it is app-global and works in every mode.
  In `rerun` and `live` it lasts only until the next `ForegroundAutosave` pass or exit capture; see [[settings]].
- The captured slots are deliberately NOT a read surface: neither command exposes what is armed, and the
  tree's `foreground`/`splitForeground` answer from the LIVE process, never from the slot. They read nil for
  an armed capture whose command has since exited, and nil again in the pre-mount launch gap where the
  pending slot is armed and no surface exists yet; the opposite pairing, a live command with nothing armed,
  is the ordinary mid-run state. `result.count` answers for the one call that wrote it and nothing else.
  BOTH commands therefore acknowledge only a checked save, since an ok over a failed write leaves state no
  caller can read back. Whether the slots become readable is a decision for `restore.capture` and
  `restore.clear` together, never bolted onto one of them.
- `session.restore` pins what a pane runs on the next launch, or when its closed session or window is reopened, for discussion #264:
  - nil/unpin/clear uses capture;
  - empty/pinNone/none forces plain shell and suppresses capture plus initial command;
  - command/set types that shell line.
- Pins persist and repeat each launch until changed, but never affect the live shell. Keep persisted
  `restoreCommand`/`splitRestoreCommand` separate from one-shot pending slots. Only `session(from:)`,
  which rebuilds a session at launch and on every reopen, copies pins to pending; factories take-and-clear pending. Never let factories fall back to persisted values.
  A pin write that lands sets pending to `""` on a restored pane whose shell has not started, so neither the replaced
  line nor its capture or creation command runs there. A soft close drops an armed line but keeps that `""`.
- `CommandRestore.restorePlan` owns precedence. Honor the immutable `rerun` launch mode, bypass
  denylist for deliberate pins, and type text verbatim. Document that persisted shell code may enter
  history and must not contain secrets.
- A Live pane takes its pending pin in `ZmxLaunch.surfaceSeed` with the same precedence over capture and
  creation command, as a create-only payload: an attach to a surviving or suppressed daemon consumes it unrun.
- Reuse command/mode/pane/paneID. Validate mode, required set command, no control characters including tab,
  maximum 1024 UTF-8 bytes, and left/right/scratch. Shell metacharacters are allowed.
- Pane ID resolves first. Unlike status, unknown pane ID without an explicit pane errors to avoid writing
  main accidentally. Reject scratch and right without a split.
- Save checked and roll back memory on failure; report that the previous value remains. This durable shell
  payload must never acknowledge an unsaved clear. In `none` mode, successful set and none save policy for
  a future rerun or live launch and return a note naming the active mode; clear works without a note in every mode.
  None of these commands opts one session out of `live`.
- Promotion moves persisted and pending right pins to main; split close clears both. Soft-close paths clear
  pending before retaining objects; duplicate copies neither.
- Seed pending only in `session(from:)`. Seed split pending state when the snapshot restores
  a shown or hidden split. A hidden split keeps its identity and pin until its pane is shown.
- Tree reads persisted pins, including empty string, never pending state.

## Recent Closed commands

- `recent.list`, `recent.open` and `recent.clear` drive File ▸ Open Recent. `recent.list` is the
  read-back for the other two; the list is app-global, so no tree or window node repeats it.
- `recent.open` restores through `WindowLibrary.reopenRecentClosedOutcome`, the menu's path, so a session
  still pending its close is undone in place and `restoreDestination` may pick another window than the
  requested one; the reply names the actual one. It neither raises nor focuses that window, and it skips
  the menu's `uiActionsEnabled` gate, like every other socket command that selects.
- A Mac remote window's `recent.list` answers from its catalog's per-window `recent`, and its `recent.clear` is
  `RemoteOperation.clearRecent`, run by the origin with `clearRecentClosedItems(inWindow:)`: the origin's own
  `--window` forms keep meaning its app-wide list, and `RemoteCatalogActions` owns the choice so the menu and the
  CLI cannot diverge.
- `complete` and `recent.clear`'s ok are read from the reloaded list, never from the call:
  `RecentClosedStore.save` logs a failed write and returns, so a restore can finish with its entry still
  on disk. Restore coverage only decides whether removal is attempted.

## Restore mode and the zmx group

- `restore.mode` reads the policy bare and writes it with a mode argument. The status carries five fields
  because two "requested" values exist once the mode can change mid-run: `configured` is what the NEXT
  launch will ask for, `requestedAtLaunch` what THIS one did, `active` what it got. `restartRequired` is
  derived from the first two rather than reported separately, so no producer can disagree with it.
  `unavailableReason` appears ONLY when live was actually requested and refused — `RestoreLaunchDecision`
  carries a probed reason even under `none`/`rerun`, and reporting it there tells a rerun user their shell
  is unsupported for a mode they never chose.
- Modes and every zmx enum travel as raw STRINGS. `RestoreMode`'s decoder is deliberately lossy so a
  settings file from a newer build is not discarded, and reusing it on the wire would make a stale CLI
  print a future mode as `none` — the mode whose next launch reaps every daemon. The dispatcher parses
  strictly instead and refuses an unknown mode by name. Same reason the zmx states are strings: a strict
  enum would make one future value fail the WHOLE response.
- Setting the mode changes no running pane, only what captures follow, and that is not a shortcut: a pane is wrapped in a daemon
  or not at the moment it is created, so no setting can retrofit a running shell. The host rolls memory
  back on a failed write, following `AppStore.setRestoreCommand` — acknowledging a policy the disk
  rejected promises a next launch that is not coming.
- `restore.mode` is a deliberate read-back EXEMPTION from the state-setting rule: it reports through its
  own bare read and as `zmx list`'s header, not through a tree or window node. The mode is app-global and
  latched per process, so a per-window node would repeat one constant on every row.
- The zmx commands need a running instance. Only the app can join live stores, pending-close records,
  checked closed-window snapshots, the directory-versus-index comparison and the observed daemons into one
  answer; a standalone reader sees neither pending-close nor live-model state. There is no app-down path
  and no hybrid fallback, which would report a weaker truth under the same command name.
- `zmx.screen` reads a daemon by the NAME `zmx list` prints, never by session: the session resolver sees
  only open stores, and closed-window and unindexed daemons are the point of the command. It is not a
  `session.text` fallback, whose default is the pane's own scrolled viewport; a daemon has no scroll
  position and answers at its last leader's grid. It attaches nothing and moves no lead.
- `zmx list` is the primitive; `prune` and `kill` act on rows it has already explained. Rows are the UNION
  of observed daemons and expected claims, so a leaked daemon and a pane whose daemon vanished are both
  visible. `state` is claimed/orphan/unknown/conflicted/pendingClose/foreign and `observation` is
  running/unreadable/absent — separate, because `clients == nil` alone cannot tell a gone daemon from one
  zmx failed to read. A closed window's panes are claimed with ZERO clients: that is the resting state,
  not a leak, so the client count alone never implies an orphan.
- The claim walk never writes. It is its own non-mutating pass rather than `PaneIdentityInventory.upgrade`,
  which mints missing identities and whose every caller saves; a missing identity makes the walk incomplete
  instead. It enumerates `windows/*.json` and compares against the index, because `bootstrap()` only scans
  the directory when `loadIndex()` returns nil — a valid-but-stale `windows.json` would otherwise leave a
  surviving window file unread and its panes reading as orphans. A directory it cannot enumerate is
  incomplete, never empty.
- `prune` is conjunctive: complete inventory, conflict-free ownership, an identity no pane claims, and a
  daemon observed detached. It is CHECKED AND REVALIDATED, never atomic — pinned zmx has no
  kill-if-detached, `--force` is consulted only when the connection fails, and a successful connection
  kills regardless of clients. So it re-lists immediately before mutating and drops anything that gained a
  client; a client attaching from outside agterm in the remaining gap can still be terminated, and the docs
  say so. It never passes `--force`, whose failed-connection branch unlinks a socket and exits zero,
  possibly leaving a live unresponsive daemon unreachable by name. Success counts ONLY the exact
  `killed session NAME` line, which zmx prints after draining to EOF.
- `zmx kill` requires an explicit target, pane and `--force`, and the dispatcher refuses without any of
  them before the host is called. Not because other close commands are recoverable — `session.close` is
  immediate by default and `session.split.close` has no Reopen path — but because this destroys a backend
  process reaching a claim no window shows and every client attached to it. Resolution runs against the
  INVENTORY rather than `ControlTargetResolver`, which searches open stores only; `--window` scopes the
  claims before the session resolves. `absent`, `unreadable`, `pendingClose`, `unknown`, `conflicted` and
  `foreign` rows are all refused.
- `zmx.kill.pane` is `zmx.kill` pinned to the pane token in `paneID` (CLI `zmx kill --pane-id`): it refuses
  `pane <id> is no longer the <role> pane; nothing was killed` when the role resolves to another pane. A wire
  command of its own, never a field on `zmx.kill`: an older app drops an unknown field and would kill whatever
  holds the role, while an unknown command fails to decode and kills nothing. The CLI maps that to
  `the running app is too old for a pinned pane kill`.
- After a successful kill the app marks the surface's exit handled through the existing
  `didHandleProcessExit`, never a parallel flag, and only AFTER the kill so a failed one leaves the natural
  path working. It then runs `agtermApp.handlePaneExit`, which owns the model transition plus the refocus
  and publishing a parent's respawn to its viewers; a store-only transition skips both.
  `alreadyFinalized` threads down the close chain so the teardown does not ask zmx to kill a name already gone.
  The suppression is gated on `backedByZmx`: a requested-live launch that fell back keeps its
  claimed daemons while each pane runs a plain shell, so an ungated kill would close a pane that never
  attached to what it destroyed.
- `zmx.reset` is Agterm ▸ Reset Live Sessions… without the dialog, and both run `LiveResetCoordinator`.
  The dispatcher refuses without `--force` before the host; the coordinator then refuses, in order, when
  Live is not both the configured and the launched mode, when the listing failed, when the claim walk is
  incomplete or claims a pane twice, and when no pane is selected.
  `LiveReset.select` in agtermCore joins `paneClaims()` to the listing; the dialog counts distinct sessions
  and the reply carries `result.liveReset` (sessions, panes, pending, and `outdated` and `staleHost` sessions
  when any) plus the dialog body as `text`.
- A pane is selected for one of three reasons, carried on each marker target. `outdated`: its daemon's
  `created=` from `zmx list` is before the launch's `ZmxBuildRecord` cutoff, whatever its attribution, which
  is what reaches supervised panes still running a zmx from before an update. `unsupervised`: otherwise, an
  orphaned or app-attributed leader. `staleHost`: otherwise, a supervised leader whose host is from an earlier
  helper build or login session. The first reason that applies is recorded.
- `ZmxBuildRecord` is `zmx-build.json` in the state directory. The build phase copies `.zmx-build-stamp` into
  the bundle as `Resources/zmx/BUILD`; `restoredRuntime` compares it with the record before
  `LaunchOrchestration.run`, dates a different or missing id at the current whole second (zmx's `created`
  resolution), and hands the cutoff to the consumer and the control server. Every app update replaces and
  re-signs zmx, so a file time would flag every session after every update; only an id change moves the
  cutoff. The first launch with no record treats every existing session as outdated once. The cutoff proves
  only that a session predates the recorded change, so user text says "predate the last Live sessions update",
  never that it runs an older zmx. No bundled id means no cutoff and no outdated selection.
  The connection thread quits only after it has written the reply to THAT request, decided from the
  request being `zmx.reset` and the response being ok, never from shared state: remote workers write
  other replies in parallel and must not quit the app. A reply that could not be written leaves the reset
  pending for the menu or a later request.
  The quit writes `live-reset.json` in the state directory only after the exit capture ran and the
  checked snapshot save succeeded, then spawns the relauncher; a relauncher that cannot start removes the
  marker. The next launch consumes the marker before any kill and only NARROWS it: a target is killed when
  it is still claimed, still listed with the same leader pid, and still qualifies for its reason (created
  before the cutoff; orphaned; on an earlier host, or orphaned since that host ended); gone restores normally;
  anything else is skipped. `consume` accepts marker versions 1 to 3, and a version-1 target reads as
  `unsupervised`; version 3 added `staleHost`, so an older build discards such a marker. Every selected leader is polled whatever the batched kill reported, and a
  survivor's pane gets neither its replay nor its durable command at that launch.
  A confirmed reset arms and skips the quit alert only while Live is still both modes
  (`armablePending`): a mode change after confirmation leaves the next launch unable to suppress a
  survivor's ordinary seed. A launch that did not get Live discards a marker it finds without killing.
  The listing and the batched kill are clamped to the remaining budget, and a batch that cannot start
  before the budget expires leaves every selected pane suppressed. The Help item shows a refusal in user
  words through `presentRefusal`; only a cancel is silent.
  Read-back is `liveReset` on the tree top level and the `zmx list` header, omitted when nothing is
  pending and no launch consumed a marker. Each `zmx list` row carries `outdated: true` for a daemon created
  before the cutoff, omitted otherwise. XCUITest exemption: the command quits the app, so its
  coverage is hosted and package tests plus the isolated acceptance run, like `restore.mode`.

## Remote sessions

- `zmx.tree` lists another Mac's attachable sessions and `zmx.attach` opens one of them here. `zmx.attach`
  imports one session, its split included, and `zmx.attach.group` a top-level session with its companions;
  attaching a whole workspace is out of scope, and several remote
  rows may sit side by side.
- `session.remote.new` creates a session on another host and attaches it into the destination window's current
  workspace; it is its own wire command for the older-app reason companions are. `RemoteSessionCreate` parses it and
  builds the origin argv with each value joined to its flag (`--cwd=DIR`), so a value starting with `-` is never read
  as an option. Discovery is strict, unlike Open Remote Window's: `RemoteSessionCreate.originKind` takes only a
  `macCatalog` with `live: true` or `headless: true` and refuses anything else before creating. The destination
  (store, workspace id, name) is captured before any picker or ssh wait and rechecked at placement, never retargeted.
  `createRemoteSession`, shared by the GUI and control, runs the create once; an unattached session is named with
  `zmx attach HOST ID`, and an undecodable reply is reported as an unknown outcome, never resent. It is in `localOnlyCommands` and `waitsOnNetwork`, and agterm-server
  refuses it as a command that makes a Mac viewer.
  `noSelect` lands the row unselected through `RemotePlacement.select`. `workspace` names an existing ORIGIN workspace
  by id or `root` in place of `workspaceName`, never with it, and the origin argv then carries no `--create-workspace`.
  An older app refuses both fields, since its parse rejected them.
- `remote.list` reads `remotes.conf` and marks this Mac's entry `self`: `RemoteSelf.isSelf` matches the `ssh -G`
  hostname, or an address it resolves to, against this Mac's names, interface addresses and loopback, and requires
  the `ssh -G` port to be one this Mac's sshd listens on, so a forwarded loopback port stays remote.
  `RemotesWatcher` runs the gatherer on a thread off the main actor at each file change and on `RemoteLinkObserver`'s retry,
  publishing entries with their flags, and `configuredRemotes` drops self entries for the File-menu pickers.
  App-global (`ControlDispatcher+Update`), in neither remote routing list, so a remote window frontmost still gets
  this Mac's file. It is in `waitsOnNetwork` because its reply waits for a pass still running. agterm-server
  refuses it by approved exception: a server has no `remotes.conf`.
- Every Mac path that can start a program in an origin pane it then attaches sends `ControlArgs.attachPending`
  (CLI `--attach-pending`): a remote session or terminal companion create with a command, Duplicate as Companion,
  and `RemoteOperation.attachesPane` and `AttachedForward.attachesPane` (restart, a scratch with a command); other
  paths that start only a plain shell send none. An attached row's `session.split` sends it in every mode for its focus
  effect: a Mac origin then leaves its focused pane alone, as it does for a remote window's split.
  A restart of a pane the window's deck does not lay out sends none either (`Session.rendersPane`); zoom and the
  Dashboard are not counted. agterm-server binds it per request (`AttachIntent`) and starts a pane running a program, never a plain login shell, with `ZMX_HOLD_UNTIL_ATTACH`
  (`ServerPanes.attachHoldSeconds`, 30 s); a Mac origin holds nothing, since its panes attach locally. A create
  without it starts at once.
- Reopening an attached row's session or an entry of a remote window sends it too: a Live-mode Mac then sets
  `Session.hiddenSplitToStart` on every session the reopen brought back with a hidden split
  (`ControlServer.startHiddenSplits`), and the deck starts that shell unseen
  (`unrealizedSplitBehindPrimary`). `zmx tree` lists a session only once every pane runs, and a remote window shows
  "Ended on HOST" in a split that does not run.
  An attached page companion's reopen also covers its already open parent, since `RemoteTree` lists a page only
  with its parent; a terminal companion attaches alone and leaves the parent as it is.
  A plain `recent.open` leaves the split's shell, and the command it replays, until the split is shown.
  It is a timing request with no state, so it has no read-back; on `session.split` its effect reads as `splitFocused`. An older server drops the field and starts
  its program at once, an older Mac leaves a reopened hidden split unstarted, so an attached row's reopen times out;
  a stale far `agtermctl` refuses the flag before sending, and only that `refusedArguments` reply is rerun
  once without it (`ControlServer.runRemoteControl`; `RemoteCatalogActions.send` keeps its operation id).
  `site/docs.html` states what a user sees: `#remote-sessions-row` for attached reopens, `#remote-window` for
  server startup.
- A row carries what a PICKER needs, not only what attach needs. Without that a caller has to run a second
  ssh and join `agtermctl tree --json` by session id, paying another authentication for data the walk
  already held and discarded. The exact fields are below, plus the far node's non-idle
  `status`/`statusColor`/`statusShape`, which File ▸ Attach Remote draws on its rows.
- A remote pane is an ORDINARY command surface whose command is ssh. There is no new surface kind, no new
  lifecycle and no remote daemon ownership, so closing locally tears the surface down, ssh dies, and the
  far-side daemon survives. Only the origin's own control API ends something there (next bullet).
  `Session.remoteHost` is model metadata, and persistence, ownership, icon and factory routing all read it.
- A request on a row attached from another host whose effect belongs to the origin runs THERE, through
  `ControlServer.attachedRoute`: `session.terminate` (`session close --terminate`; a local or server window row
  closes as `session.close` does), `session.restart`, a pinned `zmx.kill` (`zmx.kill.pane` on the origin's pane
  token), Convert to Companion, Duplicate, `session.split`, `.split.close` and `.split.close.pane`, `session.scratch`, and
  `session.restore` (refused for an agterm-server origin with `agterm-server keeps every pane running`, as on a
  server window's row). `AttachedForward` owns each origin argv, run once through `RemoteSession.controlCommand`
  from a worker: never retried, never done locally instead, and an answer that does not decode is reported as
  unknown. An origin refusing the command or a field is `the agterm on <host> is too old for this`. The GUI
  paths share the route through `AppActions.forwardAttached`. A request the dispatcher's own argument checks
  refuse (`ControlDispatcher.refusesArguments`) is never sent and gets the dispatcher's words; a pane token must
  name a pane of the origin's layout, and a pinned kill sends the role that pane holds on the origin. A batch
  terminate sends one close per origin and closes here, in every window, only the rows the origin reports in
  `closed` (`AppStore.closeExactly`), so a companion it did not end stays at top level; a partial result names
  what failed and what closed. A bare Close Split goes as `session.split.close.pane` with the origin's token of the
  pane shown on the right here, since Swap Panes on this Mac leaves the origin's order alone; with no split here it
  runs here. Restart is forwarded only to an origin advertising
  `PresentationHub.restartRespawnKind`, and its receipt names this Mac's pane.
- The viewer attaches what its origin adds after the attach (`applyRemoteLayout`, `RemoteAttachLines`): a pane in
  the layout with no mapping, into an empty split slot, including one a removal frees later
  (`attachOriginAdditions`, which then orders the pair as the saved layout does), and the scratch the layout names
  while `scratchShown` says so. A replica closed here keeps its mapping, so no layout or reconnect attaches it again.
  Only a split request from here that the origin carried out does (`AppStore.grantExpectedSplit`): it applies the saved
  layout again, since an origin already showing the split publishes nothing, and the new mapping replaces the old.
  A toggle goes out as `on` or `off` by what the row shows (`splitMode`), never as `toggle`. The first split to arrive
  after a user of this Mac asked for one (`AppStore.expectSplit`, set before the forward since the layout can beat the
  reply) claims the lead and goes through `focusSplitPane`; a relayed request claims neither, and a refusal, an unknown
  outcome or a dropped stream clears the request. The origin publishes a pane before starting it, and an
  attach that came first would create its daemon with the guard, ending the origin's own client too. So these attaches,
  and every reattach or relaunch of a pane its Mac origin can still start (`RemotePresentationState.originMayStart`) or of
  a scratch that origin's last layout lists, wait on the origin for the daemon's socket (`attachCommand(awaitsDaemon:)`), with no limit. After 2 s the wait reports
  `RemoteLinkNotice` `:waiting`, then `:started`: `RemotePaneNotice` shows it, the surface node reads `attachWaiting`,
  and the pane counts as held, so a removal closes it. A relaunched origin refuses the stream of a session it lost
  without `ended`, so a pane that starts to wait with no stream up, and each stream failure while it waits, asks the
  host for the session (`ControlServer.settleWaitingPanes`) and ends the row on the answer `checkRestoredOrigin` closes
  one on. A waiting
  split or scratch with no claim left there closes alone while the session keeps one (`layoutWithoutLost`).
  agterm-server claims only running panes and keeps the session of lost ones, so there the pane attaches again without
  the wait and reads ended. An origin that agreed no `layout` kind gets a waiting pane attached again without the wait.
  The guard stays for a daemon gone after the check. An attached row's scratch is its origin's
  (`Session.scratchFollowsOrigin`): `session.scratch` is refused while the row has no layout (`not connected`) or
  its origin predates `scratchShown` (`too old`). A stopped origin scratch parks and attaches again through the
  reconnect tick (`AppStore.originScratchStopped`), and its lead follows Pane lead below.
- A remote pane's reported cwd can be remote, so the local launches that inherit it go through
  `Session.localWorkingDirectory`: the reported path when it exists here as a directory, else HOME.
  Those are custom commands (execution cwd only; `AGT_SESSION_PWD` stays the reported path and
  `AGT_SESSION_HOST` carries the destination), the overlay default, the quick terminal
  and a new session under the current-directory setting. The primary SSH
  surface still starts in HOME without the helper. `keymap.md` owns the token contract.
- A pane's zmx daemon applies ONE client's grid, its leader's. Which client leads is explicit; see
  Pane lead below.
- `zmx list` carries the `endpoint` header — the zmx executable and its `ZMX_DIR` — because neither is
  guessable from another machine. It is INJECTED from `ZmxClient` through the restored runtime, never
  recomputed from the process environment, which would duplicate runtime selection and break hosted tests
  that inject a client. Optional on the wire, so a remote reader tells an older server apart by absence and
  refuses rather than half-attaching.
- `zmx.tree`'s host is OPTIONAL, and that is the whole design. Bare, it builds this app's own attachable
  sessions across every open window; with a host, it sshes once and runs the BARE form on the far side.
  So the far-side operation is an ordinary public command a user can run and test on its own, there is no
  second "internal export" noun, and one document comes back already joined. Nothing is composed across
  two remote calls, which is what removed the framing marker, the two-sequential-calls race, and the
  extra authentication.
- The far side cannot know which name reached it, so `ControlRemoteTree.host` is stamped by the
  REQUESTING app after decoding and is the validated ssh destination it was given, never a self-reported
  hostname. It is absent from the bare local answer, which sshed nowhere.
- Still read the exit status BEFORE the output. `agtermctl --json` prints a not-ok response to stdout and
  exits nonzero, and an ssh that dies mid-write leaves output that may still parse, so an ok-looking
  payload from a nonzero process is never accepted.
- Scope is EVERY open window on the far side, keyed by a live store the way `openCounts` tests it. Rows
  are flat and carry `windowID`/`windowName` and `workspaceID`/`workspaceName`: show the names, group by
  the ids, because neither rename path nor `addWorkspace` enforces uniqueness, so two windows called
  `main` and a `dev` workspace in each are ordinary and name-grouping silently merges them.
- A terminal session is offered only when the store reports `backedByZmx` AND every pane resolves to a `claimed`
  daemon observed `running` under an agterm daemon name. A claimed daemon alone proves nothing: a
  requested-live launch that fell back preserves its daemons while showing fresh shells. An incomplete
  split is dropped whole, never offered half. These are ELIGIBILITY rules, not only a defence against a
  race, so losing the two network reads does not retire them: the zmx observation is still a subprocess
  snapshot taken beside the model walk. They now run on whichever side owns the sessions, which is the
  far side for a remote call. A page owns no daemon; the Companions section says which pages are listed, and a
  row attached from another Mac (`remoteHost`) is never listed.
- An empty candidate list is a SUCCESSFUL answer and deliberately does not distinguish "not running live"
  from "live with nothing eligible". `zmx list` is the restore-mode diagnostic; no surface may claim the
  empty list diagnoses the mode.
- The attach argv appends a create-only guard command that exits nonzero. Stock `zmx attach` CREATES a
  daemon whose name is absent, so a daemon that vanished since the tree was read would otherwise hand back
  a fresh remote shell wearing the session's name. An existing daemon ignores the command; a vanished one
  runs it and fails visibly.
- The attach `env` sets the same FOUR variables the local pane sets in `ZmxSupport`: `ZMX_DIR` plus empty
  `ZMX_SESSION` and `ZMX_SESSION_PREFIX` and `ZMX_NO_DETACH_KEY=1`. Empty rather than `env -u` because zmx
  reads each as `getenv orelse ""` with a length check, so empty IS unset to it, and because one
  convention across both panes beats two spellings of one intent. An inherited `ZMX_SESSION` is the
  dangerous one: attach reads it first and SWITCHES session instead of attaching, never reaching the
  create-only guard. An inherited `ZMX_SESSION_PREFIX` resolves a name agterm never created, since its
  daemons are always unprefixed. The detach key is disabled for the same reason as locally — a detached
  pane has no way back. The tree read needs none of this: it goes through the far side's own app.
- Two ssh shapes. Tree uses `-T` plus an outer process deadline, `ConnectTimeout` bounding the handshake
  only; attach uses `-tt`, because a remote command does not reliably get a pty and zmx reads termios and
  window size, and carries no lifetime deadline. Both pass `BatchMode=yes`, so key-based non-interactive
  auth is a precondition and a host-key or password prompt is a failure rather than a question a
  dispatcher could answer. The host is refused rather than escaped; paths and the remote command are
  argv-quoted. The pane attach alone adds `LogLevel=ERROR`: ssh's disconnect chatter would land wherever the
  remote program left the cursor, while a takeover or an unowned reattach runs with no probe first, so a
  refused key or a changed host key must still print its reason.
  The pane wrapper also adds `ServerAliveInterval=5`/`ServerAliveCountMax=2` before the host when `ssh -G`
  reports `serveraliveinterval 0`, so a dead link ends within about 15 s, on the third missed check, unless
  the user's config sets a nonzero one. The check runs with the attach's own arguments, so a `Match command`
  or `Match sessiontype` block answers it the way it answers the attach, and a `Match exec` command runs
  twice per attach. An explicit `ServerAliveInterval 0` reads the same as unset and gets the default; a
  large value is the opt-out. When the pane's ssh joins an existing `ControlMaster` connection the options
  do nothing; that master's own settings decide.
- Neither the host nor the session target is echoed into an error unless it PASSED validation. `invalid
  host` is a constant, and `zmx.attach` refuses a session carrying EMBEDDED whitespace or a control
  character through the same `RemoteSession.isPlain` the argv builders use — outer whitespace is trimmed
  before the check — so the unresolved-session message can name the id it could not find. The later host
  interpolations are safe because reaching them means `treeCommand` already accepted it. JSON encoding
  escapes control bytes, so the protocol framing was never at risk; `agtermctl` decodes and prints to a
  terminal, which is what this closes. Remote-supplied error detail is deliberately NOT sanitized beyond
  an edge trim: an ssh failure is worth reading intact, and a chosen remote is the same trust model as
  running ssh by hand.
- The far side needs `agtermctl` on sshd's remote-command PATH — a machine merely running agterm has no
  CLI an ssh command can find, and the read fails with exit 127. sshd's compiled-in default is
  `/usr/bin:/bin:/usr/sbin:/sbin`, so the tree chain APPENDS `CommandPath.standardDirectories`:
  `/usr/local/bin` where the Help action links, `/opt/homebrew/bin` where the cask does. Appending is what
  leaves a PATH deliberately supplied to sshd, and a custom agtermctl already on it, ahead of those two.
  State this precondition on every surface describing the setup, not only where it is demonstrated:
  `site/docs.html`, `site/commands.html`, `reference.md`, `SKILL.md` and `examples.md`.
- That chain travels as `/bin/sh -c '<chain>'` because sshd runs a remote command through the ACCOUNT's
  shell, where a bare `VAR=value` assignment is a syntax error in fish and tcsh — the whole read then
  fails before the first `agtermctl`, so it is not merely a PATH that failed to widen. `attachCommand`
  already followed the same one-command rule, reaching it through `/usr/bin/env ZMX_DIR=...` rather than
  an assignment. The account shell can also change under a running agterm: live-backed panes survive a
  `chsh` that a later sshd command then honors.
- The runner is async behind an injected seam. `ControlActions` is `@MainActor`, so a blocking wait would
  freeze the UI for the whole network deadline, and the fake is what lets the end-to-end tests run without
  a second Mac.
- Commands leave the accept thread in two ways. One main-actor entry, `inlineDisposition`, decides first: a remote
  window's route is captured there, against the state the request arrived to, and sent from a worker; then
  `zmx.tree`, `zmx.attach`, `zmx.attach.group` and the rest of `waitsOnNetwork` wait on the network,
  so `handleConnection` moves each to a worker thread and that thread's descriptor close moves with it.
  When no route is prepared and the command waits on the network, its worker starts dispatch later.
  Dispatch resolves the target it executes on the main actor.
  `zmx.present`, `session.overlay.job.run` and `session.overlay.page.serve` are streaming hand-offs: each is
  dispatched inline, its
  ordinary reply is written, and on ok the descriptor passes to a `ControlStreamOwner` whose reader thread
  is the only one that closes it. A remote `overlay.close` does not leave the thread: it replies at once.
  Everything else stays inline, because dispatch
  refreshes the window cache in the same execution the fast path reads. Running an ssh inline instead
  makes `zmx tree <this machine>` DEADLOCK: the far side's own `agtermctl` waits in the backlog this
  connection is holding. Local `zmx.list` blocks that thread too, on a subprocess bounded at 3s, and
  stays inline deliberately — contention is not deadlock. `ControlServerTests` pins the free accept
  thread by probing `window.list`, which the cache answers with no main-actor hop, so only a held ACCEPT
  thread can fail it.
- `zmx.attach` re-runs the remote resolution itself before touching the model, since a picker's answer can
  be minutes old. Discovery, endpoint validation, pane resolution and command construction are all
  pre-model failures leaving no half-built row; ssh itself starts AFTER insertion, so a transport failure
  is an ordinary pane exit on the held path. It matches the
  session by ID ALONE — remote names are mutable and non-unique across workspaces — and panes by role,
  never array position. The row is selected in the destination workspace, the window's current one by default.
- `zmx.attach --window` resolves an open local destination after discovery, immediately before insertion.
  Omitted, it uses the then-frontmost window. An explicit invalid or closed window fails without creating
  a session; it never falls back or raises another window. The old `attachRemoteSession(host:session:)`
  witness remains callable. Hosts implementing only that form accept untargeted calls and refuse explicit
  window placement through the new overload's default.
- `zmx.attach` and `zmx.attach.group` take `session.new`'s workspace fields, parsed into `ControlAttachWorkspace`
  by the dispatcher with its wording. `ControlServer.attachWorkspace` resolves them after discovery for a row that
  stands alone (terminal, page root, group parent). A missing name comes back as `AttachDestination.create` and is
  created at placement: after the handover for a page root, after discovery for a terminal row, whose only later
  refusal is a payload agterm cannot address. A companion joining its parent's row ignores them.
  The window-only witnesses stay; the workspace overloads' defaults refuse a workspace by name. The row's
  workspace in `tree` is the read-back.
- `zmx.attach.group` is its own wire command for the Companions section's older-app reason, and the CLI's
  `zmx attach --companions` maps the decode refusal through `companionSend`. One `zmx tree` read serves the
  whole group: the far side lists every companion of a top-level row as `companions` (`[]` for none, absent
  from an older origin, where the listed children stand in and `membershipKnown` is false). A companion target
  is refused before any row exists. The parent attaches first and selected; each member re-resolves the
  parent's store and workspace, since a page member's ssh wait lets the row move or close, and the parent is
  checked once more after the last member. Any member unavailable or failing answers not ok with `result.id`
  and `result.remoteGroup` kept and the attached rows left in place. File ▸ Attach Remote's use of it is in
  [[menu-actions]].
- The local cwd is this machine's home, not the remote one: libghostty chdirs the pane process here and a
  path that exists on the far side may not exist locally. The attached shell reports its real cwd through
  the terminal stream.
- Both panes set `commandWait`/`splitCommandWait`, so `shouldCloseOnChildExitAction` returns false and the pane
  keeps its last remote screen. The wrapper prints no text: after the attach it prints only
  `RemoteSession.paneModeReset` (mouse, focus and kitty keyboard modes off, the last one so a bare modifier
  cannot close the held pane) and exits with ssh's status. A remote row's surface sets `consumesHeldExit`, so
  `SHOW_CHILD_EXITED` returns true and Ghostty prints no "Process exited" line either; Ghostty still marks the
  child exited first, so any key that encodes closes the pane.
  The wrapper runs as `/usr/bin/env /bin/sh -c`, since
  libghostty's `exec -l` would otherwise replace the shell with ssh and drop it. On ssh's own 255 an attach with a
  lead or link nonce reports `RemoteLinkNotice` (`OSC 2;agterm-remote;<lead nonce>:lost`, intercepted beside
  `zmx-role;`) and waits on `cat`, which ends with the app's pty. The pane then never reaches `onExitHeld`;
  `PaneLead.linkLost` believes only the current attachment's nonce and runs the same `remotePaneStopped`
  cleanup. A failed probe's stderr is kept as the entry's `reason`, last non-empty line, sanitized and
  capped, replaced by every failure and nil when ssh said nothing; it is never classified, since an
  offline host and a refused login both exit 255 and the retry must not give up on either. The pane's
  child is `cat` with echo off, so nothing can be printed into it: `RemotePaneNotice` inside
  `PaneLeadCover` draws the reconnecting panel with that reason, for left, right and scratch, and the surface
  node's `reconnect` reads it, both from the entry, so both go with the wait. `RemoteReconnectBook` probes (`RemoteSession.probeCommand`) on the remote tick with
  `RemoteRetryBackoff`, and a host that answers gets `reattachPane(claim: false)` with the entry's `reclaim` (Pane lead), covered only when the
  origin had reported a role or the attach it replaced dropped before its first report, and
  `remotePaneResumed`. Re-running the attach in the shell was rejected: it
  would claim the lead on every retry and skip that cleanup. A key on a waiting pane retries now; Command
  chords pass. A click on the reconnecting panel, or on a lead cover still up over a waiting pane, retries too
  (`PaneLead.coverClicked`, `noticeClicked`) and never claims; a dashboard cell's panel takes no clicks. `RemoteLinkObserver` calls `ControlServer.retryRemoteLinksNow` on the display wake
  `SystemWakeObserver` bridges, which a dark wake or a headless Mac never posts, and on every
  `NWPathMonitor` path change that leaves the path usable, a hand-off that stayed usable included;
  the first path report is the state at start. That makes
  every waiting pane and dropped stream due now and starts their backoff over, so a probe fired before the
  network is back ramps from 1 s again instead of waiting out the 300 s cap. A key on a waiting pane goes
  through the same `retryNow` and starts the backoff over too.
  The held exit reaches the app at once through `onExitHeld`, which forgets the pane's lead and records the
  hold for remote layout, but it carries no ssh status: `/usr/bin/login` discards it. Each pane holding and
  closing on its own is also right when one half of a split dies.
- `app.launched` is appended by `WindowLibrary.emitAppLaunched`, once per run, from the scene task after
  `hookController.start()` and only with a bound socket. The first pass settles it either way, so a
  socket that binds on a later window emits nothing. The library cannot emit it at bootstrap end:
  hooks attach to `onControlEvent` later and nothing replays the ring into them.
- `session.selected` is emitted from `selectedSessionID`'s observer, so every writer gets it: direct
  assignments in close, undo and reopen paths included, not only `selectSession`. `restore(from:)`
  suppresses it, since a reload is not a selection. `addSession` emits `session.created` first.
  The selection is per window, so a window coming forward emits nothing, and `tree.changed` still does
  not fire on selection.
  The same observer stamps `Session.lastSelectedAt` on the session entered and the one left, under the
  same restore suppression, so a relaunch keeps the persisted value.
  The observer cannot reach a session already removed, so `softCloseSessions` stamps the active member
  itself before removal: undo may select a batch mate, and nothing else would record the departure.
- `pane.focused` is emitted from one store observer over each session's selected pane IDENTITY
  (`AppStore+PaneFocus`), never from the `splitFocused` writers, which are spread across both targets.
  Identity is what keeps a swap silent: it exchanges both identities and toggles the flag. The check is a
  100 ms trailing debounce, because a shown split's deck re-render moves first responder to the primary
  and the focus retry moves it back on a later main-queue turn, which a one-turn reconciliation would
  report as two selections. `restore(from:)` rebaselines, and a session new to the store only joins the
  baseline.
- `remote.opened` / `remote.closed` are emitted by `emitSessionCreated` / `emitSessionClosed` themselves,
  gated on `remoteHost`, never from `zmx.attach`: the attach inserts the row before ssh starts, and a
  soft close emits `session.closed` while the pane is still alive for undo, whose `session.created` never
  passes through the attach path. So the pair means row visibility only, every producer of those edges
  gets it, and no kind claims the ssh connection's state: the held exit says the command ended, never why.
  The host Mac gets no event for an attach; a host-side pair would be `client.attached` / `client.detached`,
  never these kinds.
- `Session.remoteHost` and `remoteSessionID` are immutable and set at construction, because `addSession` saves
  and emits `remote.opened` before `bindRemote` runs: a marker written
  afterwards would let one snapshot reach disk carrying the ssh command. `isPersistable` gates every
  local producer: the launch snapshot's `sessions`, the Recent Closed session record, the quit capture, and a
  closed workspace's record, whose `sessionCount` and `selectedSessionID` are recomputed after filtering. The
  in-memory pending-close record keeps remote sessions, so the three-second undo still restores the row.
- A row attached from another host (`Session.attachedOrigin`; nil for a server window's row and one not yet
  bound) is saved apart in `WorkspaceSnapshot.attached`: its place, view state and binding, never a command,
  cwd or page source, so a build predating the key ignores it rather than starting a shell in it. `bindRemote`
  saves, since `addSession` saved before the binding existed. A relaunch, or a reopened window, runs the saved attach
  lines WITHOUT the lead claim (`attachedSession(from:)`) but with `ZMX_MANAGED_RECLAIM` set to the pane's saved
  `lead` (`ZmxLeadBook.savedLead` at save, nil while it followed), so it takes back an idle vacancy fill
  the way a reconnect does (Pane lead), and `ControlServer.checkRestoredOrigin` asks each host once, and again for a row that came back while or after it ran. A terminal
  session the tree lists is alive; one it leaves out closes the row (`closeEndedAttachedRow`, the row alone through
  `closeExactly`, its companions moving up and each checked on its own) only when
  the host's complete `zmx list` has no claim for it, since a session in a window closed there is left out but
  claimed; anything else is inconclusive. An agterm-server host is not asked for the list and its row stays, since it
  keeps a lost session with no claim. A page owns no daemon and the tree omits a page companion whose parent
  is not attachable, so a page row, waiting as `connecting`, always asks for its page (`requestRemotePage`) and is
  filled in place (`placeRemotePage` at `.existing`). A refusal shows as `failed` with the host's reason and is
  not asked again; no answer reads `failed` too and the check retries on `RemoteRetryBackoff`.
- Closing such a row writes a `RecentClosedState.remoteItems` entry, one per host and origin session, never a
  local one. Its id is the close's `recentID`, and a workspace close ties its rows' entries to its own entry
  through `closeID`, so `RecentClosedStore.remove` drops them on undo; a single-target `session.terminate`
  records the origin's own `recentID` on it.
  A reopen tries that id first. Only a decoded refusal, with the id gone from the origin's list, moves on to the
  first local entry there containing the session; a lost reply may mean the reopen succeeded.
- `Session.locallyManagedPaneIdentities` is the single local-ownership predicate, empty for a remote
  session, read by `finalizePaneIdentities`, the direct `closeSplit` finalizer path, `liveClaims` and live
  `finalizeWindowPanes`. Without it `liveClaims` invents an `agterm-<uuid>` claim for a pane whose daemon
  is on another machine and the zmx commands resolve a session agterm does not manage. Structural
  `paneIdentity` stays valid either way: swap, promotion and control addressing still need it.
- `ZmxLaunch.wrapsLocally` is the one gate both surface factories read, so a remote pane is never wrapped
  in a local daemon. Wrapping buys nothing for a session that never restores, and under live mode window
  close would drop the local client while the daemon kept ssh connected with no UI showing it.
- Presentation carries status, context, the info line, notifications, the HUD and the layout of attached panes. Such a program runs
  on the origin and reaches the origin's socket, so without a stream the viewer sees terminal bytes only.
  Every terminal attach opens one; the page session rules above say which page rows do. The viewer runs `ssh -T <host> agtermctl zmx present <session>`, whose far end
  bridges stdio to a `zmx.present` connection. The far-side `agtermctl` PATH precondition above applies.
- A stream whose ssh exits 255 with `agent refused operation` and a `Permission denied (` line among its last stderr
  lines closes with `RemotePresentationConnection.agentRefusedReason` (`refusedByAgent`, read by `ProcessLink`, which
  drains stderr and waits for its end before closing) and stops retrying (#1253): a confirming agent such as Secretive
  would otherwise prompt on every retry. The pause is the one exception to the stream's never-ending retry; a pane's
  reconnect probe is still never classified. `RemotePresentationState.streamPaused` holds it apart from `connection`,
  which a page root's page channel also writes, so its membership observer pauses with a notice too. A wake's
  `retryNow` skips it; Retry Connection in the row menu and `session.reconnect` share `RemoteAttaching.reconnectStream`,
  and a reattach builds a new client. Read back `presentation.paused`. Only a direct stream waits
  `ControlServer.sshLoginWait` for its hello; a pooled one waits the 30 s stale limit, its login being the pool's.
- A remote window's pool pauses instead: a master start that exits non-zero with the same two lines in what this start
  appended to its `-E` log sets `SshConnectionPool.paused`, and `ready` then starts no master until `resume`. Every
  pooled caller awaits `ready` before its own ssh, since `ControlMaster=auto` would log in itself with no master;
  a pane attach waits on `-O check` and never logs in. `AppStore.catalogPaused` mirrors it (strip, row notices,
  `remote.paused`), the catalog client waits for `reconnect` rather than retry, and `session.reconnect` on a row is
  refused. `window.remote.reconnect` (the strip's Retry) resumes the pool and wakes the catalog and the row streams.
  Only the master start gets `sshLoginWait`; other pool commands keep the runner's deadline.
- The stream is newline-delimited JSON, `PresentationFrame` with `gen`, `rev` and a body. The hub registers
  a subscriber BEFORE it takes the snapshot and holds deltas until the snapshot is sent, so nothing falls
  between the two. A viewer drops a frame from another generation or an old revision, and skips an unknown
  kind without ending the stream, which is what lets a later kind reach an older viewer.
  The origin closes the stream on a frame it cannot decode, so `link.click`'s mode and `link.refused`'s reason
  decode leniently; the forwarded-click bullet under the click paths owns their contract.
- A session its origin removes for good (`PresentationHub.end(sessions:)`) gets `ended` as its stream's last
  frame, sent only to a viewer listing `PresentationHub.endedKind`; the hub drops the subscriber first, so a later
  `ping` gets no `ack`. The viewer stops its client for good, sets `RemotePresentationState.originEnded`
  (`AppStore.remoteSessionEnded`), closes every replica that can go, the last one at its held exit, and the
  origin scratch at once, and keeps no Recent Closed entry. A pane held exit the removal does not close is settled
  in `RemoteEndBook` before any notice paints: with the stream up to an origin that agreed `ended`, the viewer
  sends `ping`, and the `ended` queued ahead of its `ack` closes the row unseen; an `ack`, a failed link or a
  stopped client shows "SESSION on HOST ended", as does a held exit with no such stream. There is no settle clock,
  so a slow link waits for its own 30 s stale check rather than painting early. Read back `attachEnded` on the
  surface node. A saved attached row with `ended=true` is not restored.
- A top-level attached row follows its origin's companions (`ControlServer+FollowCompanions`). The origin publishes the
  `companions` kind, the whole ordered membership in the snapshot and again on every change, from
  `scheduleCompanionsFlush` one main-queue turn after a tree change, so soft close, undo and reorder need no hook at
  their mutation sites; the hub sends each viewer only a list that differs from its last. The viewer keeps the
  handled origin ids on the row (`Session.followedCompanions`, persisted, baselined from the attach-time `zmx tree`),
  and marks an id handled in every copy bound to the same origin session whenever any path attaches it
  (`WindowLibrary.markOriginCompanionsHandled`): open rows, rows a pending close holds, and rows saved in closed
  windows, while each copy keeps its own baseline. A list
  attaches each unhandled id under that row, one pass per row in membership order, unless this Mac already shows it
  anywhere, which only marks it. Outcomes are final (a policy refusal), retried on `RemoteRetryBackoff` while the
  stream is up (no answer, a failed ssh exit), or parked until the next list (not attachable now). Any report
  but `connected` drops the list until the next snapshot, and a create in flight holds the origin
  (`holdCompanionFollow`) so its own New Companion is not attached twice; a failed create marks the child its error
  names, leaving that attach to the user. A Mac page root, which has no full
  stream, opens a membership observer: hello `companions`, `ended` and `view.report` as a mirror, never the presenter
  role or a lead, answering only pings and sending only an empty view report with its `inUse`; its state never reaches
  the row, so the page channel keeps the row's lifetime and
  notice, and it counts in the origin's `presenters`. Read back `followsCompanions` on the row.
- `zmx.tree` advertises `presentation`, the protocol version. A viewer never launches the bridge against an
  origin that omits it and reports `unsupported`; nothing is retried and no warning is raised.
- Read-back is `presentation {state, mode, error}` on the viewer's session node, `presenters {viewers, mirrors,
  presenter}` on the origin's, and `remote` on an origin surface whose next work `remoteRecipient` sends away.
  `viewers` is optional so an older client decodes the node; the CLI derives "viewed by" from `mirrors` and
  `presenter` when an older app omits it. `connected` means the PRESENTATION stream is up. It says nothing about the panes' own
  ssh connections.
- A `layout` frame and the snapshot's optional `layout` carry model pane identities, primary, axis and
  shown state, including an unrealized origin split. Invalid layouts are ignored without disconnecting.
  An older origin omits the field and leaves the viewer's layout alone.
- Axis and visibility follow the origin for a pair of mapped replicas. A hide waits until both are realized,
  since unmounting an unrealized pane strands its pending lead claim: each pane that realizes applies a missed one
  (`GhosttySurfaceView.onRealized`). The origin does not resend an unchanged layout
  on `split off`, so a confirmed one from here applies the saved layout (`applyMissedHide`). A show does not wait,
  since a hidden, unfocused split replica can need the show to mount after a restart or reconnect. A swap also moves a
  pair whose replica has no surface yet, as a slot (`swapPanes(allowingUnrealized:)`), so a pane the origin
  added as its primary takes the primary slot in the same frame. Panes the origin adds attach as the bullet on
  origin additions says. A locally closed replica stays closed until asked for here, and local panes keep their layout. Ratio and
  keyboard focus stay local; hiding the split maximizes this Mac's focused pane.
  A visible change re-hosts the panes and leaves the window itself first responder, so a layout and a remote
  window's catalog apply theirs through `movingRemotePanes`: `AppActions.remotePanesMoved` keeps the keyboard on its
  pane, or gives it to the survivor when the catalog closed that pane. An attached row's close refocuses in `handlePaneExit`.
  A split asked for here arrives a round trip later, so `focusRequestedSplit` leaves the keyboard in a review's editor
  or list filter and in a native page's Find or list, on either pane. Those fields are built again with the pane: `KeyboardReturn`
  names the page meanwhile, and its `PageFieldReturn` puts the keyboard back in the field, since a letter of a filter that
  reached the page would act as one of its keys.
- Confirmed removal closes a mapped replica without requiring acknowledgement, including one already
  held after ssh exited. If it is the last realized replica, it stays until its ssh exits, then the row
  may close and following stops. Automatic primary removal is skipped while a local split is pending.
  A layout never removes a local replacement. Losing the stream alone keeps the panes; an ordinary ssh
  disconnect still shows its pane notice, ended or reconnecting per the exit-255 bullet above.
- A mirrored status bypasses `applyControlStatus`: the blocked-owner rule already ran on the origin, and a
  second pass here would refuse a clear the origin accepted. The origin's pane travels as a stable pane
  identity and maps through `RemoteBinding`; one with no local counterpart maps to no pane, never to a
  neighbour. A non-idle status written locally takes the row over until a LIVE status update arrives from
  the origin, a same-value write included since the origin publishes those too. A snapshot does not end
  it: one arrives with every reconnect, so `applyRemoteSnapshotStatus` skips such a row, which also holds
  back an origin write made while the stream was down. A local clear leaves the row idle, and the next
  snapshot fills it.
- The origin's `session.context` is mirrored into `Session.mirroredContext`, never into the row's own
  `context`. The title bar and the tree's `context` show `effectiveContext`: the local value when one is
  set, else the mirrored one. A local value wins over snapshots and live updates alike, unlike status,
  and the mirror keeps updating underneath it, so `clear` on an attached row removes the local override
  and reveals the origin's latest context. It cannot blank the origin's. `tree.changed` follows the
  effective value: setting the text the mirror already shows emits nothing. Attach does not seed the
  context from `zmx.tree`, which would make the origin's label a local override that wins forever, so an
  origin predating the `context` frame mirrors none.
- The info line follows the same local, mirrored and effective split (`Session.info`, `mirroredInfo`,
  `effectiveInfo`), with a local line winning and `clear` revealing the origin's. The origin sends its
  LOCAL line's source, markdown flag and configured `hideAfter` in the `info` frame and the snapshot. The
  viewer parses the source again and arms no timer: expiry is the origin's, and its clear reaches the
  viewer as a nil frame. Stream end clears only the mirror.
  The phone's list gets it as `CatalogSessionFields.info`, with activity. It keeps its last catalog while disconnected,
  so `SessionRow` hides the line there: an expiry would never reach it. `sessionInfoDisplay` is not applied.
- The origin's manual name lands in `Session.mirroredName` (nil while no origin name is cached, `""` for none),
  which `displayName` reads after a local `customName`, terminal rows only (`mirrorsOriginName`). Unlike context
  it survives stream end and is saved for restore (`AttachedSessionSnapshot.originName`), since a row named
  nothing in between would fall back to its title.
  One negotiated kind, `PresentationHub.nameKind`, covers the `name` frame, `snapshot.name`, `rename` and
  `rename.result`; the hub strips `snapshot.name` for a viewer without it. Once a name arrives, `dropCopiedName`
  clears a `customName` equal to the attach label.
- The host's terminal look travels as `PresentationAppearance` (`snapshot.appearance` and the `appearance` frame),
  only to a phone listing `PresentationHub.appearanceKind`: a Mac viewer draws with its own config.
  `GhosttyApp.presentationAppearance` builds it on the side the Mac shows; `ControlServer.phoneAppearance` publishes
  it on attach and on each `.agtermAppearanceChanged` while `phonesUseTheme` is on, and `PresentationAppearance.empty`
  otherwise, which withdraws a look already sent without a frame a 0.47.1 phone cannot read; the hub sends only a
  change. agterm-server sends none. Without a look the phone draws iOS's own light or dark colors
  (`PresentationAppearance.phone`) and its canvas moves text under a 7:1 contrast with its cell's background
  (`ContrastFloor`), since programs send exact colors picked for the Mac's background. The phone applies a look as libghostty-vt defaults, so a program's OSC colors and
  DECSCUSR still win, and sets the cursor defaults only when they change, since either setter undoes DEC mode 12.
- A rename of an attached terminal row goes through `AppStore.renameSession(_:to:origin:)`: local for a page, an
  observer, a pre-stream binding, or a connected origin without the kind; refused `notConnected` with no client or
  with a stream that is connecting or failed, checked before the kind, and `notPresenter` unless this Mac presents
  or leads the primary or split pane (`originLeads` has no scratch); else `RemotePresentationClient.rename` sends the sanitized, trimmed name, refusing one over
  `PresentationRename.maxNameScalars` rather than cutting it, and waits `renameTimeout`. A confirmed result runs
  `applyAcceptedRename` in the frame handler before the waiter resumes, so a `name` frame right behind it still
  wins; only that acceptance clears a local alias. A timeout or a dropped link is `RenameError.unconfirmed`,
  never a failure: the origin may have applied it. `session.rename` is in `waitsOnNetwork`; the sidebar shows a refusal in
  `showActionRefusal`'s timed HUD while the session is still selected, else as `notifyCommandFailure`, and the
  edited row reloads to the model's name.
- A mirrored HUD carries the origin's REMAINING time, and the viewer counts that down on its own clock.
  The two expiries are not synchronized, so the panels can close a moment apart; the origin's withdrawal
  frame closes the viewer's early. A mirrored HUD yields to a HUD or program overlay this Mac's own caller
  opened, and never closes one.
- Only a `notify` command is mirrored. A terminal notification (OSC 9/777) already reaches the viewer in
  the pane's bytes and its libghostty raises it, so mirroring it would show it twice. Each app records
  its own `notify` event. Notifications are not part of the snapshot: one raised while the stream is down
  is never shown on the viewer, where status, context, info line and HUD are restored on reconnect.
- When the stream ends, the mirrored status, context, info line and HUD are cleared, since nothing would ever clear them. The
  client retries after 1, 2, 4, 8, 16 then 30 seconds, moves to a 300-second cap after eight failures in a
  row, and never gives up; 30 seconds without a frame counts as a failure against the origin's 10-second
  ping. One warning per failure episode or changed reason. A soft close stops the client and undo starts a
  fresh one.
- A stream a viewer opens asks for the PRESENTER role. The origin grants it to one stream per session and
  refuses the rest, which stay mirrors. When the presenter's stream ends, the origin sends `presenter.vacant` to the
  mirrors that list that kind and each asks again, the first acquire winning; an older mirror asks again only on
  its own reconnect, and a repeat acquire from the holder offers pending work once. An origin predating the
  role answers mirror. The role goes with its stream. Read back the viewer's `presentation.mode` and the
  origin's `presenters.presenter`.
- Work is routed per pane (`PresentationHub.route`). A viewer whose origin's hello lists `lead.report` sends a
  `lead.report` of the origin panes it leads (`AppStore.originLeads`), deduplicated per link and resent after
  hello, layout, every tick and `ZmxLeadBook.onChange`. A pane's recipient is the latest viewer claiming it,
  session-wide work uses `layout.primary`, and an unclaimed pane falls back to the grant holder.
  `remoteRecipient` adds the Mac gate: on a Mac origin work leaves only when that pane, the primary for
  session-wide work, reports `follower`; mixed, unknown or unowned roles of other panes do not matter.
  Booking routes, checks the recipient's kinds, reserves, then sends to that owner (`send(_:toOwner:)`);
  follow-ups go to the stored owner and answers are accepted only from it, until the placement pass moves the
  work (Open work, below). `onOwnerLost` returns only that owner's work. A viewer leading any of the session's panes forwards
  clicks and status seen/keystroke frames like the holder (`sendToOrigin`, `client.claimsLead`), only to an
  origin taking `lead.report`. A viewer or origin without the kind keeps the holder-only rule.
- A viewer whose hello lists `asks.only` (the iPhone app) takes no overlay or pick (`RemoteWork`); it takes asks and
  the pages its page kinds show. A status sound may still route to it, and `send` drops it, its hello listing no
  `sound`. Overlay and pick work passes it over: a Mac origin keeps that work,
  its own pane being the one the viewer covered; a headless origin gives it to the next claimant able to take it, or
  holds it while none can. `remoteRecipient` decides new work and `leadRecipient` open work.
- The phone reaches a `.forwarded` page through a loopback port of its own joined to `direct-tcpip` channels on its
  ssh connection (`PhoneForward`), never `ssh -L`. A forward the host refuses as administratively prohibited runs the
  hidden `agtermctl phone upgrade --key`, which gives a managed `restrict,pty` line `AuthorizedPhones.options`; only
  `changed` redials, while `current` or a failure pins the page's failure. An `--accept-files` page takes no files there.
- A viewer's hello `device` names what it runs on; the origin publishes each pane leader's device in a
  `lead.device` frame (`PresentationHub.publishLeadDevices`), which feeds the cover's "In use from <device>"
  title and the tree's `surfaces[].device`.
- A catalog hello with `activity` asks for status changes as they happen. They come from a separate
  `.activity` epoch hub (`OriginCatalog`), so they move no plain-catalog revision.
  Each session there carries `statusSince`, stamped by `setAgentIndicator` only when the status value changes, idle
  included, unlike `statusChangedAt`, which every write restamps. Both origins advertise it as `versions.statusSince`;
  a nil field from such an origin means unchanged since it started.
- A `session.status` sound follows the same routing on the status pane, scratch staying local: the origin sends
  a one-shot `sound` frame to that pane's recipient and does not play it. A nil name is the blocked-default marker,
  sent on a transition into `blocked` even when the origin's own blocked sound is off, and the presenter
  plays its own setting. A name the presenter cannot resolve plays its system alert, since the origin has
  already stayed silent. The kind is negotiated: `send(_:toOwner:)` refuses a `supportedKinds` kind the
  recipient's hello omitted, so an older viewer leaves the sound on the origin. It is never part of a
  snapshot. Below, "the presenter" is the viewer the work was routed to.
- An ask handed over keeps its slot and its id on the origin, which reads back `ask.remote`; the viewer draws
  a replica, `ask.replica`, whose answer carries the button id plus any `text`/`selected`, all checked
  against the stored ask (`PendingAsk.validatedAnswer`). A form or `cancelButton` ask goes only to a presenter
  whose hello lists `ask.form`, and only when its request and its largest possible answer each fit one
  stream frame (`PresentationAsk.fitsFrames`); otherwise it stays on the origin. A list with an `other` row
  also needs `ask.other`, since an `ask.form`-only presenter would drop the row. It ends when answered or escaped on the viewer, or when the origin cancels it or tears down its
  session or pane, which dismisses the replica. The viewer refusing it (its slot is taken, or a GUI target is
  not on screen; a terminal replica for a hidden row waits hidden like a local one) hands it back: the origin
  owns it again as an ordinary ask, pending until its target is shown, and one it cannot place ends `cancelled`
  with `reason: presentation-lost`, a field an older client ignores. A lost stream is the placement pass's
  (Open work, below). A late answer from the former presenter is refused.
- An overlay handed over is a JOB. The origin reserves the slot, so the session stays uncovered here while
  no second overlay opens on it, and the viewer opens an ordinary overlay running
  `ssh -tt <origin> agtermctl session overlay run-job <job>`. That helper claims the job over
  `session.overlay.job.run`, which is the claim itself: one winner against a 30-second launch deadline,
  after which a late claim spawns nothing. The helper runs the program under the ssh terminal, in the cwd a
  local overlay would get and with agterm's session variables over the environment and `TERM` the ssh
  session gave the helper, and reports `started` and one outcome. For `TERM=xterm-ghostty` the helper fills
  an absent or empty `TERMINFO` from the database beside its resolved CLI, when one is found
  (`OverlayJobRunner.terminalEnvironment`), since an ssh-spawned overlay bypasses libghostty's terminfo setup. The first outcome
  wins: the exit code where a local overlay keeps one, or `launch-failed` (refused, or nothing claimed it in
  time), `canceled` (closed, or the ssh went away) or `unknown` (the helper went away, or never reported
  starting), which does not prove the program stopped. A refused open ends `launch-failed`; nothing falls back to a local overlay, since the caller's
  program must run once. A command whose launch context exceeds the helper's 256 KiB frame is refused at
  open with `overlay command too large to show on another Mac`, before any job exists.
- `overlay.result` reads the slot. A non-exit outcome answers `overlay ended: <outcome>` as an error, so
  `--block` exits 1 for it; `--block` polls the slot, so an overlay opened on it before the next poll
  answers for it. The result is readable once the job ends, even while a held `--wait` surface on the viewer
  keeps the slot or a HUD opened here during the run holds the session-wide slot. The viewer's own `overlay.result` for such an overlay reports its local ssh and
  helper status; the origin's answer is the authoritative one.
- `overlay.close` on a remote overlay replies once the cancel is REQUESTED, not once the program ended;
  `overlay.result` reports how it ended. `overlay.resize` reaches only the stream the job was handed to and
  answers `the viewer showing this overlay is gone` without it. Both are best effort: what the viewer applied
  is not read back. `overlay.text` and `overlay.copy` refuse with `overlay is shown on another Mac`. Read the
  reservation back as `remoteOverlays` (`pane`, `sizePercent`, `pageID` for a page, `session` for a panel, `device` for a phone) on the origin's session node.
- A session panel handed over is no job: `overlay.session` (gated on that kind in the viewer's hello) names the shown
  panes by UUID with axis, ratio and sizes, never a host, path or command. The viewer attaches from the target row's own
  binding, so a session from a third host is refused: the viewer has no address for it.
  - `overlay.session.state` carries what changes while it is open: the shown panes holding a question, which the viewer
    must know before the first key, and the title's parts. `overlay.session.typed` carries a key's kind, never the key;
    the origin accepts it only from the slot's owner and for a pane the slot shows.
  - With no job to end, a refused, unsent, closed or orphaned slot is removed at once, never kept waiting for an exit.
  - The viewer closes the panel when the target's stream drops, since its own ssh would keep the lead unreachable.
  - `close` and `resize` work from the origin. A bare `hide`, `show` or `toggle` is refused there even when a page sits
    under the panel, which would otherwise change out of sight; `copy`, `text`, `session.focus` and `session.resize` are
    refused too. On agterm-server a panel with no viewer is refused, never kept for a later one; a Mac opens it itself.
  - Approved exceptions: the iPhone shows no panel, and those refused commands are done on the viewing Mac.
- A new PAGE follows the same placement rule and the same presenter, gated on the page kinds in its hello; an
  older presenter keeps the refusal `OverlayHtmlError.presenter`, and a loopback `--url` bound for a presenter not
  listing `PresentationHub.pageForwardKind` is refused (`remoteLoopback`), since it names a server on the origin, as is an open request over one presentation frame
  (`remoteTooLarge`), before anything is reserved. The origin reserves the slot and registers the page
  id in `HtmlPageOutcomes`, so `result --page` and `--html --block` work unchanged; the presenter shows it under a
  page id of its own (`HtmlOverlay.replicaOf` names the origin's), as `HtmlSource.replica` for a file or an
  ordinary URL page that loads directly with viewer-local `--persistent` storage.
- A file page's files and bridge requests travel over a channel of their own, never the shared stream: the
  presenter runs `ssh -T <origin> agtermctl session overlay page-serve <token>`, whose single-use token
  (bound to the page, the owning viewer's token and a 30-second deadline) is the claim, and the origin adopts
  the connection as a `PageServeStream`. It serves only files inside the grant (the page file alone without
  `--cwd`), off the main actor in 64 KiB chunks, and dispatches each bridge request through `HtmlBridge`
  against the page's place at dispatch time.
  `page.emit` is the exception: it goes to `PageServeHost.emitPageEvent` without `HtmlBridge`'s checks.
  Resource and bridge requests have separate nonblocking limits
  (`PageServeStream.resourceLimit`, `PageServeStream.bridgeLimit`); past one the request fails `too many requests in flight`,
  or the page ends when the bounded writer queue cannot take that refusal. An admitted transfer ends in exactly
  one `end` or `failure` frame, a cancel included, and a bridge call in one `reply` or `failure`. The presenter's
  `PageServeClient` holds the same limits and frees a slot only on its request's terminal frame, and holds a
  chunk's line against its transport's bound until WebKit takes it. Bridge replies reach the page as the raw JSON the origin sent.
- An image, markdown, text or PDF page travels as a content page: a typed `PresentationPageSource` case, sent only to a
  presenter listing `PresentationHub.pageContentKind`, since an older one fails its whole stream on a case it
  cannot decode; without it the open keeps `OverlayHtmlError.presenter`. The origin still probes at open and sends
  an image's oriented pixel size (`ImagePixels`); an auto-sized image carries no origin-computed points, the
  presenter sizing it through `ControlServer.imagePoints`, while explicit sizing passes through as for any page. Over the same channel, `RemotePageResources.content` serves an image or text page
  its own file and a markdown page its own file plus pictures its folder contains after resolving symlinks there
  (with a link grant: markdown-spelled requests only through `linkedDocument`, the original included, and pictures
  anywhere in the grant's root), each read whole through `BoundedFile` under its kind's cap, a picture sent only when its bytes carry a picture
  signature and a PDF only when they start with `%PDF-`, which the presenter checks again before staging; a PDF goes
  only to a presenter listing `page.pdf`. The bridge is refused. The presenter holds it as `HtmlSource.replica(path:content:)`, an origin path
  no local read ever takes, judges the fetched bytes with the local probes, lists markdown pictures lexically
  (`MarkdownPage.remoteImageReferences`) and builds the page off the main actor. Limit: an inward symlink alias
  is a second file there, so aliases count separately toward the picture budgets and one can fall to alt text
  sooner than locally. A link page's origin serves pictures anywhere in the grant's root, where a local page embeds
  only those inside each document's own folder, so a picture symlinked out of its subfolder shows remotely and
  falls to alt text locally. The grant rides `PresentationPage.markdownLinks` only to a presenter listing
  `PresentationHub.pageLinksKind`; any other gets `HtmlOverlay.withoutLinks()` in the request and in the record the
  claim serves from, since an older presenter would fetch the original spelling and `.md` pictures. A text page
  companion of a remote parent stays refused.
- An accepting page (`--accept-files`, `HtmlOverlay.acceptFiles`, read back as `htmlOverlays[].acceptFiles`) goes only
  to a presenter listing `PresentationHub.pageAcceptKind` (`page.accept`). `presenterShows(_:log:accepts:owner:)`
  is the Boolean gate for presentation offers and moves; the Mac and agterm-server open preflights
  (`acceptFilesRefusal`, `ServerActions.openPage`) refuse an open with `OverlayHtmlError.acceptRemote`; a page row's SSH
  attachment checks the viewer's `--accept-files` in `PageAttachmentBook.offer` before granting a claim token
  (`PageAttachmentBook.acceptRefusal`). An older presenter never shows a plain page instead, which would hand an
  image paste to WebKit.
  Only the Mac presenter builds `RemotePresentationClient` with `acceptsFiles: true`, so no other client advertises it.
  The drop and paste are gestures with no control twin: `session.paste` aims at a terminal, and a script already
  hands a page data through `agterm.request`. The paths come from `ControlServer.pageFilePaths`, the pane paste's
  copy, and reach the page as the answer to its pending `agtermFiles` wait (`HtmlOverlayFileDrop`), never as
  evaluated script, which would lend the listener a user gesture.
- A log page and the text actions go only to a presenter listing `PresentationHub.pageTextKind` (`page.text`): an older
  one ignores `textLog` and shows the log static, and a text action it cannot decode ends the whole stream.
  The open request carries `textLog`, the claim serves the log's end over the page channel, and the presenter's
  `TextPageBridge` follows it there.
  On the origin `follow`, `search`, `wrap`, `changes` and `files` aimed at such a slot go out as `pageCommand`s with a sequence
  number (`AppStore.remoteTextAction`) and wait at most `PresentationPageResult.deadline` for the matching
  `pageResult`, which answers with the presenter's reply and its text state; no result is `presenter did not answer`,
  and a page that ends or is withdrawn meanwhile answers `the viewer showing this overlay is gone`.
  The presenter runs each one through `runTextPageAction`, the local command, queued per page so they apply in order,
  against the replica, which the same commands also reach on its own socket.
  Every text-state change on a replica, its bar's included, rides `pageState.text` and is mirrored into the origin's
  record; a re-offer seeds the new replica with following, query, wrap and expand (`textSeed`), never a step.
  An older presenter gets `OverlayHtmlError.logRemote` for a log page, the plain page for a clicked log, and the
  store's `remote page` refusals for search, changes and wrap, for files when it also lacks `page.files`, and for
  expand when it lacks `page.expand` (the Expand bullet above).
  A headless origin answers a text action on a page held for no presenter `the viewer showing this overlay is gone`.
- On the origin, `overlay.close` sends `pageClose` and ends the reservation at once; `resize`,
  `reload [--current]`, `navigate back|forward` and hide/show/toggle reach the presenter as `pageCommand`s,
  each reply meaning requested, not applied. `navigate browser` reaches it
  for a URL page; `navigate finder` and `browser` on a file page are refused `page is shown on another Mac`.
  Bare `overlay.result` answers `noResult`, `overlay.text`/`copy` answer `noRead`, and `overlay.submit` records
  into the origin ledger. A hide/show records the requested visibility with a sequence number, and toggle uses it
  until a mirrored `pageState` echoes that sequence; an older sequence never overwrites a pending request.
  On the presenter a socket `overlay.submit` on a replica is refused (`replicaSubmit`) and leaves it open.
- The origin's `htmlOverlays` lists the page with `remote: true`: its own fields from the origin record, the
  live ones (`state`, `error`, `page`, `title`, history, `hidden`, `text`) from the presenter's coalesced `pageState`,
  and no `zoom`. The presenter lists its replica with `replica: true`; for a file replica `file` names the origin
  path, a URL replica retains `url`.
- A presenter that refuses the page answers `pageRejected`; the origin's open already answered ok, so the page
  ends `dismissed` and the reason is logged there. A claim timeout ends the page `dismissed`.
  Helper loss and presenter loss close the channel, and the page is the placement pass's (Open work, below). A replica closed on its own tells the origin once (`pageClosed`), through
  `HtmlOverlayReleases.onReplicaRelease`, URL replicas included. One leaving with its row or window must not, since that
  would end the page on the origin too: `AppStore.stopRemoteStream(of:)` ends the row's stream before its pages are
  released, and the origin then takes the page back as for any lost presenter.
- Losing the presenter ends its program overlays for good: no later stream adopts one. An unclaimed job is cancelled,
  a held surface's slot is freed, and a running job keeps its slot until its helper reports, which the
  helper does when the ssh terminal goes. On the viewer a held surface closes at once and a running one
  keeps its program and closes when its ssh ends, held or not. A session leaving either store, soft close
  included, ends all of this before it goes, so undo brings back neither a reservation nor a replica.
- Open work follows the lead (#1017). `AppStore.reconcileOpenWork` (`AppStore+OpenWork`) places each open ask,
  pick and page where new work would go now: with the viewer newest leading its pane (`leadClaimant`, never the
  grant holder) when it takes held work, or here when a Mac origin's own pane leads. The hub coalesces it to one
  pass per session a turn (`scheduleOpenWork`) after a lead report, a fresh grant, a layout change, an owner's
  loss or a broken page connection; a Mac origin also runs it when `ControlServer.trackOpenWorkPlaces` sees a
  pane role, the window modal, GUI-ask visibility or a local overlay slot change. Program overlays never move.
- A move admits the destination before taking the work: an ask or pick moves only when the destination can show
  it, and a page goes as a candidate (`AppStore+PageMove`), the old holder showing it until the move commits: for a
  channel page when the candidate's channel is adopted, for a URL page at its first `pageState`. A page the
  viewer refuses stays where it is and goes to that viewer again only after the session's next lead report
  (`RemoteOverlays.refusals`); an ask or pick it refuses comes back here. This Mac being unable to show work yet
  (modal busy, session off screen, slot taken, pane hidden) leaves it where it is until the next pass. A candidate whose viewer is no longer wanted, whose holder was lost, or whose
  channel is not claimed in time is dropped, before any new offer.
- Every hand-over carries `offer` (kind `offer.id`, `PresentationHub.newOffer`) and the viewer echoes it, so a
  reply to an earlier copy is refused. A viewer without `offer.id` is never handed back a piece it gave up while
  connected (`OfferlessHolders`), a refusal included. An `offer.id` viewer holds a pick while its modal is busy and a GUI ask while
  its row is off screen, instead of refusing.
  So a Mac origin moves a GUI ask or pick that a connected viewer or this Mac shows only to an `offer.id` viewer
  (#1026): an older one could refuse it, ending it cancelled. A refused terminal ask is drawn here, so it moves to any viewer.
- A lost viewer's work goes where new work would: on a Mac to `pendingRecipient`, else here, a page with its
  outcome still pending and dismissed only when no slot here can show it, a GUI ask that cannot be seen here as
  `presentation-lost`; on agterm-server back to pending. A Mac shows here a recovered page the next viewer refuses. A page whose connection breaks after it loaded under its
  current offer is offered once more, the same viewer included (`AppStore.remotePageLost`), and a retried page
  that breaks again before reporting loaded ends. A close of the copy that broke, overtaken by the channel's end,
  still dismisses the page offered since (`RemotePage.withdrawnOffer`). A first break with no load, or a viewer without offers, keeps the
  earlier handling: the page ends on a Mac and waits for a viewer on a server. A bridge request on a channel that
  is no longer the page's registered one is refused.
- A row whose stream is not up says so on its sidebar indicator, naming the host. Retrying is automatic;
  closing and reattaching the session is the manual way to retry now.
- The origin bounds each stream: 256 KiB a line checked before delivery, a bounded outbound queue whose
  overflow closes the subscriber, a hello deadline, and a drop when the source session leaves.
- XCUITest exemption: `zmx.present` needs a second app as its peer, and its effects on a viewer are the
  existing status, context, notification, HUD and pane paths those suites already cover. `ControlServerRemotePresentationTests`
  runs both roles in one process over the real bridge binary instead.
## agterm-server and remote windows

`site/docs.html#remote-server` owns the user contract and `site/commands.html#remote` the commands.

- agterm-server (`AgtermServerKit`, product `agterm-server`) keeps a windowless `AppStore` on Linux.
  Every pane is a zmx daemon in a systemd user scope of its own, so a server restart or crash keeps it.
- `ServerCommandPolicy.served` is default-deny: a protocol command reaches the server's store only once it
  is listed there, and `HeadlessCommandPolicy` gives the physical-window reason for the rest.
- The Linux rendezvous is `ControlResolve.defaultStateDirectory`: `$XDG_STATE_HOME/agterm` (absolute only)
  or `~/.local/state/agterm`, so a bare `agtermctl` over ssh finds the socket. zmx sockets live under
  `XDG_RUNTIME_DIR`, and the server refuses to start without one (`ServerConfiguration`).
- `catalog.subscribe` hands its descriptor to a stream like `zmx.present`: a hello with `CatalogVersions`,
  a snapshot carrying `epoch`, `rev` and `catalogID`, then diffs (`CatalogHub`, `CatalogDiff`).
  A snapshot clears an applied receipt once it reaches that receipt's epoch and revision
  (`RemoteCatalogActions.catalogMoved`); it never settles a lost reply.
- A structural command with `opID` and `epoch` answers `CatalogReceipt` (`ServerActions+Receipts`) and runs
  once while its receipt is among the 512 the table keeps (`CatalogOperationTable.capacity`); another epoch is
  refused. `--expect-panes` and `--expect-scratch` refuse it
  when the target changed under it. `catalog.op` reads the table and fences an id it does not hold, so
  the command arriving later is refused. The remote window never resends: a lost reply becomes `unknown`,
  settled through `catalog.op` or dropped once its target leaves the catalog.
- Asks, picks, pages and overlay jobs on the server wait unpresented until a viewer that can show them is
  their pane's recipient (`AppStore+Interactions`, `ServerStreams`). `offerPending` runs on a grant and a lead
  report, and the placement pass offers after its moves, an owner's loss included, inside `hub.batch(session:)`, which commits each viewer's share on its own;
  `AppStore.pendingRecipient` also requires the pending kinds. Only ask and pick take `--timeout`
  (`armDeadline`); a page or job's claim window starts when it is offered, a claimed job is never
  relaunched, and a restart forgets everything still waiting.
- A viewer tells a headless origin from a Mac by `RemoteBinding.originHeadless`, from `zmx.tree`'s
  `headless`. Only for such a row does a GUI ask for an offscreen row wait hidden and a busy window queue a
  pick. `version` reports `headless`, and the CLI binds an untargeted pick to `AGTERM_SESSION_ID` only then.
- A remote window's store is filled by `RemoteCatalogMirror` from `RemoteCatalogClient`'s stream, over
  `SshConnectionPool` masters of at most eight channels each, below stock sshd's `MaxSessions 10`.
  A pane joined to a master ignores its own ServerAlive options, so the master runs the pane attach's
  `RemoteSession.keepAliveCheck` itself; without it a half-open link keeps passing `ssh -O check`. The
  standalone `RemoteSession.forwardCommand` runs it too, or its forward outlives the link with the page's port dead.
  Structural actions go to the server through `RemoteCatalogActions` and are disabled while disconnected,
  never queued; `RemoteWindowViewState` keeps what this Mac detached and its kept views.
- `workspace.new` sent by a remote window holds the host's reply until the window shows the workspace, 5 s at most, so
  the next command can name it; without `--collapsed` it then becomes current and joins an enabled filter (`adoptWhenShown`), as locally.
  A selection, target or filter change made meanwhile wins. Past the 5 s it answers ok all the same, since an error
  would make a script create a second one, and until the window catches up `active` is still the previous workspace.
- A catalog session's `name` is its resolved label and `customName` its manual name, `""` when it has none.
  A remote window's terminal row takes `customName` as its own, so an unnamed row follows its terminal title as a
  local one does (#991); a page row takes `name`. An omitted `customName` marks an older server, whose `name` is
  taken instead, so the server sends `""` for an unnamed session, never nil.
- A loopback URL page on an origin, agterm-server or a Mac, opens through `PooledForward` on the row's ssh master, or
  a standalone `RemotePortForward`, only for a presenter listing `PresentationHub.pageForwardKind`.
  A plain `.url` page naming `*.localhost` comes from an origin predating that name and is refused
  (`showReplicaPage`), since it would load this Mac's own server.
- The server keeps page rows: `session.page`, `session.companion.page` and `session.companion.page.attach` are
  served, the page rows take operation receipts, and a loopback URL is refused
  (`OverlayHtmlError.serverLoopbackRow`), since a page row has no forward path.
  The catalog marks one with `CatalogSessionFields.page`, no panes and its own id as `primary`.
  A viewer's hello sets `CatalogHello.pageRows`; `CatalogHub` sends any other viewer the catalog without page rows,
  diffing the filtered catalogs and padding the revisions it skips with `catalog.skip` frames, an unknown kind an older
  viewer steps past. A companion of a filtered page row loses its `parent` there and shows top-level.
  The iPhone app sets it too, and opens a page row as a `PageSession` through the same `page-attach`.
  Backgrounding the phone ends its ssh link, so there a lost channel keeps the loaded page and the next claim replaces
  only the channel (`PanePages.rejoin`); a URL page claims no channel, the catalog alone ending it.
- A Mac window's sidebar panel reaches only a viewer whose hello sets `CatalogHello.panel`, the iPhone app:
  `CatalogSnapshot.panel` and `panel.changed`, filtered per `CatalogHub.Shape` like page rows, so a Mac viewer, which
  shows its own panel, gets `catalog.skip` instead. The phone claims the page with the hidden `sidebar.panel.attach`,
  which `PageAttachmentBook` offers under the window's id, and its bridge builds through `request(from:panel:)`
  (`PageServeHost.pageAttachmentPanel`); `CatalogPanel.reload` carries the panel's reload revision, which the phone
  answers by loading the file again.
  Its user cannot see what is current on the Mac, so `HtmlBridgePanel.showsSelection` is false there and
  `HtmlBridge.phoneRefusal` refuses a request that would act on it:
  - a session or `surface.*` command with no target, a window alone or `targets` it ignores, and `active` or a blank in any session address;
  - a `workspace.*` command, bar `new` and `filter`, without a named target, and `active` or a blank as the `workspace` of
    `session.move`, `session.companion.promote` and `msg.send` or the anchor of `workspace.new`; `root` needs a named window where it would be the frontmost one's;
  - a window in a field the command does not read, or a blank one, which would reach the frontmost window (`misplacesWindow`):
    `window.*` reads only the target, `HtmlBridge.windowScoped` only `args.window`, `sidebar` and `window.go` neither; unaddressed, `sidebar`,
    `sidebar.mode`, `window.go` and `window.remote.dismiss|reconnect` still act on the frontmost window;
  - `recent.open` without an entry, and `session.go` and `workspace.go` always.

  The phone shows the refusals in `HtmlBridgeError.phoneMessages` over the page.
- A remote window builds a page row as `.page` content (`catalogRowAdded`):
  `ControlServer+CatalogPage` claims a view through the server's `page-attach` and shows it with the shared replica
  builder. Waiting for the catalog connection, an unreachable server and a channel end retry, and each shows the
  reason as the row's failed page; a server refusal stays shown and is not retried. The row closes only when the
  catalog removes it; `session.detach` ends the view and `session.reattach` claims a new one.
- A Mac in Live sessions mode serves each of its windows as a catalog too, reversing the Linux server plan's
  headless-only rule at Eugene's request; `site/docs.html#remote-window-mac` owns the user contract.
  - Advertisement: its `version` keeps `versions` nil and adds `macCatalog`, so an older viewer refuses before it
    subscribes; the hello names the window (`CatalogHello.window`, saved as `WindowSource.originWindow`).
    `OriginCatalogRefusal` answers through `CatalogFrame.refused(reason, final)`: only a closed window is retried.
  - `CatalogStream`, `CatalogHub` and `CatalogOperationBook` are shared with agterm-server behind `CatalogStreamHost`
    and `CatalogOperationHost`. `OriginCatalog` holds one window's hub, `CatalogPublisher` and receipts from first use
    until quit, on `ControlServer.originEpoch`, and rebinds to the store when the window reopens.
  - Publication: `CatalogPublisher` reruns the projection under Observation and `markDirty` covers mail and Recent
    Closed. Pane liveness is `CatalogPaneEvidence` from `zmx list`, read off the main actor only when it can change
    (`readOriginEvidence`) and before `catalog.subscribe` answers, which refuses a failed read for a retry.
  - `OriginCatalogProjection` lists a row once a pane or its scratch runs or a pane exited held, then keeps every
    pane, a stopped one `held`; every pane held is `.ended`. A viewer never attaches a held pane
    (`AppStore+Catalog`) and stops reconnecting one (`waitingSurface`, `handlePaneExit`).
  - Op scope: an `opID` request runs in the window `--window` names (`originOperation`), before the remote route;
    `OriginCatalogScope` refuses targets, anchors and undo ids outside it, rows attached from a third Mac, and a
    workspace delete while it holds them. Creation, conversion, undo and Recent Closed never select on the origin.
  - All windows: a hello with `windows` (advertised as `macCatalog.windows`) gets one stream carrying every open local
    window, the iPhone's list. The Mac answers a hello and a `catalog.windows` list, resent as windows open, close or
    rename (`trackOriginWindows`); the viewer asks for each window with a `catalog.window`-wrapped hello, one at a time,
    and every frame of that window's catalog travels wrapped, ping and ack included. A wrapped hello for a window
    already served subscribes it afresh, which is how one window is refreshed. The stream pings itself so a viewer
    with no window asked is still reaped, and any window it cannot send to closes the whole stream.
    `CatalogProjection.fitting` measures a row holding a question in its wrapped addition; when that is too large, it
    omits the question's context and, if needed, the question.
    agterm-server refuses `windows`; receipts stay on the window-scoped `catalog.op`.
  - Lead (`site/docs.html#remote-sessions-lead`): claimed on a user's open (`WindowLibrary.takeOpenClaim`), for rows
    the viewer creates, reopens or undoes (`RemoteOperation.claimedRows`) and for the new pane of a split it adds
    (`claimSplitWhenShown`, which focuses it too, on a server window as well) and for a pane it restarts (`leadRestartedPane`), never on reconnect or relaunch; a pane reported before its claim is reattached with it
    (`ZmxLeadBook.claimOnReport`).
- Under musl every `ServerProcess` spawn re-execs the server as `CleanExec`, which closes inherited
  descriptors in the single-threaded child: musl has no closefrom file action, and Foundation opens files
  without `O_CLOEXEC`.

## Pane lead

- zmx keeps one leader per daemon and applies only its grid. Stock zmx moves the lead to whichever client
  sends bytes it classifies as typing, which `session.type` on the origin is, and so is a terminal's reply
  to a Kitty keyboard-status query. `scripts/zmx-patches/0001-explicit-leadership.patch` adds an opt-in:
  a client attached with `ZMX_MANAGED=<nonce>` leads only by claiming at attach (`ZMX_MANAGED_CLAIM`), its
  input is dropped while it follows, and a resize from it never claims a vacant slot. Every attach agterm
  starts is managed; a stock client on the same daemon keeps upstream behaviour.
- `zmx.attach` claims in every pane, so the attaching Mac's grid applies with no key press. A local pane
  attaches WITHOUT the claim: it leads a daemon nobody leads, and one relaunched under another Mac's lead
  comes back covered instead of taking it, unless it reclaims the lead it saved (below).
- The client reports its role as a TITLE, `OSC 2;zmx-role;<nonce>:<unowned|leader|follower>:<generation>`,
  intercepted in `GhosttyCallbacks` ahead of `applyTitle`. Not OSC 777: libghostty drops a desktop
  notification that follows another within one second APP-WIDE (`Surface.zig showDesktopNotification`),
  which lost the report after every re-attach and would lose one of a split's two. The nonce is per
  attachment and the daemon unsets it before spawning the shell, so neither a program printing the title
  nor a report from a surface the pane already replaced is accepted; a program that enables
  `title-report` can read it back and forge its OWN pane's role, which is accepted.
- A static `title` in the user's ghostty config makes libghostty drop every OSC title, the reports
  included, while the daemon goes on enforcing a role the app never learned: a follower's
  `session.type` would answer ok for input the daemon drops. `GhosttyApp.clearStaticTitle` therefore
  clears the key in EVERY config build, reload and per-surface overlay included, keeps the string as
  `staticTitle`, and agterm applies it itself where libghostty used to: when a pane is wired, in place of
  every title a program sets, and to every surface on a reload.
- The client writes a report only where it cannot split an escape sequence or a UTF-8 character,
  tracked with Ghostty's own `Stream.nextSliceUntilGround`, and forces one with CAN after 250 ms. The
  daemon reports to a client only when ITS role changed, so CAN lands in a fresh terminal or one about to
  be covered, never in the continuing leader's.
- `ZmxLeadBook` holds the state, keyed by pane identity so it follows a swap or a promoted split.
  `lead` on each primary/split surface node reads it: `leader`, `follower`, `unowned`, and omitted until
  the pane's zmx reports. A pane with no daemon never does, which is every local pane outside Live
  sessions mode, and neither does an origin or a zmx without the patch. Such a pane behaves as
  before and is never covered. A role change emits `tree.changed`.
- A pane that does not lead is covered (`PaneLeadCover`), by every host of its terminal: the deck, where
  it sits BELOW the pane's own pane overlay and hides while one is up, terminal zoom, and the dashboard.
  A dashboard cell's cover takes no click and offers no takeover, since the cell owns its clicks and keys.
  The daemon ignores a session switch while its leader is managed: the client's nonce, its generation and
  what it reads and types through the daemon are all bound to that one session. Taking the lead is always a FRESH attach into a
  new surface, by the first key or a click on the cover, by `session.lead`, or by itself when the role turns
  `unowned`. The automatic one omits the claim, so it leads only if the daemon is still unowned when it
  arrives and cannot take a lead someone claimed meanwhile.
  A reconnect after a dropped link, an attached row's origin scratch included, also sets `ZMX_MANAGED_RECLAIM` to
  `ZmxLeadState.reclaimAfterDrop`: the nonce
  of the attach that led at the drop, or the one an attach that dropped before its first report was reclaiming.
  zmx patch 0008 decides at Init, in one step: the reconnect leads while the leader is that attach, matched by the
  token every managed client sends in `Identity`, or one that filled a vacancy without a claim and has sent no
  key, paste or mouse press since. Anything else leaves it following, so it never takes a lead someone used.
  A pane's first attach after a window restore, launch or reopen, reclaims the same way. Each save writes
  `ZmxLeadBook.savedLead` per pane identity: the state's `reclaimAfterDrop`, for a pane not attached since the
  restore its armed value, and for one parked to reconnect, whose state `remotePaneStopped` dropped, its
  `RemoteReconnectBook` entry's `reclaim`. An attached row's attach line takes `AttachedOriginSnapshot.Pane.lead` directly. The
  others go through `ZmxLeadBook.arm`: `SessionSnapshot.leads` (local Live primary, split and scratch) in
  `AppStore.restore`, never `session(from:)`, which also rebuilds Recent Closed rows, and
  `RemoteWindowViewState.SessionView.leads` on the mirror's FIRST snapshot only, which disarms whatever that
  reconcile did not attach. The attach reads `pendingReclaim` and `begin` consumes it, so a fallback launch
  without a daemon keeps it; `finalizePaneIdentities` forgets a closed session's panes, scratch included.
  A remote window's claim wins, and its scratch, which is not managed, never reclaims.
  `zmx type` and `zmx send` are not use. An older daemon ignores `Identity` and the reconnect follows as before. In place repair was rejected: libghostty
  reports a new grid before its terminal has it, and the role report reaches the app a main-queue hop
  after the bytes behind it, so a replay could be parsed at the old grid.
- `agtermApp.reattachPane` runs none of the pane's close paths: session, daemon and pane identity stay,
  so the program keeps its `AGTERM_PANE_ID`. The cover stays up from the swap until the new client's
  first report. An open search owned by the old surface is cleared synchronously, since END_SEARCH
  answers through a callback `destroySurface` clears first; a dashboard cell's transient font is carried
  as the override and never seeds the new surface's own size. `remotePaneStopped` drops the pane's
  lead state when an attach ends on its exit prompt or waits to reconnect, a failed take-over included,
  or the lead cover would hide the pane notice and swallow the key that closes it. The launch
  attaches and never creates: a trailing `/bin/sh -c` fails when the daemon is gone, locally as for an
  attached pane, so a vanished session ends the pane. An attached pane is
  rebuilt from `RemoteBinding.Origin`, never from the pane's first command line, which carries that
  attachment's nonce.
- The takeover key is consumed with its repeats and its release, and a Command chord on a covered pane
  is swallowed without taking the lead. Paste, drop, IME and mouse need no app-side guard: the daemon
  drops a managed follower's input.
- The role the app holds is a REPORT, a main-queue hop and up to 250 ms behind the daemon, so it never
  decides delivery. For a LOCAL pane, after its zmx's first role report, `session.type` ALWAYS goes through
  `zmx type`, which queues bytes without the lead and acknowledges them, and `surface.cursor` plus
  `session.text --all`/`--lines` are ALWAYS answered by `zmx screen`, the daemon's own terminal, which
  has the leader's layout. Keying these on the cached role answered ok for input the daemon had already
  started dropping. This is what keeps pane-to-pane automation, the chat transport included, working on
  the Mac a session runs on while another Mac leads it. A failed daemon call is an error, never a fall
  back to the surface. The main pane's realize poll repeats the check before each inject.
- Accepted limit: between a local pane's attach and its first role report the pane types through its
  surface, so a `session.type` there can answer ok for input a daemon led from another Mac drops. The
  window is one pane spawn plus the report lag. Probing `zmx type` before every call was rejected: a
  daemon from a build predating the patch never reports and ignores the `Type` tag, so each call to it
  would time out again.
- `zmx type` is keystrokes, not bytes and not a paste: `session.type` sends each line ending as one CR
  and the daemon encodes every CR as a Return press and release, and every run between them as typed
  text, with Ghostty's own key encoder against its terminal's LIVE keyboard mode. A program that asked
  for the kitty protocol therefore gets `CSI 13 u` and the release where a shell gets a bare CR, exactly
  as `inject`'s key events do; a fixed CR was wrong for every such program in an ordinary live pane.
  A pending IME composition is sent FIRST on the same acknowledged call and dropped locally only once
  the daemon took it: committing it through the surface would race the scripted line or be dropped.
- The default `session.text` is the one read whose meaning is the pane's own scrolled viewport, so it
  stays on the surface while the pane leads and moves to the daemon only while it is covered. That read
  alone keeps the one-hop window after a demotion.
- Commands that act on the pane's OWN surface are refused while it is covered, with `pane is covered
  while another device leads it; take the lead first (session lead)`: `session.paste`, `.selectall`, `.copy`,
  and a `session.search` that opens, updates or navigates, judged on the PINNED `searchSurface` when a
  search is open. They would otherwise answer ok for a paste the daemon drops or select text laid out
  for another grid. `session.search --to close` stays available, being cleanup. A pane that leads keeps
  the native action and its read-back and NO delivery acknowledgement, the role report trailing the
  daemon by up to 250 ms; paste is not routed through `zmx type`, which is keystrokes and would lose
  bracketed paste.
- A covered pane ATTACHED from another Mac refuses all three with `pane is in use on the Mac it runs
  on; take the lead to drive it from here`: its daemon is an ssh away and these reads are synchronous.
- `session.lead [--pane]` is the control twin of the cover's key and click. A pane that already leads answers ok;
  one still attaching without the claim (a reconnect, the unowned retry) answers ok and takes the lead on
  its first report, as a key or click on its cover does; one with no reported role answers `pane has no lead to take`; a scratch outside Live
  sessions is refused.
  Read back `lead`.
  It has no menu item or chord: the cover is its GUI surface.
- The far side runs the ORIGIN's zmx, so both Macs need the patch. Against an older origin nothing is
  reported, no pane is covered, and the pre-patch behaviour holds: the attach follows until a typed key.

## Session backgrounds

- `session.background image|text|color|clear` persists a host-free `BackgroundWatermark`.
  Image requires existing PNG/JPEG path without controls. Text is capped at 256 characters and may set
  color. Image/text accept opacity 0...1, typed fit, position, and repeats. Color requires `#rrggbb` and
  uses window opacity, not a per-call value.
- Apply to main, split, and scratch through retained per-surface config overlays. Image/text force
  background opacity 1; solid color emits background plus current window opacity; include font size so
  session zoom survives. Free configs only when surfaces die.
- Text rasterizes under `<stateDir>/watermarks/<sessionID>.png` with live foreground default. Regenerate on
  restore/theme change; remove on clear, text-to-image, and permanent deletion.
- Shared config reload wipes surface overlays, so resolve theme colors then reapply. Opacity-slider changes
  must reapply color after `windowOpacity` updates, including within-range drags that do not reload.
- `Fit`/`Position` are CaseIterable typed enums. Revalidate free-text path/color during emission.
  Tree reads the stored background specification. See [[libghostty]] for live OSC 11 precedence.
- `--pane left|right|scratch` writes a per-pane override (`Session.paneBackgrounds`) over the session
  default; a pane renders `override ?? default`, so the scratch keeps inheriting (#274). Set and clear
  without `--pane` touch only the default; a pane clear returns that pane to inheriting.
  Right needs `hasSplit`, scratch a live scratch surface; otherwise the request fails.
- Overrides follow the terminal: `swapPanes` swaps left/right, `closePrimaryPane` promotes right to left,
  `closeSplit` and `closeScratch` drop theirs. Left/right persist; scratch never does.
  Text overrides render to `<sessionID>-<pane identity|scratch>.png`, removed with their pane.
- A pane set applies to that surface only; a default change re-applies only inheriting panes, since
  re-applying clears an overridden pane's OSC 11 latch. Tree `paneBackgrounds` lists overrides only,
  never effective values, omitted when none.
- Washes blend toward the pane's own solid color (`Session.washColorHex(for:)`). The floating backdrop
  paints `backdropWashRegions` opaque and fades the group once, so no pane is muted twice.

## Documentation mirrors

- Keep the bundled skill synchronized with commands, arguments, results, keymap, and model.
- `site/commands.html` documents every command, invocation, arguments, and read-back; `site/docs.html`,
  README and the skill link to it rather than restating the catalog.
