---
worth: later
where: agtermCore/Sources/AgtermServerKit/PaneObserver.swift:apply
added: 2026-12-13
---
# agterm-server panes lose their programs on a host reboot

agterm on the Mac saves each pane's running command every 5 minutes (`ForegroundAutosave`), so a crash or a power loss
starts it again. agterm-server records no foreground command at all: its panes outlive the server process, but a host
reboot ends their daemons. `PaneObserver.apply` then settles the missing panes as ended, and their rows on the Mac
read "Ended on HOST".

The shared half is in `agtermCore` already (`Session.recordForegroundSample`, `savedForegroundCommand`) and the server
reads pane argv from `/proc` for the tree. Missing are the timer, the process directory check on Linux, and a launch
step that creates the daemon again with its captured command before `PaneObserver` settles the pane.
Left out of the Mac change by Eugene's decision.
