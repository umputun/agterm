# Pages that accept dropped and pasted files as paths

## Overview
- `--accept-files` on `session overlay open --html FILE --js` lets a page take a file drop or a file paste.
  agterm keeps the files away from WebKit, turns them into paths and gives the page an `agterm:files` DOM event.
  The page never receives file contents.
- It solves [#1141](https://github.com/umputun/agterm/issues/1141): a `--js` review page that sends comments to an
  agent cannot attach a screenshot or a Finder file. A terminal pane already gives an agent the path.
- Without the flag nothing changes: pages keep refusing drags and pastes that carry files, and keep handing
  image-only drags and pastes to WebKit (`agterm/Views/HtmlOverlayWebView.swift:64-108`).
- The flag rides beside `--js` on every route that carries it: overlay, `--companion` and `--page`, local and
  over SSH, the saved form of a page row, replicas on another Mac, and agterm-server pages.

## Decisions (Eugene, 2026-11-29)
- design: the issue's opt-in flag plus DOM event, not native text insertion.
- name: `--accept-files`, read back as `htmlOverlays[].acceptFiles`.
- routes: overlay, `--companion` and `--page` all take it.
- an older Mac that lacks the feature is never handed an accepting page; the page stays where it is.
- an image dropped or pasted onto an accepting page follows the pane rule: saved as a PNG, its path sent.
- TDD; no mockup (nothing visual beyond the drop cursor and the existing failure feedback).
- the drop point (`x`, `y`) is part of the event because the issue asks for it, to find the field under the cursor.

## Context (from discovery)
- Refusal: `HtmlOverlayWebView` overrides `draggingEntered/Updated`, `performDragOperation`, `paste:`,
  `pasteAsPlainText:` and `readSelectionFromPasteboard:` behind `carriesFiles` (file URLs and promises only);
  `runOpenPanelWith` answers nil (`agterm/Views/HtmlOverlayRegistry.swift:898`). Neither changes for pages without
  the flag.
- Pane reading order: `GhosttyCallbacks.pasteOffer` (`agterm/Ghostty/GhosttyCallbacks.swift:262-275`) reads an image
  only when the pasteboard offers no URL and no text, and `PasteOffer.action` ranks URLs, then text, then image;
  `hasPasteOffer` probes without converting. A browser image drag usually carries its URL, so it resolves to a
  web link.
- Option seam: `HtmlOverlay.javascript` (`agtermCore/Sources/agtermCore/HtmlOverlay.swift:245`) flows through
  `ControlProtocol.swift:493`, `ControlDispatcherOptions.swift:32`, `ControlDispatcher+Overlay.swift:49`,
  `ControlDispatcher+Companions.swift:75` (companions and `session.page`), `ControlProjection.swift:552`,
  `Snapshot.swift:355`, `PresentationFrames.swift:394`, `PageAttachmentBook.swift:66`, `AppStore+RemotePage.swift:117`,
  `AppStore+ReplicaPage.swift:20,139`, `AppStore+HtmlOverlay.swift:504`, `AgtermServerKit/ServerActions+Overlay.swift:99`,
  the CLI at `agtermctlKit/SessionCommands.swift:647,730-748,775`, and the app at `Control/ControlServer+SessionActions.swift:86`.
  Errors live in `ControlErrors.swift:57-67` ("requires", the dispatcher's carrying the `session.overlay.open:` prefix).
- SSH forwarders that list page flags by hand: `agterm/Control/ControlServer+RemoteCompanions.swift:48-63` (reached from
  `ControlServer+Companions.swift:53-63`; an older far side reads as "too old for companions" at `:120`) and
  `agtermCore/Sources/agtermCore/RemoteCatalogActions.swift:69-78,248-249` (outcome-unknown text at `:525-527`).
- Persistence: only the page of a local page row is saved (`Session+HtmlOverlay.swift:14-18`,
  `AppStore+Snapshot.swift:45-53`); an overlay over a terminal stays transient.
- Paste rule: `PasteOffer` and `Control/ControlServer+PasteTransfer.swift`: local image staging, origin copy keyed by a
  row's `remoteHost` and `catalogPool(forSession:)` (`sendPaste`, `:43-66`), failure feedback (`RemoteAttachHud`, which
  falls back to a notification when the session's slot is taken: `AppActions+RemoteAttach.swift:288-302`,
  `AppStore+Panes.swift:499-505,618-624`). Both return shell-escaped text; a page needs raw paths.
- Bridge: `HtmlOverlayBridge.helperScript` and `HtmlOverlayBridgeHandler: WKScriptMessageHandlerWithReply`
  (`agterm/Views/HtmlOverlayBridge.swift:93-135`). Only file pages and linked replicas are bridged
  (`HtmlOverlayRegistry.swift:423-430`); a linked replica's requests go to the origin (`HtmlOverlayRegistry.swift:372-401`,
  wired to the server at `Control/ControlServer.swift:344-350`). A local page over an attached terminal is NOT a
  replica: its bridge is local. `HtmlReplicaLink` carries closures only, no host.
- Activation: `evaluateJavaScript` and `callAsyncJavaScript` hand the page a user gesture, even from an isolated world
  (`docs/plans/completed/20260926-html-overlay-security.md:13-17`). A reply-resolved promise is untested; Task 1 proves it.
- Presenter capabilities: `PresentationHub` kinds and `supportedKinds` (`PresentationHub.swift:82-140`); `page.files` is
  taken (diff file jump), so the new kind is `page.accept`. `presenterShows` (`AppStore+RemotePage.swift:125-132`) gates
  the offer, the pending offer and the move. Precedent for a capability refusal at open: `textLogRefusal`
  (`ControlServer+TextPage.swift:15-20`) and agterm-server's log-page preflight (`ServerActions+Overlay.swift:42-45`).
- Page-companion attach over SSH has no presenter hello: `agtermctlKit/OverlayPageAttach.swift:19-20`,
  `PageAttachmentBook.swift:41-70`, `ControlActions.swift:32` (protocol requirement, default in
  `ControlActionsDefaults.swift:23`; `agtermCore` is consumed by the agterm-linux fork). `requestRemotePage`
  (`ControlServer+RemoteCompanions.swift:263`) has three callers (`:242`, `ControlServer+AttachedRestore.swift:70`,
  `ControlServer+FollowCompanions.swift:252`), and `ControlServer+CatalogPage.swift:43` builds its own argv; an
  unknown argument reads as too old (`:271-272`).
- Document lifecycle: explicit reload, theme reload, history navigation (`HtmlOverlayRegistry.swift:332-340,432-461,496-511,796-806`),
  detach on unmount (a remount keeps the same web view: `HtmlOverlayView.swift:214-228`, pinned by
  `HtmlOverlayRegistryTests.swift:1011-1036`), and a page move (`AppStore+PageMove.swift:180-195`).
- Size limits: `HtmlOverlayRegistry.swift` is 952 lines (1000 limit) and `HtmlOverlayRegistryTests.swift` 1991 (2000).
  The new delivery code goes in `agterm/Views/HtmlOverlayFileDrop.swift` with `agtermTests/HtmlOverlayFileDropTests.swift`,
  leaving only hook lines in the registry, as `TextPageBridge` does. `ControlProjection.swift` (961),
  `ControlServer+SessionActions.swift` (957), `SessionCommands.swift` (941), `PresentationFrames.swift` (946) and
  `ControlServer.swift` (976) get a few lines each.
- The macOS screenshot thumbnail drops as a plain file URL (#903), so no file-promise support is needed.

## Development Approach
- **testing approach**: TDD: each task writes its failing tests first, then the code.
- complete each task fully before moving to the next; small, focused changes.
- **CRITICAL: every task MUST include new/updated tests** for its code changes, success and error paths.
- **CRITICAL: all tests must pass before starting the next task.**
- **CRITICAL: update this plan file when scope changes during implementation.**
- run the tests a task touches while working (`cd agtermCore && swift test --filter <Suite>`,
  `-only-testing:agtermTests/<Class>/<test>`); the full gates run once, in the last task.
- read `.claude/rules/control-api.md`, `libghostty.md` and `tests.md` before the matching task.
- revert `agtermCore/Package.resolved` after every hosted run (`git checkout -- agtermCore/Package.resolved`).
- no production code exists only for tests: the delivery seam Task 4 tests through is the one Task 5 fills.

## Testing Strategy
- **host-free (`swift test`)**: protocol round trip, CLI and dispatcher validation, both SSH forwarders, the model
  field, read-back, page-row snapshot round trip, presentation frame and capability refusal, page-attach refusal and
  compatibility, `PasteOffer` raw paths.
- **hosted (`make test-app` scope)**: the activation premise, web view admission and refusal with `FakeDrag`, paste
  routing, routing by bridge ownership, the `agterm:files` event reaching a real page, no user activation in its
  listener, overlapping gestures, stale-completion drop and fresh delivery across the document lifecycle, origin copy
  through a stub `RemoteInputCommandRunner`, visible failure, the Mac-origin open refusal.
- **XCUITest**: none. XCUITest cannot synthesize a Finder file drag; the hosted tests drive the same overrides.

## Progress Tracking
- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix
- document issues/blockers with ⚠️ prefix
- keep the plan in sync with the work

## Solution Overview
- **Opt-in on the page model.** `HtmlOverlay.acceptFiles: Bool` sits beside `javascript` and travels wherever it
  travels, the two SSH forwarders included. Validation is shared by the CLI and the dispatcher: the flag requires a
  file source (`--html`) and `--js`; it is refused with `--url`, and joins the "takes no" lists of the image, markdown
  and text sources. A page row saves it; an overlay over a terminal stays transient as today.
- **Admission follows the pane's reading of the pasteboard.** On an accepting page a drag or paste is admitted when
  the pane rule would resolve it to file URLs or to an image: `pasteOffer(pb).action` is `.urls` containing at least
  one file URL, or `.image`. The probe reads no image data (file-URL check; else no URL and no text and a png/tiff
  type), like `hasPasteOffer`. An admitted offer never reaches WebKit; its file URLs become raw paths in offer order
  (web URLs in the same offer are left out of the event), an image becomes a staged PNG path. Anything else, text and
  web links and an image carrying its URL included, goes to WebKit as today. File promises stay refused. `paste:`,
  `pasteAsPlainText:` and `readSelectionFromPasteboard:` share the rule. Without the flag nothing changes.
- **Paths valid where the bridge runs.** Routing follows the page's bridge, not the session's host: a linked replica
  copies its files or image to the origin of its session row through the existing paste bundle and gets the origin's
  paths; any other page, a local page over an attached terminal included, gets local paths. A copy failure is shown
  through the paste failure feedback (a panel, or the notification it falls back to when the page holds the session's
  slot), and no event fires.
- **Delivery without a user gesture.** On an accepting page the main-frame helper posts a wait to a second
  `WKScriptMessageHandlerWithReply`, `agtermFiles`, and keeps that one reply pending. agterm resolves it with the payload,
  WebKit resolves the page's promise in its own context, and the helper dispatches `agterm:files` on `window` and
  posts the next wait. agterm never evaluates script for this. Task 1 proves the continuation runs without user
  activation before anything is built on it.
- **One gesture at a time.** `draggingEntered` and `draggingUpdated` answer `.copy` for an admitted offer; the
  readiness check runs at `performDragOperation` and at paste. A gesture is taken only while the current document
  holds a ready wait and no earlier gesture is being delivered; otherwise it is refused with visible feedback ("the
  page isn't ready to receive files").
- **Stale completions.** A delivery is bound at the gesture to a generation, moved on by a newer wait, every
  main-frame navigation commit (reload, theme reload, history navigation), a dead web content process, the detach
  callback when the web view leaves its window, and close and a move to another Mac. A wait a commit or a newer wait
  retires is answered `document changed`, and a live document arms again; a document back from the history cache arms
  on its persisted `pageshow`. A completion whose token is no longer
  current is dropped with no event and no error feedback; its staged files are left to the existing 24-hour cleanup.
  A fresh gesture after any of these is delivered normally.
- **Older Macs are refused, never downgraded.** The capability check sits inside `presenterShows`, so the offer, the
  pending offer, handover, reoffer and move all inherit it: an accepting page is only shown by a presenter listing
  `page.accept`, otherwise it stays where it is. An open whose selected recipient lacks it is refused before any slot
  is reserved, with its own error, on a Mac origin (a preflight beside `textLogRefusal`) and on agterm-server (beside
  the log-page preflight); with no recipient yet it stays pending as any page does. A page-companion attach over SSH
  carries the viewer's support; the origin refuses an accepting page to a viewer that does not declare it. An older
  origin rejects the new attach argument, so the viewer retries that one attach once without it on an
  argument-parser refusal; a real refusal is never retried, and creation requests always keep `--accept-files`,
  failing with an error that names the flag when the far side is too old for it.
- **No control twin.** The gesture is the user's drop or paste; `session paste` keeps targeting panes. The exemption is
  recorded in `control-api.md` beside the accepting-page contract.

## Technical Details
- Protocol: `args.acceptFiles: Bool?` on the overlay open, companion and page requests; CLI `--accept-files`, help
  "With --html and --js, give the page the paths of files dropped or pasted on it (an `agterm:files` event), never
  their contents."
- Errors in `ControlErrors.swift`: `--accept-files requires --js`, `--accept-files requires --html` (the dispatcher's
  with the `session.overlay.open:` prefix, as today); an open refused for an older viewer: "the Mac showing this
  session cannot take dropped files on a page (update agterm there)"; a creation forwarded to a far side that refuses
  the flag: "the agterm on HOST is too old for --accept-files".
- Read-back: `htmlOverlays[].acceptFiles`, always present like `chromeless`, `persistent` and `browse`; an absent key
  decodes as false, since an older running server omits it (`ControlProjection.swift:552-562`).
- Persistence: `PageSnapshot` gains `acceptFiles`, decoded with a false default.
- Presentation: `PresentationPage.acceptFiles` (false default), `PresentationHub.pageAcceptKind = "page.accept"` in
  `supportedKinds`, separate from the required `pageKinds`. Page-attach: an added `attachCompanionPage` overload on
  `ControlActions` carrying the viewer's support, defaulted in `ControlActionsDefaults.swift` so the fork builds; its
  absence counts as unsupported.
- Event: `CustomEvent('agterm:files', {detail: {paths: [String], kind: 'drop' | 'paste', x?, y?}})` on `window`.
  `x` and `y` appear for a drop only: the viewport point of the drop in CSS pixels, taken at the gesture (view point
  flipped to top-left, divided by the page zoom), not updated if the page scrolls or reflows during a copy.
- Raw paths: `PasteOffer` gains the raw counterparts (file paths in offer order, staged paths unchanged); the
  shell-escaped `urlText`/`insertText` stay for panes.
- `ControlServer+PasteTransfer`: the surface-keyed `pasteText` keeps its contract for panes; the page path reaches the
  same staging and origin copy through an entry keyed by the replica page's session row
  (`htmlOverlaySlot(id).session`) that returns raw paths, wired at the registry-to-server seam.
- `HtmlOverlayFileDrop` owns the wait handler, the helper script for accepting pages, the document token and the
  delivery; the registry and the web view call into it.

## What Goes Where
- **Implementation Steps**: code, tests and docs in this repository.
- **Post-Completion**: the manual cross-Mac and agterm-server checks, and the comment on the issue.

## Implementation Steps

### Task 1: Prove that a reply-resolved promise carries no user activation

**Files:**
- Create: `agtermTests/HtmlOverlayFileDropTests.swift`

- [x] write a hosted test on a real `--js` page: a page script awaits `agterm.request(...)` through the existing
      handler (`HtmlOverlayBridge.swift:94-105,129-136`) and records `navigator.userActivation.isActive` in the
      continuation, for a reply sent at once and for one sent after an awaited delay; it must be false
- [x] in the same file, record what WebKit does with a reply sent after the page navigated (dropped, or reaches the new
      document); the stale-completion design in Task 5 relies on that answer
- [x] if either result contradicts the plan, stop and bring the finding to Eugene before Task 2
- [x] run the test - must pass before task 2
- result: the continuation of a reply-resolved promise reads `isActive` false, at once and after a
  delay; `evaluateJavaScript` reads true (the probe sees activation); a reply sent after a link navigation
  leaves the new document untouched (Task 5's document token guards the rest). A file page needs a folder grant to reach a second file,
  and script-initiated navigation is cancelled by the page policy, so the probe navigates by link click.

### Task 2: The `acceptFiles` option on every route that carries `--js`

**Files:**
- Modify: `agtermCore/Sources/agtermCore/HtmlOverlay.swift`, `ControlProtocol.swift`, `ControlDispatcherOptions.swift`,
  `ControlDispatcher+Overlay.swift`, `ControlDispatcher+Companions.swift`, `ControlProjection.swift`, `Snapshot.swift`,
  `AppStore+HtmlOverlay.swift`, `RemoteCatalogActions.swift`, `ControlErrors.swift`
- Modify: `agtermCore/Sources/agtermctlKit/SessionCommands.swift`
- Modify: `agtermCore/Sources/AgtermServerKit/ServerActions+Overlay.swift`
- Modify: `agterm/Control/ControlServer+SessionActions.swift`, `agterm/Control/ControlServer+RemoteCompanions.swift`
- Modify: `agtermCore/Tests/agtermctlKitTests/OverlayCommandsTests.swift`, `CatalogCommandsTests.swift`,
  `agtermCore/Tests/agtermCoreTests/ControlProtocolTests.swift`, `ControlDispatcherOverlayTests.swift`,
  `ControlDispatcherCompanionsTests.swift`, `AppStoreTreeProjectionTests.swift`, `SnapshotRoundTripTests.swift`,
  `agtermTests/ControlServerRemoteCompanionsTests.swift`

- [x] write failing tests: `args.acceptFiles` round-trips and is omitted when nil
- [x] write failing tests: CLI and dispatcher accept `--accept-files` with `--html --js` on overlay, `--companion` and
      `--page`; refuse it with `--url` and without `--js` (`requires`, dispatcher prefixed); the image, markdown and
      text sources list it among the options they take no
- [x] write failing tests: both SSH forwarders pass `--accept-files` through; a far side that refuses it fails with
      the error naming the flag on both
- [x] write failing tests: `htmlOverlays[].acceptFiles` reads back true and false and decodes false when absent; a page
      session's and a page companion's saved page keep it; an overlay over a terminal is still not saved; older state
      without the key decodes as false
- [x] add `HtmlOverlay.acceptFiles` and carry it through protocol, options, dispatcher, companions, page sessions, both
      forwarders, projection, page snapshot, agterm-server and the app's overlay construction; validation shared by
      the CLI and the dispatcher next to the existing `--js` checks
- [x] run the touched suites - must pass before task 3

### Task 3: Refuse accepting pages to Macs that lack the feature

**Files:**
- Modify: `agtermCore/Sources/agtermCore/PresentationFrames.swift`, `PresentationHub.swift`, `PageAttachmentBook.swift`,
  `AppStore+RemotePage.swift`, `AppStore+ReplicaPage.swift`, `AppStore+PageMove.swift`, `ControlDispatcher+Companions.swift`,
  `ControlActions.swift`, `ControlActionsDefaults.swift`, `RemoteTree.swift`, `ControlErrors.swift`
- Modify: `agtermCore/Sources/agtermctlKit/OverlayPageAttach.swift`,
  `agtermCore/Sources/AgtermServerKit/ServerActions+Sessions.swift`, `ServerActions+Overlay.swift`
- Modify: `agterm/Control/ControlServer+RemoteCompanions.swift`, `ControlServer+CatalogPage.swift`,
  `ControlServer+CompanionPage.swift`, `ControlServer+TextPage.swift` (or a sibling preflight), `ControlServer+SessionActions.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/AppStoreRemotePageTests.swift`, `AppStorePageMoveTests.swift`,
  `AppStoreReplicaPageTests.swift`, `PresentationFramesTests.swift`, `PresentationHubTests.swift`,
  `agtermCore/Tests/AgtermServerTests/ServerActionsOverlayTests.swift`, `ServerActionsSessionsTests.swift`,
  `agtermTests/ControlServerCompanionPageTests.swift`, `ControlServerCatalogPageTests.swift`,
  `ControlServerRemoteCompanionsTests.swift`

- [x] write failing tests: a page offer and an attached page carry `acceptFiles`, and the replica's overlay has it
- [x] write failing tests: through `presenterShows`, an accepting page is offered, offered when pending, handed over,
      reoffered and moved only to a presenter listing `page.accept`; without it the page stays where it is, and a
      non-accepting page is unaffected
- [x] write failing tests: an accepting open whose selected recipient lacks `page.accept` is refused before a slot is
      reserved with its own error, on a Mac origin and on agterm-server; with no recipient yet it stays pending
- [x] write failing tests: a page-companion attach of an accepting page is refused, with its reason, for a viewer that
      does not declare support, and succeeds for one that does; the page-attach helper that `requestRemotePage`'s
      three callers share, and the catalog page attach, each still attach an ordinary page from an older origin
      through the one legacy retry, and never retry a real refusal
- [x] add `PresentationPage.acceptFiles`, `PresentationHub.pageAcceptKind` in `supportedKinds`, the capability check in
      `presenterShows`, the two open preflights, and the viewer's support on the page-attach request through the
      defaulted `ControlActions` overload and both origin adapters
- [x] run the touched suites - must pass before task 4

### Task 4: Admit file and image offers on an accepting page and resolve them to paths

**Files:**
- Create: `agterm/Views/HtmlOverlayFileDrop.swift` (the delivery seam this task resolves into)
- Modify: `agterm/Views/HtmlOverlayWebView.swift`, `agterm/Views/HtmlOverlayRegistry.swift` (hook lines only),
  `agterm/Control/ControlServer.swift`, `agterm/Control/ControlServer+PasteTransfer.swift`
- Modify: `agtermCore/Sources/agtermCore/PasteOffer.swift`
- Create: `agtermTests/PageInputTestSupport.swift` (`FakeDrag` with an explicit point, `PageProbe`, the pasteboard
  helpers, moved out of `HtmlOverlayRegistryTests.swift` and `ControlServerPasteTransferTests.swift`)
- Modify: `agtermTests/HtmlOverlayFileDropTests.swift` (admission and routing), `ControlServerPasteTransferTests.swift`
  (the server entry), `agtermCore/Tests/agtermCoreTests/PasteOfferTests.swift`

- [x] write failing tests (admission, `HtmlOverlayFileDropTests`): an accepting page answers `.copy` and takes a file URL
      drag and an image-only drag without forwarding them; an image with a web URL, an image with text, text and a web
      link are not admitted and are answered by WebKit at `draggingEntered` (a fake drag is never handed to WebKit's
      `performDragOperation`, which ends the test host); a file-promise-only drag is refused; a page without the flag
      has no drop seam and still hands an image paste to WebKit, as today
- [x] write failing tests (routing, `HtmlOverlayFileDropTests` with the copy stubbed): a file drop and a Finder file
      paste through `paste:`, `pasteAsPlainText:` and `readSelectionFromPasteboard:` reach the copy with their offer,
      the page's session row and `viaOrigin` false, and no paste event reaches the page; a drop carries its point in
      CSS pixels from the top left at the page zoom, a paste none; a linked replica copies with `viaOrigin` true
- [x] write failing tests (the server entry, `ControlServerPasteTransferTests`): raw local paths in offer order without
      web links; an image saved here and its raw path; a local page over an attached session gets local paths with no
      copy; a replica page gets the origin's raw paths through the stub runner; a short origin reply is a failure
- [x] write failing tests: a copy failure is returned rather than shown, the drop shows it and delivers nothing; the
      refusal shows over the row, and while a page holds the session's slot no panel replaces the page (the
      notification fallback is the existing `RemoteAttachHud` path, which no test observes)
- [x] add `PasteOffer.filePaths`, the admission probe, and `pageFilePaths`/`reportPageFileRefusal`, keyed by the page's
      session row and returning raw paths, keeping `pasteText` unchanged for panes; wire them in `ControlServer.init`
      beside the registry's `dispatch`
- [x] admit and route drops and pastes in `HtmlOverlayWebView` for accepting pages, taking the drop point at the gesture
- [x] run the touched hosted tests and suites - must pass before task 5

### Task 5: Deliver `agterm:files` through a pending bridge reply

**Files:**
- Modify: `agterm/Views/HtmlOverlayFileDrop.swift`, `agterm/Views/HtmlOverlayWebView.swift` (detach),
  `agterm/Views/HtmlOverlayRegistry.swift` (hook lines only)
- Modify: `agtermTests/HtmlOverlayFileDropTests.swift`, `agtermTests/HtmlPageTestCase.swift` (a replica link's MIME type)

- [x] write failing tests: an accepting page's listener receives `agterm:files` with `paths`, `kind` and, for a drop,
      `x`/`y` in CSS pixels at the page zoom; a paste carries no point; a later gesture is delivered too; every gesture
      waits for the page's wait to be armed first
- [x] write failing tests: inside the listener `navigator.userActivation.isActive` is false, for an immediate delivery
      and for one completed after a stubbed pending copy
- [x] write failing tests: a gesture during a pending copy is refused at `performDragOperation` and paste with "the
      page isn't ready to receive files" and produces no event, while `draggingEntered` still answers `.copy`; so is a
      gesture before the page first arms, and one made from the native side between an event and the next wait
- [x] write failing tests: with a copy pending, a reload, a theme reload, a link navigation and Back, an unmount, a
      dead web content process, a close and a wait replaced by another each end with no event and no error feedback;
      after the reload, Back, the remount and the replacement a fresh gesture is delivered; a subframe cannot register
      a wait; a page without the flag has no wait handler. A move to another Mac ends in the same release and
      `close()` as a close (`takeLocalPage` then `HtmlOverlayReleases.moved`), so the close test covers it
- [x] fill `HtmlOverlayFileDrop` with the `agtermFiles` handler and helper script for accepting pages only (main frame):
      one stored reply that a newer wait replaces, a helper that re-arms on `document changed` and on a persisted
      `pageshow` and ignores a wait retired at `pagehide`, and a generation moved on by a new wait, a commit, a dead
      process, a detach and a close, checked before both delivery and failure feedback
- [x] run the touched hosted tests - must pass before task 6

### Task 6: Docs, skill and the gates

**Files:**
- Modify: `site/docs.html` (page options, page bridge JavaScript), `site/commands.html` (flag, read-back)
- Modify: `plugins/agterm/skills/agterm/reference.md`, `plugins/agterm/skills/agterm/SKILL.md`
- Modify: `.claude/rules/ui-tests.md` (two hosted-test traps)
- Modify: `.claude/rules/control-api.md` (the refusal sentence, the accepting-page contract, the no-control-twin
  exemption), `.claude/rules/libghostty.md` (one line on the page path beside the paste seam), `ARCHITECTURE.md` if it
  describes the page input path

- [x] guide: `--accept-files` in the page options; under the page bridge, the `agterm:files` event and its fields,
      what is admitted (files, images; a web link or an image carrying its URL goes to the page as before), that paths
      name files where the page's commands run, one gesture at a time, that an older Mac is not handed an accepting
      page, and the Full Disk Access note from #903 for an agent that cannot read a screenshot path
- [x] command reference: the flag on `session overlay open` with its refusals, and `htmlOverlays[].acceptFiles`;
      the paths-only behavior holds once that read-back is true: an app predating the flag, still running across an
      upgrade, opens a plain page that passes an image paste to WebKit as every page does today
- [x] skill: a reference entry and a SKILL.md trigger (a page that takes dropped or pasted files)
- [x] rules: `control-api.md` states the accepting-page contract once, beside the refusal it qualifies, with the
      exemption; `libghostty.md` points to it from the paste seam
- [x] ➕ `ui-tests.md`: a fake drag handed to WebKit's own `performDragOperation` kills the host, and a hosted
      `_killWebContentProcess` never reaches the termination delegate
- [x] verify every Overview item and Decision is implemented, then run the gates once: `cd agtermCore && swift test`,
      `make test-app`, `make lint`; revert `agtermCore/Package.resolved`; check `lsappinfo` per CLAUDE.md
- [x] move this plan to `docs/plans/completed/`

## Post-Completion
*Items requiring manual intervention or external systems - no checkboxes, informational only*

**Manual verification**
- a Debug instance with isolated state: open a `--html --js --accept-files` review page; drop the screenshot
  thumbnail, a Finder file and a folder, and paste a ⌘⌃⇧4 screenshot; the page receives paths. A browser image drag
  reaches the page as a link, as before. A page without the flag still refuses files and passes images to WebKit.
- a page attached from another Mac and one served by an agterm-server host: a drop arrives as the origin's paths;
  an older viewing Mac is not handed the page, and an open aimed at it is refused with its reason.

**External**
- the completion comment on #1141 once the change ships.

Smells pre-check: skipped — non-Go project
