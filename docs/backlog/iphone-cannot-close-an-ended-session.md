---
worth: yes
where: ios/App/Views/SessionsView.swift:RowActions
added: 2026-12-17
---
# iPhone cannot close an ended session

`RowActions.offered` returns no actions for an ended session, so its long-press menu is empty. agterm-server
keeps a session whose last pane daemon died as ended until `session.close` removes it
(`AppStore.markSessionEnded`), and it serves the checked close. The row stays dimmed on the phone with no way
to remove it there. Fix: offer only Close Session for an ended row on a fresh catalog that serves the checked
close, and keep opening and the other actions live-only. Found by review round 3 of the open/close sessions
branch.
