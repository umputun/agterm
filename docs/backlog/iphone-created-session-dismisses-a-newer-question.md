---
worth: maybe
where: ios/App/Views/SessionsView.swift:open
added: 2026-12-17
---
# A session still being created can dismiss a question opened after it

While a new session waits for its catalog entry, a tap on a question notification for another session on
the same host sets `asked` and shows the question sheet over the host list. When the new session arrives,
`open()` clears `asked` and pushes the new pane, which dismisses the question and drops any answer typed in
`QuestionSheet`'s local state. Fix: skip the creation's automatic navigation once a newer notification route
has taken over, and leave the created session in the list.
