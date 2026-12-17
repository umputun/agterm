---
worth: maybe
where: agtermCore/Sources/agtermCore/CatalogRoot.swift:HeadlessCommandPolicy
added: 2026-12-16
---
# sidebar panels opened from agterm-server or another Mac

The sidebar panel (https://github.com/umputun/agterm/discussions/1256) shipped Mac-owned: a remote window shows this
Mac's own panel, agterm-server refuses the `sidebar.panel.*` commands (`HeadlessCommandPolicy.physicalWindowCommands`),
and a script on another Mac opens a panel only in that Mac's windows, never in the windows viewing its sessions.
Eugene approved that exception for v1.

A server-origin panel would let a script on the host run `sidebar panel open` and put its page into every Mac window
viewing that host's catalog, with files and `data-agterm` / `agterm.request` calls served by the host.
Eugene postponed it on 2026-12-16 to think through how it should work; the design below was mapped with codex
against c656428f and is a starting point, not a decision. The one call he made: server and another Mac as origins
in one piece of work.

**Mapped design**

- Server control: move the panel verbs from `HeadlessCommandPolicy` to `ServerCommandPolicy`'s served set and
  implement them in `ServerActions`. A server catalog has one logical window, addressed by the catalog id; never
  send a viewer's `WindowInfo` id as the server selector. One durable panel descriptor per catalog, restored with
  the server's other state, accepted even with zero viewers.
- Discovery: a `CatalogHello` opt-in flag like `pageRows`, then a small panel frame (page id, height, reload
  counter, or removed) to opted-in subscribers after the snapshot and on change. `CatalogHub` returns early when
  workspaces and recent are unchanged, so the panel needs its own comparison. Older Macs and the iPhone get nothing.
- Transfer: model it on page-row attach (`PageAttachmentBook`, `ServerActions+Sessions` `attachCompanionPage`),
  not `openRemotePage`, which reserves one presenter. A hidden `sidebar.panel.attach` naming the catalog and the
  expected page id is a control request answered with the `PresentationPage` and a single-use 30 s token for that
  viewer; the viewer then spends the token to start its own `page-serve` stream. `PageAttachmentBook`,
  `PageServeStream.Attachment` and `pageAttachmentPlace` all assume a session owner and need a window owner;
  recheck the live owner at offer, claim, adopt and every bridge call. Never put a shared token in the catalog.
- Bridge: no single selection stands for two viewers. Each viewer sends its own selected origin session with
  every bridge request and the host checks it belongs to the catalog, or targets become required. Never fall back
  to the origin's selection or the viewer's local socket.
- Viewer: a claim loop like `ControlServer+CatalogPage.attachCatalogPage`, the replica hosted through
  `HtmlOverlayRegistry.panelPage` with an `HtmlReplicaLink`. A server panel is never saved in
  `RemoteWindowViewState`; it comes back from the catalog. Keep the host-owned descriptor apart from any
  viewer-local state.
- Another Mac as origin: shares the transport through `OriginCatalog` (catalog id is the origin window id), plus
  Live sessions eligibility checks at publish and attach, per-window lookup and release.
- `window-overlay.md` can reuse the window-owned claim and channel later; its input, submit and outcome work stays
  separate, so neither waits for the other.

**Size** (estimates from reading the code): about 700-1,200 production lines for server plus Mac viewer, 200-350
lines of focused tests (old viewer, empty catalog, two claims, independent disconnect, stale token after replace,
distinct viewer selections), 4-5 tasks. A Mac origin adds about 100-200 production lines plus its share UX and
tests.

**Open decisions**

- Precedence when the viewing Mac has its own panel: the Mac's own wins (the server's waits, `--all-windows` never
  replaces something unseen) or the host's wins. Either way the panel not shown is not loaded, so its scripts do
  not run unseen.
- Folding: per Mac, like sidebar width, or shared through the host descriptor.
- Close on a viewer: dismiss on this Mac only, remembered by page id across reconnects, or close for every viewer
  through the host (then the header must say so and the close is bound to the shown page id).
- Reload on a viewer: re-fetch on this Mac only, or reload for every viewer through the host's reload counter.
  `window.close()`, untargeted bridge reload/close, the local CLI and the tree are decided with Close and Reload.
- What `sidebar panel open` on the host reports: the count of connected capable subscriptions (zero is not an
  error), never whether any Mac displayed it; older viewers are not counted.
- Sharing a Mac's panels: only panels opened with a new share flag, or every panel of a shared window. An upgrade
  must never start sending existing `--js` panels to other Macs.
