<!-- agterm-skill -->

# Troubleshooting agterm and reporting problems

Two jobs: (1) diagnose a problem from inside an agterm session, (2) help the user file it on the repo
as a bug (issue) or a feature/question (Discussion) — safely, never posting without approval.

The full user-facing version of the diagnostics below is the repo's `docs/troubleshooting.md`.

## Diagnosing from inside a session

You are inside agterm (`AGTERM_ENABLED=1`). Use:

- **Live state** — `agtermctl tree --json`, `agtermctl window list --json`.
- **Keymap problems** — `agtermctl keymap reload` prints the parse-diagnostic count (`0` = clean). A
  non-zero count means `keymap.conf` has problems; `agtermctl keymap list` prints each one with its line
  and message, and the user also sees the list in Settings ▸ Key Mapping.
- **A keybinding does not fire** — run `agtermctl keymap list`. Check diagnostics and the binding in
  `actions` or `commands`. Focus a terminal pane and check that the action is available. The monitor
  runs enabled actions from the loaded keymap even if the menu shows a different chord. Check `menu`
  for shortcuts AppKit handles. Alternatives, custom commands, `undo_close` and `toggle_fullscreen`
  have no agterm menu shortcut. The menu carries `reload_page` only with a reloadable page and no open palette.
- **Ghostty settings** - `agtermctl config reload` re-reads the ghostty config and prints the diagnostic
  count (`0` = clean). The count covers every config source, not just `ghostty.conf` (libghostty does not
  record which file a diagnostic came from), so check the Console log for the offending line. `ghostty.conf`
  (next to `keymap.conf`, always loaded) is where agterm customizations go; it overrides the bundled
  defaults, and the global `~/.config/ghostty/config` is NOT loaded unless Settings ▸ General ▸ Use my
  global Ghostty config is on. Values agterm emits from Settings load last and win over matching values
  here; the current list is at https://agterm.com/docs#ghostty. Use it for keys the UI does not expose,
  e.g. `macos-option-as-alt`. Most keys apply to open panes on reload, but layout keys (`window-padding-*`)
  and spawn-time keys (`term`, `shell-integration-features`) only take effect in a new session/window
  or after a relaunch. Full reference: https://ghostty.org/docs/config. Two values in it do NOT apply:
  `ssh-env` and `ssh-terminfo` for `shell-integration-features`. Ghostty implements them by replacing
  `ssh` with a wrapper calling a `ghostty` CLI absent from agterm's bundle, so agterm forces both off
  after reading the config and keeps every other flag. Setting either is by design a no-op, reports no
  diagnostic, and is NOT a bug. For remote terminfo, install the entry once per host and account with
  `agtermctl terminfo install <host>` (local-only, no socket; `-p`, `-i`, `-J`, `-F` pass through, other
  connection settings belong in `~/.ssh/config`, and the execution settings are the installer's own). The symptom it fixes is `less`, `vim` or `apt` on the remote
  warning that the terminal is not fully functional, because `TERM=xterm-ghostty` is unknown there.
- **Logs** (unified logging, subsystem `com.umputun.agterm`):
  ```bash
  log show --predicate 'subsystem == "com.umputun.agterm"' --info --last 30m
  ```
  Categories: `GhosttyApp`, `GhosttySurfaceView`, `WatermarkRenderer`, `NotificationManager`,
  `SettingsView`, `SettingsModel`, `ActionRunner`, `ControlServer`, `launch` (startup
  milestones, once per process).
- **Files** — keymap `~/.config/agterm/keymap.conf`; agterm-scoped ghostty config
  `~/.config/agterm/ghostty.conf`; settings `~/Library/Application Support/agterm/settings.json`;
  socket path in `$AGTERM_SOCKET`.

### "Keymap editor won't open"

Edit Keymap runs `$VISUAL`/`$EDITOR` (else `vi`) in an overlay via the login shell. The most common
cause is a **GUI editor launched without a blocking flag** (`code`, `subl`, `zed`, `mate`, `cursor`):
it returns immediately, so the overlay flashes shut. Fix: `export EDITOR='code -w'` (the editor's wait
flag) in the shell rc. `$EDITOR`/`$VISUAL` must be **exported** (`export EDITOR=…`, or fish `set -gx
EDITOR …`) so it resolves regardless of your login shell — a non-exported value falls back to `vi`. It
also no-ops with no session selected or an overlay already open.

### "Custom action does nothing"

Causes, in order: a parse error (see the diagnostics); the chord conflicts with a built-in or another
custom command and was dropped to palette-only (it still runs from `⌃⇧P`, tagged `custom`); a reserved
chord (Tab with Control held); a first chord without a modifier or function key
(`f1` through `f20`); a native text field, Settings, another auxiliary window or a sheet has focus.
Try the shortcut in a terminal pane. The command runs in a non-interactive
`/bin/sh -c` (no aliases/functions, a smaller `PATH` — use absolute paths or `$SHELL -lc '…'`); a
non-zero exit posts a failure banner (meaning it DID fire and failed). Reload after edits:
`agtermctl keymap reload`.

### "An overlay or --command session opens then instantly closes"

The program exited immediately. Check `agtermctl session overlay result --json` — `exitCode: 127` is
"command not found": `session overlay open`, `session scratch --command`, and `session new --command`
run the program with the app's GUI `PATH` (the launchd default — no `/opt/homebrew/bin`), NOT your login
shell's PATH, so a bare Homebrew or other non-default binary isn't found. Fix: give an absolute path
(`/opt/homebrew/bin/htop`) or wrap in a login shell (`zsh -lc 'htop'`). Any OTHER exit code just means
the program ran and exited on its own — the overlay/session closes when its command finishes, by design.

⌘C/⌘V/⌘A copy/paste/select-all on any layout by default, via two layers.

The **Edit menu** owns them first: its stock Copy/Paste/Select All items carry ⌘C/⌘V/⌘A as menu key
equivalents, which AppKit matches against the character the layout produces. An enabled item consumes the
key before the terminal sees it. The items enable only when the terminal can service them — Copy needs a
selection, Paste needs something pasteable on the clipboard (text, or a file/web URL, which pastes as a
shell-escaped path), Select All needs a live surface. Cut stays disabled for the terminal (it still works in
a text field, such as the inline rename or a palette's search box). Undo and Redo are not in the menu at all:
agterm has no undo, and ⌘Z belongs to File ▸ Reopen Closed Item. Because these are standard menu shortcuts,
⌘C/⌘V/⌘A are NOT rebindable through `ghostty.conf`.

agterm's bundled ghostty defaults are the **fallback**, binding all three to the physical key POSITIONS
(`super+key_c`/`super+key_v`/`super+key_a`), matched by keycode regardless of the character the layout
prints. They fire whenever the menu equivalent does not: on a Russian/Greek/etc. layout the physical C key
yields `с`, so the menu's ⌘C never matches and the keycode bind runs instead; likewise a ⌘C with no
selection, or a ⌘V with nothing pasteable, leaves the menu item disabled and reaches the bind on ANY
layout. The three binds deliberately omit ghostty's `performable:` prefix so they always consume the key,
and one that cannot act simply does nothing. With that prefix the unperformed press fell through to key
encoding — invisible under legacy encoding, which drops ⌘ chords on macOS, but the kitty keyboard protocol
reports them and the program renders a stray `^[[…u` as text. This is why copy, paste, and select-all all
keep working on a non-Latin layout. (ghostty's own
`super+c`/`super+v`/`super+a` match the produced CHARACTER, so alone they would miss there — `super+key_a`
in particular exists because without it ⌘A would silently do nothing on a Cyrillic layout.)

To remap a shortcut ghostty still owns: a physical key name (`key_c`, `key_v`, …) matches by position on
any layout; a bare letter (`c`, `v`) matches the produced character. Edit `~/.config/agterm/ghostty.conf`,
then `agtermctl config reload`.

### "My live session came back as a fresh shell"

Check these in order:

- **Restart after selecting Live sessions.** The restore mode is fixed when agterm starts. Changing
  **Settings ▸ General ▸ Restore sessions** affects the next process, not sessions already open.
- **Read the eligibility reason in Settings.** Live mode requires zsh or fish as the macOS login shell (or as the
  absolute path in the ghostty `command` agterm loads, including an inherited global config and
  `config-file` includes, last value winning, read only at launch) and the bundled zmx and shell-integration resources (`ZDOTDIR` for zsh, `XDG_DATA_DIRS` for fish). If the launch
  cannot use live mode, every pane starts as an ordinary shell.
- **Inspect actual backing with `tree --json`.** Primary and split surfaces report `backedByZmx`; the session
  field is true only when every existing primary or split is backed. The sidebar deliberately has no zmx
  indicator.
- **Confirm the pane is in scope.** Primary and split panes can survive. Scratch, overlay, and quick terminals
  are temporary by design.
- **Start from `agtermctl zmx list`.** It reports every daemon and the pane claiming it, with the
  restore mode as a header. `claimed` with zero clients is a CLOSED window's resting state, not a leak;
  `orphan` is what `zmx prune` takes. `unknown` means the pane inventory was incomplete, so nothing
  can be pruned until that is resolved.
- **A missing daemon is recreated, running the pin or the captured command.** A reboot or a stale daemon leaves nothing
  to attach, so agterm creates one under the saved name and runs the pane's `session restore` pin, or else replays the
  command that pane was running at the last capture, taken every 5 minutes and at a clean quit. A fresh shell
  instead means no pin or capture applied: the pane has no pin, and its window was closed before the quit, the
  process had exited, it started after the last capture, it ran outside its pane's
  directory when that capture was taken, its directory no longer exists, or the command is refused by `restore-denylist.conf`.
  `agtermctl zmx kill` is not one of these — it closes a shown split
  or promotes a primary rather than leaving a daemon to recreate. To check what was captured, read
  `foregroundCommand` in `windows/<id>.json` while agterm is STOPPED: the next launch moves it into memory
  and rewrites the file with nil, so a running app shows null there until its first 5-minute capture.
- **A tool asks for the microphone again after every update.** The pane was created before the session
  host and reads `orphaned` in `agtermctl tree --json`, so macOS charges each tool version separately. Agterm ▸
  Reset Live Sessions… (or `agtermctl zmx reset --force`) ends those sessions' processes at the next launch
  and recreates them under the host; agterm quits and reopens itself, captured commands start again where
  possible, and the notification afterwards says how many sessions were covered. A session whose old process
  could not be confirmed gone gets no command restarted and the reset can be run again.
- **After an update, an attached session still needs a key press, or a zmx change seems missing.** A live
  session keeps the zmx it was created with through app updates. `agtermctl zmx list` marks such rows
  `outdated`; Agterm ▸ Reset Live Sessions… (or `agtermctl zmx reset --force`) recreates them on the current
  zmx, with the same cost as any reset: running work stops and agent conversations need resuming.
- **An older live session lost the microphone, screen recording or computer control, or cannot reach the local
  network, after an update, or after a
  logout cannot reach services of the ended login** (`No user exists for uid 501`, no keychain or codesign
  identities, `pgrep` reports `sysmond service not found`, `launchctl managername` prints
  `Could not get manager name`). A changed helper build or a new login gets its own session host, and a session
  keeps the host it started under while that host runs; `agtermctl tree --json` marks a pane still supervised by
  an earlier host `liveHostStale` (or `splitLiveHostStale` for its right pane). On macOS 27 and later the host can run inside the login session
  and end with it at logout; a surviving session then reads `orphaned`, and the same reset or restart moves it. A host started by agterm
  0.50.0 or earlier runs from the installed app, which an update deletes, and macOS can then refuse that session's
  privacy requests; later versions run it from a copy in the state directory's `host` folder and keep them, unless
  the log says `live bundle copy failed`. Local network access can still stop after an update. A new live session has
  these permissions; for the local network macOS may first ask once to allow `agterm-session-`, and connections can
  fail until the user allows it. The mark alone is no reason to
  reset. Agterm ▸ Reset Live Sessions… (or `agtermctl zmx reset --force`) moves it to the current host: it ends
  and recreates the panes it selects, which can include working panes, with the same cost as any reset;
  at every launch agterm asks each earlier host to stop, and one normally stops once no live session runs under it.
  After an update from agterm 0.50.0 or earlier an idle host can stay until logout, which does no harm.
  One pane moves alone with `agtermctl session restart --target 'SESSION_ID' --pane left --command 'COMMAND'`,
  the session's ID from `agtermctl tree` and the command to start (`--pane right` for the split), run from
  another pane: it ends that pane's shell and program and starts the
  command in a new shell; without `--command` it refuses a pane at a shell prompt. After a successful
  restart the pane should read `supervisor` with no stale mark.
- **Live sessions close about 30 seconds after a GUI program starts from one.** macOS force-quits a program
  switched off in System Settings ▸ General ▸ Login Items ▸ Allow in the Background, together with the
  coalition it started in (#985). On macOS 27 and later the session host runs as its own launchd job, so
  only the program goes. A session under a host from an earlier build stays exposed until Agterm ▸ Reset Live
  Sessions…; one whose host fell back after a `session host job ... failed` log line stays exposed, and a
  reset does not help. Switching the program on in Allow in the Background stops it in every case.
- **Switching modes ends detached live processes.** Selecting Fresh shells or Re-run commands and restarting
  reaps the live daemons in this state directory. An unavailable launch that still requests Live sessions
  preserves its claimed daemons for a later eligible launch.

SIGTERM to agterm should leave a backed pane's daemon and process alive for the next launch. Explicitly
deleting its session, workspace, split, or window kills it after any undo grace period.

A reattached screen can look slightly different without being a fresh shell. Usable text, TUI state, and
normal colors survive, but inline images, earlier OSC 133 prompt markers, program-changed palette entries,
and hyperlink metadata already attached to cells do not. New output behaves normally.

Saving settings with this version removes the legacy `restoreRunningCommand` key. If an older agterm opens
the same state directory later, it sees no restore setting and defaults to fresh shells.

### "`tree` shows `(not realized)` right after a launch that replays commands"

That is pacing, not a fault. A launch that replays commands starts each window's visible panes at once,
then the remaining replaying panes one at a time, a short interval apart, so tens of programs do not boot
in the same instant. A session whose MAIN
pane is waiting its turn reads `(not realized)` in `tree` and `realized: false` in `tree --json` until its
turn comes; a queued right pane shows no tag, since `realized` describes the main pane only, so a tree with
no tags is not proof the launch has finished. While a pane waits for its permit, its captured command stays
on the session.
Selecting it, or a command that must act on it (`session type`, `session search`, `session paste`,
`session selectall`, `font inc`/`dec`/`reset`), brings it up at once; reads such as `session text` and
`session copy` answer `session not realized` and leave it queued. A main pane still `(not realized)` long
after its neighbours came up is a different fault, not pacing.

### "My session restore override didn't fire"

You set `session restore` but the pane came back as a plain shell (or re-ran the old captured command).
Check, in order:

- **The launch is in fresh-shell mode.** A `set`/`--none` still saves policy, and `result.text` names the
  active mode. Select Re-run commands or Live sessions in General settings and restart agterm.
- **The pane's live shell survived.** In live mode the pin runs only when the pane's live shell is gone, as
  after a Mac restart. A surviving shell reconnects instead, even when the program it ran has exited, and the
  pin waits for a launch or a reopen that finds it gone.
- **The pane resolved to the scratch, or you pinned `--pane right` on a session with no split.** Both are
  rejected at set time (`the scratch terminal is never restored` / `session has no split`), so nothing was
  pinned — re-read the command's output.
- **The pin landed on the other pane.** Pass `--json` when setting the override and compare `result.pane`
  with the pane you meant.
- **It already fired once this launch or reopen.** The override is consumed once per launch or
  reopen: after it runs, a second
  surface for the same pane in the SAME session (e.g. opening a fresh split with ⌘D) gets a plain shell. It
  is still pinned — `tree` reports `restoreCommand` — and the next launch or reopen arms it again.
- **The split is still hidden.** Its identity and pin survive restart, but the surface is created only when
  the split is shown; the saved policy applies then.
- **The pin was changed before the pane's shell started.** After a launch or a reopen the pane then
  opens a plain shell this time, with or without an earlier pin, and the new pin waits for the next launch or reopen.
- **You reopened a closed session inside its undo grace.** Reopen Closed Item (⌘Z) and `recent open` bring the
  running shell back then, so no new shell starts to run the pin.
- **It is not the denylist.** `restore-denylist.conf` is deliberately bypassed for overrides — an override
  names its command on purpose — so a denylisted basename is never the reason it did not run.

Confirm what is pinned from `tree --json`: the node's `restoreCommand` (main pane) / `splitRestoreCommand`
(split pane) reports the persisted value, which survives after the override fires, so a read at any point
shows the truth.

### "notify says ok but no notification appears"

Check **Settings ▸ Notifications ▸ Show notification banners** first. With it off, `notify` succeeds and
the unseen badge still rises, but nothing is handed to macOS — the command answers `ok` with
`result.text` = `badge updated, but "Show notification banners" is off, so no banner was posted`
(a delivered notification carries no `result.text`). macOS must also have granted permission (System
Settings ▸ Notifications ▸ Agterm), and Do Not Disturb / a Focus mode suppresses banners system-wide.
A snoozed target holds its alerts: `result.text` then says the session is snoozed here; `session unsnooze` ends it.

To separate "never posted" from "posted but not shown": `tree --json` shows a rising `unseen` on the
target session whenever the command reached the notification path, and the log above records both the
posted and the suppressed case under the `NotificationManager` category.

### "Codex sends no desktop notifications"

Codex does not recognize `TERM_PROGRAM=agterm`, so with its default notification method it rings the
terminal bell, which agterm does not turn into a notification. Fix: in Codex's `config.toml`
(`~/.codex`, or `CODEX_HOME` when set), add or change `notification_method = "osc9"` in the `[tui]`
table, adding `[tui]` only if the file does not have it, and restart Codex. The setting applies in
every terminal, so one without OSC 9 support loses its bell. Codex notifies only while its pane is not
focused, unless `notification_condition = "always"` is set.

### "a tool cannot get a macOS permission"

Programs run in a session request Automation, Camera, Microphone, Contacts, Calendars, Reminders, Photos,
Location, Bluetooth, local network, speech recognition, system administration and system audio recording
through agterm while macOS attributes them to it. The prompt names agterm and the answer applies to
programs with that attribution. A dismissed prompt is never re-offered (`osascript` keeps returning
"Not authorized to send Apple events"). The user changes the answer in System Settings ▸ Privacy & Security
under the matching service, for example Automation ▸ agterm. This is macOS policy, not an agterm bug: do not file it.

### "a permission is granted but a tool still cannot use it"

A service shows agterm enabled in System Settings, yet a tool in a session is denied. One cause is a stale
grant: macOS stores each grant with a code requirement, and a grant made while agterm was signed ad-hoc
requires a bare code hash, so a rebuilt or reinstalled agterm no longer matches while the toggle still reads
on. Confirm it before concluding anything: save the row's raw `csreq` blob from the system TCC.db to a
file, the bytes rather than sqlite's printed output (`SELECT writefile('/tmp/ax.csreq', csreq) FROM access
WHERE service='kTCCServiceAccessibility' AND client='com.umputun.agterm'`), then run
`codesign --verify -R /tmp/ax.csreq /Applications/agterm.app`. Only `code failed to satisfy specified code
requirement(s)` is the stale grant; an extraction, parsing, or signature error needs resolving first. The
[stale-grant diagnosis](https://github.com/umputun/agterm/blob/master/docs/troubleshooting.md#an-accessibility-permission-you-granted-stops-working-after-an-update)
in docs covers the `tccutil reset` and the re-grant. A confirmed stale requirement is a machine-state issue,
not an agterm bug: do not file it. A denial with a requirement that does match needs a different diagnosis.

### "a command cannot read ~/Downloads, ~/Desktop or ~/Documents"

macOS protects those folders, plus removable and network volumes, on its own: a separate mechanism from the
services above, gated by no entitlement, and agterm is not sandboxed. The per-folder usage-description
strings are optional and agterm ships one for each, so the prompt carries agterm's wording. The answer is
recorded against the app macOS holds responsible, so another terminal listing the folder proves nothing
about agterm. The user grants it in System Settings ▸ Privacy & Security ▸ Files & Folders ▸ agterm, or
gives agterm Full Disk Access, which covers all of them at once. A dismissed prompt is never re-offered.
`/bin/ls -la <folder>`, against the failing folder itself, usually tells the two causes apart: `Operation
not permitted` for the privacy denial, `Permission denied` for ordinary permission bits, and some `ls`
replacements print the same wording for both. Needing the grant is macOS policy, not an agterm bug: do not
file it.

### "a dropped screenshot reaches a Live pane but cannot be read"

The pane gets the thumbnail's `TemporaryItems/NSIRD_screencaptureui_*` path, but opening it fails with
`Operation not permitted` and Claude Code drops the image silently. In the reported case Full Disk Access fixed
it without a restart; see the [screenshot read diagnosis](https://github.com/umputun/agterm/blob/master/docs/troubleshooting.md#a-dropped-screenshot-reaches-a-live-pane-but-cannot-be-read).

### "Ctrl-V pastes no image into Claude Code in a remote session"

Claude Code's Ctrl-V reads the clipboard of the host it runs on, which in a remote pane is the other Mac or the
server. Use ⌘V: agterm copies the clipboard image, or files copied in Finder, to that host and pastes the path
there, which Claude Code attaches. A paste binding of your own in ghostty.conf, and the bundled one at the V position on a
Latin alternative layout such as Dvorak, paste text only in a remote pane.

### "agterm would like to access data from other apps, over and over"

Use `agtermctl tree --json` to read `liveAttribution` and `splitLiveAttribution`; see the
[tree field definitions](reference.md#tree). The [App Data diagnosis](https://github.com/umputun/agterm/blob/master/docs/troubleshooting.md#agterm-would-like-to-access-data-from-other-apps-keeps-coming-back)
covers the permission guidance: which panes keep agterm's attribution after a relaunch, and Full Disk
Access for `orphaned` and `app` panes. Needing the consent grant is macOS policy: do not file the consent
prompt itself as an agterm bug.

### "The agent-status glyph does not update"

Install the hooks from Help ▸ Install Agent Status Hooks…. For shell-integrated agents, start a fresh shell
so the installer-added `source` line takes effect. For Pi, restart it or run `/reload` so it loads
`~/.pi/agent/extensions/agterm-status.ts`; the extension installs only after Pi has created `~/.pi/agent`.
For OpenCode, restart it to load `~/.config/opencode/plugins/agterm-status.js` (v1) or
`~/.config/opencode/plugins/agterm-v2/tui.js` (v2).
The installer detects the major via `opencode --version` in your interactive login shell; failed detection offers a manual choice.
V1 uses `~/.config/opencode`. V2 uses the shell's `OPENCODE_CONFIG_DIR`, then `$XDG_CONFIG_HOME/opencode`, then `~/.config/opencode`.
The selected directory must already exist. An empty `OPENCODE_CONFIG_DIR` skips v2 with a warning. So does an unavailable shell configuration when `~/.config/opencode` exists; without that directory OpenCode is skipped as not installed.
Re-run it after switching major versions: v2 removes the marked v1 plugin in its selected directory; v1 leaves the v2 directory alone.
User-owned or unreadable v1 files are preserved and reported in the install result.
The v2 CLI plugin follows the selected session and its descendants, excluding background tabs and headless runs.
For agy (Antigravity CLI), restart it to load the `agterm-status` hook in `~/.gemini/config/hooks.json`; it installs only
after agy has created `~/.gemini/config`. Approval prompts show as blocked through agy's status line command in
`~/.gemini/antigravity-cli/settings.json`, which wraps a status line command you already had; a disabled one or an
edited agterm one is left alone, and those prompts then show as blocked only if it still runs agterm's command. A session held active by agy's background work releases when that work ends,
but not when agy exits first: press Esc or Ctrl-C in that pane, or clear the status. Export
`AGTERM_AGY_IGNORE_BACKGROUND=1` before starting agy to complete each turn regardless. A subagent's finish reports completed,
even over a pending question, so the session can show completed while the main agent or another subagent still works.
For GitHub Copilot CLI, restart it to load `~/.copilot/hooks/agterm-status.json` (under `COPILOT_HOME` when set); it
installs only after Copilot has created that directory. A cookbook `copilot-status-hooks.json` beside it reports every
status twice; the installer moves an unchanged one aside.
The installed wrapper resolves the bundled `agtermctl` itself; a bare development build instead needs
`agtermctl` on `PATH`. Moving or replacing agterm.app invalidates the path the installer baked in — the
wrapper then falls back to `agtermctl` on `PATH`, and with nothing there the glyph silently stops
updating. Re-run Help ▸ Install Agent Status Hooks… after moving the app, or install the CLI with
Help ▸ Install Command Line Tool….

### "The agent-status glyph updates the wrong session"

One session's glyph blinks/changes while the work is happening in a DIFFERENT session — typically when
the agents run inside tmux (or a tmux-backed session manager like agent-deck). Cause: the working
process inherited another session's `AGTERM_SESSION_ID`, and the agent-status hook targets whatever id
it finds in its environment. The usual carrier is a long-lived daemon started from inside an agterm
session — a tmux server captures the spawning shell's `AGTERM_*` into its GLOBAL environment
(`tmux show-environment -g | grep AGTERM`), and every pane created on that server inherits it, no
matter which client attaches. Diagnose: find the agent's pid and check its real environment —
`ps eww <pid> | tr ' ' '\n' | grep AGTERM_SESSION_ID` — if the id is not the session the process
lives in, it leaked. Fix a poisoned tmux server without restarting it:
`for v in AGTERM_ENABLED AGTERM_PANE AGTERM_PANE_ID AGTERM_SESSION_ID AGTERM_SOCKET AGTERM_WINDOW_ID AGTERM_WORKSPACE_ID; do tmux set-environment -g -r "$v"; done`,
then restart the affected panes/processes (a respawn is enough; existing processes keep their
inherited copy). Prevent it: start daemons and session managers with the variables scrubbed
(`env -u AGTERM_SESSION_ID … <cmd>`, full list in SKILL.md), or from a shell outside agterm.

By default, Codex 0.160.1 CLI sessions share a background app-server daemon, started by the first
`codex` that needs it, and the same leak follows. The server launches hooks using its inherited
environment, so every daemon-backed session reports to the session that started the server, or to none
when the server started outside agterm or that session has closed. Diagnose: run
`ps eww <pid> | tr ' ' '\n' | grep AGTERM_SESSION_ID` on the app-server process carrying
`--managed-daemon`. Scrubbing prevents wrong-session updates but does not restore status reporting, and
agterm has no automatic mapping from the hook payload's Codex session id to the pane displaying it.
Fix: run `codex --no-daemon`, which keeps the session and its hooks in its own process; that running
session is unavailable for control through the shared server from the Codex desktop or mobile app.
To make that the default for plain `codex`, run `codex features disable daemon_auto_start` once, then
`codex app-server daemon stop`; later plain launches start no shared daemon and report to their own
session. Disabling auto-start alone still joins a daemon that is already running, and stopping it
disconnects the CLI sessions attached to it. A daemon-backed conversation can stay locked after its TUI
exits: if `codex --no-daemon resume <id>` shows "This conversation is open in another app", stop the
shared daemon and press R to retry.

### "Claude Code background session status lands on another session, or on none"

A session started with `claude --bg` or from `claude agents` runs under Claude Code's supervisor, which
starts on demand from the first shell that needs it. By default the session can inherit `AGTERM_*` from
that supervisor rather than the pane that launched or shows it, so its status hooks can report to the
session that started the supervisor, or exit quietly if the supervisor has no session id. `--settings` carries over into a
background session, and its `env` block reaches both the session and its hooks, so `cbg` explicitly
passes the launch session, socket and pane. With the hooks installed (Help ▸ Install Agent Status
Hooks…), launch from the pane that should show the status:

```bash
cbg() {
  claude --bg --settings "$(jq -cn \
    --arg s "$AGTERM_SESSION_ID" --arg k "$AGTERM_SOCKET" \
    --arg p "$AGTERM_PANE" --arg i "$AGTERM_PANE_ID" \
    '{env:{AGTERM_SESSION_ID:$s,AGTERM_SOCKET:$k,AGTERM_PANE:$p,AGTERM_PANE_ID:$i}}')" "$@"
}
cbg "your prompt"
```

The status stays with the launching pane; `claude attach` from another pane does not move it.
`cbg` does not set `AGTERM_WINDOW_ID` or `AGTERM_WORKSPACE_ID`. On Claude Code 2.1.327, the four `cbg`
values reached the Bash tool and a Stop hook.

### "Claude Code's question/permission prompt is unresponsive after switching apps"

Known upstream Claude Code bug, NOT agterm. Do not file an agterm issue for it. While Claude Code shows
an interactive prompt (a question menu or a permission dialog), switching to another app and back leaves
it deaf to the keyboard (arrows and Return do nothing); the normal prompt and the shell still work. On
refocus agterm sends the standard focus-in report (`ESC[I`, DEC mode 1004); Claude Code's dialog handler
mishandles it. agterm emits correct paired focus-in/focus-out and is already macOS focus-first (the
refocus click is not forwarded into the pty), so the terminal is not at fault. Tracked as
anthropics/claude-code#72188 (mouse-click variant #72273). Workaround: answer before switching away, or
`Esc` the stuck prompt and let it re-ask.

### "Claude Code prints links as `label (url)` instead of clickable labels"

Detection, not rendering. agterm identifies as `TERM_PROGRAM=agterm` (see the env list in SKILL.md) and
Claude Code's hyperlink allowlist lacks that name, so it prints the URL. agterm renders OSC 8 links fine.
Workaround: `FORCE_HYPERLINK=1 claude` (Claude Code reads it before any terminal check), or
`env = FORCE_HYPERLINK=1` in `~/.config/agterm/ghostty.conf` for every new shell, after a config reload
(`agtermctl config reload` or File ▸ Reload Config) and a new session; that form also forces links into
redirected output. Open rules skip OSC 8 file links, so `FORCE_HYPERLINK=0 claude` keeps printed paths
reaching them. `env = TERM_PROGRAM=ghostty` there does nothing: agterm applies its identity after the
config file. Do not file an agterm issue for it; the fix belongs upstream (Claude Code recognizing `agterm`
or `TERM=xterm-ghostty`).

### "Every session restores to the directory it was created in"

NOT an agterm bug when a shell wrapper is in play. agterm learns a session's cwd only from OSC 7, reported
by Ghostty's shell integration, which is injected into the shell agterm spawns and does NOT survive that
shell replacing itself. A `.zshrc` that `exec`s a wrapper (Amazon Q CLI, Kiro CLI, Fig) replaces it before
the first prompt, so `currentCwd` is never written and every cwd consumer falls back to the creation
directory: restore, the directory under the session name, `session reveal`, and `{AGT_SESSION_PWD}`.
Confirm with `cd` then `agtermctl tree --json` — the session's `cwd` does not follow the `cd`. Fix in
`.zshrc`, below the block that replaced the shell:
`[[ -n "$GHOSTTY_RESOURCES_DIR" ]] && builtin source "$GHOSTTY_RESOURCES_DIR/shell-integration/zsh/ghostty-integration"`
(a no-op where it already loaded; bash, fish and nushell have their own files in that directory).

Three neighbouring cases share the cause; the block covers all but the last. `exec zsh` at a prompt
replaces a shell that already reported, so the cwd FREEZES at that moment rather than never being set —
the replacement reads `.zshrc`, so the block fixes it. `sudo -E zsh` and other nested shells are children,
not replacements: the cwd stays frozen while one runs, then the outer shell resumes at its next prompt. A shell inside tmux
needs the block AND a tmux setting — tmux is a terminal rather than a passthrough, so the pane shell's
report reaches tmux, which forwards it on only with its `osc7` terminal feature on, and its default
`terminal-features` does not grant that to `xterm-ghostty`: add
`set -as terminal-features ',xterm-ghostty:osc7'` to `~/.tmux.conf` and restart the tmux server.

Separate limit, unrelated to the block: the program runs on the wrapper's inner pty, which agterm cannot
see into, so the capture never reaches it and restore cannot bring that program back — pin it with
`session restore '<command>'` instead.

### "⌘-hover does not underline links inside tmux or vim"

By design, NOT a bug. Do not file an agterm issue for it. libghostty detects links only while the
foreground program has mouse reporting OFF, so a program that captures the mouse takes link handling with
it: ⌘-hover stops underlining, the pointer stays a text bar, and ⌘-click opens nothing, all four together
and only inside that program. Ghostty.app behaves the same. It is per-program, not per-category:
`tmux` with `mouse on` and stock `vim` (`defaults.vim` sets `mouse=a`) suppress it, while an agent CLI
that never enables mouse reporting keeps links working. Workaround: hold shift too (⌘⇧-hover, ⌘⇧-click).
A program can claim shift via `XTSHIFTESCAPE`, so `mouse-shift-capture = never` in
`~/.config/agterm/ghostty.conf` makes shift always win; `mouse-reporting = false` there turns reporting
off for every program, trading in-program mouse support for always-on selection. Links still need ⌘⇧
there: link detection follows the program's mouse request, not that setting.

## Reporting: decide bug vs unsupported FIRST

- A bug or a wanted change **in a cookbook recipe** whose Author line names someone other than @umputun →
  a pull request against the recipe, never an issue; see
  <https://github.com/umputun/agterm/blob/master/cookbook/CONTRIBUTING.md#bugs-and-improvements>. Bugs in
  @umputun's recipes, and agterm bugs a recipe exposes, are reported as below.
- A **supported** thing misbehaves (a documented command/feature does the wrong thing, a crash, a parse
  bug) → a GitHub **issue**.
- The user wants something **not supported**, or it is a question / idea / "can it do X" → a GitHub
  **Discussion** (category `Ideas` for a feature request, `Q&A` for a question). Do NOT file a feature
  request as a bug.

## Hard rules for filing

1. **Never run any `gh` command without the user's explicit approval in this conversation.** Drafting
   is fine; posting needs a clear go-ahead ("post it").
2. **Check tooling first** — `gh auth status`. If `gh` is missing or not logged in, do NOT install or
   authenticate it. Give the user the prefilled content plus the URL to paste it into:
   - issue: <https://github.com/umputun/agterm/issues/new>
   - discussion: <https://github.com/umputun/agterm/discussions/new>
3. **Draft first.** Show the user the full title and body, and get explicit approval before any `gh`.
4. **Scrub sensitive content** before showing or posting: API tokens/keys, passwords, internal
   hostnames/IPs, usernames embedded in absolute paths (replace with `~` or `<user>`), private repo
   names, and the contents of a selection / `session.copy` / clipboard. When unsure, ask.
5. **Gather the repro facts yourself** where you can: agterm version (the user reads it from
   Agterm ▸ About Agterm), `agtermctl tree --json` shape, a scrubbed `keymap.conf` excerpt, a scrubbed
   `log show` excerpt.

## Issue template (bug)

```
Title: <short, specific>

What happened: <one or two sentences>
Expected vs actual: <…>
Steps to reproduce:
1. …
2. …
Environment: agterm <version>, macOS <version>
Logs: <scrubbed `log show --predicate 'subsystem == "com.umputun.agterm"'` excerpt>
Config: <scrubbed keymap.conf lines, if keymap-related>
```

File it (only after approval) with `--body-file -` so a multi-line body is not mangled by quoting:

```bash
gh issue create -R umputun/agterm --title "<title>" --body-file - <<'EOF'
<body>
EOF
```

## Discussion (feature request / question)

```bash
gh discussion create -R umputun/agterm --category "Ideas" --title "<title>" --body-file - <<'EOF'
<body>
EOF
```

Use `--category "Ideas"` for a feature request, `"Q&A"` for a question. Same draft-first, scrub, and
explicit-approval rules apply.
