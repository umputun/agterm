---
worth: later
where: ios/App/Terminal/PaneSession.swift:output
added: 2026-12-28
---
# the iPhone misses a full-screen program when its first bytes arrive split

Opening a session on the phone while a full-screen program runs brings no shell scrollback, so the phone attaches once
more when the program exits. It does that only if it saw the program's screen on the first output after the leader
report. When the report comes in a read of its own and the next read ends in the middle of the switch, such as
`ESC[?7hESC[?1049` and then `h` with the program's text, the pane counts as ready after the first part and the second is
not checked. The shell's earlier output is then missing until the session is opened again.

A throwaway test that delivers those bytes in two reads fails on v0.50.0 and passes with one read. How often a real
connection splits them there is unknown.

The fix is to go on looking for the alternate screen after the pane is ready for typing, until the first text arrives.
Do it after https://github.com/umputun/agterm/pull/1476 is merged, since that PR reworks the same code.
It did not introduce this.
