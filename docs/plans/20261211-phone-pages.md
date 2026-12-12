# Web overlays on the iPhone

## Overview

A page a program opens for a pane the phone leads never reaches the phone today. The phone's presentation hello lists
`asks.only`, so `RemoteWork.asksOnlyTakes` refuses `.page`: a Mac origin keeps the page, and agterm-server holds it for a
Mac. A pane that waits on a page (a review, a form, a dashboard) alerts the phone, and the phone then opens a pane whose
page it cannot reach. That breaks the project rule that a remote view gets every capability a local one has.

This plan makes the phone show every page kind the Mac viewer shows (an HTML file page with its bridge, a URL page, a
page on the origin's loopback, markdown, image, text and log pages with their actions, a clicked document, PDF), for pages
opened while the phone leads and for pages already open when the phone takes the pane, on a Mac origin and on
agterm-server. They all occupy the same HTML overlay slot, so the remote rule makes every kind part of the task; leaving
one off would be a remote gap needing Eugene's direct approval. Picks and program overlays stay `asks.only`: they are not
web overlays and not part of this plan.

Recorded decisions (decision page and question of 2026-12-11):

- the page covers the whole pane under an app-drawn top bar (close, the file name or origin, the page title dimmed,
  back/forward/reload only with `--navigation`, and a hide button); a hidden page leaves a "Show page" pill over the
  terminal; a page's floating size is ignored on the phone; terminal input is off while a page covers the pane.
- the phone key gains localhost-only port forwarding, with one rewrite of the key lines already installed, so a page on
  the origin's loopback reaches the phone through a forward, as it reaches a Mac.
- a page opened with `--accept-files` shows on the phone with no way to add files there (approved remote gap; the docs
  say so).
- an HTML file page with no viewport tag gets a device-width viewport on the phone; agterm's own page builders always
  carry one.
- the web view setup moves out of `agterm/Views/HtmlOverlayRegistry.swift` into files both apps compile.

## Context (from discovery)

- Routing: `agtermCore/Sources/agtermCore/ZmxLead.swift` (`RemoteWork`, `asksOnlyTakes`, `takes`, `recipient`,
  `leadRecipient`, `takesHeld`, `takesHeldWork`, `takesHeldAsk`), `AppStore+RemotePage.swift` (`presenterShows`,
  `openRemotePage`, `offerPendingPage`, the `pageRejected`/`pageClosed` handling), `AppStore+PageMove.swift`
  (`offerPageCandidate`, `finishPageMove`), `AppStore+OpenWork.swift` (`remotePageLost`, placement),
  `AppStore+RemoteOverlay.swift` (`remoteOverlayOwnerLost`, `remoteOverlayNodes`), `AppStore+RemoteTextPage.swift`
  (text actions waiting on `pageResult`), `PresentationHub.swift` (`phoneKinds`, `pageKinds`, the per-source page kinds,
  `Subscriber.device`).
- `takesHeldWork` requires `job.token`, a program overlay's helper capability; a page uses no job token.
- A `pageRejected`, or a `pageClosed` without `channelLost`, from the viewer holding a page ends it as dismissed
  (`AppStore+RemotePage.swift:209-234`). The origin already moves pages by itself: owner loss withdraws them for
  placement, and a lead change offers them to the new leader and then sends the old holder `pageClose(channelLost)`.
- Viewer side on the Mac: `agterm/Control/ControlServer+RemotePage.swift` and `ControlServer+TextPage.swift` (show,
  forwarded page, close, commands, text actions, state flush), `agterm/Control/RemotePageChannel.swift` (page-serve
  client behind a descriptor-based `RemotePageLauncher`), `agterm/Views/HtmlOverlayRegistry.swift` (968 lines;
  `HtmlOverlayPage` writes load state, page info and slot lookups straight to `AppStore`), and the AppKit-free WebKit
  glue `HtmlPageSchemeHandler`, `HtmlOverlayBridge`, `HtmlReplicaLink`, `MarkdownPageSource`, `StagedPageSource`,
  `MarkdownAssets`, `DocumentRules`, `TextPageBridge`, `LogFollower`. `HtmlBrowser.confirm` takes an `NSView`; the page
  theme comes from `GhosttyApp`, `NSColor` and `NSAppearance`.
- Page builders already in `agtermCore`: `ImagePage`, `MarkdownPage`, `TextPage`, `PdfPage`, `DocumentPage`,
  `HtmlNavigationPolicy`, `HtmlOverlayTheme`, `HtmlBridge`, `RemotePageResources`, `PageServeCodec`, `ForwardedPage`.
- Phone: `ios/App/Terminal/PaneSession.swift` (presentation client with `PresentationHub.phoneKinds`, `effects()`,
  `typable`, leave stops the stream), `ios/App/Views/PaneView.swift` (closes the pane in `onDisappear`, compose yields to
  a card), `ios/App/Connection/HostLink.swift`, `StreamLink.swift` (line framer closes at 256 pending lines),
  `AttachLink.swift` (`autoRead` pause and resume), `SSHParent.swift` (opens only `.session` children),
  `ChannelBudget.swift` (catalog 5, presentation 1, attach 1, one-shot 2, within sshd's `MaxSessions 10`; one catalog
  feed per host, `HostSessions.swift:389-412`, `MacFeed` multiplexes windows). No `AppStore` on the phone.
- Phone key line: `AuthorizedPhones.options` is `restrict,pty`, matched exactly by the parser (`AuthorizedPhones.swift:660`).
- `agtermCore` builds on Linux: nothing importing WebKit or `os` moves into it.

## Decisions carried from the draft

Earlier documents: `docs/plans/completed/20261201-ios-app.md` (Ask delivery) and
`docs/backlog/iphone-cannot-show-pages.md`.

| Decision | Status | Reason |
|---|---|---|
| pages out of the first iPhone release | changed | this plan adds them |
| a phone lists `asks.only` and is never eligible for overlays, pages or picks | changed | `asks.only` stays for overlays and picks; a phone is eligible for a page it can show |
| held asks use their own predicate; `takesHeldWork` shared by picks, pages and overlays | changed | pages get their own held predicate, so the phone claims no `job.token` |
| the phone is an active mirror and never asks for the presenter role | kept | a session-wide page reaches the phone only as leader of the session's primary pane |
| the phone claims no pane until the host agreed `asks.only` | kept | an older host still never sends it a page |
| backlog: URL pages stay out, the phone key has no forwarding | changed | ordinary URLs load directly; loopback pages use a localhost-only forward added to the key |
| backlog: recipe-only fallback (ask cards from webrev while the phone leads) | dropped | webrev-specific; this plan covers pages in general |
| backlog: a rule for a recipe's unsent notes kept in device storage | dropped | webrev's own concern, not agterm's |
| backlog: a viewport meta for the recipe's pages | changed | agterm adds a device-width viewport to any HTML file page without one, and its builders carry one |
| backlog: the Mac's `RemotePageChannel` spawns ssh and does not carry over | kept | its protocol logic moves into `agtermCore` behind a transport seam; process launch stays on the Mac |

## Development Approach

- **testing approach**: Regular (code first, then the tests that earn their place).
- The project's Tests section in `CLAUDE.md` overrides any default of a test per function: add a test only for a failure a
  user would suffer that nothing else shows, in `agtermCore` unless it needs a real view or process, well under half a
  second, no fixed sleeps. The tests worth having are named in each task.
- Complete each task, with its tests passing, before the next.
- Mac behavior stays the same for every viewer that is not a phone; the refactor tasks change no wire frame.
- Update this plan when scope changes during implementation.

## Testing Strategy

- `agtermCore` tests for routing, held and moved pages, the phone page model, text actions, the page-serve client and the
  key line.
- `ios/Tests` only for what needs the app: the input gate under a page and the forward's loopback check.
- No new UI test. XCUITests are not in the gate.
- Gate, once at the end: `make test`, `make test-app`, `make lint`, `make test-ios`.

## Progress Tracking

- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix
- document issues/blockers with ⚠️ prefix
- keep the plan in sync with the work done

## Solution Overview

1. **The origin admits pages to the phone.** The phone's hello adds the page kinds it can show. For an `asks.only` viewer
   `takes(.page(needs))` is exactly `presenterShows(needs)`, so a page whose source the phone lacks takes today's path: the
   Mac shows it, agterm-server offers it to a capable Mac or holds it. Pages already open move to the phone on lead
   through a page-specific held predicate, with no `job.token`.
2. **Giving a page back never ends it.** The phone sends nothing on lead loss and lets the origin's own move run, stops
   its stream before tearing pages down on leave, tags every close it did not choose `channelLost`, and waits for a free
   page channel instead of refusing. A phone's channel loss re-places the page once even before it loaded.
3. **The shared parts live once.** The page-serve client and the replica page model move into `agtermCore`; the text
   actions (`TextPageActions`), the web view setup, safety rules and WebKit glue move into app files both targets compile, reporting
   through a page sink protocol `AppStore` and the phone's model both implement.
4. **The phone shows pages.** A page layer inside the pane view, as approved. File and content pages load through a page
   channel, URL pages directly, loopback pages through a localhost-only forward.

Why this way: the capability negotiation already decides per page source who can show what, so the phone joins it as one
more viewer with its own kinds instead of a phone-only routing path, and an older host or an older phone keeps today's
behavior with no version check.

## Technical Details

- **Phone kinds.** `PresentationHub.phoneKinds` adds `pageKinds`, `page.content`, `page.document`, `page.pdf`,
  `page.links`, `page.text`, `page.files`, `page.expand`, `page.forward` and `page.accept`. It keeps `asks.only` and claims
  neither `job.token` nor the pick or overlay kinds. `page.accept` routes a files page to the phone, which shows it; every
  phone page refuses file drops and pastes.
- **Eligibility.** `presenterShows` reads only `hub.supports`, so it moves onto the hub. For an `asks.only` owner,
  `takes(.page(needs), owner:)` returns `presenterShows(needs, owner:)`; overlays and picks still return false. Both
  origins then keep their branches: a Mac whose routed claimant cannot show the page returns nil and opens it locally;
  agterm-server falls through to `takesInstead`. `leadRecipient` uses the same `takes`. The held predicate for a page is
  `takesHeldAsk(owner) && presenterShows(needs, owner:)`, in `takesHeld(.page)` and in `offerPageCandidate`; overlays and
  picks keep `takesHeldWork`. Desktop viewers do not list `asks.only` and keep today's path.
- **Giving a page back.**
  - Lead change (Take back on a Mac): the phone sends nothing and keeps the page loaded, but at once stops taking input
    on it (no touches, no close, hide or navigation from the bar) and draws the existing Take back card above it, since
    placement can leave the page with the phone when no other viewer can take it (`AppStore+OpenWork.swift:189-197`).
    Taking the lead back makes it interactive again. When the origin moves the page, it sends the phone
    `pageClose(channelLost)`, which the phone answers tagged `channelLost` as `closeOriginPage` does on the Mac.
  - Leaving the pane or backgrounding: the phone stops its presentation stream first, then takes its pages down with no
    report; owner loss withdraws them for placement (`remoteOverlayOwnerLost`).
  - No free page channel: the claim waits for a slot within `pageClaimWindow`, queued as one-shots are; the phone never
    refuses a page for want of one. A page that cannot be shown at all (an invalid source) is refused as a Mac refuses it.
  - Channel loss: reported as `channelLost`, never as the user's close. On the origin a phone's loss re-places the page
    once whether or not it reported loaded; a second loss of that retry ends it, as `remotePageLost` does today. A Mac
    origin otherwise ends a page lost before it loaded, and phones drop mid-load far more often than Macs.
- **Read-back.** `ControlRemoteOverlayNode` gains `device` (`iphone`), read in `remoteOverlayNodes` from the hello device
  of the slot's owner (`Subscriber.device`, through a hub accessor), omitted for a Mac viewer or a slot with no owner. This
  is the control coverage: the phone's page needs no new command, since `overlay close|hide|show|reload|navigate` and the
  text actions on the origin already reach a page held by a viewer.
- **Replica page model in core.** `ReplicaPage`, host-free in `agtermCore`, owns the viewer side the Mac keeps in
  `ControlServer+RemotePage`: offer echo, `appliedSeq` on every `pageState`, close versus loss, and the ordering of text
  actions, each answered with `pageResult` and refused when its page was replaced meanwhile. The text seed of a re-offered
  page is already in core (`AppStore.seeded`). `ControlServer+RemotePage` and the phone both drive it.
- **Page-serve client in core.** `PageServeClient` (`@MainActor`, `agtermCore`) owns the transfers, slots, permits and
  bridge waiters now in `RemotePageChannel`, over `PageServeTransport` (`send(_ line: Data) -> Bool`,
  `start(onLine:onClose:)`, `lineHandled()`, `close()`). The transport counts lines on receipt and stops reading at its
  bound until the client hands lines back, on handling or when a held chunk is pulled or discarded. The Mac adapter keeps
  `ControlStreamOwner`, the helper process and today's limits, blocking on a permit on the reader thread; the phone
  adapter runs `agtermctl session overlay page-serve` on an ssh exec channel and pauses with `autoRead` as `AttachLink`
  does. `HtmlPageResource` moves with it.
- **Channel budget.** `ChannelBudget.limits` becomes catalog 3, presentation 1, attach 1, one-shot 2, page 2: a
  session-wide page and a page on the shown pane can be open together, within sshd's 10.
- **Loopback pages.** The origin sends `.forwarded(address)` to a viewer listing `page.forward`. The phone binds a NIO
  listener on the page's own host (both 127.0.0.1 and ::1 for `localhost`) at a free port and loads the URL
  `ForwardedPage.url(localPort:)` gives, which keeps the host and changes the port, so the navigation policy is pinned to
  that rewritten URL's origin, as on the Mac. It carries each accepted connection over an ssh `direct-tcpip` channel, which `SSHParent` learns to open
  beside `.session`, to the origin's address. Only a loopback destination (`ForwardedPage`, `HtmlSource.namesLoopback`)
  is forwarded; anything else is refused before a channel opens. `direct-tcpip` channels are not sessions and do not count
  against `MaxSessions`. While the page is open, other apps on the phone can connect to that listener and reach the same
  host service, as other processes on a Mac can reach its `ssh -L` port; the listener lives only while the page is shown
  and the app is in the foreground.
- **Key line.** From sshd(8) AUTHORIZED_KEYS FILE FORMAT (OpenSSH 10.5 here): `restrict` disables all forwarding,
  `port-forwarding` re-enables it, `permitopen` limits `-L` destinations to literal hosts with `*` ports, and
  `permitlisten` limits `-R` listeners; there is no documented `none` for `permitlisten`. The new options field:
  `restrict,pty,port-forwarding,permitopen="localhost:*",permitopen="127.0.0.1:*",permitopen="[::1]:*",permitlisten="localhost:*",permitlisten="127.0.0.1:*",permitlisten="[::1]:*"`.
  Out-bound forwards reach only the host's loopback; a reverse forward listens on the host's loopback unless sshd's `GatewayPorts yes`
  forces a wildcard bind, which the phone's key could already do from a shell (the key has no forced command). Agent and X11 forwarding stay off.
  `permitlisten` needs OpenSSH 7.8 or later; Task 4 checks the oldest OpenSSH agterm-server supports and stops if it is
  older. The parser accepts both options fields. Existing lines are upgraded by the phone, never on a read: it runs a
  hidden `agtermctl phone upgrade --key KEY` over its own link when a forward is refused; the host finds the managed line
  by the phone's public key (as `phone push --key` does), rewrites it under the locked swap redeem uses, refuses a key
  that is not a managed phone, and answers `changed` or `current`. Only `changed` makes the phone reconnect its link,
  since sshd applies options at authentication; `current`, a refusal or a forward still refused after the reconnect
  fails the page with the forward's reason and reconnects nothing, so a host policy that blocks forwarding cannot loop
  the connection. An older agterm build does not recognize the new line as a managed phone
  (`phone list` omits it, `phone remove` refuses it); the docs say to update every host a phone pairs with.
- **Page sink.** `HtmlPageSink`, a protocol in the shared app files, covers what the page code reads and writes on its
  store: load state, page info, the slot lookup, the text and log reports and settings, and the viewer-on-Escape close.
  `AppStore` conforms on the Mac (an extension in the app target), the phone's page model on the phone.
  `HtmlBrowser.confirm` takes the web view instead of an `NSView`.
- **Theme on the phone.** The page theme takes the phone terminal's own colors (`TerminalScreen`'s palette and
  background) in place of `GhosttyApp`; `HtmlOverlayTheme` already takes plain values.
- **Phone web settings.** `NSAllowsLocalNetworking` added to the iOS Info.plist keys, as on the Mac, so a plain-http
  page on a LAN or loopback address loads. A `--persistent` page keeps its store id in the app's container; `browser.clear`
  on a host clears the host's own store, not the phone's (documented).
- **Viewport.** Builders that emit agterm's own documents (`MarkdownPage`, `TextPage`, `ImagePage`) carry
  `<meta name="viewport" content="width=device-width, initial-scale=1">`; the Mac's WebKit ignores it. An HTML file page
  and a clicked document (`DocumentPage`, which wraps the user's own file) get the tag only when they have none, from a
  document-end user script on the phone, so the author's head is parsed first and the doctype stays first.
- **Look.** The approved look as a layer inside `PaneView`, not a presented cover, since `PaneView` closes the pane in
  `onDisappear`: a 44-point top bar (close, identity and dimmed title, navigation buttons with `--navigation`, hide), the
  web view below, the terminal kept mounted underneath. The compose sheet yields to a page as it yields to an ask card.
  An ask card draws over a page, and a pane page opened while a session-wide page is shown draws above it, as on the Mac.
  Each hidden page leaves its own "Show page: NAME" pill, stacked. The identity is the app's, never the page's.

## What Goes Where

- **Implementation Steps**: code, tests and docs in this repository.
- **Post-Completion**: checks on a real iPhone and real hosts.

## Implementation Steps

### Task 1: The origin hands pages to a phone and never ends them on hand-back

**Files:**
- Modify: `agtermCore/Sources/agtermCore/ZmxLead.swift`, `AppStore+RemotePage.swift`, `AppStore+PageMove.swift`,
  `AppStore+OpenWork.swift`, `AppStore+RemoteOverlay.swift`, `PresentationHub.swift`, `ControlProjection.swift`
- Modify: the existing routing tests in `agtermCore/Tests/agtermCoreTests` and `AgtermServerKitTests`

- [x] phone kinds; `presenterShows` on the hub; `takes(.page)` for an `asks.only` owner as in Technical Details
- [x] the page held predicate in `takesHeld(.page)` and `offerPageCandidate`; overlays and picks keep `takesHeldWork`
- [x] a phone's `channelLost` re-places a page once, loaded or not
- [x] `ControlRemoteOverlayNode.device` from the slot owner's hello device
- [x] tests (extend the existing routing tests): a page with the phone leading goes to it on both origins; a page whose
      source the phone does not list opens on the Mac, and on agterm-server goes to a capable Mac viewer, else is held; a
      page already open moves to the phone when it takes the lead, with no `job.token`; a phone hello of the first iPhone
      release (no page kinds) never gets a page; an overlay and a pick still skip the phone; a page the phone held keeps
      its `--block` outcome pending through a Take back, the phone's owner loss and a channel loss before load, on both
      origins
- [x] `cd agtermCore && swift test` passes

### Task 2: The page-serve client and the replica page model move into agtermCore

**Files:**
- Create: `agtermCore/Sources/agtermCore/PageServeClient.swift`, `agtermCore/Sources/agtermCore/ReplicaPage.swift`
- Modify: `agterm/Control/RemotePageChannel.swift` (Mac transport and process only), `ControlServer+RemotePage.swift`,
  `ControlServer+TextPage.swift`, `agterm/Views/HtmlPageSchemeHandler.swift` and the callers of `HtmlPageResource`
- Modify: the tests that cover `RemotePageChannel` and the replica text actions, moved to `agtermCore/Tests/agtermCoreTests`

- [x] `PageServeClient` over `PageServeTransport` as in Technical Details; no WebKit or `os` import
- [x] `ReplicaPage`: offer echo, `appliedSeq`, close versus loss, text actions answered with `pageResult`
- [x] the Mac drives both; no wire change, today's limits
- [x] tests: reading pauses while no permit is free and a chunk is held until the page pulls it; a cancelled load drops its
      late chunks; a bridge request gets exactly one reply or failure; channel close fails every waiter; a text action on a
      replica page is answered with `pageResult`, not left to time out
- [x] `make test` and `make test-app` pass

### Task 3: The web view setup is shared by both apps

**Files:**
- Create: `agterm/Views/HtmlPageWebView.swift` (configuration, safety rules, navigation and UI delegate glue),
  `agterm/Views/HtmlPageSink.swift`
- Modify: `agterm/Views/HtmlOverlayRegistry.swift`, `TextPageBridge.swift`, `LogFollower.swift`, `MarkdownAssets.swift`,
  `DocumentRules.swift`, `StagedPageSource.swift`, `HtmlOverlayBridge.swift`, `HtmlPageSchemeHandler.swift`,
  `HtmlReplicaLink.swift`, `MarkdownPageSource.swift`, and an `AppStore` conformance in the app target
- Modify: `ios/project.yml` (shared sources, the markdown and highlight assets, `NSAllowsLocalNetworking`)
- Modify: `agtermCore/Sources/agtermCore/MarkdownPage.swift`, `TextPage.swift`, `ImagePage.swift`

- [x] move the web view configuration out of `HtmlOverlayPage`: JavaScript only with `--js`, the per-page or saved store,
      `DocumentRules` before a document or PDF loads, link preview off, the content worlds and script set, the navigation
      policy and the bridge frame refusal; AppKit pieces stay in Mac-only files or behind `#if os(macOS)`
- [x] `HtmlPageSink` with the `AppStore` conformance; `TextPageBridge`, `LogFollower` and the page code use it;
      `HtmlBrowser.confirm` takes the web view
- [x] the viewport tag in the three builders
- [x] the shared files and assets compile into the iOS target (`scripts/test-ios.sh` builds it); `HtmlOverlayRegistry.swift`
      shrinks
- [x] no new test: Mac behavior is covered by the existing hosted page tests, which must pass unchanged; the hostile-text
      test counts the builder's meta tags, three with the viewport
- [x] `make test`, `make test-app`, `make test-ios` and `make lint` pass

### Task 4: The phone key allows localhost forwards

**Files:**
- Modify: `agtermCore/Sources/agtermCore/AuthorizedPhones.swift`, `agtermCore/Sources/agtermctlKit` phone commands
- Modify: `agtermCore/Tests/agtermCoreTests/AuthorizedPhonesTests.swift`

- [x] check the oldest OpenSSH agterm-server supports (`permitlisten` needs 7.8); if older, stop and bring it to Eugene:
      pairing already requires OpenSSH 9.3 on every host (`HostIdentity`, `site/docs.html#phone-pair`)
- [x] write new phone lines with the options field in Technical Details; parse both fields; hidden `phone upgrade --key`
      finds the line by public key, rewrites it under the locked swap, answers `changed` or `current`, and refuses an
      unmanaged key
- [x] tests: an upgrade of a file holding an old phone line and unrelated lines changes only that line's options, every
      other byte kept, and a second upgrade answers `current`; both fields list and remove; an unmanaged key is refused
- [x] `cd agtermCore && swift test` passes

### Task 5: The phone shows pages

**Files:**
- Create: `ios/App/Pages/` (the page channel transport, the loopback forward, the page layer view, the sink conformance)
- Modify: `ios/App/Terminal/PaneSession.swift`, `ios/App/Views/PaneView.swift`, `ios/App/Connection/HostLink.swift`,
  `SSHParent.swift`, `ChannelBudget.swift`
- Modify: `ios/Tests`

- [x] `ChannelKind.page` and the budget; the page channel transport with `autoRead` backpressure; a page claim queued for
      a free slot
- [x] the page effects in `PaneSession.effects()` through `ReplicaPage`; leave stops the stream before pages come
      down; on lost lead the page stops taking input under the Take back card; the origin's close after a move answered
      tagged `channelLost`; `typable` false under a shown page
- [x] file and content pages through `PageServeClient` and the shared scheme handler; the bridge goes to the origin; URL
      pages direct with the shared navigation and storage rules; loopback pages through the forward, with `direct-tcpip` in
      `SSHParent`, running `phone upgrade` when a forward is refused and reconnecting only on `changed`
- [x] the page layer in the pane screen's own bars as approved: the covering page's name and title, a close button, a
      toggle naming where a tap goes (terminal while a page covers, the page while hidden, a menu for several), back,
      forward and reload in a bottom toolbar; the one-item session menu that duplicated Back removed; compose yields to
      a page; ask card over pages, pane page over session page; every page refuses file drops and pastes; the viewport
      script; the phone terminal's theme
- [x] show the rendered page layer on a simulator build to Eugene before writing tests
- [x] tests: neither the terminal nor a page takes input once the phone lost the lead, and the terminal takes none while
      a page covers it; a forward to a host that is not loopback is refused before any channel opens; a refused forward
      after `current` fails the page without reconnecting
- [ ] `make test-ios` passes

### Task 6: Docs, backlog and the full gate

- [x] `site/docs.html` (the remote sessions bullet near line 970 and the phone pane bullets near line 1208: pages show on
      the phone, files pages take no files there (before iOS 18.4 a page's own `showPicker()` or a file input in a closed
      shadow root can still open the system picker), `browser.clear` clears the host's store only, every host a phone pairs with needs the update); `site/commands.html` for `ControlRemoteOverlayNode.device`; agterm-server's refusal texts
      "no connected Mac" and "the connected Mac cannot show this page" (`ServerActions+Overlay.swift:61-64`) reworded for a
      phone leading
- [x] `.claude/rules/control-api.md` (the `asks.only` bullet near line 2639 and the page presenter rules), `ARCHITECTURE.md`
      iPhone app section, `plugins/agterm/skills/agterm/` where it says pages stay on the Mac
- [x] remove `docs/backlog/iphone-cannot-show-pages.md` through the backlog skill
- [x] full gate: `make test`, `make test-app`, `make lint`, `make test-ios`; `git checkout -- agtermCore/Package.resolved`
      after hosted runs
- [ ] move this plan to `docs/plans/completed/`

## Post-Completion

**Manual verification** on a real iPhone, a Mac origin and an agterm-server host:

- a file page with `--navigation` and `--js`, a URL page, a dev server on the host's localhost, a markdown page with links,
  a log page that follows and is searched from the origin, a PDF; each opened while the phone leads and opened before the
  phone took the pane
- Take back on the Mac moves the page to the Mac; leaving the pane on the phone does the same
- a phone paired before the update gets the forward after it upgrades its line and reconnects
- a `--block` caller stays blocked through a network drop on the phone and finishes on submit or close

Smells pre-check: skipped — non-Go project
