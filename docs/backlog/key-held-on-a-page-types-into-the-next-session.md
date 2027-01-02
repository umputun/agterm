---
worth: later
where: agterm/Commands/KeyboardMonitor.swift:handle
added: 2027-01-01
---
# key held on a page goes on in a terminal clicked meanwhile

Hold a key with no agterm shortcut, such as Down, on a focused page and click another session before releasing it.
The repeats and the release then go to that session's terminal.

`handle` records only the presses agterm claimed, in `presses.held`. For a press it left to the page it remembers no
owner, so each repeat goes to whatever has the keyboard. `tabOwner` and `swallowsLentTab` already solve this for a
Ctrl-Tab lent to a page.

Found by a review of PR #1534 by reading the code, not reproduced. It is in v0.51.1 as well.
