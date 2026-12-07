---
worth: later
where: agtermCore/Sources/AgtermServerKit/ServerActions+HeldQuestions.swift
added: 2026-12-07
---
# a held question on agterm-server once ended a second after it was held

In the phone checks for PR #1179, the first question held on an agterm-server host (the test container)
was accepted, so the session went blocked, and about a second later `askResult` returned something other
than answered or pending. The hook printed no decision, so Claude would have asked in the terminal: the
safe fallback, and the phone missed the question.

It did not happen again in 16 holds: 10 back-to-back 8 s holds in one waiting episode, 4 that each started
a new episode with the host's CA bundle removed, and two answered on the phone. Ruled out: the failed alert
send (its answer never touches the hold) and the phone's hand-back on leaving a pane (Mac hosts only).
Still open: the phone had connected two minutes earlier and had just been sent back to the host list and
locked; sshd logs no disconnect for the phone's connections, so whether it was still connected is unknown.

Nothing on the server records why a hold ends (the sweep's cancel for a daemon client, a session gone or a
phone removed, a viewer's hand-back, a hook that went quiet). The fix: log the ending reason to the server's
stderr, then repeat the sequence: open the host on the phone, open the question's session, go back to the
host list, lock the phone, and hold a question right away.
