---
worth: later
where: agterm/Control/ControlServer+RemoteReconnect.swift:remoteScratchStopped
added: 2026-12-25
---
# an attached session's scratch that loses its connection during the Undo grace never reconnects

Close a session attached from another host in the sidebar while its scratch terminal runs, let that scratch lose its
connection before the close is final, then Undo. The scratch comes back with its last screen and never attaches again.
`session type --pane scratch` answers ok and a paste can still copy files to the host, since nothing records that it
stopped.

`remoteScratchStopped` looks only among visible sessions, so it records no wait for a closed one, and the next layout
from the host keeps the old surface because the scratch is still the same one. `originScratchStopped` also needs a
visible session, so changing the lookup alone is not enough: the fix marks the stopped scratch on the closed session
itself and queues it to reconnect, as `waitToReconnect` does for the main panes through `heldSession`.

A remote window is not affected: its Undo runs on the host and builds a new scratch here.

Found in the code review of https://github.com/umputun/agterm/pull/1450, not reproduced.
