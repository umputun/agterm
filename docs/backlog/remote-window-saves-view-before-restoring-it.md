---
worth: yes
where: agtermCore/Sources/agtermCore/RemoteCatalogMirror.swift:take
added: 2026-12-25
---
# a reopened remote window saves an empty view before restoring the saved one

`take` sets `catalogMirrored` before the first `reconcile`, and from then on `saveRemoteViewState` writes the whole
view instead of the panel alone. When a session or workspace detached in that window was deleted on the host in the
meantime, `shownCatalog` drops the stale id and calls `catalogViewStateChanged` while the store is still empty. That
writes an empty view over the saved filter, folds and session views. `reconcile` and `applyWindow` then restore the
view from memory only, so a crash before the next save loses it. With a selectable session in the window that save
follows 0.3 s later; with none, nothing schedules it.

To reproduce: detach the only session of a remote window, mark a named workspace that will stay, close the window,
delete that session on the host and reopen the window. The mark is back on screen, but `focusedWorkspaces` in
`remote/<window-id>.view.json` is empty.

Candidate fix: keep saving the panel alone until the first `reconcile` and `applyWindow` are done, then write any full
save asked for meanwhile.

Found while reviewing https://github.com/umputun/agterm/pull/1439; the order dates from
https://github.com/umputun/agterm/pull/949.
