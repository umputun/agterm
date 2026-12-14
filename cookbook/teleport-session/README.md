# Teleport session

Move a running Claude Code session, with its worktree and conversation, to another Mac or an agterm-server host, and back.

Author: [@umputun](https://github.com/umputun)

<img src="screenshot.png" alt="the Teleport progress cover over a session, and the result panel on the session that arrived on the host" width="700">

## What it does

"Teleport session to" stops Claude in the session, copies its git worktree (committed, staged, unstaged and untracked changes, deletions and the index) and its conversation to a host listed in `remotes.conf`, and starts the same conversation there in a new session that takes the old one's place in the sidebar, with a fresh peer agent in its split. "Teleport session here" does the reverse for a session running on a host: an attached session, or a session in a remote window. Claude resumes with a short note saying where it moved and that a tool call may have been interrupted.

Every step shows on a progress cover over the session, and every outcome ends in a panel saying where Claude is now and what to do next. Nothing is stopped until the checks that can run first have passed, and a failure after the stop tries to put Claude back where it was.

## Requirements

- agterm 0.47.0 or later (`agtermctl remote list`, and `session new --remote` with `--no-select` and `--workspace`), with Live sessions (Settings > General > Restore sessions) on this Mac and on a host Mac. An agterm-server host needs agterm-server installed there (`agtermctl server install`).
- Python 3.9 or later, git, tar and ssh on both sides; the host is reached with the same ssh destination `remotes.conf` names, without a password prompt.
- Claude Code signed in on the host under the same config folder (`~/.claude`, or the same `CLAUDE_CONFIG_DIR`), and the folder the session lands in trusted there. Each launcher you run Claude through (`claude`, a wrapper) must be on the login PATH on both sides and honor `CLAUDE_CONFIG_DIR`.
- A clone of the repository on the host, at the path the map below gives. The session must run in a linked git worktree on a branch, not in a main checkout.
- The peer agent (`codex` by default) on the login PATH on both sides.

## Setup

Copy `teleport-session.py` anywhere and keep it executable. Create `~/.config/teleport-session/config` with one `TELEPORT_MAP` line per host, giving the ssh destination exactly as `remotes.conf` writes it, then where your repositories live on this Mac and on that host:

```
TELEPORT_MAP=studio.local ~/dev /Users/me/dev
TELEPORT_MAP=ssh://me@build-box ~/dev /home/me/src
TELEPORT_PEER=codex
```

Write both paths exactly as the disk names them, with no symlink anywhere in them and the same letter case: git reports them that way, so any other spelling would make a session that comes back look like another one, and "Teleport session to" refuses one on the host. `TELEPORT_PEER` is the command the new split runs; it defaults to `codex`. Bind both directions in `keymap.conf`:

```
command "Teleport session to" ctrl+cmd+shift+t /path/to/teleport-session.py to
command "Teleport session here" ctrl+cmd+shift+h /path/to/teleport-session.py here
```

The config and the departure records (`~/.local/state/teleport-session/`) follow `XDG_CONFIG_HOME` and `XDG_STATE_HOME` from agterm's own environment, not your shell's rc files, since agterm runs the command.

## Usage

Press "Teleport session to" in a session where Claude is running. With more than one other host in `remotes.conf` a picker asks where to; this Mac is never offered. A cover opens over the session and names each step: checking the host, preparing it, stopping Claude, copying the worktree and conversation, starting Claude there. Meanwhile a new session for the host appears in the sidebar, unselected. On success the cover closes, the old session is closed, and the new one sits in its place with the same name (a companion's lands right after its old group, since an attached session and a local one never share a group), Claude continuing the conversation and the peer in its split. A panel says where it came from, what was closed and anything kept. Focus follows only if you were still on that session.

To bring it back, press "Teleport session here" on that session; it lands right after it, after its group for a companion. When a session in a remote window comes back and several local windows are open, a picker asks which window takes it; cancelling the picker changes nothing. It lands under a local session named like its parent, else in a workspace named like its own, else among the top-level sessions, and the panel says which. The worktree comes back over the copy that left, and the host's worktree is removed. A session that started on the host comes back as a new worktree under the mapped path.

A refusal before the stop leaves Claude running and says why. A failure after the stop closes the new session, undoes what was copied and restarts Claude where it was. When that pane is still at its shell but the restart is refused, a dialog offers to resume it; when something else now runs there, the panel gives the command to resume it yourself; when the restart's outcome is unknown, the panel says to look at the session before starting anything. When Claude's start on the far side cannot be confirmed, both sessions stay, and the panel names the one to look at and warns not to start a second copy of the conversation.

## How it works

Claude is found by the agterm pane id in each process's environment and its `sessions/<pid>.json`. The worktree is frozen as two commits, one of the working tree (through a temporary index seeded from the real one, so untracked files and deletions count) and one of the index, pushed with the branch over ssh as `refs/teleport/<id>/*`, and laid out on the far side with `read-tree`. The transcript and its folder travel as a tar stream. Every script on the far side is this same file, fed to `python3` over ssh, so the host needs no install.

Going out leaves the local worktree and a record of what left. Coming back, the local worktree must still equal that record, and the far branch must build on the commit that left; the far state is then applied as a two-tree `read-tree` from the departure snapshot, so every host change lands and nothing local is guessed at. The local transcript is replaced only if it is unchanged since the departure, and kept as a backup until Claude is confirmed running.

A move counts as done only when the far side shows Claude registered on the conversation in the new pane and the transcript gained the continue prompt. Only then is the source closed: the old session must still be at the shells the move left, and an origin session with companions is refused before anything stops, because closing it would end them.

## Limits

- Teleporting kills the running tool call mid-way; Claude is told to check its effects before retrying it.
- It stops the split pane's agent and its conversation; a fresh one starts on the far side and knows nothing of the old one.
- It closes the source session. Coming back, it ends the host session and removes the host worktree and transcript, each only when nothing would be lost; whatever it keeps is named in the panel.
- Coming back replaces the local transcript with the host's.
- The transcript, which can hold secrets, is copied to the host, and the one that comes back is trusted as the host wrote it.
- Worktrees only, Claude only. Ignored files (`.env`, `node_modules`, build output), submodules and LFS objects do not travel; a host worktree holding ignored files is kept rather than removed.
