---
paths:
  - "agterm/AppActions*.swift"
  - "agterm/AppDelegate+DockMenu.swift"
  - "agterm/agtermApp*.swift"
  - "agterm/Views/Palette.swift"
  - "agterm/Commands/KeyboardMonitor.swift"
  - "agterm/Views/SessionSwitcher.swift"
  - "agtermCore/Sources/agtermCore/PaletteCatalog.swift"
  - "agtermCore/Sources/agtermCore/RecencyStack.swift"
  - "agtermCore/Sources/agtermCore/Fuzzy.swift"
  - "agtermUITests/SplitUITests.swift"
  - "agtermTests/DockMenuTests.swift"
---

## Menu bar and actions

- agterm ▸ Check for Updates… sits under About Agterm and is enabled by `UpdateController.canCheck`, Sparkle's
  `canCheckForUpdates` mirrored through KVO: off in a build without an update feed and while a check runs, on
  again while a menu check shows its progress. The title-bar icon shares it; `update.check` has its own busy rule
  (control-api.md).
- `@MainActor AppActions` shares nontrivial behavior among titlebar/footer, menu, palette, and control:
  placement, directory picking, split/focus, and font. Trivial toggles may call their owner directly.
- **`Action.isEnabled(in:)` is the single owner of menu enablement.** Every menu item backed by a
  palette row spells its `.disabled(…)` as that predicate, the palette row renders inert on it, and a
  `keymap.conf` alternative dispatches through it in `ActionRunner.run(_:in:)` (see [[keymap]]), so the
  three cannot drift. It layers `isVisible(in:)`, then the modal cover, then the presence terms
  (no active session, no current workspace). Add a term to `ActionContext` and the predicate; never to one
  item's `.disabled(…)`. An action's own `AppActions` method keeps its guard as well — belt and braces, not
  the contract.
- Window modal covers include terminal zoom, the dashboard, picks, and GUI asks. Terminal asks use
  session/pane input ownership; see [[control-api]] for priority and lifecycle.
  Close Session, both reloads, the three font sizes, Toggle Full Screen and Toggle Terminal Zoom carry no modal term
  (⌘W is how a cover is dismissed); Dashboard carries every cover but its own grid, its item being that
  grid's escape hatch. Use `menuButton` on a menu label to share dispatch, shortcut and enablement.
  Route agterm menu shortcuts through `MenuContext.dispatch` so KeyboardMonitor tracks the press
  before the action changes focus. Native AppKit items stay outside that path.
  Keep Close Session's window fallback, the synchronous Attention and Snoozed toggles, and Reload Page's
  conditional shortcut explicit. Reopen Closed Item leaves ⌘Z to `KeyboardMonitor` so text fields keep Undo.
  The launchers have no palette rows. Window rows check live enablement like
  other actions. If only one window remains, an existing Delete Window row becomes inert and Return
  leaves the palette open.
- `isVisible(in:)` stays WIDER than `isEnabled(in:)`: the palette lists Rename Session with no session and
  renders it disabled, and `runItem` neither runs nor dismisses it. Do not narrow `isVisible` to match the
  menu — that deletes rows users search for.
- **`PaletteItem.isEnabled` is a closure over live state, never a flag captured when the list was built.**
  `filtered` refreshes only on appear, query and mode, so a snapshot goes stale under an open palette: a
  session exits, a pending close expires, control mutates the tree. The row asks it during body evaluation
  and `runIfEnabled()` asks it again at the keystroke, returning whether it ran, so an inert row cannot close
  the palette on a keystroke that did nothing. A row that ran closes it unless the mode `keepsOpenOnRun`.
  `PaletteItem.indicator` is a closure for the same reason: a session row reads its live `agentIndicator`
  in the row body, so an agent finishing under an open ⌃P or attention palette updates its glyph.
- `toggleQuickTerminal` gates on all `uiActionsEnabled`, including terminal zoom and dashboard.
  Control drives `QuickTerminalController.shared` directly, there being one panel per app. The titlebar
  button is replaced by dashboard chrome, which hides an open quick terminal before showing the grid.
- Every new action must satisfy the control contract in [[control-api]]: protocol, dispatch and CLI.
  Do not restate per-action audits here.
- File ▸ Attach Remote… picks among `remotes.conf` entries (`destination [label]`, parsed by
  `parseRemotesConf`) other than this Mac (`RemotesWatcher.others`, [[control-api]] `remote.list`) in the window
  picker, skipping the question for a single entry, and is disabled when no other entry is left
  (`ActionContext.hasRemotes`). It is `Action.attachRemote`, default
  Command-Shift-R, with a palette row. `RemotesWatcher` re-reads on file and directory events
  and banners once when an edit turns a clean file into one with bad lines or an unreadable one,
  because SwiftUI rebuilds `Commands` on its own schedule and a read in the menu body would go stale.
  `AppActions.attachRemote()` composes the existing `remoteTree`, window picker and `attachRemoteGroup` (a
  top-level pick) or `attachRemoteSession` (a companion) through `RemoteAttaching`, so it adds no control
  command: `zmx tree` + `pick` + `zmx attach [--companions]` already script it. A HUD over the starting
  session shows the ssh waits and a failure, the latter hiding itself after `remoteAttachErrorSeconds`;
  a partial group attach moves the failure to the new parent row, and a window with no session or a parent
  row already gone falls back to `notifyCommandFailure`. `RemoteAttachHud` opens only into an empty slot, its own
  panel, or an error panel an earlier one left: another operation's progress or a script's HUD stays, and the
  failure goes to the notification. Paste reuses it for its copy panel
  with a longer time, since a copy may outlast an attach.
- File ▸ Edit Remotes… (palette row, cannot be bound) follows Reload Config and opens `remotes.conf` in the
  editor overlay through `AppActions.editRemotes`, writing `ConfigPaths.starterRemotesConf` only then: a launch never
  creates the file. It has no Reload twin, since `RemotesWatcher` follows the file, and no control command, by the
  Edit Keymap exemption in [[keymap]]. The overlay is local, so it edits this Mac's file over a remote row too.
  It and the other three Edit items need `hasActiveSession` and are `terminalOnly`: a page holds the overlay slot
  their editor opens in.
- File ▸ Attach Remote Attention… (`attach_remote_attention`, default Command-Option-Shift-R) is the same flow under
  `RemoteAttachScope.attention`: only sessions reporting a status, in `attentionRank` order and inside a rank each window's
  top-level sessions before its workspace sessions, companion labels named from the full listing.
  It shares Attach Remote's enablement and `localOnly`.
  The four host actions sit between two dividers in File; Detached Sessions… stays with Open Recent.
- File ▸ Open Remote Window… uses the same host list and picker, then a second pick of the Mac's open windows
  when the host is a Mac with several (`AppActions+RemoteAttach`, `RemoteOriginWindow`); one window or an
  agterm-server host asks nothing. `window remote open --origin-window` is its control twin.
- File ▸ New Remote Session… (`new_remote_session`, keyless) follows Attach Remote… with a palette row and shares its
  enablement plus `localOnly`. `AppActions.newRemoteSession` captures the destination before `pickRemote`, asks a
  Mac with several windows which one, then calls `RemoteAttaching.createRemoteSession`, the creator
  `session.remote.new` runs, with failures in the Attach Remote HUD.

- File ▸ New Top-Level Session (`new_root_session`, keyless) follows New Session, with a palette row, through
  `AppActions.newRootSession`, which shares New Session's path into the root. `ActionContext.hasRootWorkspace` disables it
  in a server window whose owner has no root. Focus items read `ActionContext.focusNoun`, "Top-Level Sessions" while the
  active container is the root, and the focus editor lists a disabled root row for a rootless owner.

- New Companion (`new_companion`, keyless) sits beside Duplicate Session in the row menu and the Session
  menu, with a palette row. On a remote row it asks the origin through `RemoteAttaching.createRemoteCompanion`,
  showing the two ssh waits in the Attach Remote HUD.
- Duplicate as Companion (`duplicate_companion`, keyless) follows it in both menus, with a palette row; it is in
  `terminalOnly` and takes the same remote route. `AppActions` reaches the local planner through
  `CompanionDuplicating`, which `ControlServer` implements, so the GUI and `session.companion.duplicate` share one
  planner; a refusal shows in a timed `RemoteAttachHud` over the session, falling back to `notifyCommandFailure`.
- Convert to Companion (`convert_companion`, keyless) follows Duplicate as Companion in both menus, with a palette row;
  a top-level page takes it too. `ActionContext.activeSessionIsCompanion` disables it; a server window's row is
  converted by its server and a row attached from another host by its origin.
  `AppActions.convertToCompanion` shares `AppStore.convertToCompanion` with `session.companion.convert`, and a
  refusal reaches the same timed HUD Duplicate as Companion uses.

## Dock menu

- `applicationDockMenu` exposes New Session, New Window, Quick Terminal, Dashboard, captured-window MRU
  sessions, and attention ordering.
- New Window alone is app-scoped (Discussion #313): capture nothing, call
  `newWindowFromDock()`, enable only when `actions != nil`, and explicitly unhide/activate.
  Do not mark it always enabled before the action hub is wired. Require `openWindow` before persisting an
  open entry. Menu and palette New Window retain modal gating.
- Other items capture store and window ID at build time. Recheck per-window modal/controller state, raise
  that window, synchronously publish it frontmost, then dispatch. A stale closed/modal item is inert;
  dashboard built open may close it, but one built closed becomes inert if it opens before invocation.
- `NSMenuItem.target` is weak and AppKit sends nil sender. Retain closure targets until the next rebuild,
  invalidate old targets first, and capture session IDs rather than `Session` or surfaces.
- Selection uses the pre-reset indicator returned by store selection and reveals pane tags only for
  blocked/completed. Active and idle use ordinary focus.
- `navigableRecentSessions`, excluding current and capped by `SessionSwitcher.maxCandidates`, supplies
  visible-scope MRU entries. Hosted coverage uses `make test-app`, isolated state/socket variables, and
  `AGTERM_HOSTED_TESTS=1`; never add that sentinel to the UI-test scheme. Dock actions compose existing
  control capabilities.

## Menu organization and shortcuts

- View contains display state: font/theme, sidebar and workspace expansion, flagged/focus controls,
  split/scratch/find/quick terminal, and fullscreen. Navigate contains palettes, session/attention
  stepping, pane focus, and Dashboard. File UI tests against the menu that owns the item.
- Workspace focus controls are mode-agnostic because membership applies when tree mode returns.
  Expand/Collapse Workspaces and Collapse/Expand Workspace need workspace ROWS
  (`ActionContext.sidebarShowsWorkspaceRows`): the ordinary tree or the flagged tree, not the flat flagged list.
  Previous/Next Workspace keep the narrower `sidebarShowsWorkspaceTree`, since `navigateWorkspace` steps the
  focus projection and would land on a workspace the flagged tree has no row for.
  An init call that omits `sidebarShowsWorkspaceRows` takes `sidebarShowsWorkspaceTree`, which is what keeps
  the `agterm-linux` fork's fold commands visible.
- Dashboard uses Command-Shift-G, `Action.dashboard`, and `toggleDashboard`; it toggles an MRU,
  auto-sized grid unless terminal zoom is active. Share `dashboardMembers` with control.
- View ▸ Hide/Show Overlays, the palette's Toggle Overlays, the optional title-bar button and `toggle_overlay`
  run `AppActions.toggleOverlays` over `Session.displayedOverlaySlots`: the session-wide slot and the panes on screen, the
  scratch alone while it is up, never one another Mac presents. `session.overlay.toggle` without `--pane` takes every slot. The item's title follows the
  same slots; it is enabled through `ActionContext.activeSessionHasOverlay`.
- File ▸ Files (`open_files`, no default key) runs `AppActions.openFiles`, whose control twin is `session overlay open --folder`; the
  command takes a folder and never looks for one. A refusal shows in a HUD on the session. See [[control-api]].
- View ▸ Reload Page (`reload_page`, default Command-R) reloads `Session.reloadablePage`, the topmost page unless
  an ask covers the focused pane, through the toolbar's `HtmlOverlayRegistry.reload(.current)`; its control twin is
  `session overlay reload --current`. It is enabled through `ActionContext.activeSessionShowsPage`, which the
  quick terminal holding the keys also clears. The item carries its chord only while enabled and no palette is open
  (`ownsPageReloadShortcut(in:)`), keeping ⌘R available to the terminal. `ActionRunner` applies
  the same palette rule to the key monitor, because a page can hold first responder under an open palette.
- The View menu carries no fullscreen item of agterm's own, and `toggle_fullscreen` rides the key monitor
  rather than a menu shortcut; see [[windows]]. It remains rebindable and control-drivable.
- Font shortcuts call libghostty binding actions on the key window's first-responder surface, falling back
  to the active session, unless an HTML page owns the keys, which steps that page's size factor ([[control-api]]).
  Persistence still flows from cell-size callbacks.
- `shortcutGlyph` delegates to host-free `Keymap.glyphHint`. Use it for palette hints and the ten built-in
  toolbar/sidebar tooltips so rebinds update both. This visual text is keep-in-sync exempt.

## Search

- `Action.toggleSearch` defaults to Command-F and drives the focused surface's `start_search`.
  A search whose surface goes off screen keeps its query, and its bar returns with the surface.
  Command-F on another terminal meanwhile replaces it; each search callback checks that its surface still owns the search.
  View > Find and the palette read its configured equivalent.
- `START_SEARCH` toggles: if this session's bar is visible, send `end_search`; otherwise open, seed the
  returned needle, and focus. `END_SEARCH` clears all four ephemeral fields and refocuses the terminal.
  TOTAL/SELECTED convert negative `ssize_t` to nil. Copy callback strings before the main-actor hop.
- Wire all four callbacks through `wireSearchCallbacks` for main, split, and scratch. Surface methods are
  thin binding-action wrappers; `AppActions` owns GUI needle/navigation/end behavior. The same session
  state and `searchDisplayText` back `session.search`.
- What is on top owns Command-F. `AppActions.coverTakesSearch` runs before the close branch: the quick terminal
  holding the keys, or `Session.visibleCover` (a shown page or program overlay over the shown scratch or the focused pane, full or
  floating), takes the key, so the terminal behind never opens or closes its bar. A text or markdown page
  opens or closes its own Find unless an ask covers it; every other cover does nothing with it.
  On a page session Find is enabled only for such a page (`Session.searchablePage`).
  A HUD is passive and a pane overlay on the other pane of a split
  covers nothing the user types into, so neither takes it.
- While a session panel is the visible cover, the pane focus actions and ⌃1/⌃2 move between its panes, titled by the
  panel's axis; Close Split keeps acting on the session's own split.
- Scratch is searchable. With no cover on top, `searchTarget` checks the scratch FIRST, then the focused surface,
  so the scratch above a split pane's overlay keeps Command-F. Its own overlay is a cover and takes the key.
- On scratch exit, clear search only when `searchSurface === scratchSurface`; pane-owned search survives.
  Split/primary teardown follows the same ownership rule, and every pane close leaves the keyboard in a Find field
  still open on the survivor (`AppActions.findHasKeyboard`), a hidden survivor included.

## Split panes

- `isSplit` means both panes are shown, `hasSplit` means the second shell exists, `splitAxis` chooses
  left/right or top/bottom, and `splitFocused` chooses focus. Split title/cwd feed focus-aware display name
  and focused cwd based on `splitFocused`, even hidden.
  `effectiveCwd` remains primary and seeds new terminals; a custom command's `AGT_SESSION_PWD` resolves
  through `cwd(for:)`. `activeSurface` follows focus.
- Creating a split focuses right. Hiding retains both shells and shows the focused pane maximized;
  reshown splits preserve focus. `closePrimaryPane` promotes right into primary with cwd/title/foreground
  command; `closeSplitPane` keeps primary when both exist and otherwise closes the session.
  `focusAfterReparent` restores focus after the surviving view changes host.
- Pane focus actions, menu/palette, and `session.focus` gate on `hasSplit`, not `isSplit`, so they also swap
  the maximized hidden pane; over a session panel they gate on its second pane. KeyboardMonitor uses physical Ctrl-1 and Ctrl-2 as fallbacks when
  no binding matches and consumes the fallback even when no split exists.
  Focus Left Pane and Focus Right Pane are disabled while the quick terminal holds the keys; `session.focus` still works.
- Swap Panes is a role-and-view exchange, exposed through View, the action palette, and `session.swap` with
  no default shortcut. It gates on `hasSplit`, including a hidden split, and stays available under terminal
  zoom and the dashboard. Focus follows the terminal; axis and ratio stay with the layout.
- The store exchange keeps each terminal's pane-owned state together: surface role, cwd/title, live and
  pending foreground command, restore pin and pending restore command, creation command and wait policy,
  pane overlay model/surface/exit code, and status ownership. Host identity must resolve from the current
  surface occupant before any public swap entry point is added.
- Persist each pane cwd and the 0...1 primary-pane `splitRatio`. `SplitRatioAccessor` is an unconditional
  background representable on primary, introspects `NSSplitView`, retries until its axis extent exists, observes
  `didResizeSubviews` but writes only during a drag, and debounces save by about 0.4 seconds. Regular saves and quit flush also persist it.
  It re-applies the stored ratio whenever the split's safe-area inset or axis length changes, because
  SwiftUI's own redistribution leaves the primary pane at zero after one large shrink (#691).
- Double-clicking the divider restores `splitRatioDefault` through the same `applyRatio` path as
  `session.resize`, persisting immediately rather than through the drag debounce. AppKit offers no hook:
  `NSSplitView`'s own double-click collapses a pane through the delegate SwiftUI owns. One shared
  `SplitProbeView` monitor, installed with the first split and removed once the last probe leaves its window
  (a probe freed without that callback leaves it installed, passing every event through an empty weak
  claimant table), sees the second click
  after the first one's drag-tracking loop ends, so dragging is unaffected; consume that press and its
  release so neither starts a drag nor reports a phantom button-up. The target is `dividerOwns`, the band
  already used for the resize cursor, so the gesture claims no pixel that could have selected a word.
  `clickCount == 2` also matches a re-grab after a nudge-drag, so require the divider not to have moved
  since the previous press.
- `SplitRatioAccessor` masks only the compact-titlebar divider overrun. At 30pt compact height, SwiftUI
  padding lies inside the safe-area band and AppKit expands `NSSplitView` full height; normal 48px mode is
  already bounded. Compute the live overrun and apply a CALayer mask, removing it at zero.
  Do not use SwiftUI mask/clipping because it reflows and loses the terminal's top row; do not use an
  opaque cover because it breaks translucency. Key each `HSplitView`/`VSplitView` identity by session and
  keep the terminal surface identities stable when changing axis.
- That full-height compact split's pane hosts consume the native top inset, which a hidden deck entry
  reads as 1pt against 32pt shown: its opacity-0 wrapper sits at the deck top. Every switch therefore
  resized both panes by about 2 rows and showed a stale frame under the titlebar. `DeckPaneInset` lays
  every pane out from `terminalDeckTop` instead, and the probe's top/bottom inset uses the same value.
  A split pane's host applies the native inset with the toolbar hidden too, so a zero deck top gets no exception.
  SwiftUI still moves a hidden top/bottom divider when the native inset flips, so that change stays a
  re-arm trigger and leaves a one-frame divider jump on show. Moving the content below the band
  removed every resize but made the compact toolbar look taller, which was rejected.
- Sidebar icon follows `hasSplit` and `splitAxis`. The titlebar has seven accessibility states: `none`,
  `both`, `left`, and `right` for the left/right symbols, plus `both-horizontal`, `top`, and `bottom` for
  the top/bottom symbols. A shown split fills both halves; a hidden split fills the visible primary or
  split half on its current axis.

## Close and reselection

- Command-W dismisses a window pick or GUI ask, or the terminal ask that owns input. Ask dismissal
  returns `escaped`, as with Esc; input ownership is defined in [[control-api]].
  Then come the quick terminal (un-zoom, then hide), terminal zoom,
  dashboard, session overlay, the overlay of the shown scratch or else of the focused pane (`topmostOverlayPane`;
  a sibling's overlay does not intercept), and the scratch. Only then close the active session, or the window when no session remains.
  Keep cover checks before the active-session lookup; a sessionless window can still show a modal.
- The panel's two rungs read `holdsKey`, not `isVisible`. A PINNED panel (a control `quick show`) stays on
  screen without owning the keyboard, and Command-W in a terminal window must then close that session
  rather than reach past it to the panel.
- The menu item diverts to a plain `performClose` when the key window is not an agterm terminal window —
  Settings, the About panel, an open/save panel — because `applyCloseSessionChord` takes ⌘W off the stock
  File ▸ Close item and nothing else would close them (issue #401). `WindowRegistry.contains` is the
  predicate, as in `KeyboardMonitor`, EXCEPT for `QuickTerminalPanel`: it is unregistered too but it is
  a cover, not an auxiliary window, and being borderless it has no close button, so `performClose` would
  only beep and the ladder's own panel rungs would never run. A `nil` key window still runs the deck sequence: with every
  window minimized the equivalent still dispatches, and `performClose` on nothing would make ⌘W silently
  no-op. The divert is gated on `close_session` still holding ⌘W, the same condition
  `applyCloseSessionChord` splits on: rebound off it, the stock item takes the chord back and the
  auxiliary window closes itself, so the new chord keeps its labelled meaning.
- All active-session close paths use host-free `closeReselectionTarget` (Discussion #147). Prefer the most
  recent survivor in three widening scopes: same workspace intersected with `navigableSessions`, all
  navigable sessions, then the whole tree. Build scopes from the post-removal tree; soft close retains
  recency until grace finalization for undo.
- This preserves the current workspace when possible, remains inside flagged/focused views while they
  contain survivors, and lets `disableFocusIfSelectionOutsideSet` reveal a whole-tree fallback while
  preserving membership.
- If MRU is empty, narrowed modes use `nearestInScopeTarget` over flattened sidebar order; the flat and plain
  flagged lists first walk the saved `flaggedOrder` from the closed id's slot (`nearestInSavedFlaggedOrder`),
  so every caller passes the closed id; unfiltered tree uses the sole `reselectionTarget` caller. Do not choose the first flagged row because it destroys locality.
  Closing the last flagged session widens to the whole tree rather than leaving no terminal. Every scope leaves out
  snoozed sessions the sidebar hides, so the walk goes through the scope whenever one is hidden, and a window whose
  remaining sessions are all hidden is left with no selection; ⌘W there does nothing.
- Workspace removal uses `workspaceRemovalTarget`: most recent visible, then first visible, then positional.
  Preserve `softCloseSessions.removedBeforeActive` for fallback index adjustment. The named
  close/reopen/filter tests in `AppStoreCloseReselectionTests` pin these scopes.
- Delete Workspace centralizes confirmation in `AppActions.deleteWorkspace(_:in:)`, then removes surfaces,
  recency, and reselection. Row menus pass their own store because right-clicking a background window does
  not raise it. Menu/palette target active workspace and enforce `uiActionsEnabled`. The last named workspace may go; the root stays.

## Navigation

- Previous/Next Session default to Option-Command-Up/Down; First/Last have no hotkey. Avoid bare
  Command-arrows because menu equivalents shadow caret navigation in rename, palette, and settings fields.
  Option-Command-Left/Right remains pane focus.
- `navigateSession` uses `navigableSessions`, wraps previous/next, selects ends for first/last, chooses
  first on nil/invalid selection, and no-ops when empty. Menu, palette, and `session.go` share it.
- Previous/Next Workspace are the level above: `navigateWorkspace` steps `currentWorkspaceID` through the
  named `visibleWorkspaces`, never the root, and lands on the target's FIRST session, so the keybind, the palette row and
  `workspace.go` mean one thing. Keyless, tree mode only, and it reveals a landed pane off the step's
  captured indicator exactly as plain session nav does. **Collapse is not a navigation filter** —
  `navigableSessions` and `navigateWorkspace` both ignore `isExpanded`, and adding a term to either would
  silently rewrite where every existing keystroke, `session.go` call and Ctrl-Tab candidate lands.
- Only Previous/Next Visible Session skip sessions inside folds within `navigableSessions`. Use the coordinator's
  expansion mirrors while shown. While hidden use saved folds, treating the sole focused workspace as open
  only under `showsOrdinaryTree`. Flagged layouts never nest companions. Both steps start at the first
  eligible session when there is no selection in scope.
- Previous/Next Window are the level above THAT, and the only navigation pair keyed on the library rather
  than a store: `WindowLibrary.navigateWindow` steps the open windows in library order, wrapping, and raises
  the target. Keyless, and live in either sidebar mode — a window has no sidebar row for flagged mode to
  hide. `ActionContext.canStepWindows` is the enablement term, so one open window disables rather than
  no-ops. Menu, palette and `window.go` share the one step. The raise and the frontmost publication follow
  [[windows]]: `WindowRegistry.raise` directly, never the `openWindow` hub, and `takeFrontmost` explicitly,
  because the key monitor fires this from the quick terminal with agterm inactive.
- When selection moves, GUI callers reveal a captured blocked/completed pane; unchanged plain navigation
  only refocuses, preventing a one-item wrap from resetting split focus. Modal focus guards still apply.
- Attention navigation defaults to Control-Option-Up/Down, includes blocked/completed (plus active under
  `attentionIncludesActive`, see [[settings]]), wraps, and excludes current. If it finds no other target, GUI callers may use the current live indicator solely to
  reveal its tagged pane. Control changes selection only.
- Under `attentionNavigationAcrossWindows` the GUI step walks windows in library order and each window's
  `navigableSessions` in sidebar order, skipping a window `uiActionsEnabled(for:)` refuses. The attention
  commands then stay enabled without an active session, so an empty window can step out. A target in
  another window goes through `selectAttention` one main-queue tick later, as the attention palette does;
  a same-window target selects at once. `session.go` never crosses windows.
- `revealActiveBlockedPane` focuses right only while the split exists, realized or not,
  explicitly chooses primary for left/nil, and shows/focuses scratch. Promotion retags right to left.
  Idle/active never change pane or dismiss scratch.
  Plain visits (session/workspace navigation, session palette, sidebar, Dock recents, Snoozed) pass `keepingChosenPane`:
  a hidden split keeps the pane chosen since the status asked for one (`Session.keepsChosenPane`),
  and a scratch over it while the status is on the other pane.
  A new completion or block ends the choice; a repeated block of the same pane does not.
  Viewers tell the two apart by the origin's `PresentationStatus.attentionSince`, across a reconnect or a swap too.
  An explicit pane pick goes through `Session.choosePane`; a reveal writes `splitFocused` alone.
  A hide counts only for whoever asked for it: a layout from another Mac and a split relayed with
  `--attach-pending` record none, and a hide sent to another host counts once that host confirms it;
  until the answer the pane is only held (`Session.choiceByHiding`).
  Navigation, palettes, sidebar, Dock menu, titlebar attention, and auto-follow share it.
- Sidebar selection expansion/scroll makes the target visible. Spatial navigation is distinct from MRU
  Ctrl-Tab and fuzzy Ctrl-P.
- Back/Forward (`session_back`/`session_forward`, Command-[ / Command-]) walk the store's in-memory
  `NavigationHistory`, browser-like: a user move truncates what is ahead, and Back from an unrecorded move
  returns to the last recorded visit. Recording is opt-out at the mutation seam (`recordsHistory` on
  `selectSession`, `addSession(select:)` and the reopen/undo rebuilds), defaulting on; every control caller
  passes false, as do auto-follow and the store's own reselections, so an agent's selects never add steps.
  GUI create, reopen and undo record once from the selection they replace; in a remote window only create does,
  since its reopen and undo never select.
  The step itself selects without recording and moves the cursor, through `navigatePlain`; closes prune.
  `ActionContext.canGoBack`/`canGoForward` are the enablement terms, and `session.go --to back|forward` the
  control twin.

## Palettes, rename, and switcher

- `PaletteController`/`CommandPalette` consume `paletteActions`, `paletteSessions`, and host-free
  `fuzzyScore`/`paletteSearchKeys`. Store the visible results in state on query/mode changes so rendering
  and Enter target cannot diverge; sort by score then title. Built-in palettes match label plus subtitle;
  caller-supplied pickers never match the subtitle, so its consequence text cannot filter a safe row out
  and leave a destructive one preselected; they rank through `pickRank`, label plus hidden `search` text. Ctrl-P opens sessions; Ctrl-Shift-P opens actions.
- An empty query skips ranking in five cases: attention mode, ⌃P sessions, Go to Snoozed… (soonest return first),
  the two membership editors, and a caller-supplied picker. All keep their source order, because every row scores 0 and the tie-break would
  re-sort A→Z and replace the row Return runs. ⌃P's source order is `AppStore.listOrdered`: A→Z by label,
  each parent followed by its companions. Every other palette lists everything A→Z.
- Go to Snoozed… (`PaletteMode.snoozed`) lists every open window's snoozed sessions; Return opens, waking a hidden one
  (a showing session keeps its snooze), ⌥Return
  opens the actions menu for the highlighted row, rechecked by id and owning window when it runs, and is consumed
  before the field's `onSubmit`. Navigate ▸ Snoozed (N), the titlebar popover and the palette share one actions set
  (`AppActions+Snooze`): Unsnooze, Snooze for ▸, Wake Mode ▸, named for the parent on a companion its parent hides.
  The Navigate submenu offers the actions only; the popover opens on click.
  The six presets and `go_to_snoozed` are bindable actions without default shortcuts enabled through `ActionContext.hasActiveSession`
  and `hasSnoozed`.
- Flat session lists title a companion `parent › child` through `AppStore.listLabel(for:)`: ⌃P, ⌃Tab, the
  attention palette, both titlebar popovers, the Dock menu, dashboard captions, the flagged editor and every
  flagged layout. The sidebar tree, rename and Copy Name keep the bare `displayName`. The Attach Remote picker
  builds the same label from its listing (`remotePickItem`), with the bare name when the parent is not listed.
- Edit Flagged Sessions (`.flaggedEditor`) lists every session of the frontmost window in tree order, focus-hidden
  ones included; Edit Focused Workspaces (`.focusEditor`) lists every workspace. Both are `keepsOpenOnRun`:
  Return or a click toggles the row through `setFlag`/`setFocusMembership` and the palette stays open on the same
  query, order and highlight, and a click moves the highlight first so the next Return hits that row. Each row
  captures its id and store, never the active session, and reads membership live through `PaletteItem.mark`.
  Focus membership follows [[sidebar]]. One deferred opener per editor serves the palette row, the
  keymap, the View menu and the flagged empty-state link; opening them is keep-in-sync exempt like every palette,
  `session.flag` and `workspace.focus` being the scripted forms.
- Attention mode lists every open window's non-idle sessions (`WindowLibrary.attentionAcrossWindows`),
  ordered blocked, active, completed and then newest `statusChangedAt`, with nil last, as one combined
  sort. Items carry a subtitle naming the window once more than one is open, and `isEnabled` asking the OWNING
  window's modal gate. A pick defers `AppActions.selectAttention` past the palette's close, which raises
  another window before selecting. Typed queries use fuzzy score.
- Open attention through `show_attention` (Ctrl-Shift-I), Navigate > Go to Attention, or Show Attention
  in the action palette. The titlebar bell opens a popover, not this palette. Palette opening is
  keep-in-sync exempt.
- Every session list draws the status glyph TRAILING, as the sidebar does, with per-call color/shape
  through the sidebar's helpers and nothing for idle: ⌃P, attention, the session editor, Ctrl-Tab, both
  titlebar popovers, and a pick whose items carry status (Attach Remote).
- Ctrl-J/Ctrl-K move the selection through `CommandPalette.selectionStep`, which resolves the key with
  `chordKey` from `NSApp.currentEvent`; `KeyPress` carries only the typed character, which is not `j`/`k`
  on a non-Latin layout. See [[keymap]] for the layout rule.
- Keep the next-runloop `fieldFocused = true` retry: button-opened palettes otherwise lose first responder,
  even though no current titlebar button uses this path.
- An open palette owns its window's keyboard: `focusActiveSession` checks `palette.mode`, `focusCover` and both
  surface focus retries check `GhosttySurfaceView.paletteOwnsFocus`, a search bar appearing under it leaves the
  field alone, and closing the palette refocuses the cover.
  Keep it out of `pickOwnsFocus`, which also sets `deckActive`, gates the mouse and hands focus to an ask.
- A pane exit refocuses only when its session was selected or the selection moved, and `focusAfterReparent`
  stops on `hiddenInDeck`: a hook selecting another session mid-retry must not have the keys pulled back.
- Rename actions post begin-edit notifications; the Coordinator edits the selected row asynchronously after
  palette dismissal. `renamePending` suppresses terminal focus restoration for about 0.6 seconds.
- Ctrl-Tab snapshots `sessionRecency` and cycles without reordering until commit. Limit candidates to 10
  while retaining 100 history entries. Persist optional recency, drop stale IDs, and float restored
  selection on load (#110).
- Use the shared `KeyboardMonitor` for Ctrl-Tab, reverse, Esc, and release-to-commit.
  The overlay has no focusable control, so terminal first responder remains.
  Any window losing key cancels it: a Control release elsewhere never reaches the monitor, and the next modifier
  event would commit a stale pick.

## Titlebar popovers

- Keep clock and bell popovers in `WindowContentView+RecentSessions` so `WindowContentView.swift` remains
  below 1000 lines. They use
  `SessionPopoverRow`: trailing status glyph, hover selection color, full-row hit target, terminal
  background, and chrome text.
- Clock lists up to `maxCandidates` recent visible sessions excluding active and enables only with at
  least two sessions. Selection records activity, selects, and focuses.
- Bell lists all non-idle sessions across open windows, current included. Selection uses the same
  pane-aware reveal as the palette; see [[notifications]] for the cross-window raise.
- Popover opens are keep-in-sync exempt. Synthesized XCUITest clicks inside `NSPopover` do not fire the
  SwiftUI button, though real clicks do, so selection is checked by hand.
