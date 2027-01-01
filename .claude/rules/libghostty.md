---
paths:
  - "agterm/Ghostty/GhosttySurfaceView*.swift"
  - "agterm/Ghostty/GhosttyApp.swift"
  - "agterm/Ghostty/GhosttyCallbacks.swift"
  - "agterm/Ghostty/GhosttyResources.swift"
  - "agterm/ContentView.swift"
  - "agterm/Views/WindowContentView*.swift"
  - "agterm/Views/SplitRatioAccessor.swift"
  - "agterm/Views/TerminalView.swift"
  - "agterm/Views/TerminalSearchBar.swift"
  - "scripts/setup.sh"
  - "project.yml"
---

## libghostty gotchas

## Rendering

- Nothing in agterm paints a surface. `GHOSTTY_ACTION_RENDER` comes only from `Surface.redraw`, which
  answers the `.redraw` surface message, and only the OpenGL renderer's `Frame` posts that message. Metal
  presents through its own layer, so the action is unreachable on macOS and the `action` switch drops it
  to `default`. If a `GHOSTTY_REV` has Metal post `.redraw`, check that frames still present without an
  apprt draw before leaving the action dropped.
- The render thread is not the only painter: libghostty installs its own `CALayer` subclass as the surface
  view's layer, and its `display` calls a callback holding a raw `*Renderer`, so CoreAnimation draws on the
  main thread too. Before upstream `4b4a5b241109` nothing cleared that callback — `Metal.deinit` dropped
  only ghostty's retain while the view kept the layer alive — so after `ghostty_surface_free` the layer
  pointed into a freed renderer and the next display aborted on
  `BUG IN CLIENT OF LIBPLATFORM: os_unfair_lock is corrupt` (#443). Reproduced deterministically only under
  `MallocScribble=1`; on unrecycled memory the same sequence survives, which is why one report over 46
  hours was the expected shape rather than a weak signal.
- `destroySurface` swaps in a plain layer anyway, carrying the last frame's contents, and must do it AFTER
  the free, which is what joins the render thread. The current pin carries the upstream fix, so this is
  defence against building on a libghostty that does not — keep it even though it looks redundant.
- `ghostty_surface_set_occlusion(false)` stops hidden rendering and releases the Metal swap chain on the
  current pin. Drive it from `deckOnScreen`, not `deckVisible`: dashboard cells paint while
  non-interactive, and `deckVisible`'s quick-terminal `holdsKey` term is focus ownership, not visibility —
  the inset panel leaves panes on screen. A detached quick/scratch/split host is hidden regardless of its
  last deck value, and the ordered-out quick panel clears `deckOnScreen` itself since `orderOut` keeps
  `window` set.
- A window that is miniaturized, ordered out or hidden with the app keeps its views attached, so
  `showsOnScreen` also requires `window.isVisible`. The view observes that key on its current window
  (`observeWindowVisibility`, re-armed in `viewDidMoveToWindow`): ordering has no notification of its
  own, and occlusion notifications can miss an order-in. Whole-window occlusion and other Spaces are
  deliberately not terms: a covered window keeps its swap chains. Since occlusion is terminal
  visibility, a program using mode 2033 gets a report when its window is hidden this way and when it
  returns.
- Occlusion is TERMINAL visibility, not a renderer lever: every edge flips `terminal.flags.visible` and,
  under mode 2033, emits a visibility report, so never toggle it to force a GPU re-release for a pane
  that stayed hidden. The release is edge-triggered while the CA display callback draws unguarded, so a
  present after the hide edge rebuilds the swap chain and only an upstream fix can re-release it; the
  hidden janitor sweeps only the layer's retained frame. Reveal draws synchronously
  (`ghostty_surface_draw`) because that sweep cleared `contents` and `refresh` merely queues a render.
- A hidden pane also clears `needsDisplayOnBoundsChange` on libghostty's layer and restores it on
  reveal. Without that, a window resize makes CoreAnimation display every mounted hidden pane and
  rebuild the chain the release just freed. At `83fb956`, `Metal.init` installs one `IOSurfaceLayer`
  for the surface renderer and sets the flag once; no later Ghostty path replaces the layer or
  rewrites the flag. A `GHOSTTY_REV` bump has to recheck both, and that the synchronous reveal draw
  still restores the intended visible-resize path.

## Theme and sidebar

- Chrome reads background/foreground through `ghostty_config_get`. It cannot read optional
  `selection-*` keys, even when set, so `resolveSelectionColors` parses the same last-wins config sources
  and the theme file, found as libghostty finds it: a leading `~/` expanded, an absolute path directly,
  a name in the user themes directory and then the bundled one.
  `GhosttyConfigText` owns ghostty's quote, empty-reset and last-valid-wins rules for those keys.
  Selected rows use selection background/foreground, black/white luminance text over a background with no
  foreground, and the theme foreground for both when neither is set.
- Pass `theme = light:X,dark:Y` raw. The pinned libghostty supports conditional themes, but
  `set_color_scheme` does not re-resolve the theme: it changes conditional state and emits an
  unhandled soft reload. agterm must set app and surface schemes, then call `update_config`.
- A dark launch must re-side the app config through `update_config` BEFORE the first surface exists;
  `GhosttyApp.syncLaunchColorScheme`, called from `applicationDidFinishLaunching`, owns that.
  `Surface.init` rebuilds a surface config whose conditional state differs from the app's, keeps only
  `working-directory`, and drops the per-surface env, `initial_input` and `command` (#260).
  A host-built config always resolves light, and `GhosttyApp` is built before `NSApp` exists, so its own
  appearance read is always light; the KVO reload is debounced and lands after the launch restore.
- Observe app-level `NSApplication.effectiveAppearance` through KVO, not per-view appearance,
  `AppleInterfaceStyle`, or the early distributed notification. Post the KVO-delivered settled `isDark`
  and thread it through `reloadConfigPreservingSessionZoom`; do not use `apply`, whose unchanged text skips
  the reload. KVO also survives sleep/wake.
- Appearance reload preserves per-session zoom and reasserts it after shared config. Explicit File Reload,
  `config.reload`, and settings changes use `reloadConfigClearingSessionZoom`. Record
  `lastAppliedIsDark` from the applied value; suppress same-side repeats. Seed false so initial KVO causes
  at most one dark reload.
- Set the app color scheme before update even with zero surfaces. Host-built config getters always expose
  the light conditional side. Instead, consume the synchronous app-target `CONFIG_CHANGE` config that
  libghostty actually applied; clone it under a lock, ignore surface-target watermark config changes, use
  it for chrome colors, then free it.
- AppKit draws disclosure triangles from `NSAppearance`, not explicit tint. Pin outline appearance to
  aqua/darkAqua from perceived luminance of the sidebar-tinted theme background, using the 0.5 midpoint.
  Apply at creation and `.agtermAppearanceChanged`. Verify by eye.
  A selected row's triangle sits on the pill instead, so `SidebarRowView` gives its button the side matching
  the selected row text, and nil again on deselect.
- Disable AppKit outline selection immediately after `.plain`, which otherwise restores it. Also clear
  outline/scroll backgrounds; `.plain` avoids source-list's roughly 10px top inset but installs opaque
  control background.
- `SidebarRowView` alone draws selection and reapplies cell colors from live `isSelected` in `didSet` and
  `didAddSubview`. Builder-time row lookup can be -1 during reload/animation, making inverted-selection
  themes render invisible text. Rename restoration also uses row-view selection.
- `SidebarOutlineView.acceptsFirstResponder` is false so clicks select without terminal-to-outline focus
  bounce and pill flicker. Reconcile `TreeShape` changes with full reload and `RowContent` changes per row,
  except rows only added or removed under unchanged containers, which go in place
  (`WorkspaceSidebar+RowInsertion.swift` owns why).
  Inline rename uses theme foreground/background, then restores selection-aware colors. Visual tint cases
  are manual-only.

## Resources and lifecycle

- libghostty catches a crash of the app itself, so macOS writes no crash report and launchd logs a plain exit
  whose code is the Mach exception type (1 is `EXC_BAD_ACCESS`).
  The next launch writes the dump to `~/.local/state/ghostty/crash/*.ghosttycrash`: JSON header lines, each followed
  by a body of its `length`; the body that starts with `MDMP` opens with `lldb -c <file>`.
- `GHOSTTY_RESOURCES_DIR` points to `Contents/Resources/ghostty`; terminfo must be its sibling at
  `Contents/Resources/terminfo`. Never set `TERMINFO`; libghostty derives and overwrites it at spawn.
- Sessions own surfaces. The eager detail deck mounts every session once in a ZStack and toggles only
  opacity, hit testing, and active state. Rehosting through identity changes invalidates Metal drawables.
- A focused hidden split shows the right pane alone and mounts an unrealized primary unseen behind it, so the
  primary launches, takes its pacer turn, and a right-pane exit collapses to it (`closeSplitPane` reads `surface`).
- `dismantleNSView` is a no-op. Every close and pane swap frees through `retireSurface` (scripts/ghostty-patches
  0003); `destroySurface` is the synchronous free. Both run `releaseCallbacksAndFiles` before the free: it reads
  the overlay exit status, then nils every store-capturing callback to break the
  store/session/surface/closure cycle, so none of it waits on a retired surface.
  A retired surface takes no config, binding or IO pushes (the 0003 README says why).
  Quit runs `SurfaceRetirement.drainForQuitOnceWindowless` from the last window's `willClose` and from
  `applicationWillTerminate`, and only the later of the two finds no window left; its doc owns why and how long.
- Create surfaces only with nonzero backing size; otherwise Metal stays blank. Defer through
  `pendingSurfaceCreation` until `setFrameSize`.
- After the size guard `createSurface()` asks the launch `SpawnPacer` for a permit, then resolves the
  launch seed, in that order. A launch that replays commands arms the pacer before any window mounts with
  every open window's restored primary and shown split. Among those keys, a pane whose seed would start a
  program is denied unless it is in the burst (each window's selected panes) or was expedited before it
  asked; a key outside the armed order, a hidden split shown later for one, is granted synchronously; a
  denied pane is resumed by its grant, which
  re-enters `createSurface()` against the bounds the view has THEN, so the wait cannot race layout: a
  zero-size pane never asks, and its later `setFrameSize` retry is the request. The seed resolves on the
  first PERMITTED creation attempt, right before `ghostty_surface_config_new`, and stays cached on the view
  when `ghostty_surface_new` fails, so until then the captured argv and restore pin stay on the session.
  Only a burst or pre-expedited key is granted inside `request` itself; `SpawnRegistry.grant` resumes only
  a pane already denied, because re-entering under the requester spawned the surface twice.
- The pacer never jumps an expected key, and only a built view cancels one, so a pane leaving the visible
  model before its window mounts would hold the queue at the head forever and silence `onDrain`. Every
  hard or soft session close, workspace removal, shown-split hide or close, and loaded-window close or
  delete therefore calls the store's `launchPaneDrop`, wired to `SpawnPacer.discard`, so the key is
  dropped even when no view exists. A new removal path owes the same call; a drop after a view's teardown
  is harmless.
- On Ghostty `4dcb09a` (#416), `ghostty_surface_new` returned NULL for as long as the DISPLAY was asleep,
  with a valid backing size — measured 21 consecutive failures over 40s, then success within ~2s of wake
  while the screen was still LOCKED. In that measurement unlock was irrelevant and display wake was the
  earliest moment creation succeeded, so retrying during sleep was pure spin.
  On `83fb956` (2026-12-17) a Live-mode session created 16 s into display sleep, screen locked, appeared
  in the activity catalog in the same second with `realized` true and echoed typed input before the wake.
  Why the two differ is unproven, and hours of display sleep are unmeasured on `83fb956`.
  Nothing in the deck re-attempts on its own: every other retry path rides
  SwiftUI layout, which does not run for an off-display window, so `updateNSView` never fires. That is why
  a session a scheduled job creates overnight realized no surface and never ran its `--command`, while
  `session.new` had already answered `ok` (#416). `SystemWakeObserver` posts `.agtermScreensDidWake` and
  `GhosttySurfaceView.retryCreationAfterWake` re-attempts, bounded, because creation can still fail for a
  second or two after the notification. A failed create also re-arms `pendingSurfaceCreation`, so the
  layout path retries as well: the wake hook makes recovery TIMELY, not possible, and a view first
  mounted inside that residual window registered its observer too late for the wake that just fired.
- Release builds strip libghostty's Zig-internal symbols and the linker reorders them, so `atos` resolves
  only the exported `ghostty_*` ones. `scripts/symbolicate-frames.py BINARY ARCHIVE OFFSET...` matches the instructions before
  each return address against `libghostty-internal.a` of the same `GHOSTTY_REV` and names a frame only on
  a single match; an ambiguous or missing match is reported as such and exits 1.
- `working_directory`, `initial_input`, and environment strdup buffers must outlive
  `ghostty_surface_new`; retain them until destruction.
- Reparenting invalidates the drawable while leaving terminal buffer intact. `set_size` with an unchanged
  grid does nothing, so `updateMetalLayerSize` must call `ghostty_surface_refresh` after every size push.
  The parked font-increase blank is also buffer-intact but is not fixed by refresh or size jitter.

## Drag, paste, and overlays

- Only `deckVisible` surfaces register for file drag. SwiftUI opacity/hit-testing does not stop AppKit
  drag destination lookup, and rejecting in `draggingEntered` does not fall through. Visible split panes
  both qualify; full overlay, scratch-covered, and self-overlaid panes do not. This closes the latent
  background-session target shipped with single-session file drop in #52.
- An HTML page needs more than unregistering: `WKWebView` overrides the private `_hitTest:dragTypes:` and
  answers for any point in its frame, registered types or not, so an off-screen page stacked above the
  visible pane took its drops (#677). `HtmlOverlayWebView` overrides the same selector and returns nil
  while `setDropsEnabled(false)` holds.
  `HtmlOverlayRegistryTests.testAnOffScreenPageLeavesTheDropToTheViewBeneathIt` pins it through the
  container's own lookup.
- Chrome drawn over a deck view (an ask, a window modal, the search bar, a floating page's strip, a connection notice)
  is SwiftUI, so the lookup still finds the terminal or page under it. Both refuse the drag themselves through
  `NSDraggingInfo.isCovered`, by point, since a pane ask leaves the other half of a split or of a session-wide page
  open. Do not unregister for it: a floating page would hand the drop to the pane behind.
  A HUD is left out: it passes clicks to the pane, so it passes drops too.
- File drop uses `insertPasted`/`ghostty_surface_text`, preserving bracketed-paste behavior. It may still
  submit a trailing newline when the program disables mode 2004. Do not reuse `inject`, which intentionally
  translates newline/return into Return for `session.type`. `PasteOffer.urlText` is shared with the clipboard
  read, and `ShellEscape.path` keeps file paths one token; #96 newline escaping remains defense in depth.
- One seam pastes for ⌘V, Edit ▸ Paste, `session.paste` and a drop: `GhosttySurfaceView.paste(_:drop:)`, fed a
  `PasteOffer` read synchronously from the pasteboard. `PasteOffer.route(onOrigin:)` decides; what needs no copy
  takes the exact pre-seam call (`paste_from_clipboard`, or `insertPasted` for a drop), and files or an image are
  copied by `PasteTransfer.shared.text`, which the app points at `ControlServer.pasteText`. `pasteRefusal` (a stopped
  remote attach, a lead cover, a copy in flight) is checked before the pasteboard is read, and a link lost or a cover
  gained during the copy drops the insert. `keyDown` sends exactly-Command ⌘V to the seam by the keymap's chord rule (`isPasteChord`, the produced
  character through the Command table, per [[keymap]]), so a non-Latin layout's V position reaches it. On a Latin
  alternative layout the V position types its own letter and falls to the bundled physical `super+key_v`, which
  is libghostty's paste and copies no files to a remote pane.
- A page opened with `--accept-files` takes drops and pastes by the same pane rule but through
  `HtmlOverlayFileDrop`, not this seam: it reads `GhosttyCallbacks.pasteOffer` and hands the page paths.
  `control-api.md` owns that contract.
- `readClipboard` never copies: it runs inside a libghostty tick, and a copy needs ssh and a panel. For a file
  offer outside the selection clipboard it answers one main turn later and hands a program on another host no
  text, since the paths name this Mac's files; a ghostty.conf paste binding therefore pastes text only there.
  Every other read completes synchronously as before.
- `PasteBundle` is the wire format and `PasteStaging` the landing folder (`agterm/paste` in the user's caches,
  0700, entries older than `retention` swept on each receive), both host-free so agterm-server stages the same
  way. `agtermctl paste receive` on the origin reads the bundle from stdin and prints `PasteStaging.Reply`.
- AX exposure (`axExposed` in `GhosttySurfaceView+Accessibility.swift`) rides on FOUR terms: `!viewOnly`,
  `deckVisible`, `surface != nil`, and `window?.isVisible`. Every one drives
  `postAccessibilityExposureChange` behind the `axPostedExposed` latch, so a new term owes a post site;
  none may be assumed to imply another. Detach posts from `viewDidMoveToWindow` ABOVE its nil-window
  guard, the only site that sees the quick terminal unmount. `liveFocus` has a second consumer here
  (`isAccessibilityFocused` and the AX write guard) besides the cursor, so it is not `private`.
  Focus posts are deferred one run-loop turn because `window.firstResponder` reads stale inside the
  responder transitions; the per-view `axPostedFocus` latch, not `axFocusPostScheduled`, is what stops a
  resign/become pair from announcing twice. This bridge adds no user action and no per-session state, so
  it is a genuine exemption from the control-API keep-in-sync rule: `session.type` already drives text in.
- Both programmatic writers commit a live IME composition first through `commitOrDiscardComposition`, in
  `GhosttySurfaceView+Input.swift` beside the `_markedText`/`_markedRange` state it operates on:
  `insertPasted` (drop and the AX control-character branch) and `inject` (`session.type`). Text inserted
  under a composition leaves it to re-commit on the next keystroke, landing the half-typed word after the
  inserted text. It no-ops unless this pane is composing, and it tears the IME session down only while the
  view holds first responder, because `inputContext` resolves to the shared context and discarding from a
  background pane would abandon whichever view is really composing.
- Never change the `sessionDetail` ZStack shape for per-session toggles; doing so rehosts `NSSplitView`
  into the titlebar. Search bar is a `detailPane` overlay at the searched pane's top right corner, hidden while a
  page or program covers that pane (`Session.searchSurfaceCovered`).
  Overlay panel stays in an always-present `sessionDetail` overlay preference layer whose internal
  content changes.
- The boundary is the arranged subview, not what it contains. Inside one, a constant-shape ZStack may swap
  children and change modifier values freely: a real NSView mounting and unmounting there held the divider
  across repeated toggles, both focus states, and a 0.85 ratio. That is what makes per-pane chrome — the
  pane overlay, `paneDim` before it — possible at all; a wrapper AROUND the split still perturbs it.
- Keep the detail deck — `detailPane`, `sessionDetail`, `deckPane`, `overlayPanel`, `paneOverlayPanel`,
  `paneDim` — in `WindowContentView+Detail.swift` so `WindowContentView.swift` remains below the
  1000-line limit. `sessionDetail` owns the constant-shape statement; every other site cross-references it.
  One `deckPane` renders each pane, so the split's two arranged subviews are the same view type.
- Palettes, switcher, and dashboard live in `windowOverlayLayer`, inset by
  `titlebarHeight` below `customTitlebar`. The quick terminal is NOT among them: it is a detached
  `QuickTerminalPanel` above every window, so it needs no inset and paints its own frame ([[windows]]).
  A body overlay's 0.2-opacity black scrim darkens the transparent tall titlebar.
  The seam appears in 48px normal mode; 30px compact remains inside the native band.
  Keep the empty overlay layer free of Color/contentShape so it cannot intercept hits. Do not add an opaque
  titlebar background; it breaks translucent chrome.
- With translucency, every surface has zero background opacity. A full overlay has no opaque SwiftUI
  backing, so hide panes and scratch beneath it and remove their drop eligibility. A floating overlay has
  an opaque terminal-color panel; the quick terminal takes the same backing from its own panel's content,
  through `WindowContentView.resolvedTerminalColor`.
- Because a floating overlay leaves a live terminal around its panel, its tap-catcher also paints the
  `inactivePaneMuteStrength` wash. Fill the existing catcher; never add a sibling scrim. Suppress `paneDim`
  while a backdrop wash is up or the covered inactive pane takes both. The quick terminal no longer takes
  part: its panel is a separate window, so there is no in-window margin left to catch a tap or wash.
- Anything that HIDES a pane in place takes the wash with it, so the cover must carry `paneDim` itself:
  `paneOverlayPanel` washes an overlay opened on the unfocused pane, or split focus stops reading.
  Wash a cover against ITS OWN background, not `washColor(for:)`. An overlay surface is sessionless and
  never inherits the session background, so the session color would shift the background it blends into.
- The wash is neutral only at full window opacity. Below it the wash color is opaque while the backing is
  not, so the body rises to `m + p(1-m)` against a title bar left at `p`; scaling by the rendered opacity
  shrinks that gap but no fill closes it. Scale by what the window actually renders at, not the saved
  setting: fullscreen and Reduce Transparency (unless ignored) force it opaque, and scaling there
  under-mutes to nothing at a saved 0. Fullscreen is per-window, so it needs its own notification pair, not an app-global mirror.
- Take the covered session's own solid background when it set one, else the theme color. Neither that field
  nor a live OSC 11 color is observed, so the color is whatever it was when the wash was last drawn.

## OSC 11 backgrounds

- Handle background `GHOSTTY_ACTION_COLOR_CHANGE` per pane. Under zero surface opacity, apply a surface
  config overlay containing only `background-opacity = windowOpacity`; never include `background`.
  Preserve and reassert the latch through reload, opacity, and dashboard font changes.
- A live OSC 11 override masks config defaults in the pinned libghostty. No embedding API clears
  it: RIS leaves colors, PTY writes bypass the parser, and COLOR_CHANGE is outbound-only.
  `session.background color` changes only the default and cannot override live OSC.
- OSC 111 copies current default into override. Per-surface update also reseeds default from a
  `background` key. Restating OSC color in the overlay therefore made reset permanently retain it (#309).
  Opacity-only overlay leaves theme as default, so reset returns to theme.
- `tree.background` reports the stored specification and may differ from a live OSC-rendered color.
  `oscBackgroundColorHex` is both dedupe key and reassert source. Applying/clearing session background
  releases it so an identical later OSC value is not discarded.
- `session.background clear` cannot clear the underlying OSC override; it installs an empty overlay,
  returning opacity to zero and hiding OSC behind window backing. A later OSC re-renders. Setting a color
  restores opacity, so the live OSC resurfaces and masks it across main, split, and scratch.
- Host-free `OSCBackgroundPolicy` distinguishes set/reset because libghostty reports both identically.
  Baseline is the surface's own color without an OSC overlay: session color, overlay color, or theme.
  While the opacity-only OSC overlay is installed, baseline is theme. Baseline means reset, unchanged
  means ignore repeated prompt emission, anything else applies. Equal-to-baseline deliberate sets are
  harmless. Clear the latch on pane close. This behavior is visually verified.
- Only background needs this; OSC 10/12 render despite transparency.
  At 100% window opacity Ghostty renders OSC background itself, so the host fix is visible only when translucent.

## Dashboard

- Dashboard generalizes terminal zoom from one reparented focused surface to at most
  `DashboardLayout.maxCells` (9) view-only pane surfaces in a `ceil(sqrt(n))`-wide grid. A split session
  contributes primary and split cells, so the limit counts panes.
- Each `DashboardMember` hosts its existing pane with stable primary/split slot identity. Claim each exact
  slot through `dashboardHostsSurface`, leaving a clear placeholder in the eager deck so other surfaces
  still realize. Enter selects, closes, then focuses that exact pane.
- A cell hosts the pane's TERMINAL, never its overlay, so a pane the session shows under a page or program
  gets `DashboardOverlayCover` from `Session.dashboardCover(for:)` (#688): a full session-wide cover first,
  then the pane's own overlay. A HUD, a floating overlay and the scratch produce none.
  The page or program remains hosted in the deck.
- Place dashboard in `windowOverlayLayer`, never a body overlay.
- View-only requires all five gates:
  1. terminal hit testing off with a transparent click/highlight/enter layer above;
  2. `viewOnly` rejects first responder and hits;
  3. `deckInteractive` requires no zoom and no dashboard;
  4. an AppKit key catcher owns responder, handles arrows/Enter/Esc, and swallows all other keys;
  5. `focusActiveSession` returns while dashboard is active, preventing its roughly 12 by 0.03s
     retry from focusing a grid cell.
- Dashboard font uses transient per-surface `dashboardFontOverride`, never record/restore of
  `session.fontSize`. Compose override before session font, reassert on reload, and suppress CELL_SIZE model
  reporting while set. Auto uses `DashboardLayout.dashboardFontSize` with configured font or 13.0;
  fixed uses its value; untouched remains nil. On close, clear both primary and split overrides store-wide.
- Dashboard and terminal zoom are reciprocal: opening dashboard clears zoom; activating zoom closes
  dashboard. Reparenting grid cells necessarily resizes PTYs and sends SIGWINCH; view-only promises no
  input, not no process resize.

## Cursor defaults and focus

- Defaults load before user config and set `cursor-style = block` plus
  `shell-integration-features = no-cursor,no-title`. `no-cursor` prevents prompt DECSCUSR bar resets;
  `no-title` prevents abbreviated local cwd OSC 2 from overriding sidebar names. User/remote OSC titles
  still work, and OSC 7 is unaffected.
- `ssh-env` and `ssh-terminfo` are forced OFF after `ghostty_config_load_recursive_files`, so no user
  source including a `config-file` include can enable them: their wrappers call a `ghostty` CLI agterm
  does not bundle, and enabling either broke `ssh` outright (#463). The override reads the resolved
  packed bits back and restates all six flags, because ghostty re-parses the key from its defaults on
  every occurrence. Setting either is a silent no-op with no diagnostic: a report that it has no effect
  is by design, while a report that it still installs an `ssh` wrapper or breaks `ssh` is a regression.
- A one-shot local OSC 2 is cleared by the next prompt. Hold the shell with
  `printf '\033]2;X\007'; cat` to test; SSH works because it blocks the local prompt cycle.
- zmx replays each daemon's terminal title in the attach snapshot (since v0.8.0), so a Live reattach
  restores pane titles with no prompt. A label that changes after relaunch comes from split focus returning
  to the primary pane, which the snapshot does not save (PR #515 plan), not from a lost title (#1093).
- `liveFocus` is key window and first responder. The key gate is essential because AppKit retains one
  responder per inactive window. Observe all didBecomeKey/didResignKey events and reevaluate this window.
  Push directly from responder callbacks because AppKit has not updated `window.firstResponder` yet.
  Creation, attachment, and retry paths read live state, while `onFocusChange` tracks responder transitions,
  not window key state. Remove observers on destruction. Verify the solid/hollow cursor manually.
- `acceptsFirstMouse` permits left mouse only, so inactive-window clicks select a pane without permitting
  default right-click paste. Under `autoHideSidebarInactiveWindows`, reject first mouse because sidebar
  expansion resizes the surface mid-gesture and causes phantom selection; the next click selects.
- Before `mouse_scroll`, report the event position only when it differs from `lastReportedMousePoint`.
  This fixes stale/-1,-1 positions after keyboard activation without generating synthetic motion for every
  scroll packet in mouse-reporting TUIs.

## Process-global cursor

- Every hidden eager surface otherwise receives tracking and can call process-global `NSCursor.set`,
  causing issue #225 flicker, especially restored sessions and quick terminal.
- Gate both sides with `deckVisible`: install tracking areas only while visible, and guard `mouseMoved`,
  `applyMouseShape`, and `cursorUpdate`. Tracking alone is insufficient because hidden surfaces receive
  activation `cursorUpdate`; setter guards alone leave hidden mouse-report fan-out.
- On didBecomeKey, `reassertCursorOnActivation` for a visible, key-window, pointer-in-bounds surface because
  AppKit does not update the visible cursor automatically. Every `deckVisible` expression must exclude full
  overlay, scratch, persistent quick terminal, and that pane's own pane overlay coverage.
- `deckVisible` answers "am I the on-screen pane?", never "do I own this pixel?". Chrome drawn over a pane
  — the sidebar grab handle, an `NSSplitView` divider, a floating overlay's margin — still gets the pane's
  per-move `NSCursor.set`, which beats chrome setting the cursor on hover entry alone (#324). All four
  writers also gate on `ownsPointer`, a hit test against the window content view; it declines for chrome
  only, treating a hit on any surface as ownership so it can never silence the visible terminal. Do not
  replace either gate with the other.
- The split divider is decided BEFORE that hit test, by asking the pane's own `NSSplitView` whether the
  point is in its grab band. Every session's split is mounted at the full frame, so a window-down hit
  answers for whichever the deck stacked last, not this pane's — and a hidden entry's split reaches the
  divider column of the session that is on screen.
- Never gate `GhosttySurfaceView.hitTest` on `deckVisible` to fix that. Refusing while off-screen only
  promotes the hidden entry's own container, an `NSSplitView` or a pane view, to answer in its place: an
  `NSSplitView` whose subviews decline returns itself for its whole frame, `ownsPointer` sees a non-surface
  and declines everywhere, and the visible terminal loses every shape it paints. `alphaValue = 0` does not
  suppress hit testing and the deck never sets `isHidden`.
- Both dividers paint ↔ themselves: the sidebar handle from `onContinuousHover`, the split from
  `SplitProbeView`'s tracking area over the split, which covers both panes, so it repaints only inside the
  band and gates on the deck's `visible` minus any overlay or scratch.
- AppKit's own divider cursor rect stays live on a background session's split, which the deck hides by
  opacity only. The visible terminal's per-move writes mask it, so it surfaces only under a cover with no
  per-move writer: a session ask left ↔ stuck over the hidden divider's column.
  `SplitCursorRects` drops that rect while the probe's `deckVisible` is false and restores it when shown.
  Reproduce with two split sessions at different ratios.
- Chrome that paints its own cursor must re-assert per move and per drag tick, then again on the next
  runloop turn re-reading live hover state: a replacement lands after a synchronous `.set()` returns, and a
  deferred pass that captured hover instead strands the shape over live terminal.
- A native page's controls set their pointer per move through `pointer(_:)` (`PagePointer.swift`), on the one view that takes the
  click.
  `pointerStyle` and cursor rects lose to the page's text view, and two nested setters flicker.
  Hidden and covered pages get the moves too: ask the page (`takesPointer`, `viewUnderPointer`), never the window.
  What covers only part of a page (an ask, a divider, the sidebar handle) is asked per point in `isUnderChrome`; `takesPointer` is for the whole page.
  Only a real mouse shows this: hosted tests' synthetic events do not reach the hover tracking.
  Post `CGEvent` moves over a Debug window with a second session open and read `NSCursor.currentSystem`.
- WebKit 624 (macOS 26) forwards mouse moves to a covered web page through its own tracking observer, so a hidden
  session's page set the pointer over the page on screen (#1526).
  `HtmlOverlayWebView.takesPointer` stops it with the private `_setIgnoresMouseMoveEvents:`; a `hitTest` override
  cannot stop that observer.
  To test the switch on WebKit 626, send moves directly to the tracking observer of a visible page and count them in
  the page.
- Reproduce manually with stacked sessions and `printf '\033]22;crosshair\007'`. What libghostty asks for
  and what the divider paints are both verified by eye.

## OSC 52 clipboard

- Gate clipboard in host callbacks. Write carries `confirm` for `clipboard-write = ask`; read confirmation
  distinguishes OSC 52 / Kitty reads and writes from paste and list. Prompt only protocol reads and writes,
  never Command-V.
- `ClipboardPromptController` owns app-session-wide per-direction ask/allow/deny policy. Coalesce by
  requesting surface plus direction so separate surfaces cannot inherit one decision.
- Defer sheets to the next main turn because callbacks occur inside a libghostty tick and a modal loop
  would reenter it. Deny via `ghostty_surface_deny_clipboard_request`, which writes the protocol's denial
  reply and invalidates the request; completing with `confirmed = false` re-asks in an endless loop.
- A text read always completes, serving a zero-length `text/plain` when the pasteboard is empty: an
  `UNAVAILABLE` result never starts the request, so an OSC 52 reader would wait for a reply that never comes.
- A write keeps every representation (`NSPasteboard.PasteboardType(mimeType:)` mapping): the callback is
  void and core reports `DONE` right after it, so a dropped representation is a false success.
- Reads and writes follow the callback's clipboard location through `GhosttyCallbacks.pasteboard(for:)`:
  selection (`copy-on-select = true`, OSC 52 `s`) is a private pasteboard named for the bundle id, as in
  Ghostty.app, so selecting text never replaces the system clipboard. Primary stays on the general one,
  because an OSC 52 `p` write reaches the embedder although `supportsClipboard` reports none.
- Default ungated writes are synchronous so a same-tick read sees them. Read defaults to ask; write defaults
  allow and can be changed in agterm `ghostty.conf`.
- Deferred completion captures `GhosttySurfaceView`, then rereads its live surface. If a pane closed while
  the sheet was open, skip completion rather than use the freed raw pointer; freeing already discards the
  request. Keep request state `nonisolated(unsafe)` under the same lifetime check.
- AppKit dialog behavior is manual-only; unit-test `ClipboardPromptPolicy`.

## GhosttyKit

- `scripts/setup.sh` builds upstream `ghostty-org/ghostty` at `GHOSTTY_REV` using
  `zig build -Demit-xcframework=true -Dxcframework-target=native`, after applying
  `scripts/ghostty-patches/*.patch`, then runs the patches' Zig tests before staging anything.
  That directory documents each backport, its tests and its removal.
- `GHOSTTY_REV` is `83fb956` (v1.4.0, 2026-10-27), a plain reproducibility pin carrying upstream's
  hidden-surface GPU release.
  It sat at `4dcb09ada` (2026-04-30) from June while later builds blanked scrollback on a font-size
  increase; upstream fixed that and the case was re-verified by hand before the bump. Re-test the
  font-increase case when moving it, and check `minimum_zig_version` in `build.zig.zon` against
  `ZIG_FORMULA`, which zmx shares: the compiler is part of zmx's stamp and cache keys, so a jump
  rebuilds zmx too.
- ghostty and zmx reach packages whose own manifests name codeberg.org, which agterm must not use (`CLAUDE.md`).
  `scripts/ghostty-patches/0007` and `scripts/zmx-patches/0016` list each one in the root `build.zig.zon` under
  the same hash and another URL, and zig then never asks for the nested one.
  The entry must not be `.lazy`: zig 0.17 replaces a lazy entry with the nested URL.
  A pin move that changes a hash brings codeberg.org back with no error while the site answers.
  So after a move, before anything is staged from it, run `scripts/setup.sh --zmx-only`, `scripts/setup.sh` and
  `scripts/setup-ios.sh` in that order, each with its own new `ZIG_GLOBAL_CACHE_DIR` and with a
  `DYLD_INSERT_LIBRARIES` library whose `getaddrinfo` refuses codeberg.org.
  A matching stamp makes a script exit without building, and a shared cache hides a package one manifest lacks.
  `zig build --fetch=needed` is not enough: it skips lazy packages and whatever their manifests name.
  Start the scripts with Homebrew's `bash`: macOS drops that variable from `/bin/bash` and `env`.
- `.ghostty-build-stamp` records the revision and patch digest the staged artifacts came from
  and is what decides a rebuild.
  Presence alone would serve an xcframework built from a different rev silently, so a `GHOSTTY_REV`
  change costs everyone exactly one libghostty rebuild and nobody keeps a stale core by accident.
- Setup stages the xcframework and `zig-out/share/{ghostty,terminfo}`. All are ignored build artifacts.
- Link the xcframework with `embed: false`; embedding breaks non-Developer-ID signatures.

## Callbacks

- `GhosttyCallbacks` is `@unchecked Sendable`, not `@MainActor`. C closures capture nothing and reach
  `GhosttyApp.shared`. Copy `char*` before hopping; every main-actor touch uses
  `DispatchQueue.main.async`.
- Wakeup coalesces through an `OSAllocatedUnfairLock` into one main-queue `ghostty_app_tick`. Painting is
  libghostty's own render thread, not an app callback: the embedded apprt cannot emit
  `GHOSTTY_ACTION_RENDER`, so agterm handles no draw action. Never restore the rejected continuous 120Hz
  poll or use `assumeIsolated`.
- `close_surface_cb` only recovers the view and dispatches; it never frees synchronously.
