# Teleport session

Move a running Claude Code session, with its worktree and conversation, to another Mac or an agterm-server host, or from one to this Mac, and keep working there.

Author: [@umputun](https://github.com/umputun)

<img src="screenshot.png" alt="the session that arrived on the host: Claude resumed on the left, its split program on the right, and the result panel" width="700">

## What it does

"Teleport session to" stops Claude in the session, copies its git worktree (committed and uncommitted changes, untracked files, deletions) and its conversation to a host listed in `remotes.conf`, starts the same conversation there in a new session with the same panes, and closes the old one: Claude resumes in the left pane, and a split pane starts the program it ran again, such as a peer agent, as a fresh process. "Teleport session here" does the same in the other direction for a session running on a host: an attached session, or a session in a remote window. Claude resumes with a short note saying where it moved and that the tool call running at the move was interrupted.

Every connection goes from this Mac to the host over ssh; the host never connects back. The archive streams through this Mac in both directions.

## Requirements

- agterm 0.47.0 or later (`agtermctl remote list`, `session new --remote`), with Live sessions (Settings > General > Restore sessions) and `agtermctl` installed on a host Mac, or agterm-server on a Linux host. Bringing a session with a split here also needs Live sessions on this Mac.
- Python 3.9 or later, git and ssh; the host is reached with the ssh destination `remotes.conf` names, without a password prompt.
- Claude Code, and the split pane's program, on the login PATH on the destination, signed in under the same config folder in your home (`~/.claude`, or the same `CLAUDE_CONFIG_DIR`, such as `~/.claude2`).
- A clone of the repository on the destination, at the path the map below gives, holding the commits the branch starts from (fetch first if it is behind). The session must run in a linked git worktree on a branch.

## Setup

Copy `teleport-session.py` anywhere and keep it executable. Create `~/.config/teleport-session/config` with one line per host: the ssh destination as `remotes.conf` writes it, then where your repositories live on this Mac and on that host:

```
TELEPORT_MAP=studio.local ~/dev /Users/me/dev
TELEPORT_MAP=ssh://me@build-box ~/dev /home/me/src
```

Bind both directions in `keymap.conf`:

```
command "Teleport session to" ctrl+cmd+shift+t /path/to/teleport-session.py to
command "Teleport session here" ctrl+cmd+shift+h /path/to/teleport-session.py here
```

## Usage

Press "Teleport session to" in a session where Claude is running. With more than one other host in `remotes.conf` a picker asks where to; this Mac is never offered. A panel says the move is under way and that the session closes after the copy. The new session opens with the old one's name and panes: Claude resumes on the left, and a split, when the old session had one, starts the same program in Claude's directory. The old session closes; ⌘Z reopens it while the close grace lasts.

Press "Teleport session here" on a session running on a host to bring it to this Mac. An attached session lands right after the row; a session from a remote window lands in the first local window.

Nothing stops until the checks pass: the destination clone exists and has the base commits, the worktree path and branch do not exist there, the conversation is not already there, and `claude` is on the login PATH. A refusal leaves Claude running and says why. A failure after Claude stopped says what failed and where Claude is, and gives the `claude --resume` line when it is safe to start it again.

## How it works

The script runs its own subcommands on the far side with `python3 -c` over ssh, always started from this Mac, and streams the copy through this Mac.

1. It finds Claude by the pane's `AGTERM_PANE_ID` in the process environment and its conversation id in `<config>/sessions/<pid>.json`.
2. It checks the destination and creates the empty worktree folder there.
3. It creates the new session, unselected, with both panes waiting for a ready file this attempt writes last.
4. It stops Claude with SIGTERM, then sends a tar of the worktree's tracked and untracked files, a git bundle of unpushed commits and the conversation. The far side adds the worktree on the same branch, lays the files in, publishes the conversation and writes the ready file.
5. It selects and renames the new session and closes the old one.

## Limits

- A one-way move. The destination worktree path must not exist; there is no merge into an existing worktree. The source worktree stays where it was.
- It kills the running tool call; Claude is told to check its effects before retrying it.
- It closes the old session, with everything in it: a split pane's agent, a scratch terminal, companions.
- Claude must run in the left pane. The split pane's program starts fresh on the other side; its own conversation does not travel.
- Staged and unstaged changes arrive as unstaged. Ignored files (`.env`, `node_modules`, build output), submodules and LFS objects do not travel. Submodules and paths a sparse checkout leaves out show as deleted on the other side, so check `git status` before `git commit -a`.
- The transcript, which can hold secrets, is copied to the destination.
- The destination takes the worktree, the conversation and the split's program name as the source sends them, so move only between machines you trust as your own account. Bringing a session here also needs its Claude config folder to be a dot-folder directly in your home, such as `~/.claude` or `~/.claude2`.
