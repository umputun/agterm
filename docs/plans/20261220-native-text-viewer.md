# Native text viewer on the Mac

## Overview
- Text pages on the Mac (source and plain text, diff and patch, followed logs, JSONL) render in a native AppKit view
  instead of the WebKit page that runs `text.js`. Speed is the goal: the spike (local branch
  `spike-native-text-viewer`, commit 6abfe207, `docs/spikes/native-text-viewer.md` there) laid out pages 11x to 37x
  sooner and applied a log update in 25 to 28 ms against 320 to 659 ms, with no WebContent process.
- Every behavior of today's text page stays: syntax colors from the terminal theme, gutter, `:N` target band, Wrap,
  Expand for JSONL, diff bands with the change stepper and file menu, Find, log follow and pause, zoom, theme
  rebuilds, copy, the control commands and their `htmlOverlays[].text` read-back.
- One behavior changes, by Eugene's pick: a followed log keeps the color an SGR code opened after that code's line
  leaves the kept tail, as a terminal does. A reload, reopen or handoff reparses the tail and shows those lines plain.
- Markdown pages on the Mac render natively too, in the same text view (Tasks 4 and 5): Foundation's markdown parser,
  already used by HUD boards, walked into attributed text, with SwiftHighlight for fenced code and frontmatter.
- The iPhone and older presenting Macs keep their WebKit renderers, bundled `text.js` and `render.js`.

## Context (from discovery)
- Page side today: `agterm/Views/TextPageBridge.swift` (document build, reports, steps), `LogFollower.swift`
  (follow ticks, `agtermTextUpdate`), `TextPageActions.swift` (control actions before and after mount),
  `HtmlPageWebView.swift` (text readers at 505-534, `textPage` wiring, load state), `HtmlOverlayRegistry.swift`
  (pages, `pageZoom`), `HtmlOverlayView.swift` (overlay chrome), `HtmlPageWebView+Insert.swift` (insert --page),
  `agterm/Resources/markdown/text.js` and `text.css` (the renderer being replaced on the Mac).
- Model and wire, unchanged until the review picks under Task 5: `agtermCore` `HtmlOverlay+Text.swift`, `AppStore+RemoteTextPage.swift`,
  `AppStore+ReplicaPage.swift`, `ControlProjection+Text.swift`, `TextPage.swift` (`diffSections`, `diffLanguages`,
  `hunkCounts`, `grammar(forFile:)`), `JSONLines.format`, `TextProbe`, `LogTail`.
- Remote: a presenting Mac builds a `.replica(path, .text(line))` page eagerly
  (`ControlServer+RemotePage.swift:30-74`) and reads through `HtmlReplicaLink`; older presenters gate on
  `page.content`/`page.text`/`page.files`/`page.expand` and keep their own renderer.
- Phone: `ios/project.yml` compiles `HtmlPageWebView.swift`, `TextPageBridge.swift`, `TextPageActions.swift`,
  `LogFollower.swift` and `HtmlPageSink.swift` from the Mac tree and shares `Resources/markdown`, so their web paths,
  `text.js`, `text.css` and highlight.js stay, and every change to those files builds on iOS.
- Reused control: `agterm/Views/TerminalSearchBar.swift`, which `text.js`'s Find copies today.
- Library: SwiftHighlight 1.0.0 (native grammars, `Theme`/`Style` per scope), measured in the spike.

## Development Approach
- **testing approach**: Regular (code first, then tests).
- The project's Tests section in `CLAUDE.md` overrides the template: a test is added only for a failure a user
  would suffer that nothing else shows, in `agtermCore` unless it needs a real view. Each task names its tests.
- Complete each task before the next; the gate (`make test`, `make test-app`, `make lint`, and `make test-ios`
  because `agtermCore` changes) runs once at the end.

## Solution Overview
- `agtermCore` gets the renderer-free parts: style runs built on the existing `TerminalText` escape scanner, an
  incremental line index, incremental search, diff row indexing and the log overlap check. They are pure,
  Linux-safe and tested there.
- The app gets `NativeTextPage`, an NSScrollView with a read-only TextKit 1 NSTextView, a ruler gutter, band and
  match drawing in `drawBackground`, and a native bar. The overlay chrome around it is unchanged.
- The registry stores pages behind one `@MainActor` protocol, `OverlayPage`, which `HtmlOverlayPage` and
  `NativeTextPage` both adopt: id, view, apply, onScreen, theme, zoom, focusSearch, close, navigate, reload,
  holdsFocus, deferFocusToAsk and drops. Callers that serve both kinds use the common lookup; callers that only make
  sense for a web page (page read, insert until Task 3, the sidebar panel, web page tests) keep a typed web-page
  lookup, and the native page carries no web-only method.
- The registry builds a native page for `.text` and `.replica(_, .text)`, the eager presenter path included, so a
  text page never allocates WebKit on this Mac.
- The page writes the same model state `HtmlOverlayPage` and `TextPageBridge` write today, so control commands,
  read-back, events and replicas see no difference.
- A followed log applies an update in place (drop the front, append the new text) after checking
  that the kept bytes still match the file; anything else takes the full rebuild.
- Tasks 2 to 4 land together: between them the Mac's text pages are incomplete, so the branch ships as one PR.

## Technical Details
- Style runs: foreground, background and bold, as today's page draws; italic and underline stay unstyled. Private
  CSI (`ESC[>4;1m`) and OSC sequences, OSC 8 included, are dropped; no run carries a link. Lines break on LF, CRLF
  and a lone CR, as `LogFollower.shift`, `diffSections` and `text.js` count them.
- Theme: a SwiftHighlight `Theme` built from the terminal palette with the scope-to-slot mapping `page.css:46-54`
  gives highlight.js classes; SGR colors from the terminal's 16 colors plus the 256 and truecolor ranges. A theme or
  zoom rebuild recolors the kept style runs, so a log's retained color survives it.
- Grammars: SwiftHighlight ships fewer grammars than highlight.js; a language it lacks shows plain, and the docs
  list what is colored.
- Highlighting stays capped at `maxHighlightBytes`, applied after a JSONL expansion; a diff under the cap colors
  each hunk side in its file's language with the marker column at zero width, as today.
- Line index: starts of every line plus an end sentinel, updated in place on a log edit; binary search maps a
  character to its line for the gutter, the target band and the files report. Log pages have no gutter, as today.
- Search, case-insensitive as today: matches kept sorted; a log edit drops matches in the cut and rescans from the
  start of the old last line, so a hit split across the append is found; a multiline query rescans the whole text;
  the current match stays on its occurrence as lines slide and is drawn apart from the rest. Reports
  `{query, matches, current}` under the model's revision.
- Bar, flat like the titlebar: `Wrap`, `Expand` and `Follow` (`Paused` when it is) as an icon and a word, the icon
  filled when on; the change stepper with `N of M changes`, the file pop-up with a filter field and numbered list; the `first line clipped`, `waiting for file` and `unreadable data` notes for logs, and `TerminalSearchBar`.
- Keys, as `text.js:1159-1190` handles them: `/` and ⌘F focus Find; `n`/`N` and Return/Shift-Return step matches;
  `]`/`[` step changes; `f` files; `w` wrap; `e` expand; and on a log `F` follow, `G`/End bottom and follow, `g`/Home
  top and pause. Esc or ⌘. closes an open file menu, keeping the query; otherwise it clears the query and leaves Find in
  one press, or closes the page when neither is active (`text.js:536-550,1001-1015,1159-1167`).
- Diff navigation, as `text.js:817-944`: a step starts from the current change while it is in view, else from the
  view's top; a file pick makes its first change current and keeps it as the origin; the files report follows
  scroll; a rebuild keeps the entered change and pinned file only while the view has not moved.
- Log scroll: only a scroll the user started (a live scroll by wheel, trackpad or scroll bar, a key, or a selection
  drag) changes following; scrolling up pauses, back to the bottom resumes, and the paused offset survives a rebuild. Pausing stops
  reads, as today.
- Focus: the page body takes focus on open so the keys work; Find takes it only when asked. The body is a marked
  NSTextView subclass: the keymap, zoom and undo-close checks treat it as a page (chords fire, the page's
  `close_session`/`toggle_overlay` chords are taken) and its Find and filter fields as text fields; its
  `cancelOperation` closes as `HtmlOverlayWebView.cancelOperation` does.
- The text view is inert: no link detection, no data detectors, no loading, no bridge, no drag types, so a drop
  under a hidden page falls through to the view beneath (#677).
- Zoom: the registry's zoom value scales the native font, one value for every page, as `pageZoom` does.

## What Goes Where
- **Implementation Steps**: code, tests and docs in this repo.
- **Post-Completion**: Eugene's hands-on check and the iPhone follow-up.

## Implementation Steps

### Task 1: Renderer-free text model in agtermCore

**Files:**
- Create: `agtermCore/Sources/agtermCore/TextStyleRuns.swift`, `agtermCore/Sources/agtermCore/TextLineIndex.swift`, `agtermCore/Sources/agtermCore/TextMatches.swift`
- Modify: `agtermCore/Sources/agtermCore/TerminalText.swift`, `agtermCore/Sources/agtermCore/TextPage.swift`, `agtermCore/Sources/agtermCore/JSONLines.swift`, `agtermCore/Sources/agtermCore/LogTail.swift`
- Create: `agtermCore/Tests/agtermCoreTests/TextStyleRunsTests.swift`, `agtermCore/Tests/agtermCoreTests/TextLineIndexTests.swift`, `agtermCore/Tests/agtermCoreTests/TextMatchesTests.swift`, `agtermCore/Tests/agtermCoreTests/LogTailTests.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/TextPageTests.swift`

- [x] style runs on the `TerminalText.strippingEscapes` scanner, so its plain output and the runs' text are the
  same string; a start style in, the open style out; an incomplete trailing escape is reported
- [x] `TextLineIndex`: line starts with the CR rule, a front cut plus an append updated in place
- [x] incremental search (`TextMatches`) over a front cut plus an append, case-insensitive
- [x] diff rows: hunk regex only on `@@ ` rows, change blocks and per-side language spans from `diffLanguages`;
  files from `diffSections`, renames and binary-only files included
- [x] log overlap check (`LogTail.edit`): given the previous and new snapshot bytes and offsets, say whether the kept text can be
  reused, or the full path is needed
- [x] `JSONLines` exposes the laid-out text and record starts publicly, within the page's `maxBytes`
- [x] tests: the line index and search equal a full rebuild across a cut inside a line, a lone-CR file and a match
  split across the append; a patch cut mid-hunk indexes without an empty range (the spike's crash); an equal-size
  rewrite and a regrown copytruncate fail the overlap check
- [x] run `swift test --filter 'TextStyleRunsTests|TextLineIndexTests|TextMatchesTests|LogTailTests|TextPageTests'` in `agtermCore`

### Task 2: The page seam and the native view

**Files:**
- Modify: `project.yml` (SwiftHighlight 1.0.0, exact version)
- Create: `agterm/Views/OverlayPage.swift`, `agterm/Views/NativeTextPage.swift`, `agterm/Views/NativeTextView.swift`, `agterm/Views/NativeTextTheme.swift`
- Create: `agterm/Views/TextPageReads.swift` (the readers from `HtmlPageWebView.swift:505-534`), listed in `ios/project.yml`
- Modify: `agterm/Views/HtmlOverlayRegistry.swift`, `agterm/Views/HtmlOverlayView.swift`, `agterm/Views/HtmlPageWebView.swift`, `ios/project.yml`
- Modify: `agterm/AppActions+PageSearch.swift`, `agterm/AppActions.swift` (`htmlPageOwnsKeys`), `agterm/Views/UndoCloseShortcut.swift`
- Modify: `agterm/Control/ControlServer+TextPage.swift`
- Modify: `agterm/Views/TextPageActions.swift`, `agterm/Views/TextPageBridge.swift`, `ios/App/Pages/PanePages.swift` (call site at 349-350)
- Modify: `agtermTests/TextPageRenderingTests.swift`, `agtermTests/HtmlOverlayRegistryTests.swift`

- [x] `OverlayPage` protocol and a common lookup; the registry, `HtmlWebViewHost`, `wire(to:)`, `focusCover`, zoom,
  reload, navigate, copy link, ⌘F and `ControlServer+TextPage` go through it; `HtmlOverlayPage` adopts it with no
  behavior change; `ControlServer+PageRead`, `ControlServer+Insert`, the sidebar panel and the web page tests
  (`HtmlPageTestCase`, `MarkdownPageRenderingTests`, `ControlServerRemotePageTests`,
  `ControlServerSessionActionsTests`) keep a typed web-page lookup, so the app and test bundle build after this task
- [x] the shared text-action protocol is declared in `TextPageActions.swift` here, and `TextPageBridge` adopts it
  here, since `ControlServer+TextPage` and `ios/App/Pages/PanePages.swift:349-350` switch to it in this task
- [x] `NativeTextView`: read-only, inert TextKit 1 NSTextView with non-contiguous layout, the ruler gutter, band,
  target and match drawing; wrap sizes the container to the visible width so no character clips at the right edge
- [x] `NativeTextPage` for `.text` and `.replica(_, .text)`: local reads through `TextProbe`/`BoundedFile`, replicas
  through `HtmlReplicaLink`, the document built off the main actor; a load overtaken by a reload or close dropped
- [x] the page writes `setHtmlPage` (path, history flags) and `setHtmlLoadState` (loading, loaded, failed and its
  error); handles `reloadRevision`; refuses browser and Finder hand-off as `HtmlOverlayPage.navigate` does for text
- [x] the terminal-palette theme; theme and zoom changes rebuild from the kept source and style runs and keep the
  view's position
- [x] the marked text view, its `cancelOperation`, and the `htmlPageOwnsKeys` and undo-close checks treating it as a
  page
- [x] `TextPageRenderingTests`' hostile-content cases build `HtmlOverlayPage` directly (the phone's renderer) with
  the fixed sleep removed; `testAnOffScreenPageLeavesTheDropToTheViewBeneathIt` runs on a native page too
- [x] run those two test classes with `-only-testing`

### Task 3: Native bar, input and the model writes

**Files:**
- Create: `agterm/Views/NativeTextBar.swift`
- Modify: `agterm/Views/NativeTextPage.swift`, `agterm/Views/TextPageActions.swift` (the shared page protocol lives here), `agterm/Views/TextPageBridge.swift`, `agterm/Views/TerminalSearchBar.swift`
- Modify: `agterm/Commands/CustomCommandRunner.swift`, `agterm/Control/ControlServer+Insert.swift`
- Modify: `agtermTests/ControlServerTextPageTests.swift`, `agtermTests/CustomCommandRunnerTests.swift`

- [x] the bar per the approved mockup; the keys, Esc layering and diff navigation in Technical Details
- [x] `TerminalSearchBar` gains a focus request and optional autofocus; the terminal's own bar keeps its behavior.
  No caret restore mechanism: a rebuild leaves the field's caret alone, checked in the Debug instance
- [x] `CustomCommandRunner` (`handleKeyDown`'s `NSText` pass-through, `pageHoldsFocus`) treats the marked body as a
  page and its Find and filter fields as text fields; a page under an ask, or hidden, resigns focus as a web page does
- [x] model writes as today: `setTextSearch` for typed and cleared queries and `setTextSearchReport` for counts; the
  echo of the field's own typing never overwrites newer typing, while a query set by a control command replaces the
  field (`text.js:607-624`, `TextPageBridge.swift:260-270`); `setTextChangesReport` and
  `setTextFilesReport`, cleared on a fresh read and published before a command's reply; `setTextWrap`,
  `setTextExpand`; settings written before mount apply on load
- [x] the native page adopts the Task 2 protocol for step, stepChange and goFile; refused while
  not loaded; a search step pauses following only when it lands on a hit
- [x] the file index builds off the main actor after first paint; the file button shows it is indexing, and a
  `files --go` before it is ready waits for it rather than answering "no file"
- [x] Wrap keeps the displayed line under the bar, or the bottom while following; Expand lays records out from
  `JSONLines` and keeps the source record under the bar, the gutter numbering source lines
- [x] `ControlServer+Insert.swift:31-78` finds a native page and writes into its focused Find or filter field only
  when that field belongs to the page, keeping today's checks (key window, topmost, single line, marked text,
  selection replacement, UTF-16 limit) and refusals; never falls through to the terminal
- [x] show Eugene the rendered bar in a Debug instance before writing its tests
- [x] tests: `CustomCommandRunnerTests` fires a chord and ⌘W with the native body as first responder;
  `NativeTextPageTests` checks Esc closing the file list, then the search, then the page, wrap keeping the top line,
  and the model holding a search, change step and file jump before each reply, a step before load refused

### Task 4: Native markdown page

**Files:**
- Create: `agterm/Views/NativeMarkdown.swift` (parsed markdown to attributed text)
- Modify: `agterm/Views/NativeTextPage.swift`, `agterm/Views/NativeTextView.swift`, `agterm/Views/NativeTextBar.swift`,
  `agterm/Views/HtmlOverlayRegistry.swift` (a `--markdown` page and a clicked `.md` make the native page on the Mac),
  `agterm/Views/MarkdownProbe.swift`, `agterm/Views/MarkdownPageSource.swift` (checked bytes split from the HTML
  build, which stays for the phone), `agterm/AppActions+PageSearch.swift` (⌘F reaches a markdown page's Find)
- Modify: `agtermTests/MarkdownPageRenderingTests.swift`, `agtermTests/HtmlOverlayRegistryTests.swift` (retargeted to
  the native page; the symlink-on-reload and replica picture checks kept)

- [x] parse with `AttributedString(markdown:)` (`.full`, partial on failure), as `HudMarkdown` does, and build fresh
  styled runs from its `PresentationIntent`: headings, paragraphs, emphasis, strikethrough, inline code, ordered,
  bullet and nested lists, block quotes, thematic breaks, tables (`NSTextTable`, column alignment) and fenced code
  colored by SwiftHighlight for known languages on a code background. Never import HTML, never copy the source's
  `.link`/`.imageURL` attributes into the shown text
- [x] task-list boxes: `[ ]`, `[x]` or `[X]` plus whitespace at the start of an item's first plain text only (never in
  code or a link), drawn as disabled boxes (`render.js:77-89`)
- [x] inline and block HTML show as literal text, tags included; a file mixing HTML and markdown drops no content
- [x] frontmatter: the exact leading YAML block is split off before parsing and before collecting pictures (CRLF and
  trailing spaces on the closing `---` honored, an unclosed opener stays markdown) and shows first as a colored YAML
  code block (`render.js:36-44`)
- [x] pictures through `MarkdownProbe`'s checked bytes, before any base64: attachments scaled to the page width, one
  decoded image shared per file, the 256 distinct probes, 256 shown occurrences, 32 MiB and total pixel caps kept;
  any other picture, or one past a cap, shows its alt text, or its source when the alt is empty
- [x] the page always wraps, has no gutter, and ignores `w` and model wrap and expand; wide code and tables stay
  readable; it wears the terminal theme, zooms, rebuilds on a theme change and copies text
- [x] Find is new on a markdown page: ⌘F and `/` open it, it searches the rendered text, `n`/`N` and the Esc layering
  work as on a text page; local at first, on the model since the review pick under Task 5
- [x] tests (only nameable failures): HTML in a markdown file reaches the page as text; a picture outside the file's
  folder is not read
- ⚠️ a markdown page with a link grant (every clicked `.md` outside `/` and home) and a replica stay on WebKit until
  Task 5: a native read would skip `MarkdownPageSource.linkSource`'s checks on linked documents

### Task 5: Markdown links, Back/Forward and the remote path

**Files:**
- Modify: `agterm/Views/NativeTextPage.swift`, `agterm/Views/NativeTextView.swift`,
  `agterm/Views/MarkdownPageSource.swift`, `agterm/Views/HtmlOverlayView.swift`, `agterm/Views/HtmlOverlayRegistry.swift`

- [x] every link click goes through the page and is consumed, refusals included: links carry internal destinations, and
  the text view's default open, preview, context menu and attachment double-click are disabled
- [x] a deliberate click on an http(s) link asks before handing it to the browser, through `HtmlBrowser.confirm`
  reworked to take a window rather than a `WKWebView` on the Mac side only (the phone's `PhoneWeb.swift:55` and
  `HtmlPageTestCase.swift:14` callers keep theirs), Cancel the default, cancelled when the page hides or closes; no
  bare-URL linkification and no other scheme
- [x] a `#fragment` scrolls to the heading by `render.js`'s slug rule, duplicate and Unicode headings included
- [x] on a link page a relative `.md`/`.markdown` link (no leading slash, no backslash anywhere, no scheme) opens in the
  same page, then scrolls to its `#fragment` if it has one, after `MarkdownPage.linkedDocument` checks it, on every read including the first, a reload, history moves and a
  symlink retargeted; pictures stay under the shown document's folder; a page with no grant (a file directly in `/` or
  home, or no `--navigation`) shows only its local neighbor links as text, keeping http(s) links and fragments, as
  `render.js:54-59` does
- [x] Back, Forward and reload reuse `HtmlOverlayView.swift:45-55`'s controls: history entries keep path, fragment and
  scroll, the original and current reload stay distinct, `setHtmlPage` and both history flags are updated; a failed
  link or reload after the first load keeps the old document, history and loaded state; page sessions and companions
  included
- [x] a markdown page another Mac presents here renders natively: linked paths resolved lexically here and fetched
  through `HtmlReplicaLink`, where only the origin resolves symlinks; pictures fetched the same way
- [x] control: the markdown page keeps every command and read-back field it has today
- [x] tests (only nameable failures): a link outside the grant does not open; a web link opens nothing without the
  confirmation
- [x] ➕ picked in review: markdown is one more native format (its headings are the file list, `]`/`[` step
  headings, frontmatter rendered); every page's controls sit in the top bar, on a second row only when the title
  would get under 80 points; page text uses the terminal font and size; copy-on-select follows the terminal; Find
  opens and closes like the terminal search (⌘F, `/`, Esc) at the top right; a markdown page's search and headings
  go through the model as a diff's do, so `session.overlay.search` and `files` drive them, `markdownView` reads them
  back and they pass between Macs; the terminal search bar sits on the pane
  it searches and hides under a page covering that pane
- [x] ➕ picked in review: a `<details>` section starts closed and opens with a click; a search step, a heading pick or a
  link to something inside a closed section opens it; HTML comments are hidden; other HTML stays text;
  the iPhone keeps showing the tags. YAML text blocks and apostrophes in prose no longer color as strings

### Task 6: Log follow on the native page

**Files:**
- Modify: `agterm/Views/LogFollower.swift` (seam at `loadDocument`, `setFollowing`, `rendererReady`, `push`)
- Modify: `agterm/Views/NativeTextPage.swift`, `agterm/Views/NativeTextView.swift`
- Modify: `agtermTests/LogFollowerTests.swift`

- [x] `LogFollower` talks to a renderer seam at its four WebKit touchpoints: the native page on the Mac, the existing
  `agtermTextUpdate` push on the phone
- [x] the overlap check from Task 1 decides between an update in place (front cut, append, retained start style, line
  index and search updated in place) and the full rebuild; rotation, truncation, a mid-line clip and an interrupted
  escape take the full path
- [x] the log scroll rule from Technical Details, reported through `LogFollower.scrolled(following:top:)`
- [x] a small non-ANSI `--tail` source file keeps its syntax colors under the cap and drops them over it, as
  `NativeTextDocument.language(of:path:)` and `TextPageBridge` do
- [x] the bar shows `Follow` or `Paused` and the three notes; the log report keeps the last good
  snapshot on a read failure
- [x] `LogFollowerTests` move to the seam; one added case applies consecutive edits at a forced wrap width and checks
  the shown text equals the parsed snapshot; run the class with `-only-testing`
- [x] ➕ picked in review: a long unwrapped line keeps a margin and fades out at a side that hides more of it; the
  overlay strip, on web pages too, is flat like the titlebar, with dividers beside the file button; the title moves
  aside before the controls take a second row

### Task 7: Remote check, speed, docs and gate

**Files:**
- Modify: `site/docs.html`, `.claude/rules/control-api.md`, `ARCHITECTURE.md`

- [x] a text page another Mac presents here renders natively, runs page commands and sends `pageResult` and stamped
  `pageState` as today; reoffer restores following, query and revision, wrap and expand. Checked with two isolated
  Debug instances and a test-only SSH environment that routes the far side's `agtermctl` (`present`, `page-serve`;
  `RemoteSession.swift:52-57,89-95,169-173`) to the Debug CLI with the origin's isolated state, the origin's identity
  confirmed before any command. The presenting side is the same code for a Mac or an agterm-server origin, whose
  serving side is unchanged and keeps its existing server tests
- [x] speed check in an optimized build with the spike's fixtures and target line in an adapted harness, not
  committed, which also times the page's setup; a material regression fixed before the gate
- [x] wrapped-text check: a wrapped page in a Debug instance shows no character clipped at the right edge
- [x] docs: `site/docs.html` text page section (look, key table, the Resume sentence at 2268, retained log color,
  colored languages), `control-api.md` text page bullets (native page on the Mac, what stays WebKit),
  `ARCHITECTURE.md` page kinds, the markdown page paragraph (Find added)
- [ ] the guide's diff and markdown pictures and the home page's viewer gallery retaken through
  `ScreenshotUITests.testDiffPage` and `testFileViewers` under new names, after asking, since it takes the keyboard
- [x] ➕ found by the speed check: the first checks for CR and ESC read UTF-8 bytes, and a source file takes the
  highlighter's own text, which brought the 4 MB file from 209 to 87 ms and the 256 KB Swift file from 153 to 57 ms
- [x] gate: `make test`, `make test-app`, `make lint`, `make test-ios`; revert the Sparkle rewrite in
  `agtermCore/Package.resolved` before committing
- [ ] move this plan to `docs/plans/completed/`

## Post-Completion
**Manual verification**
- Eugene opens a 4 MB diff, a wrapped patch, a JSONL file and a followed log in a Debug instance and judges the
  speed and look against the mockup; the wrapped page is checked for characters clipped at the right edge.
- A page presented from another Mac to this one, and from this one to an older Mac, both still open and step.

**Later**
- The iPhone text page, after the Mac version ships.
