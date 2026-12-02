# PDF Link Viewer

## Overview
- A ⌘-clicked `.pdf` path reveals the file in Finder (`LinkPolicy.localPath` falls through to `.reveal`); every other common file kind opens over its session.
- No issue, plan or commit rejected PDF: #844 scoped clicked files to bitmaps, #917 added HTML, and PDF was never added.
- Side effect: an `open *.pdf …` keymap rule (#1051) never fires, since rules replace only built-in pages, so a user cannot bind a viewer either.
- Add a `.pdf` page kind: WebKit's built-in PDF view in the existing overlay web view, fed the file's checked bytes through the page scheme, locally, from another Mac and from agterm-server, with `session overlay open --pdf FILE` and tree read-back.

## Context (from discovery)
- Blueprint: #917 (`0011d6c5`) added `.document` across `LinkPolicy`, `HtmlSource`/`HtmlPageKind`/`ReplicaContent`, `PresentationPageSource` + `PresentationHub.pageDocumentKind`, `RemotePageResources.content`, `ControlServer+DocumentPage`, `HtmlOverlayRegistry`, tree projection, docs and skill.
- Byte delivery: #1074 (`bab9fa43`) moved image pages off data URIs to `ImagePageSource` + `HtmlPageSchemeHandler` (`agterm-page://<id>/image/<load>`), one-shot staging, because base64 data URIs failed at 48-55 MB and tripled WebContent memory.
- Remote serving: `PageServeStream.contentBody` (`agtermCore/Sources/agtermCore/PageServeStream.swift:423`) serves `text/plain` or a sniffed picture, switched on `RemotePageResources.ContentResource.picture: Bool`.
- Opener rules: `LinkPolicy.previewBytes` and `openerFile` admit only image, markdown, document and text dispositions.
- Control: `session overlay open` has `--html`, `--image`, `--markdown`, `--text` (`agtermCore/Sources/agtermctlKit/SessionCommands.swift:716`); `.document` has no flag.
- Downstream: `melonamin/agterm-linux` (checked at `b1445af`) builds `agtermCore` from its own merged tree (`path: "../agtermCore"`) and switches exhaustively over `LinkPolicy.Route` (`LinuxLinkOpening.swift:115`), `ReplicaContent` (`LinuxReplicaContent.swift:27`) and `HtmlSource` (`LinuxHtmlOverlayPage.swift:177`); the new cases break its build on its next merge, as `.document` did, and need its own Linux PDF handling.

## Development Approach
- **testing approach**: TDD - write the failing test for each slice, run it to see it fail, then implement.
- complete each task fully before moving to the next; every task ends with its new and updated tests passing.
- run only the tests a change touches while working (`swift test --filter`, `-only-testing:<Target>/<Class>/<test>`); full gates run once, in the last task.
- revert `agtermCore/Package.resolved` after any `xcodebuild` run before committing.
- update this plan when scope changes.

## Testing Strategy
- host-free logic in `agtermCore` (dispositions, caps, signature sniff, content mode, capability gate, projection, CLI parsing) gets Swift Testing table cases next to the existing `.document`/`.image` cases.
- app behavior (scheme serving, focus, Esc, refused loads) gets hosted tests in `agtermTests` on `HtmlPageTestCase`, like `ImagePageSourceTests` and `HtmlOverlayRegistryTests`.
- no new XCUITest; the PDF link-click check is a manual Debug-instance check inside Task 2.

## Progress Tracking
- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix
- document issues/blockers with ⚠️ prefix
- keep plan in sync with actual work done

## Solution Overview
- **Rendering**: WKWebView loads `agterm-page://<id>/pdf/<load>` answered with `application/pdf`; WebKit's PDF view renders it in the sandboxed WebContent process, so a malformed PDF crashes that process, not the app.
- **Containment**: no file grant, no bridge, `allowsContentJavaScript = false`, non-persistent data store, `DocumentRules` content blocking, and `HtmlNavigationPolicy` confirming user-activated `http(s)` links and cancelling `file:`, `javascript:`, subframes and other schemes.
- **Input checks**: a click, the control open and agterm-server's `checkedPage` run `BoundedFile.check` (regular file, under the cap) plus `BoundedFile.readPrefix(count: 5)` for `%PDF-` at offset 0, so no check reads the whole file; the page load reads it whole with `BoundedFile.read` off the main actor and checks the prefix again.
- **Network blocking**: the pdf load installs `DocumentRules` like a document page. [Unverified] WebKit's PDF view can issue requests for PDF actions (form submit, URI) outside the navigation policy; the rule list blocks any such load, and a refused compile fails the page as it does for documents.
- **Sizing**: the page opens at the session's page size, like markdown and document pages; no probe of page dimensions.
- **Rejected**: data URI / `ImagePage` (retired by #1074; `<img>` shows one page; pixel sizing does not apply), PDFKit (parses untrusted input inside the unsandboxed app, and needs a second overlay view host), opener-rule-only (Finder stays the default).

## Technical Details
- `PdfPage` (agtermCore, new): `extensions: Set<String> = ["pdf"]`, `maxBytes = 64 << 20` (the image cap), `isPdf(_ data: Data) -> Bool` checking the `%PDF-` prefix.
- `LinkPolicy.LinkDisposition.pdf(URL)` and `Route.pdf(URL, session: UUID, sizePercent: Int?)`; `localPath` maps `PdfPage.extensions` before the text check; `Route.localFile` returns its URL; `previewBytes` returns `PdfPage.maxBytes`.
- `HtmlSource.pdf(path:)`, `HtmlPageKind.pdf`, `ReplicaContent.pdf`, `PresentationPageSource.pdf(path:)` (`usesChannel` true), `PresentationHub.pagePdfKind = "page.pdf"`.
- `RemotePageResources.ContentResource.picture: Bool` becomes `check: ContentCheck` with cases `text`, `picture`, `pdf`; `PageServeStream.contentBody` serves `application/pdf` only when `PdfPage.isPdf` accepts the bytes, else refuses with `not a pdf file`.
- Staging: the PDF bytes are served through the page scheme. One-shot like `ImagePageSource` when WebKit's PDF view requests the address once per load; held until the page closes, reloads or fails when it requests it again. A hosted test pins whichever WebKit does, and `ImagePageSource` is generalized (path segment as a parameter) rather than copied.
- Navigation (`HtmlNavigationPolicy.decide`): `.pdf` and `.replica(_, .pdf)` allow a main-frame load of the page's own `agterm-page://<id>/pdf/…` address only when it is not user-activated (the app's own load or reload; the policy cannot see the load number, and a relative link in the PDF resolves under `/pdf/`); a user-activated `http(s)` link is `.openExternal`; everything else cancels.
- Bridge: `.pdf` joins the no-bridge list in `PageServeStream.answer` (`PageServeStream.swift:374`), a `contains` the compiler does not check.
- Capability: `page.pdf` joins `PresentationHub.supportedKinds`, so `RemotePresentationClient` (line 422) advertises it.
- `HtmlPageKind.isViewer` includes `.pdf`, so an unhandled Esc closes it like an image page.
- Registry (`agterm/Views/HtmlOverlayRegistry.swift`): the staged-bytes source is created for `.pdf` and `.replica(_, .pdf)` as well as images (line 241), so the scheme-handler branch (line 265) serves it instead of the generic `replica.fetch` handler; the web view keeps drawing its own background (line 283), since WebKit's PDF view paints its own canvas; `pageURL` returns the file path for a local or replica pdf page ahead of the `replicaScheme` branch (line 772), or the strip and `page` would read `/pdf/1`; `.pdf` counts as `textLoaded`, so reload calls `loadOriginal` and re-reads the file instead of `webView.reload()`; the pdf load installs `DocumentRules` before loading and records its navigation in `builtNavigations`, as `show(_:load:)` does, so a late finish cannot overwrite a failed reload.
- `navigate browser` on a pdf page is refused (`OverlayHtmlError.pdfInOverlay`) for the document page's reason: the browser's PDF viewer can run the file's scripts. `navigate finder` answers `finderRequiresFile`, as for every non-`--html` page; ⌘⌥-click still reveals the file.
- Focus: if WebKit's PDF view makes a descendant of the web view first responder, the ⌘. repeat check (`agterm/Views/HtmlOverlayWebView.swift:167`) and the Esc check (`HtmlOverlayRegistry.swift:317`) accept a descendant, as `holdsFocus` (line 55) already does.
- Control: `session overlay open --pdf FILE` (wire `pdf`), `HtmlSource.pdfPath`, refused synchronously in `ControlServer+SessionActions.swift` like `--text` before opening; exclusive with the other page flags in `ControlErrors.oneSource`, in `validateNoDescriptorPath` (`SessionCommands.swift:716`) and in `acceptFilesRefusal` (`ControlDispatcher+Overlay.swift:181`). Read back as `htmlOverlays[].pdf: String?` on `ControlHtmlOverlayNode`, the source-path field family (`file`, `image`, `document`…), defaulted in its init for agterm-linux.

## What Goes Where
- **Implementation Steps**: code, tests and docs in this repo.
- **Post-Completion**: downstream fork notice and the release note.

## Implementation Steps

### Task 1: PDF page kind in agtermCore

**Files:**
- Create: `agtermCore/Sources/agtermCore/PdfPage.swift`
- Create: `agtermCore/Tests/agtermCoreTests/PdfPageTests.swift`
- Modify: `agtermCore/Sources/agtermCore/LinkPolicy.swift`, `HtmlOverlay.swift`, `PresentationFrames.swift`, `PresentationHub.swift`, `RemotePageResources.swift`, `PageServeStream.swift`, `AppStore+RemotePage.swift`, `AppStore+ReplicaPage.swift`, `AppStore+HtmlOverlay.swift`, `ControlProjection.swift`, `ControlErrors.swift`
- Modify tests: `LinkPolicyTests.swift`, `HtmlOverlayTests.swift`, `PresentationFramesTests.swift`, `RemotePageResourcesTests.swift`, `AppStoreRemotePageTests.swift`, `AppStoreReplicaPageTests.swift`, `AppStoreTreeProjectionTests.swift`

- [x] write failing tests: `.pdf` paths (bare, `file://`, `~`, upper-case extension) classify as `.pdf`, and `LinkPolicyTests.otherBarePathsReveal` keeps its other cases; `previewBytes("x.pdf")` is `PdfPage.maxBytes`; `openerFile` returns the file for a `.pdf` route
- [x] write failing tests: `HtmlNavigationPolicy` allows a pdf page's own non-user-activated `/pdf/` main-frame load only, cancels a user-activated `agterm-page://<id>/pdf/other`, sends a user-activated `https` link to `.openExternal`, and cancels `file:`, `javascript:`, a subframe and another page's host; `HtmlPageKind.pdf.isViewer` is true
- [x] write failing tests: `PdfPage.isPdf` accepts `%PDF-1.7…`, refuses empty, short, BOM-prefixed and `%PDF` not at offset 0; `RemotePageResources.content` gives a pdf page only its own file with the `pdf` check
- [x] write failing tests: `PresentationPageSource.pdf` round-trips and goes only to a presenter listing `page.pdf`; a replica of a pdf page keeps `ReplicaContent.pdf`; the tree projects `htmlOverlays[].pdf` with the file and omits it for other pages
- [x] implement `PdfPage`, the new enum cases, the navigation arm, `ContentCheck` with `contentBody`'s pdf branch, the no-bridge list, `page.pdf` in `supportedKinds` with its gate, `ControlHtmlOverlayNode.pdf` (godoc at `ControlProjection.swift:531` names it) and `OverlayHtmlError.pdfInOverlay` until the tests pass
- [x] ➕ `PdfPage.check` (one descriptor for size and signature via a `maxBytes` on `BoundedFile.readPrefix`) with tests, and the `.pdf` arms of AgtermServerKit's `checkedPage` and click switches, which the build needs now; their behavior tests stay in Task 3
- [x] `cd agtermCore && swift test --filter` the touched suites - must pass before Task 2

### Task 2: Local clicked-PDF page in the app

**Files:**
- Create: `agterm/Control/ControlServer+PdfPage.swift`, `agterm/Views/PdfProbe.swift`
- Modify: `agterm/Views/ImagePageSource.swift` (generalize), `agterm/Views/HtmlOverlayRegistry.swift`, `agterm/Views/HtmlOverlayWebView.swift`, `agterm/Views/HtmlOverlayView.swift` (switches at lines 58 and 160), `agterm/Ghostty/LinkOpener.swift`, `agterm/Control/ControlServer+ForwardedClick.swift`, `agterm/Control/ControlServer+RemoteCompanions.swift` (switch on `options.page`), `agterm/agtermApp.swift` (LinkOpener wiring)
- Modify tests: `agtermTests/ImagePageSourceTests.swift`, `HtmlOverlayRegistryTests.swift`, `ControlServerLinkOverlayTests.swift`, `GhosttySurfaceViewInputTests.swift`
- Create: `agtermTests/PdfProbeTests.swift`

- [x] PDF fixtures are generated in the tests (a minimal one- and two-page PDF written to the test's temp directory), never committed
- [x] write failing hosted tests: a `.pdf` page finishes loading from `agterm-page://<id>/pdf/<load>` with `application/pdf`; a non-PDF file named `.pdf`, an oversize file and a FIFO fail the page and the click reveals the file; the page has no bridge, no file grant and JavaScript off
- [x] write a hosted test that records how many times WebKit requests the staged address for one load, and pick one-shot or hold-until-close staging from it (record the result here): WebKit requested `/pdf/1` exactly once per load, so one-shot staging stays
- [x] write failing hosted tests: Esc closes a loaded PDF page and returns focus to the terminal; the page keeps focus while it is the visible layer
- [x] write failing hosted tests: the strip identity and `page` name the file, not `/pdf/1`; reload re-reads the file (an edited file shows its new bytes, a removed one fails the page); a failed reload stays failed when the earlier load finishes late; `navigate browser` is refused `pdfInOverlay` and `navigate finder` answers `finderRequiresFile`
- [x] implement `PdfProbe` (off-main `BoundedFile.read` + `PdfPage.isPdf`), `openPdfLink` on the `openDocumentLink` pattern, the registry load case with `DocumentRules` and `builtNavigations`, `pageURL` and `textLoaded`, generalized staging, `LinkOpener` routing, the new switch arms, and the focus fix if the Esc test shows a descendant responder
- [x] in an isolated Debug instance (short `/tmp` `AGTERM_STATE_DIR`, `windows` marker), ⌘-click a multi-page PDF with an `https` link, a `file:` link, a relative link and an OpenAction `app.launchURL`: pages scroll and zoom, the `https` link asks before opening, the `file:` and relative links and the OpenAction do nothing, and the PDF view's context menu offers no hand-off to another app (record what it offers here); stop the instance by PID; if anything bypasses the policy, stop and ask: Eugene ran it and reported everything as expected, with no hand-off reported in the context menu (items not listed)
- [x] run the touched `-only-testing` classes - must pass before Task 3
- [x] ➕ `PdfPage.read` in `agtermCore` replaces the planned `PdfProbe`: one descriptor, the cap and the signature, shared by the click check and the load
- [x] ➕ the margin of WebKit's PDF view follows the view's `NSAppearance`, never page CSS or `underPageBackgroundColor` (measured), so a pdf page sets it from the terminal theme's polarity at build and on `applyTheme`; the pages stay white
- [x] ➕ split the files this task took past `file_length`: the staged image and pdf loads to `HtmlOverlayRegistry+StagedPages.swift`, their hosted tests to `HtmlOverlayRegistryStagedPagesTests.swift`, the `LinkOpener` page wiring to `ControlServer.installLinkOpeners()`

### Task 3: Remote PDF pages (attached Mac and agterm-server)

**Files:**
- Modify: `agterm/Control/ControlServer+ForwardedClick.swift`, `agterm/Views/HtmlOverlayRegistry.swift` (replica pdf load)
- Modify: `agtermCore/Sources/AgtermServerKit/ServerStreams.swift`, `agtermCore/Sources/AgtermServerKit/ServerActions+Overlay.swift`
- Modify tests: `agtermTests/ControlServerForwardedClickTests.swift`, `ControlServerPageServeTests.swift`, `HtmlOverlayRegistryTests.swift`, `agtermCore/Tests/AgtermServerTests/ServerStreamsTests.swift`, `ServerActionsOverlayTests.swift`

- [x] write failing tests: a forwarded `.pdf` click from a presenter listing `page.pdf` opens a pdf page whose bytes come over the page channel; a presenter without `page.pdf` gets a refusal, not a dropped stream; a forwarded click on a missing `.pdf` is refused `notFound`; the viewer re-checks `%PDF-` before staging and fails the page otherwise; a replica pdf page's strip and `page` name the origin file
- [x] write failing tests in `ControlServerPageServeTests`: `contentBody` serves a pdf page's file as `application/pdf`, refuses non-PDF bytes and an oversize file, and a bridge request on a pdf page's channel is refused `this page has no bridge`
- [x] write failing tests: agterm-server's `receiveLinkClick` and `checkedPage` accept a `.pdf` file under the cap with the signature, refuse a missing one `notFound` and refuse the rest, same as the Mac origin
- [x] write failing tests: an `open *.pdf` rule runs on a copied remote PDF, and a remote PDF over the cap follows the built-in page rules
- [x] implement the origin, viewer and agterm-server paths until the tests pass, including `.pdf` in the `present` guards at `ControlServer+ForwardedClick.swift:31` and `ServerStreams.swift:332` (both `default: break`, so the compiler does not force them)
- [x] run the touched test classes and `swift test --filter` for AgtermServerKit - must pass before Task 4
- ➕ the origin and viewer arms landed with Task 2 (the forwarded-click `.pdf` arm and the replica load), so these tests pinned existing code rather than failing first
- ➕ agterm-server held a forwarded click the clicking viewer could not show (pdf, document) in an unowned slot that never expired, refusing every later click in the session; `openRemotePage` now refuses a forwarded click there `notOpened` as a Mac origin does, while a CLI open still waits for a viewer (approved by Eugene)

### Task 4: Control API, docs and gates

**Files:**
- Modify: `agtermCore/Sources/agtermCore/ControlProtocol.swift`, `ControlDispatcher+Overlay.swift`, `ControlErrors.swift`, `HtmlOverlay.swift` (`pdfPath`), `agtermCore/Sources/agtermctlKit/SessionCommands.swift`, `agterm/Control/ControlServer+SessionActions.swift`, `agtermCore/Sources/AgtermServerKit/ServerActions+Overlay.swift`
- Modify tests: `agtermCore/Tests/agtermctlKitTests/OverlayCommandsTests.swift`, `agtermCore/Tests/agtermCoreTests/ControlDispatcherOverlayTests.swift`, `agtermCore/Tests/AgtermServerTests/ServerActionsOverlayTests.swift`, `agtermTests/ControlServerLinkOverlayTests.swift`
- Modify docs: `site/docs.html`, `site/commands.html`, `plugins/agterm/skills/agterm/SKILL.md`, `plugins/agterm/skills/agterm/reference.md`, `.claude/rules/control-api.md`

- [x] write failing tests: `session overlay open --pdf FILE` parses, is exclusive with the other page flags (`oneSource`, `validateNoDescriptorPath`), refuses `--accept-files` and the other flags `--image` refuses, and opens a pdf page read back as `htmlOverlays[].pdf`; a non-PDF or oversize file is refused before opening; agterm-server's `openPage` does the same
- [x] implement protocol, dispatcher, `agtermctl` flag and app open path until the tests pass
- [x] docs, `site/docs.html`: clicked PDFs in the click-viewer section and in the `open` rule paragraph's list of kinds
- [x] docs, `site/commands.html`: `--pdf` on `session overlay open`; `pdf?` in the `htmlOverlays` field list and its "one of file, url, …" sentence (line 517); PDF in the remote content-page paragraph (line 4695)
- [x] docs, skill: `SKILL.md` description trigger and `reference.md` entry for clicked PDFs and `--pdf`
- [x] docs, `.claude/rules/control-api.md`: a PDF page bullet beside the document page bullet (line 1022) covering scheme staging, navigation, no bridge, `DocumentRules`, refused browser hand-off and Esc; `page.pdf` and the pdf content check in the remote content-page paragraph (line 2521)
- [x] ➕ page rows refuse `.page(.pdf)` in `pageRowOptions` (agy review); `overlayContent`'s file arms moved to `fileContent` and the CLI file-page refusals to `validateFilePage()` to stay inside lint limits
- [x] ➕ security review (codex and Fable): `allowsLinkPreview` off except `--html`/`--url`, and a pdf page cancels `about:` links. Eugene declined gating WebKit's "Open with" hand-off (a deliberate pick, like a Finder double-click) and limiting replica page flags (not a PDF concern)
- [x] gates once: `cd agtermCore && swift test`, `make test-app`, `make lint`; revert `agtermCore/Package.resolved`; `lsappinfo list | grep -A4 agterm.debug` after the hosted run
- [x] verify every Overview item is covered by a passing test or the Task 2 Debug check; move this plan to `docs/plans/completed/`

## Post-Completion
- Cross-host check: ⌘-click a PDF in a session attached from another Mac and in an agterm-server session, and run an `open *.pdf` rule on each; needs a second Mac and a server host.
- `melonamin/agterm-linux`: its next merge of master needs the new `pdf` cases in the three switches named in Context, and its own WebKitGTK PDF page or a refusal. Its presenter advertises every `supportedKinds` entry, so it advertises `page.pdf` from that merge; it must either show the page or drop `page.pdf` from its hello. Its Linux code does not read `ContentResource.picture`, so replacing that field breaks nothing there.
- Release note in `CHANGELOG.md` at release time.

Smells pre-check: skipped — non-Go project
