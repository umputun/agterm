---
worth: later
where: ios/App/Terminal/PaneSession.swift
added: 2026-12-15
---
# iPhone app cannot attach photos or files to a pane

A TestFlight tester (max.manuylov, build 0.1.0) asked to attach photos and files, upload them to the host and
insert the path at the cursor. The phone's ssh key (`AuthorizedPhones.options`) has no forced command, so the
phone could run `agtermctl paste receive` over ssh the way a remote Mac does (`RemoteSession.pasteReceiveCommand`)
and type the staged path. Needs a picker in the pane toolbar, upload progress and errors, and a check that
agterm-server stages the same way.
