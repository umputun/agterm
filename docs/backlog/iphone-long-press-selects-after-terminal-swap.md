---
worth: later
where: ios/App/Terminal/TerminalView.swift:selected
added: 2026-12-27
---
# a long press begun before a reconnect finishes selects on the new terminal

On the iPhone, a finger already held on a word when the reconnected terminal replaces the old one selects whatever
is under it on the new screen, which can be a different word or link.
`selected` reads `canvas.terminal` when the press reaches `.began`, and nothing cancels a press still waiting out
its hold when that terminal changes.
The fix is to restart the long press recognizer when the shown terminal changes, as the `covered` setter does for the
drag.

Found reviewing https://github.com/umputun/agterm/pull/1476, which did not introduce it.
Work it after that PR is settled, since the PR reworks the same terminal change.
