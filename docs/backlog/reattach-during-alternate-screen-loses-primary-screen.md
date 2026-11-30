---
worth: later
where: scripts/zmx-patches
added: 2026-11-29
---
# reattach during a full-screen program loses the pane's earlier screen and scrollback

In Live sessions, a pane whose program holds the alternate screen across an app relaunch shows only the new prompt after
that program exits: the earlier screen is missing from the Mac view, and a search for an early line found no match. The
daemon still held both. Reproduced with a small script that enters and leaves the alternate screen (`1049h`, `1049l`),
standing in for programs like vim or less, which were not tested. SIGTERM and relaunch of an isolated Debug instance on
the same daemon, same pid and creation time, grid unchanged; a normal quit was not run. A pane that left the alternate
screen with no relaunch in between kept both.

**Cause.** zmx's `serializeTerminalState` (terminal.zig, pinned `a35f00a`, v1.0.1) builds the attach snapshot from
`term.screens.active` only. An attach while the alternate screen is active gives the fresh Mac surface an empty primary
screen, so leaving the alternate one shows nothing but what is printed after it.

**The fix.** A zmx patch, used only while the alternate screen is active: replay the primary screen and its retained
scrollback, restore its cursor, then emit the alternate-screen switch once and replay the alternate screen. The
formatter emits the screen mode before the active content, so the primary pass must omit it and the alternate pass can
emit it; a duplicate `1049h` can save the wrong cursor and clear the alternate buffer. Any zmx patch changes the build
id in `.zmx-build-stamp`. Acceptance, on a daemon started by the patched binary: seed a pane with history, enter the
alternate screen, relaunch on the same daemon. Check the alternate screen right after the attach, then, after the program
exits, the earlier primary screen, the cursor and the scrollback.
