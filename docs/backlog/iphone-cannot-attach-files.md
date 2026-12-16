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

A second tester (rashpile, https://github.com/umputun/agterm/discussions/1180) asked for the clipboard case: paste a
screenshot to show Claude Code an error. A smaller first step skips the picker: the key row's paste key
(`TerminalView.swift:KeyRow`) builds a `PasteOffer`, so text still wins over an image as on the Mac, and an image
goes through `PasteBundle.entries(image:)` and `pasteReceiveCommand` on `HostLink.run`'s stdin. What that still needs:
a deadline of 15 s plus 1 s per MB as `ControlServer+PasteTransfer` allows (the link's run default is a flat 15 s),
a copying state on the key, a check that the pane still takes input before the path is typed, and the upload holds
one of the two one-shot slots in `ChannelBudget` while it runs. Unverified: a multi-MB stdin through
`ChildHandler`'s single write.
