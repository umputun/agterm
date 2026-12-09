---
worth: maybe
where: agtermCore/Sources/AgtermServerKit/ServerActions+HeldQuestions.swift:mayHold
added: 2026-12-08
---
# agterm-server holds no question while any Mac is attached, even an away one

An agterm-server host holds Claude's question for the phone only while the pane's zmx daemon has no client.
A Mac attached to the session keeps the daemon open, so the question is asked in the terminal whenever a Mac
is attached, even one that is locked, asleep or past its Settings ▸ Phones ▸ Inactivity timer. A Mac host
holds when no Mac in use shows the pane, and alerts on both hosts already use the attached Macs' in-view
reports (`paneQuiet`, via `presentationHub.viewed`).

Undecided: whether to judge Linux holds on `presentationHub.viewed` like `paneQuiet`, and how a plain
`zmx attach` terminal, which sends no in-view report, would still count as presence. The guide's alerts
paragraph states the current server rule and changes with any fix. Surfaced by the revmux review of PR #1190.
