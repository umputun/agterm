# Sidebar panel: an HTML page docked at the bottom of a window's sidebar

## Overview

Requested in https://github.com/umputun/agterm/discussions/1256: a small panel pinned to the bottom of the sidebar,
above the footer, showing an HTML file the user writes. The reporter wants the usage limits of several coding agents
always in view; today everything a script shows either sits under one session's row and scrolls away (`session info`,
`session progress`) or covers the session and takes the keyboard (an HTML overlay).

The panel is fundamentally a page session for one place: owned by its window, one per window, with the page powers,
restore and close a page session has. It is not a session row.

Recorded decisions (decision pages and questions of 2026-12-16):

- HTML file pages only; the page's own JavaScript owns layout, data and refresh. No text-line model in agterm.
- `agtermctl sidebar panel open --html FILE [--js] [--cwd DIR] [--height N] [--window W | --all-windows]`, and
  `reload`, `close`, `collapse`, `expand`, each with `--window` (default: the frontmost window, as every window-scoped
  command). Opening on a window that has a panel replaces it.
- one panel per window; `--all-windows` opens an independent copy in every window open now and replaces what each had;
  windows opened later start without one.
- the panel never takes keyboard focus and never keeps it: clicks reach the page (buttons, tabs, `data-agterm`), the
  keyboard stays with whatever had it. A text field in the panel takes no typing.
- fixed `--height`, capped at a share of the sidebar; the page scrolls inside. No drag handle, no fit-to-content.
- a header with the page's `<title>` (the file name without one) and a disclosure arrow collapses the panel per window;
  a context menu on the header offers Reload and Close. The look is the approved mockup of 2026-12-16.
- same page powers as a file page: `--agterm-*` theme variables, the `--cwd` grant, `data-agterm`, and with `--js` the
  page's scripts and `agterm.request`. A session command the page leaves untargeted acts on the panel window's selected
  session and is refused when that window has none.
- restored with its window, the way page sessions are restored, including remote windows' own view state.
- remote: Mac-owned v1, an exception Eugene approved in a direct question. This Mac's panel shows in its remote windows;
  agterm-server refuses the commands; another Mac opens only its own panel, never one in its viewers.
- no Settings > Interface switch. iPhone: not in this plan (backlog).

## Context (from discovery)

- Sidebar column: `agterm/Views/WindowContentView.swift` `sidebarColumn` puts `bottomBar` in a bottom `safeAreaInset`
  under `WorkspaceSidebar`; the panel stacks there above the footer, outside the outline and all selection and filter
  logic (`.claude/rules/sidebar.md`).
- Page hosting: `agterm/Views/HtmlOverlayRegistry.swift` (`page(for:store:)` caches pages strongly by id until
  `release`; `pageShown`, `closePageOnRequest`, `reload`, `wire(to:)`, `dispatchLocal` answers `page closed` for a page
  with no session slot), `HtmlPageWebView.swift` (`HtmlOverlayPage.init` creates the `final` `HtmlOverlayWebView`
  directly, and the iOS target has its own class of that name), `HtmlOverlayWebView.swift` (`becomeFirstResponder`,
  `mouseDown`, `performKeyEquivalent`, which every view in the window is offered), `HtmlOverlayView.swift` (mounting),
  `AppStore+HtmlOverlay.swift`, `agtermCore/.../HtmlBridge.swift` (`HtmlBridgePage` is public with a non-optional
  `session`, used by the agterm-linux fork; `ownOverlay` points 14 untargeted `session.overlay.*` commands at the page's
  own slot).
- Precedent for a click target that never takes focus: `SidebarOutlineView.acceptsFirstResponder` is false.
- Model and persistence: `AppStore.swift`, `AppStore+Sidebar.swift` (`setSidebarWidth` saves and does not schedule
  `tree.changed`), `Snapshot.swift` (`PageSnapshot`; its decoder drops a malformed optional to nil and keeps the tree),
  `AppStore+Snapshot.swift`, `RemoteWindowViewState.swift` (its own hand-written decoder, strict today),
  `WindowLibrary+Remote.swift` (`loadRemoteStore` starts empty, `saveRemoteViewState` refuses before `catalogMirrored`),
  `WindowLibrary.swift` (`closeWindow` and `removeWindow` both drop a store).
- Control: `ControlProtocol.swift` (`ControlArgs.height: Int?` and `javascript` already exist),
  `ControlDispatcher.swift`, `ControlActions.swift`, `ControlActionsDefaults.swift`,
  `agterm/Control/ControlServer.swift` (exhaustive fallback list), `ControlServer+RemoteActions.swift` (commands outside
  `structuralCommands` and `localOnlyCommands` run on this Mac), `CatalogRoot.swift`
  (`HeadlessCommandPolicy.physicalWindowCommands`; `ServerCommandPolicyTests` requires every command classified),
  `agtermCore/Sources/agtermctlKit/MiscCommands.swift` (`Sidebar`), `ControlProjection.swift` (`ControlTree` keeps
  GUI-mutable window state such as `sidebarWidth` at its top level, `tree` only).
- Files at the 1000-line lint limit that this work touches: `ControlProjection.swift` (1000),
  `MiscCommands.swift` (989), `ControlServer.swift` (986).

## Decisions carried from the draft

Earlier documents: the decision pages of 2026-12-16 (`/tmp/rr-agterm-discussion-1256-325bd963.html`, three rounds),
the mockup page (`/tmp/mockup-1256-325bd963.html`) and `docs/backlog/window-overlay.md`.

| Decision | Status | Reason |
|---|---|---|
| native keyed status lines (`sidebar line set KEY`), neutral meter, sort by key | dropped | Eugene: over-built; the page's own JS owns structure |
| app-wide lines, collapse per window | changed | per window, with `--all-windows` for the windows open now |
| one panel spec for the Mac, a live copy per window | dropped | per-window ownership: one page, one owner, nothing to sync |
| click gives focus, click-away or Esc returns it | changed | never takes focus and never keeps it; fields in the panel take no typing |
| restore at launch | kept | like a saved page session, with the same bridge rule |
| remote host-labelled lines in v1 | changed | Mac-owned v1 by direct exception; server-origin panels to backlog |
| iPhone shows it | changed | backlog |
| Settings > Interface switch | kept as no switch | shown only after an explicit open |
| fixed `--height`, capped, page scrolls | kept | a changing number never moves the list |
| header disclosure only | changed | plus a context menu with Reload and Close |
| window overlay (#989) decided design | kept | this plan builds the window-owned page core it reuses; its cover, sizing, hide/show, submit and `--block` stay its own |

## Development Approach

- **testing approach**: Regular (code first, then the tests that earn their place).
- The project's Tests section in `CLAUDE.md` overrides any default of a test per function: add a test only for a failure a
  user would suffer that nothing else shows, in `agtermCore` unless it needs a real view or process, well under half a
  second, no fixed sleeps. The tests worth having are named in each task; existing tests are extended where they exist.
- Task 1 is the focus gate: if a page that never takes focus cannot also take clicks, stop and bring Eugene the finding
  before building further.
- New code goes in new files where an existing file would cross the 1000-line limit; splitting an existing file is asked
  first (see `ControlProjection.swift` below).
- Complete each task, with its tests passing, before the next. Update this plan when scope changes.

## Testing Strategy

- `agtermCore`: `HtmlBridgeTests.swift` (panel routing), `PersistenceTests.swift` (a malformed panel row in
  `malformedOptionalScalarsDropToNilKeepingTree`), `WindowLibraryRemoteTests.swift` (pre-catalog changes, close before
  reconnect, a malformed panel field). `ServerCommandPolicyTests` already fails on an unclassified command.
- `agtermTests/HtmlOverlayWebViewTests.swift` (`HtmlPageTestCase`): a panel page focusing its own field leaves the
  window's first responder unchanged; it fails with the private focus switch disabled.
- No new behavioral UI test; one screenshot scene in `agtermUITests/ScreenshotUITests.swift` for the docs.
  XCUITests are not in the gate.
- Gate, once at the end: `make test`, `make test-app`, `make lint`, `make test-ios` (the change touches `agtermCore`).

## Progress Tracking

- mark completed items with `[x]` immediately when done
- add newly discovered tasks with ➕ prefix
- document issues/blockers with ⚠️ prefix
- keep the plan in sync with the work done

## Solution Overview

1. The window's store holds an optional panel: the page (an `HtmlOverlay` built from the same fields a file page uses),
   its requested height and its collapsed flag. Setting, replacing and clearing it go through store mutations that save
   and schedule `tree.changed` when something changed.
2. Five control commands drive it through the dispatcher; `--all-windows` fans out over the windows open now inside the
   app action. agterm-server refuses them through its existing window-command policy; a remote window runs them on this
   Mac.
3. The page is hosted by the existing page registry and web view, keyed by the panel's page id. A focus-refusing flag on
   the web view keeps it from ever becoming first responder. A panel page's bridge requests take that window's
   selected session as their session default at request time.
4. A panel view in the sidebar column's bottom inset shows the header and the web view.
5. The panel is saved with its window in the local snapshot and in a remote window's view state, and reopened at load.

**Why this way:** reusing the file-page machinery gives the panel every page power with no new rendering or bridge
code, and a window owner is the piece #989 needs anyway. A text-line model would have been smaller per feature but
fixed the panel's shape in agterm; a session row would have dragged selection, filters and the switcher into a place
that is not a row.

## Technical Details

**Model.** `AppStore.sidebarPanel: SidebarPanel?` with `overlay: HtmlOverlay` (file, grant, `javascript`, id),
`height: Int` (requested, default 180 points) and `collapsed: Bool`. The view shows `min(height, 40% of the sidebar
column)` and the page scrolls inside. Every open mints a new page id, so a replaced page's late callbacks find nothing.

**Page lifetime.** The registry holds pages until the model releases them through `HtmlOverlayReleases`; otherwise
the page's scripts and polling keep running. Replace and `close` are store mutations that clear or swap
`sidebarPanel`, save, and fire the release for the old page. Window teardown uses a release-only call (like
`Session.teardownOverlaySlot`) that fires the release without clearing `sidebarPanel` and without saving, because a
window close saves the store before teardown and a clearing call would erase the saved panel. `WindowLibrary` calls it
from `closeWindow` and `removeWindow`, which covers every window-delete caller. The panel view builds its page only
while its store is open in the library, so a late `makeNSView` after teardown cannot rebuild a page nothing releases. Collapse and a hidden sidebar keep the
page and call `setOnScreen(false)`; expand shows it again without a reload. A theme change reloads it as file pages
reload.

**Persistence.** `Snapshot.sidebarPanel: SidebarPanelSnapshot?` wrapping `PageSnapshot` plus height and collapsed, with
explicit coding keys. Restore accepts only a `.file` source (or the unreadable state for a failed file) and drops
the page flags the panel does not use, so an edited state file cannot restore a URL panel. Both `Snapshot`'s and `RemoteWindowViewState`'s decoders read it with `try?`, so a missing or
malformed field leaves no panel and keeps the rest. A remote window applies its panel once, at store load, before its
catalog arrives; a change made before `catalogMirrored` rewrites only the panel field of the saved view state, and
`applyWindow` never touches the panel. `closeWindow` keeps the saved descriptor; `removeWindow` deletes it with the
window. A missing file restores as a panel showing the error, closable from the header menu or the CLI.

**Control.** Wire commands `sidebar.panel.open`, `.reload`, `.close`, `.collapse`, `.expand`; new
`ControlArgs.allWindows`. `open` reuses `html`, `cwd`, `javascript` and `height` (any positive integer; its doc comment
gains the panel meaning), validates the file and grant as overlays do (`HtmlOverlay.grantError`), and refuses
`--all-windows` with `--window`. `reload`, `close`, `collapse` and `expand` on a window with no panel answer
`no sidebar panel`. All five join `HeadlessCommandPolicy.physicalWindowCommands` and neither remote routing set, so a
remote window runs them on this Mac and its server never sees them. Read-back: `sidebarPanel` at `ControlTree`'s top
level (file, `javascript`, `cwd`, requested height, collapsed, title, load state, error), omitted when the window has
none, `tree` only, like `sidebarWidth`. `tree.changed` already has a human line; no event is added.

**Bridge.** `HtmlBridgePage` stays as it is. A panel page builds its request through a separate entry in `HtmlBridge`
that takes the window and an optional selected session, sharing decoding and defaults with the session path, so no
placeholder session id exists. For a panel page:
- a session-addressed default takes the window's selected session at request time and is refused with
  `no selected session in this window` when there is none; it never falls through to another window.
- untargeted `session.overlay.close` and `.reload` act on the panel (`sidebar.panel.close` and `.reload`); every other
  `ownOverlay` command is refused with `a sidebar panel has no overlay slot`.
- the page's own `window.close()` closes the panel through `closePageOnRequest`.
- creation commands, `tree` and explicit targets behave as on any page.

For every page, panel or not: the automatic `args.window` is not added to a `sidebar.panel.open` carrying `allWindows`.

**View.** `SidebarPanelView`: a SwiftUI header row (title, a disclosure arrow drawn like the sidebar's existing ones,
the context menu) over an `NSViewRepresentable` that mounts the registry's web view and handles visibility only. A
Mac-only `refusesFocus` flag on `HtmlOverlayWebView`, set by the registry when it wires a panel page, makes
`acceptsFirstResponder` and `becomeFirstResponder` return false, drops it from key view traversal, skips the session
focus, click and cancel callbacks, and makes `performKeyEquivalent` return false so no key reaches the panel. It keeps
`super.mouseDown`. The header and its button are non-focusable.

**Code placement.** The dispatch cases go in a new `agtermCore/Sources/agtermCore/ControlDispatcher+SidebarPanel.swift`,
as other features do, leaving one routing line in `ControlDispatcher`'s switch. The `agtermctl` `Panel` group goes in a new `agtermCore/Sources/agtermctlKit/SidebarPanelCommands.swift`;
the app adapter in a new `agterm/Control/ControlServer+SidebarPanel.swift`; the read-back node type in a new
`agtermCore/Sources/agtermCore/ControlSidebarPanelNode.swift`. `ControlTree`'s new field still pushes
`ControlProjection.swift` past 1000 lines, so `ControlTree` moves unchanged to its own `ControlTree.swift`; Eugene
approved that split in the go/no-go brief (a clean submit of its "Needs your decision" section).

**Security.** Untrusted input: the HTML file and what it loads. `data-agterm` buttons run agterm commands on a click
even with `--js` off, and `--js` adds `agterm.request`, which can type into sessions and so run commands. `--cwd` limits
which files the page reads, not what the bridge does. Bounds: file pages only, no URLs; the panel shows files the user
or his scripts chose, the same trust as any file page; restore reopens a panel with the same powers at every launch, as
saved page sessions do, and the docs say to use trusted files. A command from agterm-server never opens or replaces a
panel.

## What Goes Where

- **Implementation Steps** (`[ ]`): code, tests and docs in this repository.
- **Post-Completion**: manual checks on remote windows and a real usage page.

## Implementation Steps

### Task 1: A panel page that takes clicks and never the keyboard

**Files:**
- Modify: `agtermCore/Sources/agtermCore/AppStore.swift`, `AppStore+Sidebar.swift`, `AppStore+HtmlOverlay.swift`,
  `HtmlBridge.swift`, `WindowLibrary.swift`, `ControlProtocol.swift`, `ControlDispatcher.swift`, `ControlActions.swift`,
  `ControlActionsDefaults.swift`, `CatalogRoot.swift`
- Modify: `agterm/Views/WindowContentView.swift`, `HtmlOverlayRegistry.swift`, `HtmlOverlayWebView.swift`,
  `agterm/Control/ControlServer.swift`, `agtermCore/Sources/agtermctlKit/MiscCommands.swift`,
  `agtermTests/HtmlOverlayWebViewTests.swift`
- Create: `agterm/Views/SidebarPanelView.swift`, `agterm/Control/ControlServer+SidebarPanel.swift`,
  `agtermCore/Sources/agtermctlKit/SidebarPanelCommands.swift`,
  `agtermCore/Sources/agtermCore/ControlDispatcher+SidebarPanel.swift`

- [x] the store's optional panel with set/replace/clear, collapse/expand and reload; `sidebar.panel.open` and `.close`
      for one window through the dispatcher, the app adapter and `agtermctl`; both classified in `HeadlessCommandPolicy`
- [x] the registry hosts the panel page by id and sets `refusesFocus`; `pageShown`, `closePageOnRequest`, `reload`,
      `htmlOverlay(withID:)` and `updateHtmlOverlay` recognize it; release on replace and close through the store, and
      the release-only teardown from `WindowLibrary.closeWindow` and `removeWindow`
- [x] the panel bridge entry and the panel branch of `dispatchLocal`, so `data-agterm` and `agterm.request` work in the
      probe
- [x] `SidebarPanelView` in the bottom inset above the footer: header with title, disclosure and the Reload/Close menu,
      the web view, the height cap
- [x] probe in an isolated Debug instance, with real mouse events from computer use or `CGEvent` clicks against the
      verified Debug PID (never System Events), after asking Eugene (about 10 minutes of his foreground): a page with
      JS buttons, `data-agterm` buttons, tabs, an `autofocus` text input, a JS `alert()` and content taller than the
      panel. Log every first-responder change, WebKit's inner views included; clicks fire, the wheel scrolls the page,
      the responder never moves off the terminal, an open ask or a covering page, the next keystroke reaches it; ⌘V,
      ⌘A, ⌘C, ⌘W and ⌘. with the terminal focused act on the terminal; no app path calls `makeFirstResponder` on the
      panel. Record what `alert()`, a context-menu Paste and a text drag onto the input do, and bring any that puts
      text in the panel or takes focus to Eugene. Repeat after reload, collapse and expand; confirm an ordinary overlay
      page still takes focus. Record the result here and strip the probe logging
- [x] if the probe fails any of those, stop and bring Eugene the finding with the options
- ➕ probe result: `refusesFocus` alone failed. A page that focuses its own element (`autofocus`, `focus()`) makes
  WebKit call `NSWindow.makeFirstResponder` itself, so the terminal resigned and the window kept the keys. Restoring
  the previous responder still sent the terminal a focus-out. Eugene picked WebKit's private
  `_setShouldSuppressFirstResponderChanges:`, set in the panel page's `prepare` before the first load; where it is
  missing, `sidebar.panel.open` and Reload refuse and a restored panel shows the error instead of loading. With it:
  no focus change or focus event across autofocus, reload, `focus()`, `window.focus()`, clicks into a field, a
  non-key window made key, collapse and expand; ⌘A/⌘C/⌘V/⌘W act on the terminal, ⌘. does nothing in the panel; an
  ask and a covering page keep the keys through panel clicks; an ordinary overlay page still takes focus. A
  right-click Paste put text in a panel field, so (Eugene: clicks only) panel pages refuse drops and open no menu
  over an editable element, inputs in an open shadow root included. `alert()` shows nothing, as on every page.
  Terminal text cannot be dragged out; ⚠️ a text drag from another app onto a panel was not checked on screen (drops
  are declined through `setDropsEnabled(false)`)
- [x] show Eugene the running Debug instance before writing tests
- [x] the hosted test in `agtermTests/HtmlOverlayWebViewTests.swift`: a panel page in an attached window whose first
      responder is another view focuses its own field; the DOM reports the field focused and the window's first
      responder is unchanged. ➕ It pins the probe's failure (the page focusing itself) instead of a click, and fails
      with only the private setter call disabled (the window becomes first responder)
- [x] `cd agtermCore && swift test` and the touched hosted tests pass; `git checkout -- agtermCore/Package.resolved`

### Task 2: The remaining commands, bridge routing and read-back

**Files:**
- Modify: `agtermCore/Sources/agtermCore/HtmlBridge.swift`, `ControlProtocol.swift`, `ControlDispatcher.swift`,
  `ControlDispatcher+SidebarPanel.swift`,
  `ControlActions.swift`, `ControlActionsDefaults.swift`, `CatalogRoot.swift`, `ControlProjection.swift`,
  `AppStore+Sidebar.swift`, `AppStore+ControlTree.swift`
- Modify: `agterm/Views/HtmlOverlayRegistry.swift`, `SidebarPanelView.swift`, `agterm/Control/ControlServer.swift`,
  `ControlServer+SidebarPanel.swift`, `agtermCore/Sources/agtermctlKit/SidebarPanelCommands.swift`
- Create: `agtermCore/Sources/agtermCore/ControlSidebarPanelNode.swift` (and `ControlTree.swift` if approved)
- Modify: `agtermCore/Tests/agtermCoreTests/HtmlBridgeTests.swift`

- [x] `reload`, `collapse`, `expand`, `--height`, `--all-windows` (windows open now, refused with `--window`) and their
      refusals, classified in `HeadlessCommandPolicy`; collapse keeps the page off screen without a reload
- [x] the rest of the bridge rules in Technical Details: `ownOverlay` mapping and refusal, `allWindows` without the
      automatic window
- [x] `sidebarPanel` at the top level of `tree`
- [x] tests in `HtmlBridgeTests.swift`: a panel page's untargeted command reaches its own window's selected session and
      never another window's, is refused with no selection, keeps an explicit target; untargeted
      `session.overlay.close` acts on the panel and `session.overlay.hide` is refused; a `sidebar.panel.open` with
      `allWindows` from a session page gets no automatic window, and `tree` with a stray `allWindows` still does
- [x] `cd agtermCore && swift test` passes and the app builds (`scripts/build.sh`);
      `git checkout -- agtermCore/Package.resolved`
- ➕ `AppStore.sidebarPanelUnavailable`, set by the app at launch where WebKit lacks the focus switch: `tree` reports a
  panel failed with that reason and reload refuses it, mounted or not (a hidden sidebar never mounts the view)

### Task 3: Restore with the window, local and remote

**Files:**
- Modify: `agtermCore/Sources/agtermCore/Snapshot.swift`, `AppStore+Snapshot.swift`, `RemoteWindowViewState.swift`,
  `WindowLibrary.swift`, `WindowLibrary+Remote.swift`
- Modify: `agtermCore/Tests/agtermCoreTests/PersistenceTests.swift`, `WindowLibraryRemoteTests.swift`

- [x] `SidebarPanelSnapshot` in the local snapshot, saved and restored independently of the selected session and of
      `openRestoredPages`; `try?` decoding in both decoders
- [x] remote windows: panel in `RemoteWindowViewState`, applied at store load, pre-catalog changes rewrite only the panel
      field, `applyWindow` leaves it alone; `closeWindow` keeps the descriptor, `removeWindow` deletes it
- [x] tests: a malformed panel row in `malformedOptionalScalarsDropToNilKeepingTree`; in `WindowLibraryRemoteTests.swift`,
      open, replace and close on a remote window before its catalog arrives keep the other saved fields and survive
      reconnect and reopen, a close before reconnect does not bring the old panel back, and a malformed panel field keeps
      the rest of the view state
- [x] `cd agtermCore && swift test` passes
- ➕ a restored file panel whose grant breaks `sidebar.panel.open`'s bounds restores failed with that error; before the
  catalog, an unreadable saved view state is left alone and an unchanged panel writes nothing

### Task 4: Docs, skill, backlog and the full gate

**Files:**
- Modify: `site/docs.html`, `site/commands.html`, `plugins/agterm/skills/agterm/SKILL.md`,
  `plugins/agterm/skills/agterm/reference.md`, `.claude/rules/control-api.md`, `.claude/rules/sidebar.md`,
  `.claude/rules/windows.md`, `ARCHITECTURE.md`, `docs/backlog/window-overlay.md`
- Modify: `agtermUITests/ScreenshotUITests.swift`
- Create: `docs/backlog/sidebar-panel-from-server.md`, `docs/backlog/iphone-sidebar-panel.md`, the panel screenshot
  under `site/`

- [x] `site/docs.html`: the sidebar panel (what it is, the focus rule, height, collapse and the header menu, restore,
      the bridge powers and trusted files, remote limits), with a screenshot; `site/commands.html`: the five commands,
      their refusals and the `sidebarPanel` read-back
- [x] the screenshot: a scene in `ScreenshotUITests.swift`, captured with `scripts/screenshots.sh` after asking Eugene
      (it holds his screen and keyboard for about 2 minutes); `git checkout -- agtermCore/Package.resolved`
- [x] the agent skill: a trigger in `SKILL.md`'s description ("show a panel at the bottom of the sidebar", "keep my usage
      limits in view") and the commands in `reference.md`
- [x] rules and `ARCHITECTURE.md`: the window-owned page, its lifetime, persistence paths and responder policy;
      `control-api.md`'s Public catalog list and its `HtmlBridge` defaults bullet (the panel's session default, the
      `ownOverlay` mapping and refusal, the `allWindows` exception);
      `docs/backlog/window-overlay.md` notes the owner core this builds
- [x] the two backlog items through the backlog skill: panels opened from agterm-server or another Mac into its viewers,
      and the iPhone showing a window's panel
- [x] full gate: `make test`, `make test-app`, `make lint`, `make test-ios`; `git checkout -- agtermCore/Package.resolved`
      after hosted runs
- [x] move this plan to `docs/plans/completed/`

## Post-Completion

**Manual verification:**

- a usage page with `--js` that polls a local JSON file, in two windows with `--all-windows`, collapsed in one, across a
  relaunch
- the panel in a remote window of an agterm-server host and of another Mac, and the server's refusal of
  `sidebar panel open`

Smells pre-check: skipped — non-Go project
