---
worth: yes
where: agtermCore/Sources/agtermCore/RemoteSession.swift:pageServeCommand
added: 2026-12-29
---
# a request from an attached page can wait for minutes on a dead connection

A page row or page companion attached from another Mac runs over its own ssh process. When the network drops, a promise
from `agterm.request()` on that page neither resolves nor rejects until TCP gives up, so a button that waits for it
shows nothing meanwhile. `agterm.emit()` from PR #1493 uses the same channel and waits the same way.

`attachRemotePage` and the iPhone's `PanePages` call `pageServeCommand` without a `controlPath`, so ssh gets a connect
timeout and no keepalive. The other paths are covered: pages in a remote window share the pooled connection, which
sends `ServerAliveInterval=5`, and an overlay over an attached session closes with its presentation stream.

Read from the code while reviewing PR #1493, not reproduced. How the phone's ssh treats these options was not checked.

A fix adds the keepalive to the page command when it has no `controlPath`, through `keepAliveCheck` as `attachPaneCommand`
does, so a user's own `ServerAliveInterval` still wins. The ssh process then exits, the channel closes and every waiting
request rejects. It does not cover an app on the other Mac that hangs while the network is fine. That would need a
deadline in `PageServeClient`, which has to drop an unsent request and settle a sent one exactly once, and must not
apply to requests that wait for the user, such as an ask.
