---
worth: later
where: ios/App/Terminal/TerminalView.swift:KeyFace
added: 2026-12-29
---
# the iPhone key row is wider than the screen at the largest text sizes

With Larger Accessibility Sizes on, the key row outgrows the phone from the third of the five accessibility sizes.
On an iPhone 17 the Compose key is cut off at that size and is off the screen at the fifth.
The row widens everything stacked with it, so at the fifth size the terminal's first columns and part of the
"Reconnecting" banner are cut off too.
The usual sizes and the first accessibility size fit.

`KeyFace` scales its text and symbols with the text size, and seven of them share one row.
The fix is to cap how large the keys' text grows, so the row always fits; the look needs a check on screen.
