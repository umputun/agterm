---
worth: yes
where: ios/App/Terminal/PaneSession.swift:takeBack
added: 2026-12-28
---
# the iPhone restores the shell scrollback only once across Take back

An attach made while a full-screen program runs brings no shell scrollback, so the phone attaches once more when that
program exits. `repaired` limits this to one time, and `takeBack` does not clear it.

To reproduce: open a pane on the phone while a full-screen program runs and exit the program, so the scrollback comes
back. Let the Mac take the pane and start another full-screen program, tap Take back on the phone, then exit that
program. The shell's earlier output is missing. A throwaway test with these steps fails on v0.50.0.

The fix is to set `repaired = false` in `takeBack`, which passed that test in a scratch copy, with a regression test.

Do it in a follow-up PR once https://github.com/umputun/agterm/pull/1476 is merged, since that PR reworks the same code.
It did not introduce this.
