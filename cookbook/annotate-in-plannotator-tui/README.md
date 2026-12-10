# Annotate in plannotator-tui

Mark up what a pane printed, or the newest reply from Claude Code or Codex, in plannotator-tui, and send the notes back to the prompt you are sitting at.

Author: [@pySilver](https://github.com/pySilver)

## What it does

Two chords open [plannotator-tui](https://github.com/plannotator/plannotator-tui) in a floating overlay on the session you pressed them in:

- **Annotate pane output** reviews your selection, or the pane's last 50 lines when nothing is selected. Scroll back, select some old output and press the chord, and only that selection opens, however far up the scrollback it sits. It works on any program's output, not only an agent's.
- **Annotate replies** opens the newest Claude Code or Codex reply in that pane, rendered as markdown. `p` picks an older one.

You select text and mark it 👍 looks good, 💬 comment or ✗ delete, then press `S` to send and close. The notes come back as plannotator-tui's numbered feedback, each quoting what it is about:

```
# Annotations on terminal · claude in left pane

## Annotation 1
Comment on: "$ make test"
> why does this run twice?
```

Pane notes land at the prompt unsent, so you can add to them before pressing Return. The replies chord can submit notes for you. It checks that Claude Code still runs in the pane or that the Codex transcript on record still matches.

It covers the same ground as [annotate-pane-output](../annotate-pane-output/) and [annotate-claude-replies](../annotate-claude-replies/), with plannotator-tui in place of revdiff.

## Requirements

- agterm 0.26.2 or later. `session paste --pane` shipped there, which is how the notes reach a split or scratch pane; the `foregroundShell` fields in `tree`, which tell a pane holding a bare shell from one whose process could not be read, came in 0.26.0. Everything else is older: `session overlay open --block`, `--size-percent`, `--background-color` and `notify` shipped by 0.13.0.
- [plannotator-tui](https://github.com/plannotator/plannotator-tui) 0.9.9 or later: `brew trust plannotator/tap && brew install plannotator/tap/plannotator-tui`. The recipe drives the interface plannotator-tui built for Herdr (see *How it works*) and was written against 0.9.9. Herdr itself is not needed.
- Python 3.9 or later, standard library only. The `/usr/bin/python3` that comes with the Xcode Command Line Tools is 3.9.
- For a session attached from another Mac (`zmx attach`, File ▸ Attach Remote…): agterm 0.29.0 or later on this Mac, which gives a custom command `$AGT_SESSION_HOST` (0.26.2 stays enough for local sessions), and the recipe on that Mac too, set up as in *Setup*. The ssh key agterm attaches with is the one the chord uses.
- For Claude Code replies, use the Stop hook in *Setup*. For Codex replies, use the Codex launcher and SessionStart hook in *Setup*, agterm 0.45.0 or later for `session paste --stdin --pane-id`, and plannotator-tui with its Codex transcript reader (checked with 0.21.1 on 2026-12-10).

## Setup

Copy `annotate.py`, `plannotator-host.py` and `save-transcript-path.py` into one directory, say `~/.local/bin/agterm-annotate/`, and make them executable:

```sh
chmod +x annotate.py plannotator-host.py save-transcript-path.py
```

`plannotator-host.py` must sit **beside** `annotate.py`, which finds it in its own directory.

Register the Stop hook by adding an entry to the `Stop` array in `~/.claude/settings.json`, alongside anything already there. If you also run [annotate-claude-replies](../annotate-claude-replies/), register only that recipe's hook and skip this one. Its hook serves both recipes: it writes the same record to the same file, plus Claude's last message, which that recipe falls back to when the transcript can't be read. With both registered, whichever runs last wins, and this one drops the message.

```json
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "python3 ~/.local/bin/agterm-annotate/save-transcript-path.py",
            "timeout": 5,
            "async": true
          }
        ]
      }
    ]
  }
}
```

Add the two chords to `~/.config/agterm/keymap.conf` and apply them with File ▸ Reload Keymap or `agtermctl keymap reload`:

```
command "Annotate replies"  ctrl+cmd+e  ~/.local/bin/agterm-annotate/annotate.py replies
command "Annotate pane output"  ctrl+cmd+a  ~/.local/bin/agterm-annotate/annotate.py pane
```

Pick chords that are free in your own keymap. A custom command cannot shadow a built-in, so one that collides is demoted to palette-only and the chord appears to do nothing; `agtermctl keymap list` shows what every chord resolved to.

For Codex, add an entry to `~/.codex/config.toml` and use the launcher from [codex-session-resume](../codex-session-resume/). This hook needs only the launcher. Install the resume recipe's hook too if you want its automatic resume.

```toml
[[hooks.SessionStart]]
[[hooks.SessionStart.hooks]]
type = "command"
command = 'python3 "$HOME/.local/bin/agterm-annotate/save-transcript-path.py" codex'
timeout = 5
```

Trust the new hook in Codex. Run plain `codex` through the launcher and finish a turn before you use the shortcut.

For sessions you attach from another Mac, install the recipe on that Mac as well: the three scripts, executable, at the path this Mac's copy has under its home directory (or anywhere, named by `AGTERM_ANNOTATE_REMOTE` here), the hook for the agent you run there, and plannotator-tui. It needs no keymap lines there unless you also press the chords on that Mac. A Linux host running agterm-server needs nothing: the pane chord works on its sessions without it, and the replies chord says it could not run the recipe there.

Settings, read from the environment. Put them in front of the script in the keymap line:

- `AGTERM_ANNOTATE_LINES` is how many lines the pane chord reads when nothing is selected, 50 by default.
- `PLANNOTATOR_TUI` and `AGTERMCTL` take an absolute path when either binary is somewhere the script does not look. It tries `PATH`, both Homebrew prefixes and `~/.cargo/bin` for plannotator-tui.
- `AGTERM_ANNOTATE_DIR` moves the cache the hook writes, `~/.cache/agterm-annotate` by default. Set it for the hook too, or the two stop meeting.
- `AGTERM_ANNOTATE_LOG` moves the log, `$TMPDIR/agterm-annotate.log` by default.
- `AGTERM_ANNOTATE_REMOTE` is the path of `annotate.py` on the Mac a session is attached from, when it is not this install's path under that Mac's home directory.
- `CLAUDE_FG_MATCH` is the pattern an argv element of the pane's foreground must match for reply notes to be submitted, `(^|/)claude$` by default. Widen it when you start Claude through a wrapper, e.g. `(^|/)(claude|mywrapper)$`.

Whether each chord submits its notes is the `SUBMIT` table at the top of `annotate.py` on the Mac you press it on, attached panes included.

On an attached pane the replies chord's work happens in the copy on the other Mac, started by a non-interactive ssh command, so the keymap line here does not reach it. `AGTERM_ANNOTATE_DIR` and `CLAUDE_FG_MATCH` must be set where that Mac's login shell sets them for such a command (`~/.zshenv` for zsh, `~/.config/fish/config.fish` for fish), or a moved cache reads as "no transcript" and a wrapper's notes arrive unsent.

## Usage

Select text in agterm first if you want a particular passage, then press the pane chord. With nothing selected it opens the last 50 lines. For a reply, wait until the agent's turn has finished in that pane, then press the replies chord.

In the viewer:

- Drag with the mouse to select, or press `i`, move with `hjkl` `w` `b` `0` `$`, press `v`, move again and press `Enter`. Then `a` looks good, `c` comment or `d` delete.
- In a reply, `j` and `k` step through the blocks and `c` comments on the whole block.
- `S` sends and closes. `E` sends and stays open; the notes are pasted once the viewer closes, and sending twice pastes the review once.
- `q` quits, and asks first when a note is unsent. ⌘W closes the overlay and sends nothing.
- `p` opens the picker of earlier replies.

A capture opens at its top. Scroll with the mouse wheel or PageDown; `G` does not jump to the end of a capture, because the capture is a single block.

## How it works

Outside Herdr, plannotator-tui sends feedback only to the clipboard. Inside Herdr it hands it to the agent by running `$HERDR_BIN_PATH agent prompt <pane> <feedback>`. So `annotate.py` opens `plannotator-tui herdr pane`, the entrypoint Herdr runs in a pane it opens, with `HERDR_ENV=1` and `HERDR_BIN_PATH` pointing at `plannotator-host.py`. The `PLANNOTATOR_TUI_*` variables tell it what to show: `PLANNOTATOR_TUI_TERMINAL_PANE` for a pane review, or `PLANNOTATOR_TUI_HOST`, `PLANNOTATOR_TUI_SESSION` and `PLANNOTATOR_TUI_NEWEST` for a reply. `PLANNOTATOR_TUI_DELIVER_TO` and `PLANNOTATOR_TUI_DELIVER_AGENT` name the target, which labels the Send button ("Send 1 to claude in left pane").

`plannotator-host.py` answers three calls. `pane read` returns the text `annotate.py` captured, `pane get` names the agent for the label, and `agent prompt` appends the feedback to an outbox file. Anything else gets an `unsupported` error in Herdr's own JSON shape, so a plannotator-tui release that calls something new says so in the viewer's footer rather than half working. A refusal works the same way: when agterm reports the pane holds a bare shell, the host refuses the send, and the viewer keeps the notes, copies them to the clipboard and says why. A shell would read every quoted `> ` line as a redirect. That report is not always available: agterm exposes no foreground for the scratch pane, and none for a process macOS will not show, such as what `sudo -s` leaves. So the refusal is a first line only. After the viewer closes, `annotate.py` reads the foreground again. For Claude Code replies, it presses Return only when an argv element matches `CLAUDE_FG_MATCH`. Otherwise it pastes the notes unsent.

The paste waits until the overlay closes, because the overlay covers the pane the notes go to. Each send from a pane or reply review carries every note the review holds, so only the last send is pasted; pasting them all would repeat the early notes once per later send.

The Codex hook saves the transcript path by pane ID, so a split can move without losing its record. It requires the launcher's `CODEX_AGTERM_TAB` environment variable. The launcher passes `-c 'shell_environment_policy.set.CODEX_AGTERM_TAB=""'` so nested Codex commands do not update the record. The shortcut checks for that argument in Codex's foreground.

The shortcut reads the foreground to select the viewer's transcript reader. For Codex, it compares the transcript paths on record before and after the review. If the recorded path changes, the notes stay at the prompt. If the pane no longer has a recorded Codex transcript, the shortcut keeps the notes in `last-notes.md`.

The gotchas that cost time:

- An overlay's command runs through `sh -c` with the app's GUI `PATH`, which has neither `/opt/homebrew/bin` nor `~/.local/bin`. A bare `plannotator-tui` there exits 127 and the overlay flashes shut, so the script resolves it to an absolute path. agterm runs the script itself detached with stdout on `/dev/null`, which is why it logs to a file.
- `session overlay open --block` exits with the program's status, so a non-zero code can also mean agterm refused before the viewer ran. The script reads the reply text: "overlay already open" and "not realized" become a banner, and the "no overlay result" that ⌘W produces is a dismissal, not an error.
- The theme is set to dark through `PLANNOTATOR_TUI_THEME`. On `auto` the viewer asks the terminal for its background color at startup, and a key typed into that window is lost.
- Putting text at a prompt unsent needs `session paste`, because `session type` sends a real Return for each newline. For pane notes and Claude Code replies, the script saves the clipboard, pastes, and puts it back. For Codex replies it uses `session paste --stdin --pane-id`. Before the Return that submits reply notes it waits 0.4 s, since the agent is still reading a long paste when `session paste` returns.

### A session attached from another Mac

A session attached with `zmx attach` runs its programs on the Mac it came from. The agent, its transcript and the hook's record are all there, and the row here only runs `ssh … zmx attach agterm-<id>`. So for the replies chord on such a pane `annotate.py` asks its copy on that Mac, over ssh with the `BatchMode` agterm's own attach uses:

1. `annotate.py locate agterm-<id>` finds the session, pane and window that run that zmx daemon through the far side's `agtermctl zmx tree`, and answers with the pane's foreground, read from that window's tree, and the transcript its hook recorded. agterm gives a custom command `$AGT_SESSION_HOST` but not the session's id on the other Mac, and the daemon name in the pane's ssh command line is the one key both sides share.
2. The overlay here runs `ssh -tt <host> annotate.py serve <session> <pane> <window>`, which starts plannotator-tui on that Mac against its own transcript. Nothing is copied: a long session's transcript runs to tens of megabytes.
3. Once the overlay closes, `annotate.py take <session> <pane> <window>` hands back the last send. It reports whether Claude Code still runs there and gives the transcript path on record if it finds Codex. This Mac's `SUBMIT` decides whether the notes are submitted at all. They are pasted here, and the pane's ssh carries them over.

The pane chord stays on this Mac: what the pane printed is on this screen too. It asks `locate` only for the agent's name and the shell check, and goes on without them when the other side cannot answer. A split or scratch pane opened here on an attached session runs locally and takes the ordinary path. The helpers accept only a daemon name, session and window ids and `left` or `right`, so the command line ssh sends holds nothing a login shell, `sh` or `fish`, could read differently.

## Limits

- **It types into your session, and the replies chord sends.** Pane notes are pasted at the prompt of the pane you pressed the chord in. Reply notes can be submitted without you reading them first; set `SUBMIT` in `annotate.py` to stop at the prompt instead.
- **Scratch panes support Claude Code replies only.** agterm reports no foreground there. Claude Code notes arrive unsent. Press Return yourself.
- **Explicit `codex resume` and `codex fork` calls do not register a transcript.** The launcher passes them through without `CODEX_AGTERM_TAB`. Run plain `codex` through the launcher and finish a turn.
- **Unsent means bracketed paste.** The notes arrive unsent against a program with bracketed paste on, which is what an agent CLI, a readline shell prompt and any full-screen editor turn on. A destination with it off, such as macOS `/bin/sh`, a `read` loop or a bare REPL, takes the newlines as Return and runs the lines. That is what a manual ⌘V of the same notes would do there, and nothing in the control API can ask which mode a program is in, so the chord cannot check first.
- **Claude replies and pane notes use the clipboard.** What was on it is saved and put back, but only plain text; an image or rich content is lost.
- **plannotator-tui archives every sent review** under `~/.plannotator/feedback/<project>/`, quoting the text you marked. Turn that off with `"feedbackHistory": false` in `~/.plannotator/config.json`.
- **The chord reads the last transcript on record.** After a fresh launch or `/clear`, wait for the first turn to finish before you use the chord. Until the record refreshes, the chord can open the previous conversation's reply and submit notes into the new one.
- **The hooks write to `~/.cache/agterm-annotate/`.** Claude Code's Stop hook writes after each turn, keyed by session ID and pane role. Codex's SessionStart hook writes on the first turn of each conversation, keyed by pane ID. `last-notes.md` there holds the last notes sent. Nothing prunes the directory.
- It depends on plannotator-tui's Herdr interface, which that project documents for Herdr rather than as a public API. A release that changes it shows up as an error in the viewer's footer.
- A promoted Claude Code pane can open the wrong replies. Its hook keys the record on the pane role when the shell started, which can change after a promotion.
- No search inside the viewer, and a reply opens one message at a time rather than everything since your last prompt.
- **An attached pane depends on a private detail.** The other Mac's session is found through the daemon name in the pane's ssh command line, which agterm does not document. An agterm that changes that command breaks the replies chord on attached panes with a banner, and the local panes keep working. Each press also costs two ssh round trips; `locate` took 0.96 s over a tailnet, and `take` was not timed.
- One review per pane at a time; pressing the chord again while the viewer is open is dropped with a banner. The script removes its lock on exit and on SIGTERM. A SIGKILL leaves it behind, and the banner then names the lock directory to remove. A session that already has an overlay open cannot take another, so the chord says so and stops.
