# Recent sessions view

One chord toggles the sidebar between the workspace tree and the sessions with a status in the last half hour, keeping that list current.

Author: [@umputun](https://github.com/umputun)

<img src="screenshot.png" alt="the sidebar showing only the sessions with a recent status, under their workspaces" width="220">

## What it does

With a dozen sessions open, the ones that matter right now are those an agent is working in, waiting in, or just finished in. `agt-recent-projection.sh` shows a sidebar projection named `recent` in the window the chord fired in: every session whose status is not idle, plus those that went idle within `RECENT_MINUTES` (30 by default). Each one stays under its own workspace row, in tree order.

The list keeps itself current. A background updater rewrites it whenever a session's status changes, and again every `RECENT_REFRESH` seconds so sessions age out. Press the chord again to delete the projection and return to the workspace tree. You can also leave the view with the flagged-view footer button, View ▸ Show All Sessions, or `agtermctl sidebar mode tree`. The updater exits by its next refresh after the projection is deleted, the window is closed, or agterm quits.

## Requirements

- agterm 0.49.0 or later. That release added sidebar projections (`agtermctl sidebar projection set|show|delete`) and the `statusSince` field on each session in `tree`.
- `jq`. The filters run on the `/usr/bin/jq` 1.7.1 macOS ships.

## Setup

Copy the script somewhere stable and make it executable:

```sh
mkdir -p ~/bin
cp agt-recent-projection.sh ~/bin/
chmod +x ~/bin/agt-recent-projection.sh
```

Then add an entry to `~/.config/agterm/keymap.conf`:

```
command "Recent Sessions" ctrl+shift+e --error-hud ~/bin/agt-recent-projection.sh
```

Apply the file with File ▸ Reload Keymap or `agtermctl keymap reload`. Any free chord works. This is a keymap or palette command, not a shell command: the custom-command runner supplies `AGT_SOCKET`, `AGT_WINDOW_ID` and `AGT_SESSION_ID`, and the script refuses to run without the first two.

Custom commands do not load your shell profile. Override these variables in the keymap line when needed:

- `RECENT_MINUTES`: how long an idle session stays in the list after its status went idle. Default `30`.
- `RECENT_REFRESH`: seconds between refreshes when no status changes, a whole number above 0. Default `60`.
- `JQ`: path to `jq`. Default `jq`.
- `AGTERMCTL`: path to `agtermctl`. Default `agtermctl`.

```
command "Recent Sessions" ctrl+shift+e --error-hud RECENT_MINUTES=60 ~/bin/agt-recent-projection.sh
```

## Usage

Press the chord to turn the view on. A short panel over the selected session says the view is on and how far back it looks. Press the chord again to delete the `recent` projection and switch back to the workspace tree; the background updater exits when its next refresh finds the projection missing. If you left the view some other way (such as View ▸ Show All Sessions) while the updater is still running, pressing the chord again switches back to it quietly. To stop the updater after leaving the view that way, delete the projection:

```sh
agtermctl sidebar projection delete recent --window <window id>
```

## How it works

A sidebar projection is a named list of session ids the sidebar can show in place of the workspace tree. `sidebar projection set` stores or replaces the list without showing it, and `sidebar projection show` switches the sidebar to it. Setting the list that is already shown updates it in place and keeps the selected session, which is what lets a background script rewrite it while you type.

One `agtermctl tree --json --window` read gives every session its `status` (absent when idle) and `statusSince`, the epoch second the status last changed to its current value, along with `activeProjection`. When `activeProjection` is already `recent`, the script deletes the projection, which returns the sidebar to the tree, and shows a panel if agterm refuses. Otherwise a `jq` filter keeps every non-idle session and every idle one whose `statusSince` is inside the cutoff.

The chord sets and shows the projection, then starts the updater only when none is running for that window and socket. A pid file under `$TMPDIR`, named from both, decides that. The updater re-runs the script with an internal `update` verb under `nohup`, with its output sent to `/dev/null`, so the custom command finishes at once. It reads `agtermctl events --kind status` through a FIFO and refreshes on every status event, or after `RECENT_REFRESH` seconds without one. Before each refresh it reads the window's `tree` and stops when the tree is gone (closed window), the read fails (agterm quit or the socket refuses), or `projections` no longer lists `recent`. A refused write, as when a session closes between the read and the write, shows a panel and is retried on the next refresh.

## Limits

The projection lives in memory only. After agterm restarts it is gone and the sidebar shows the workspace tree; press the chord again.

Only a completed status whose program still runs survives a restart, with its time. Every other session starts idle with no time, so it stays out of the list until its agent reports again.

A projection only shows sessions. Leaving it with a toggle shows the ordinary tree, with the workspace filter as it was, and the updater keeps rewriting the hidden list until you delete it.

Deleting the projection, with the chord or by command, while a refresh is already in progress can bring the list back, hidden, and the updater carries on. Delete it again with the command above.

A session from a host older than 0.49.0 carries the time this Mac saw the change, not the time it happened there.
