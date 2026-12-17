---
worth: maybe
where: agterm/Ghostty/GhosttySurfaceView.swift:createSurface
added: 2026-12-17
---
# a session created while the Mac's display sleeps starts only at wake

The terminal deck cannot create a new session's surface while the display sleeps, even on an awake, locked Mac, so
`session new` answers ok and the shell starts only when the display wakes (https://github.com/umputun/agterm/issues/416, `.claude/rules/libghostty.md`). The catalog leaves
out a pane that never started (`CatalogProjection`), so a viewer that creates one, a Mac remote window today and
the iPhone if it gets open (`iphone-open-close-sessions.md`), gets a success and no row until the Mac wakes.
Not reproduced: inferred from the code and the measured #416 failure. agterm-server starts the daemon itself
and is not affected.

`session restart` creates its surface outside a window (`agtermApp.replacePane` with `spawnFirst`), measured
working for 60 s with the display asleep; whether creation can take the same path is unverified.
