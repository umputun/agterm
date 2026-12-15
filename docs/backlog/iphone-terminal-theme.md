---
worth: maybe
where: ios/App/Terminal/VTerminal.swift:defaultColors
added: 2026-12-15
---
# iPhone terminal ignores the Mac's theme

A TestFlight tester (almazic91, build 0.1.0) asked to pick a theme. The phone draws the terminal's default colors;
the origin's theme is never sent. Two designs: the host sends its theme colors in the presentation stream (a
protocol change, with a fallback for older hosts and Linux), or a local picker on the phone, which CLAUDE.md
allows for data the phone is not sent. Sending it keeps the phone matching the Mac. Undecided which.
