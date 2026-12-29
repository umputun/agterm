---
worth: later
where: agtermCore/Sources/agtermctlKit/OverlayPageCommands.swift:resultRequest
added: 2026-12-29
---
# a blocking overlay caller can read another overlay's result

`agtermctl session overlay open <command> --block` polls `session.overlay.result` every 100 ms by session and
pane, so it gets the result of whichever overlay holds that pane at the time, not of the one it opened:

- swapping the panes while a blocking overlay runs in each: each caller exits with the other command's status;
- closing the left pane moves the right overlay left and clears the right slot, so its caller ends with
  "no overlay result" and exit 1 while the program can still run;
- a second open in the same pane (or of the session-wide overlay) after the first program ends and before its caller
  polls again clears the first result, so the first caller waits for the second command and exits with its status.

Rare: each needs a pane moved in the middle of a run, or two callers on one overlay slot.

Fix: `open` returns an id for the opening, `result` accepts it, and the result is kept under that id after the overlay
closes. `PaneOverlay.mountID` alone is not enough, since it goes away with the slot, and the session-wide overlay has
none. An older `agtermctl` must go on working with the poll by pane.
Found by reading the code while reviewing https://github.com/umputun/agterm/pull/1496.
