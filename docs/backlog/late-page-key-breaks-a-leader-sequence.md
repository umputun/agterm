---
worth: later
where: agterm/Commands/KeyboardMonitor.swift:dispatch
added: 2026-12-31
---
# key returned late by a busy page breaks a leader sequence

WebKit sends a key its page left unused back through `NSApp`, and the monitor treats it as a new press.
When a leader was pressed in between, the returned key reaches `engine.advance` and changes the pending sequence.

For example, with `map ctrl+a>c new_session`, type `j` in a page that is busy for a moment, then Ctrl-A, then `c`.
The `j` comes back after Ctrl-A and cancels the sequence, so `c` goes to the page.
With `ctrl+a>j` mapped as well, the returned `j` runs that command.

Found by reading the code while reviewing PR #1523, not reproduced. It is in v0.51.1 as well.
A returned key keeps its first timestamp, so it can be told from a new press.
That PR is asked to remember the keys handed to a page; the same record can keep them out of the engine.

The same late key cancels a Ctrl-Tab. On a page opened with `--ctrl-tab` that is busy for a moment, type a letter the page
ignores, then Ctrl-Tab. The letter comes back first, counts as a new press and drops the loan in `handle`, so
`returnCtrlTab` finds none and the switcher does not open. One fix covers both: a returned key is no new press.
