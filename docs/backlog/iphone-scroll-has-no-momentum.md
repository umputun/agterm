---
worth: later
where: ios/App/Terminal/TerminalView.swift:scrolled
added: 2026-12-15
---
# iPhone terminal scrolling stops at lift, with no momentum

A TestFlight tester (oleg, build 0.1.0) asked for inertial scrolling like the Claude app. `scrolled` turns pan
translation into whole rows and stops when the finger lifts. Momentum would decay the release velocity on a
display link, carrying fractional rows through the same route: mouse wheel when the program tracks the mouse, arrow
keys for a full-screen program without tracking (alternate screen with mode 1007), local history otherwise. The
arrow case is the risk: arrows sent after lift can move a selection or step shell history, so the decay stops on a
touch, typing, a cover, a pane or input change, or a route change. Same bytes on older hosts and agterm-server.
