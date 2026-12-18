---
worth: later
where: agtermCore/Sources/agtermCore/AppStore+Snooze.swift:armSnoozeTick
added: 2026-12-18
---
# agterm-server returns a snooze late after the host suspends

`armSnoozeTick` schedules the next return through `Debouncer`, which is `DispatchQueue.main.asyncAfter` on the
uptime clock (CLOCK_MONOTONIC on Linux, which excludes suspend). The Mac compensates by calling `sweepSnoozes` from
`SystemWakeObserver`; AgtermServerKit sweeps only at restore and undo. A Linux host that suspends with 45 minutes
left and resumes two hours later keeps holding delivery until the remaining uptime passes, and the cached
`snoozeClock` keeps every predicate on the old time, so neither a tree read nor a new block clears it. The phone
compares the sent deadline with its own clock and may already show the session as returned.

Fix: sweep on resume and on forward clock changes on the server, or schedule expiry against a wall-clock deadline.
Surfaced by revmux round 2 on the session-snooze branch (#1274).
