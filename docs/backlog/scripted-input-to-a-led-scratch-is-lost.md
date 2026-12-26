---
worth: yes
where: agterm/Control/ControlServer+SurfaceIO.swift:injectText
added: 2026-12-25
---
# text typed into a scratch terminal another Mac leads is lost

`session type --pane scratch` answers ok while another Mac leads that scratch, but nothing reaches its program. The
keys go into the scratch's own surface, and its zmx daemon drops input from an attachment that does not lead.

The left and right panes ask `coveredType` first, which types through the daemon or refuses. `injectText` leaves the
scratch out of that call and only checks whether it is connected. The fix is to send the scratch through `coveredType`
too: `paneSource` already finds a local scratch's daemon and refuses a covered remote one.

Found in the code review of https://github.com/umputun/agterm/pull/1450, not reproduced.
