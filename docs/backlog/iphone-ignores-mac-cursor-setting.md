---
worth: maybe
where: agtermCore/Sources/agtermCore/AppSettings.swift
added: 2026-12-15
---
# iPhone does not follow the Mac's cursor style setting

A TestFlight tester (anadale, build 0.1.0) sees a block cursor on the phone while his Mac shows an underline. The
phone can draw a shape the program requests through the stream, but the Mac's own cursor setting is local Ghostty
config the phone never receives. Matching it means the host sends its effective cursor default, with the phone's
block as the fallback for older hosts and Linux. Same shape as the theme item; worth deciding together.
