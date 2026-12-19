# Session finder

Find a session by what happened in it when you no longer remember its name.

Author: [@umputun](https://github.com/umputun)

<img src="screenshot.png" alt="the session picker narrowed to the one session whose output mentions a parser timeout" width="540">

## What it does

One chord opens agterm's native picker over every session of every open window, in sidebar order. Each row shows the session's name, with its workspace and context line under it. Typing filters the list as usual, and each word you type also matches what the session showed: its last few hundred lines of output, its context line, its workspace and its directory. So "parser timeout" narrows a hundred sessions to the one where a parser timed out, even though it is named `api`.

Sessions whose name matches what you typed list first, then the ones found by their content. Return raises that session's window and selects it, as a click on it in the sidebar would; Escape leaves everything as it was.

## Requirements

- agterm 0.48.0 or later, the release whose picker matches an item's hidden `search` text. An older agterm opens the same picker but matches names only.
- `jq`

## Setup

Copy the script somewhere on your `PATH` and make it executable:

```sh
mkdir -p ~/bin
cp session-finder.sh ~/bin/
chmod +x ~/bin/session-finder.sh
```

Bind it in `~/.config/agterm/keymap.conf`:

```
command "Find Session"  cmd+opt+shift+f  ~/bin/session-finder.sh
```

Apply the file with File ▸ Reload Keymap or `agtermctl keymap reload`.

Fired from a key chord or the palette, the script runs under the app's `PATH`: the launchd default plus the `agtermctl` bundled inside the app, `/usr/local/bin` and `/opt/homebrew/bin`. A `jq` installed elsewhere needs its absolute path in the script, and an `agtermctl` somewhere unusual needs `AGTERMCTL` set to its full path.

`AGT_FIND_LINES` (default 300) sets how many of each pane's last lines of output are read, set in front of the command in the keymap line: `AGT_FIND_LINES=1000 ~/bin/session-finder.sh`.

## Usage

Press the chord, type a few words you remember from the session, and press Return on the row.

## How it works

`agtermctl window list` names the open windows and `agtermctl tree --window` lists each window's sessions with their name, workspace, context line, directory and status. For every pane, the scratch terminal included, `agtermctl session text --lines` reads the end of its output, piped straight into `jq` so no command line carries it. The script joins each session's text and metadata into one `search` string per picker item, which the picker matches as plain text but never displays, and hands the list to `agtermctl pick` on the window the chord was pressed in. The picked row's id carries the window and session, which `window select` and `session select` bring forward.

## Limits

- It searches what is still in a pane's last `AGT_FIND_LINES` lines. Older output, a closed session, and a full-screen program's earlier screens are not searched.
- An attached remote pane led by another device cannot be read, so only that pane's output is left out; the session's other panes and its name, context line, workspace and directory are still searched.
- A session whose terminal has not started yet, such as one waiting its turn after a relaunch, is found by its name, context line, workspace and directory only.
- Reading every session takes one request per pane, about a tenth of a second per session, so with a hundred sessions the picker takes several seconds to open.
- The 1 MiB control request limit caps the search text. When the panes' output does not fit, every pane keeps the same share of its most recent output, so with many sessions each one is searched less far back.
