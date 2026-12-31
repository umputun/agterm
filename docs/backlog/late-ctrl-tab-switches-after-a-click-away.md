---
worth: later
where: agterm/Commands/KeyboardMonitor.swift:returnCtrlTab
added: 2026-12-31
---
# late Ctrl-Tab reply switches the session after the user clicked away and back

On a page that is asked for Ctrl-Tab first, the loan of the key ends only when the page's reply arrives or another
key is pressed. A click elsewhere does not end it, and `returnCtrlTab` checks the focus only when the reply arrives.

For example, press Ctrl-Tab on a page that is busy for a moment, release Control, click the other pane and click back
into the page. When the page then leaves the key unused, the session switches.

Found by reading the code while reviewing PR #1523, not reproduced. It is in v0.51.1 as well.
Ending the loan when its page loses the keyboard fixes it. Keep `tabOwner`, or a Tab still held down reaches the next view.
See also `ctrl-tab-late-reply-steps-twice.md`, which is about the same function.
