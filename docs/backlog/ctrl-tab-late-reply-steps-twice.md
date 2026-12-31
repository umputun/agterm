---
worth: later
where: agterm/Commands/KeyboardMonitor.swift:returnCtrlTab
added: 2026-12-31
---
# late Ctrl-Tab reply from a busy page can step the switcher twice

On a page that is asked for Ctrl-Tab first, `returnCtrlTab` matches a reply to the current loan by the page alone,
so a reply to an earlier Tab can count for a newer one.

For example, start with three recent sessions and a page that is busy for a moment. Hold Control, tap Tab, press a Control
shortcut the page itself keeps, tap Tab again, and keep Control down. The other key drops the first loan and the
second Tab makes a new one. When the page then leaves both Tabs unused, both replies step the switcher, one session
too far. Releasing Control before the replies arrive can limit it to one step.

Found by reading the code while reviewing PR #1523, not reproduced. It is in v0.51.1 as well.
WebKit's reply names no event, and a Tab the page keeps gets no reply at all. Counting the replies a dropped loan
still owes therefore does not work: it would swallow the next genuine unused Tab.
