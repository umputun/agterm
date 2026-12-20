---
worth: maybe
where: ios/App/Terminal/TerminalCanvas.swift:draw
added: 2026-12-20
---
# iPhone history flick may drop frames on a ProMotion device

Each row a history scroll crosses repaints the whole viewport on the main thread: `frame()` re-reads every
cell and the canvas redraws every row, so the row cache saves only the text shaping. At 120 Hz a
2000-3000 pt/s flick crosses 1-2 rows a frame, so nearly every frame is a full repaint against an 8.3 ms
budget. The 5.6 ms median from #1277 was measured on the simulator, and a median hides the slow frames.

Measure the hitch rate with Instruments on an ad-hoc build on a ProMotion iPhone before changing anything.
A taller margin is not small: `VTFrame` keeps one row above and below, the canvas margin is one row, and the
slide and glide assume a carry under one row. Drawing off the main thread changes how rendering is built.

Raised in https://github.com/umputun/agterm/discussions/1270 (point 4 of the 2026-12-20 reply).
