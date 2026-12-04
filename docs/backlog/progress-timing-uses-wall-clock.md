---
worth: maybe
where: agtermCore/Sources/agtermCore/PaneProgress.swift:ProgressBook
added: 2026-12-04
---
# progress expiry and percent rate limit compare wall-clock dates

`ProgressBook` stamps `deadline` and `publishedAt` with `Date()`, while the tick that checks them fires on
`DispatchTime`. If the wall clock steps back while a pane holds a report, a silent report's bar stays for
the length of the step. Every percent-only report is also queued until wall time passes
`publishedAt + 0.1`, so the bar freezes while the build runs. A forward step expires reports early. The
trigger is rare. `SpawnPacer` and `SoundThrottle` already use `ContinuousClock` for this kind of timing.
Surfaced by revmux round 1 on the osc-progress branch.
