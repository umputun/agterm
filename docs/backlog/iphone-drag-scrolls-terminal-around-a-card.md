---
worth: maybe
where: ios/App/Terminal/TerminalView.swift:scrolled
added: 2026-12-27
---
# a drag around a card scrolls the dimmed terminal behind it

With an ask card or the Take back card over an iPhone pane, a vertical drag on the dimmed terminal around the card
still scrolls its local history, so the pane is at another position once the card closes.
`covered` turns off only the sideways axis, smooth sliding and the glide in `scrolled`; the row scroll has no such
check.
The fix is to refuse a new drag while covered and keep the cleanup of one already in progress.
Whether reading history behind a card is useful enough to keep is the call to make first.

Found by reading the code while reviewing https://github.com/umputun/agterm/pull/1476, which did not introduce it.
