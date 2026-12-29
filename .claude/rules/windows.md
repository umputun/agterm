---
paths:
  - "agtermCore/Sources/agtermCore/WindowLibrary.swift"
  - "agtermCore/Sources/agtermCore/WindowGeometry.swift"
  - "agtermCore/Sources/agtermCore/QuitPrompt.swift"
  - "agtermCore/Sources/agtermCore/QuitReason.swift"
  - "agterm/WindowRegistry.swift"
  - "agterm/AppDelegate.swift"
  - "agterm/AppDelegate+DockMenu.swift"
  - "agterm/Views/WindowAccessor.swift"
  - "agterm/Views/WindowControlArea.swift"
  - "agterm/Views/QuickTerminal.swift"
  - "agtermUITests/MultiWindowUITests.swift"
  - "agtermUITests/QuickTerminalUITests.swift"
  - "agtermTests/DockMenuTests.swift"
  - "agterm/Ghostty/LiveResetConsumer.swift"
  - "agterm/Ghostty/ZmxClient.swift"
---

## Windows

A window is a named, persisted workspace/session bundle rendered in exactly one macOS window. One bundle
never appears in two windows, and one window never holds two bundles. Shared live state and cross-window
session drag are out of scope.

- The Dock menu snapshots the last-active store and strongly retains item targets because `NSMenuItem.target`
  is weak. Invalidate previous targets on rebuild. Every item except New Window keeps its captured scope,
  rechecks that window's modal/dashboard/zoom state, raises it, and synchronously publishes
  `frontmostWindowID` before invoking shared actions. Stale items become inert. New Window captures no
  store and bypasses modal gating. Do not defer scope publication to key-window notifications.
- Dock actions compose existing session/window/quick/dashboard/select capabilities and need no new command.

## Model and persistence

- A window's `WindowInfo.source` names the agterm-server or the Mac window (`originWindow`) it mirrors
  (`WindowSource`); nil is this Mac's own tree. One is raised by host plus origin window, never opened twice.
  A remote window is never seeded and saves no rows: its store loads empty with its saved
  `RemoteWindowViewState` and is filled from the catalog (`WindowLibrary+Remote`, `control-api.md`).
- A window's sidebar panel (`AppStore.sidebarPanel`) is the window's own page, saved in its snapshot or, for a remote
  window, in its view state, and reopened at load. `loadRemoteStore` applies it before the catalog; until
  `catalogMirrored` a save rewrites only that field, leaving an unreadable state file alone, and `applyWindow` never
  touches it. `closeWindow` and `removeWindow` call `releaseSidebarPanel`, which stops the page and keeps the field,
  because the save before teardown already wrote it; `removeWindow` deletes the saved files with the window.
- Host-free `WindowLibrary` owns ordered `WindowInfo` values, live stores, and `frontmostWindowID`.
  Use `WindowInfo`, not `Window`, to avoid framework name collisions. `WindowsIndex` has its own version,
  independent of `Snapshot.version`; `WindowEntry` stores ID, name, and open state.
- A window is open when its store is loaded. `loadStore` lazily caches `windows/<id>.json`; `newWindow`
  seeds a root and a `$HOME` session, in the root when the source window's selected session is a root session and in
  workspace 1 otherwise; the Dock menu passes no source and a remote source counts as none. Keep at least one library entry. `openIDs` drives relaunch.
  `applyInactiveWindowSidebarHiding` shows the active sidebar and hides other windows' sidebars.
- `closeWindow` that empties the open set pins `frontmostWindowID` to the closing window.
  The persisted index then has no open entries, so the next launch takes reopen's never-windowless
  fallback — the pin makes it reopen the exit window (whose captured commands were just persisted),
  not `windows.first`.
- State lives under `AGTERM_STATE_DIR` or Application Support: `windows.json` plus
  `windows/<uuid>.json`. Legacy `workspaces.json` remains dormant after migration. `PersistenceStore.fileName`
  defaults to `workspaces.json`; index and window mutations save only their own files.
- A failed `windows.json` write sets `WindowLibrary.indexUnsaved`, which the tree reports and which
  clears only on an index write that lands. While it stands, each snapshot save that lands retries the
  index (`AppStore.snapshotDidSave`), and the exit flush writes it through `saveAllChecked`, ahead of
  arming a Live reset. It does not recover a crash with no later write: a valid index that names no
  entry for a window still short-circuits bootstrap past the orphan scan, which stays index-loss only
  because scanning after a clean load can resurrect a window whose snapshot removal failed.
- A failed `windows/<id>.json` write sets that store's `AppStore.snapshotUnsaved`, reported by its
  window's tree and cleared by the next snapshot write that lands. The failure logs through `NSLog`:
  `agtermCore` imports no `os`, since the agterm-linux fork builds it on Linux.
- Bootstrap never throws. Load a valid index; otherwise recover every UUID-named per-window file before
  considering legacy migration or an empty seed. Recovered files are appended before `loadStore`, named
  `window N`, all opened, and the first made frontmost. Missing/corrupt window snapshots open as an
  empty tree. The library is never empty after launch.

## Scene lifecycle

- Use plain `WindowGroup(id: "terminal")`, not value-based `WindowGroup(for:)`: with restoration off,
  the value form opens no launch window and its task never bootstraps. The library owns the open set.
- Appearing windows claim IDs from a FIFO queue: seed launch first, pop with `claimNextWindowID`, enqueue
  new windows, and dismiss SwiftUI-restored strays. `reopenWindows` opens remaining IDs once behind
  `hasReopened`.
- Do not use `.restorationBehavior`; it requires macOS 15, the floor is 14, and `SceneBuilder` rejects
  availability conditionals without an `AnyScene` eraser. Deduplicate by ID on both systems.
- `TitleProbeView` persists the frame under the window UUID in `UserDefaults` on close and restores it
  once on attach (SwiftUI's index-based autosave overrides `frameAutosaveName`), reports key/main
  changes, and on close tears down surfaces before `closeWindow`.
  An app-exit close captures foreground commands first, while those surfaces are still alive; see
  [[settings]] for that contract.
- `AppActions`, commands, palette construction, `ControlServer`, `SettingsModel`, and `SessionSwitcher`
  resolve through observable `WindowLibrary.activeStore`: frontmost open store, then first open store.
- On termination, set `isTerminating` before windows close, then `saveAllChecked` writes every open
  store and the index. This preserves live cwd changes, which structural saves may not capture.
  Selection and font use a roughly 0.3-second `Debouncer`; structural mutations save synchronously and
  cancel pending saves.
- Quit uses `applicationShouldTerminate` and a warning alert with host-free `openCounts` and
  `QuitPrompt.message`, which takes the launch decision's active restore mode:
  Live drops the shell clause and promises no reattachment.
  Skip it for system shutdown/restart/logout, no open windows, XCUITest, `confirmQuit` off, or an unwired
  library during the first roughly four seconds. The system-quit half is host-free in
  `QuitReason.isSystemQuit` and covered by `QuitReasonTests`.
  The keyword must come from `kAEQuitReason`, because `AEKeyword("why?")` resolves to
  `UInt32.init?(String)` and is always nil.
  The reason is an attribute, not a param, despite `AERegistry.h` calling it a parameter: loginwindow
  writes it with `AEPutAttributePtr`. Never switch that read to `paramDescriptor`.
  The GUI-only prompt is keep-in-sync exempt and manually verified.
- The window-close sheet takes its text from `QuitPrompt.windowCloseMessage` under the same mode rule.
- Sparkle's Install and Relaunch quits through the same path with no quit reason. After the system-quit and Live-reset
  guards, `UpdateFlow.quitAlert` picks "Restart to update?" (Restart / Later) once `updaterWillRelaunchApplication` has
  fired; the mark outlives Later, since Sparkle's retry does not announce again, and clears at the cycle's end or abort.
  `QuitPrompt.restartMessage` words it from `WindowLibrary.restartCounts` (this Mac's terminal rows; pages excluded)
  and says to reopen with the same `AGTERM_STATE_DIR` when one is set, since Sparkle's relaunch drops it.
- A confirmed Live sessions reset (`LiveResetCoordinator.pending`) skips the quit alert, since its own
  dialog or `zmx.reset --force` was the confirmation. `AppDelegate.exitFlush` fixes the order: capture,
  finalize pending closes, then the CHECKED save; only a fully saved snapshot arms the marker and the
  relauncher. `LaunchOrchestration.run` in `LiveResetConsumer.swift` owns the launch side: the library's
  inventory sink only stores the inventory, the consumer runs after `WindowLibrary` returns, and the
  ordinary reap and the foreground resolver refresh follow it, all before any window mounts.
- App-side `WindowRegistry` maps IDs to `NSWindow`. Register/unregister through `TitleProbeView`;
  `raise` deminiaturizes and fronts, and `close` uses `performClose` so standard teardown runs.

## Quick terminal, notifications, and environment

- `QuickTerminalController` is an app-level singleton hosting one `QuickTerminalPanel`, a borderless
  non-activating `NSPanel` on `.canJoinAllSpaces` that lands on the POINTER's screen — it is summoned from
  another application, where agterm's own key window is no guide to where the user is looking. Providers
  resolve through `activeStore` at call time rather than capturing a window, `agtermApp.wireQuickTerminal`
  binding them once after the socket binds. `canShow` refuses with no open window, agterm terminating on an
  empty open set; the panel is not a library window, so it neither keeps the app alive nor appears in
  `openIDs`.
- Losing key hides a HUMAN-summoned panel (hotkey, ⌃`, toolbar, Dock), which is what makes it
  summon-and-dismiss rather than window chrome. A control-driven `quick show` passes
  `dismissOnFocusLoss: false` and pins it instead, because the caller's NEXT command runs while focus is
  still settling and a blur-dismissing panel is already gone by the time `quick.type` or
  `surface.zoom --target quick` arrives — measured, not theorised. `show` applies that pin even when the
  panel is ALREADY visible, which is the case a script hits over a hotkey-summoned panel; `hide` and a shell
  exit clear it. `NSApp.activate` is never called: activating raises agterm's own windows over the
  application the panel was summoned from, so `.nonactivatingPanel` plus `orderFrontRegardless` is what lets
  it take the keyboard while agterm stays inactive. A resign-driven hide records its time, and a show within
  `reshowSuppression` is dropped — AppKit makes a clicked window key BEFORE delivering its button action, so
  the toolbar and Dock toggles would otherwise re-show the panel the same click dismissed. This is AppKit
  key-window behavior, so it is manually verified, not unit-tested.
- `QuickTerminalMetrics.panelSize` owns the frame. Unset, it is 90% of the focused screen capped at
  1100x700: the in-window overlay needed no cap because a window is already modest, and 90% of a large
  display is a wall of terminal, not a quick aside. `quickTerminalSizePercent` REPLACES both terms with a
  plain share of the screen rather than raising the cap, a cap in points being what ages badly across
  displays. nil keeps its own path because no single percentage reproduces the pair: the cap binds above
  roughly 1222x780 points and the share below it. The panel re-frames on every show, so a Settings change
  lands on the next summon and needs no notification.
- While the quick terminal OWNS THE KEYBOARD, no deck surface may be active. Gate main, split, maximized
  split, scratch, and overlay with `deckInteractive && isActive && !quickTerminal.holdsKey`. Read `holdsKey`,
  never `isVisible`: the predicate is app-level, so it inerts EVERY window, and a PINNED panel (a control
  `quick show`) stays on screen after agterm loses key. Gating on visibility there makes
  `TerminalSurfaceHost.updateNSView` revoke first responder in every window on the next SwiftUI update, so the user
  clicks into a terminal, types, and loses the keyboard again at the next title or status change. The same
  distinction governs `focusActiveSession`, `focusSplitPane`, the scratch's `suppressAutoFocus`,
  `coverHidesActiveSession` and the Command-W rungs. `holdsKey` follows the panel's own
  didBecomeKey/didResignKey, so a resign clears it whether or not the panel also hides.
- An action that opens a palette or a name field in the terminal window joins `Action.awaitsTyping`, which is off
  while any other agterm window has the keyboard (`WindowRegistry.otherWindowHasKey`: the panel, Settings, a dialog),
  since that window would keep the typing the field waits for. `SessionSwitcher.canSwitch` carries the same term.
  Raising the terminal window instead would bury the app the panel was summoned over.
- The panel is not a window surface, so no window's `TerminalZoomController` can hold `.quick`;
  `QuickTerminalController.isZoomed` owns it and `surface.zoom --target quick` grows the panel to fill its
  screen. `resolveTarget` never returns `.quick` and `isTargetValid` always rejects it, so a stale value
  clears. `zoomedSurface` reports `quick` from the app-level flag ahead of the window's own target.
- `GlobalHotkey` registers the `keymap.conf` `global-hotkey` chord through Carbon `RegisterEventHotKey`,
  which needs no Accessibility grant and CONSUMES the key, unlike an `NSEvent` global monitor. It is
  re-registered on `.agtermKeymapChanged`. See [[keymap]] for the verb's grammar.
- Notification identity is `"<windowID>:<sessionID>:<paneRole>"`. Capture resolves the owning window.
  Reveal reopens a closed window through raise or enqueue/open, polls until its store loads, then selects
  and focuses the pane. Unknown window/session only activates. This internal route is keep-in-sync exempt.
- `GhosttySurfaceView` accepts an environment dictionary. `strdup` keys/values, retain a
  `[ghostty_env_var_s]` beside `configCStrings`, call `ghostty_surface_new` inside its mutable-buffer
  lifetime, and clear it with the strdup storage on destroy/deinit.
- Tree surfaces inject `AGTERM_ENABLED`, window/workspace/session IDs, and `AGTERM_SOCKET`; split/overlay
  inherit the session IDs. Quick terminal gets enabled and socket only — it belongs to no window, so it
  carries no window id and an untargeted `agtermctl` run from it resolves the active window. Use
  `ControlServer.boundSocketPath`, omitting the variable before bind, so overridden sockets match children.

## Window state controls

- `window.zoom` uses `NSWindow.zoom`: visible-frame maximize, not native fullscreen. The control toggle
  requires an open window. Read back `isZoomed` on `window.list`.
- `WindowControlArea` handles titlebar dragging and double-click because SwiftUI titlebar views do not
  receive native handling. Keep `mouseDownCanMoveWindow = false` and the hit-testable background shape;
  the flag alone does not exclude the header from the window server's title-bar drag region (#856).
  Since macOS 27.2 WindowServer can refuse `performDrag` (`no client initiated window drag trait gesture` in its log,
  FB25207761); 12 of 16 real drags were refused on 27.3, and a retry in the same press never helped.
  The view then moves the window itself, unless `NSWindow.willMoveNotification` shows AppKit took the drag.
  A drag moved this way has no edge tiling or Spaces. Check changes here with a real mouse, not synthetic events.
  Keep its `acceptsFirstMouse`: without it an inactive window can need a click before it can be dragged.
  Double-click reads live `AppleActionOnDoubleClick`: Zoom/Fill zooms, Minimize miniaturizes,
  Do Nothing does nothing, and an absent key defaults to Zoom.
  Decorative titlebar regions disable hit testing; buttons remain above them.
- With the toolbar hidden, the top 32pt of the terminal area lie in the window server's title-bar drag region.
  The hit-testable background on `detailPane` takes the deck out of it.
  The same background in `zoomTerminalHost` had no effect: a zoomed terminal's top rows still move the window.
  To measure it on a Debug instance, load a small dylib with lldb and call
  `_regionForOpaqueDescendants:forMove:forUnderTitlebar:` (YES, NO) on the content view's superview, then test points
  with `CGSPointInRegion`: a point inside is the app's, one outside moves the window.
- `window.fullscreen` uses `toggleFullScreen`, a distinct native Space. GUI surfaces are the palette,
  `Action.toggleFullscreen` with Ctrl-Command-F through the key monitor, AppKit's own injected
  View menu item, and the green button. Control resolves an open ID; read back the `.fullScreen` style mask.
- agterm ships NO full screen menu item. AppKit appends its own "Enter Full Screen" (`toggleFullScreen:`,
  Globe+F) to the View menu as it is prepared for display, so any item of agterm's own is a visible
  duplicate. All of these were measured and none suppresses it: removing the injected item on
  `NSMenu.didBeginTrackingNotification` (posted once per ROOT tracking session, before the injection);
  removing it deferred one runloop turn (too late — the displayed menu is already snapshotted, so the model
  loses the item while the duplicate stays on screen); registering `NSFullScreenMenuItemEverywhere` false,
  which macOS 26 ignores; and giving agterm's own item the `toggleFullScreen:` selector, which AppKit
  injects past anyway. Do not install a menu delegate, which would replace SwiftUI updates.
- `toggle_fullscreen` therefore has no menu item to carry its equivalent, and is matched in
  `KeyboardMonitor` instead.
  A half-typed leader sequence still wins. The menu affordance and Globe+F are AppKit's item.
- A check for the duplicate counts items and matches on TITLE: matching by identifier silently fails to find
  the injected item. Never trust the AX tree alone here: it reflects the menu model,
  which a removal can change without changing the pixels. Verify a menu fix by opening the menu and looking.
- `window.minimize` accepts `on`, `off`, or `toggle` through `ControlToggleMode`, defaulting to toggle.
  Deterministic modes support park-all-but-one. GUI Command-M, yellow button, and titlebar preference use
  AppKit directly, so observe `didMiniaturize`/`didDeminiaturize` to keep control read-back current.
- Reject closed or full-screen windows for minimize; AppKit silently ignores full-screen miniaturize.
  Poll the animated transition until `isMinimized == desired` before refreshing the cache. Retain geometry
  for minimized windows through shared `resolvedScreen`: live screen, largest-overlap display, then main.
  Geometry reads, move, and resize must share this resolver to preserve display-index round trips.
- Minimizing the frontmost window calls `handOffFrontmost` to a visible open window. A minimized store
  remains loaded, so `activeWindowID` cannot correct it. Background scripts receive no AppKit key-window
  handoff; if all windows are minimized, retain the pointer. Minimized state is live-only.
- CLI window subcommands normally take ID first. A bare `window minimize on` would parse `on` as the ID;
  recover mode words by targeting `active`. Do not copy
  the mode-first `surface zoom --target` convention.
- `window.new --minimized` reuses the existing command argument and `window.list.minimized`. Wait one poll
  tick after registration before parking because `WindowAccessor` presents again on the next main turn.
  Then hand frontmost off. `bringForwardForUITests` must latch as soon as the window is already presented;
  otherwise its six ticks over 0.95 seconds undo a deliberate minimize.
- Control changes to frontmost state must call `takeFrontmost`, which records, persists, and reconciles
  auto-hidden sidebars. Inactive apps do not receive `didBecomeKey`, so relying on AppKit makes following
  untargeted commands hit the previous window. This requires manual isolated verification: background
  agterm, select the non-active window, confirm list marks it active and untargeted session creation lands
  there. XCUITest cannot deactivate without disturbing the user's Space.

## Live session host

- `agterm-session-host` is a persistent responsibility root for Live daemons in one state directory.
  Reuse it across app restarts; host death leaves its panes orphaned and later panes can start a
  replacement host.
- Live panes and their host run from `LiveBundle.url`, one copy of the app at `<stateDir>/host/agterm.app`; the
  installed bundle is used only when the copy cannot be made.
  tccd looks the responsible process up by path, and Sparkle moves the old app to its cache and deletes it, so a host
  of the installed bundle loses Accessibility, Screen Recording and the microphone at the next update.
  Measured on 27.3.1: a missing path denies within seconds, any valid agterm at that path is accepted, a different build
  included, and the grant returns once one is there.
  The local network is allowed per signing id and path, and the running helper's `LC_UUID` must match the file there:
  the copy's path can bring one new system question, and access still stops under a host older than the copy.
- A Debug build makes no copy: its bundle is never deleted, and each new state directory would bring that question again.
  Check the copy with a signed Release build in an isolated state directory; reuse one directory for the same reason.
- The copy is refreshed on the first launch after an update that runs Live or retires a leftover host, file by file
  (`BundleRefresh`): deleting and renaming the bundle refused 3 or 4 checks in each of 6 runs.
  Renaming over each file refuses only checks running while the main executable changes: 51 of 4883 with four sessions
  checking nonstop through 40 refreshes. The main executable goes last; moved in directory order, all checks failed for 100 ms.
  A leftover `.staged-agterm.app` marks an interrupted refresh, which the next launch redoes.
  A copy per version was rejected: sessions that never close would keep every version on disk.
- Each helper build, bundle path and login session has its own host endpoint, `session-host-<key>` under the zmx socket
  directory: the key is 12 hex digits hashed from the helper image's `LC_UUID` and the bundle path, plus the audit session
  id (`agterm-session-host key`). An update or a forced logout therefore starts a new host for new panes
  (#971), and the old one stays the root of its existing daemons, since responsibility cannot be moved.
  The fixed `session-host` directory is a build predating keys; it is never served again.
- On macOS 27 and later the client starts the host as a launchd job in `gui/<uid>` (`HostJob`), so the host
  and its daemons get a coalition of their own. A spawned host stays in the coalition of the agterm that
  started it, and loginwindow force-quitting a program BTM disallows in the background ends that whole
  coalition, live panes included (#985). Responsibility disclaim does not change the coalition.
  Each attempt has a unique label, `<bundleID>.session-host.<key>.<nonce>`, and a 0600 plist removed once
  bootstrap returns. The host takes the key and label as arguments, exits when either is not its own, and
  tries to boot out its label after serving ends, including on error.
  A job host ends with the GUI login session, so the forced-logout case above applies to a spawned host only.
  A definite bootstrap failure falls back to the disclaimed spawn, which keeps the shared coalition;
  a timed-out one never starts a second host. Older macOS keeps the spawn.
- A host whose panes are gone is retired, never killed: after every launch's reap `HostRetirer` runs
  `agterm-session-host stop <dir>` off the main thread, which asks every other endpoint to stop and a host
  refuses while it roots a live daemon. Reset Live Sessions… moves panes off an earlier host (`staleHost`),
  and the relaunch's retirement then ends it.
  A host refuses a `stop` from another bundle path, and `HostBackend.daemonPID` compares the exact zmx path, so an idle
  host from 0.50.0 or earlier, or one beside a daemon of that path, stays until logout. The stop client (`ClientConnector.stopExisting`) checks the
  host's socket credentials, pid, hello and self-responsibility but never its image; pane creation keeps
  the image check.
- The app finds hosts from their pidfiles (`LiveAttributionProbe.publishedHost`): a pid counts when its
  process started no later than the pidfile was last written. The executable path is no test after an
  update. Measured: `proc_pidpath` keeps the old path when a new file lands there, names the moved path
  when the old bundle is moved aside, and fails when nothing is left at the path.
  The current key comes from running the bundled helper's `key`, cached by file identity
  (`HelperEndpointKey`); when it cannot be read, no pane is called stale.
- Keep all `responsibility_*` SPI lookups in the `AgtermResponsibility` target.
  If the SPI is unavailable, panes fall back to bare attach.
- `SessionHostTrampoline` owns the `forkpty` child path through `execve`; no Swift runs there.
- The host creates a pane's daemon with `zmx attach --detached NAME [payload]`, spawned on a PTY at the pane's
  size, and answers once the creator exits and the daemon's host-rooted child is live; a daemon gone by then
  fails the request at once, since the serial host would otherwise hold every queued pane to its deadline.
  A payload runs under `ZMX_HOLD_UNTIL_ATTACH` (`Host.Configuration`, 5 s): it stays parked before `exec` until
  the pane's own attach leads, so its startup terminal queries (codex's OSC 10/11 and CPR) reach the pane's
  terminal, and a bound expiry starts it unattached. A plain shell is not held, so its startup overlaps the
  attach. zmx patch `0013` owns the hold.
- The host answers one client at a time.
  A connected client waits up to 30 seconds for its turn before falling back to a bare attach,
  so a long enough queue of creations still yields an `app` pane.
- After a confirmed or uncertain creation, a `session new --command` pane (`client NAME --ends-pane`)
  attaches with a "session is gone" guard in place of its payload (`Client.attachArgv`): a command whose
  daemon is gone by then ends the pane instead of leaving a login shell. A replay, a restart and a plain shell
  attach bare, which recreates their shell.
- Fresh shells and Re-run never stop a live host.
- The host's files live under `/tmp`, where macOS deletes a regular file after three days untouched
  (`/usr/libexec/tmp_cleaner`; sockets stay). The host touches its lock, log and pidfile at start and
  hourly, on a clock that counts sleep, and publishes the pidfile again when it is missing or does not
  hold the host's pid.
  A deleted lock or log cannot be brought back, and a host started by an older build does none of this
  until it is replaced.

- A confirmed Live sessions reset (Help item or `zmx.reset`) is the one path that ends CLAIMED daemons at a
  Live launch: `LiveResetConsumer` consumes the marker before any kill and only narrows it, then the
  ordinary reap runs. Nothing arms it but the dialog or an explicit `--force` request; `control-api.md`
  owns the contract.
- Live-session reap follows the requested restore mode. A requested-live launch preserves claimed daemons
  when eligibility falls back to fresh shells; a deliberate Fresh shells or Re-run commands launch reaps
  every detached app daemon in the state directory. A launch whose settings cannot be read or decoded, or
  name an unknown mode, skips the reap (`RestoreLaunchDecision.modeKnown`).
  Semantic deletion kills the named daemon, while app and reopenable-window close only end attach clients.
  Keep reap, semantic kill, and leader refresh synchronous:
  launch ordering, termination finalization, and same-call tree foreground depend on their completion.
- Live fallback capture and replay are paired across two boundaries. Clean-exit capture reads each zmx-backed
  pane from the kernel under the exit deadline, never from `zmx list`. A restored factory consumes the pending argv only
  after `.wrapped` is established, then passes it to zmx as a create-only attach payload. A surviving daemon
  ignores it; a missing daemon runs it. Never add an app-side daemon preflight or consume on fallback.

## Attachment and cache

- `window.new` is not ready when its store becomes open. Its `NSWindow` registers only after store
  resolution, a second render, and `viewDidMoveToWindow`. Poll `WindowRegistry.isRegistered`; selection
  waits for both open and registered. Never gate NSWindow work on `isOpen` alone.
- `window.list` is served from `cachedWindowNodes`. Registration and unregistration post
  `.agtermWindowAttachmentChanged`. A `.main` observer runs inline for a main-thread post, so the close
  handler's unregister refresh captures `open: true` without geometry; its `.agtermWindowCatalogChanged`
  post after `closeWindow` replaces that node.
- Refresh after main-actor dispatch except `events.read` and `msg.read`, frontmost change, sidebar
  visibility change, attachment, NSWindow move/resize/fullscreen/minimize transitions, and
  `.agtermWindowCatalogChanged`, which the GUI window close, rename and delete and the Settings
  auto-follow fan-out post. A change to a `window.list` field outside dispatch owes one of these signals
  or a direct `refreshWindowCache` (the remote-catalog dedupe, `ControlServer.takeFrontmost`), since an
  idle follower's poll does not rebuild the cache. Ignore notification payloads: carrying non-Sendable
  `Notification` into a main-actor region fails Swift 6 Release WMO even when Debug passes.

## Control catalog

- Commands are `window.new`, `window.list`, `window.select`, `window.go`, `window.close`, `window.rename`,
  `window.delete`, `window.resize`, `window.move`, `window.zoom`, `window.fullscreen`, and
  `window.minimize`. Keep their protocol cases, dispatch/actions, and CLI mappings synchronized
  per the repository-wide control contract.
- `window.list` returns ID/name/open/active plus open-store auto-follow/sidebar state and live
  geometry/fullscreen/zoom/minimize. Closed-window live fields are omitted. Geometry is top-left,
  display-relative, y-down, matching move/resize.
- `window.go --to next|prev` steps the OPEN windows in library order, wrapping, through host-free
  `WindowLibrary.navigateWindow`, which the `previous_window`/`next_window` built-ins share. A CLOSED entry
  is not a candidate: `window.select` is the verb that opens one, and a step that silently opened a window
  would make the wrap length depend on the library rather than on what is on screen. It takes no target and
  no `--window`, being app-global, and errors `no other open window to navigate to` below two open windows.
  BOTH it and the GUI twins raise through `WindowRegistry.raise`, never `AppActions.openWindow`: that hub
  falls back to `enqueueClaim` plus a fresh scene when a raise fails, and the failure case for a step is an
  OPEN window still attaching, so one store would get two scenes. `enqueueClaim` dedups only PENDING claims,
  so a popped claim does not protect it. Control refuses out loud; the GUI drops the step. Both then publish
  frontmost themselves — `WindowAccessor.reportFrontmost` rides `didBecomeKey`, which never arrives while the
  app is inactive, the state a step from the quick terminal raises in. Read back `window.list`'s `active`.
- Delete enforces at least one library entry without GUI confirmation. `window.select` raises or opens.
  Window ID resolution accepts active, exact ID, unique prefix, ambiguity, and not found; most library
  commands can address closed entries.
- `window.resize` and `window.move` are control-native and require open windows. Validate positive sizes,
  then clamp inside `WindowRegistry` with host-free `WindowGeometry`: size to min/visible frame, origin to
  a grabbable screen strip. `WindowGeometry` may use CoreGraphics but not AppKit/Metal.
- Global `--window` requires that window open. Without it, untargeted operations use active placement,
  while an explicit session/workspace ID resolves across all open stores and returns its owning store.
- For exact coverage names and command inventory, see [[control-api]]; do not duplicate its audit here.

## Finder open

- `open -a agterm /path` (Discussion #230) resolves folders to themselves and files to parents,
  queues them, and drains into the active store through `openSession(atDirectory:)`. A local destination waits
  for a current workspace, retrying every 0.1 seconds for at most 50 ticks; a remote one refuses at once
  without waiting for its catalog. After insertion, raise the active window so
  a minimized target becomes visible.
- `CFBundleDocumentTypes` with `public.folder` and Viewer role adds Finder's Open With entry; it is not
  required for the `odoc` event itself.
- Finder open composes `session.new --cwd` with frontmost placement, so it is keep-in-sync exempt.
- A cold launch by URL (`GURL`) or document (`odoc`) closes the launch window inside that event, before
  `applicationDidFinishLaunching`, after it adopted the saved frontmost id; SwiftUI shows the others.
  `LaunchHandoff.isHandoff` (agtermCore) recognises the close (no user or control close runs inside those events;
  `NSRunningApplication.isFinishedLaunching` is already true there, hence `AppDelegate.launchFinished`),
  `WindowRegistry.retire` unregisters that NSWindow and records `launchHandoffID`, every close effect is skipped, and
  one main-queue hop reopens the id with the same store and surfaces. A retired window posts a second `willClose` and
  keeps keying while SwiftUI closes it: those closes, its `bringForward` and its frontmost reports are ignored, and
  the stray reconcile leaves it to SwiftUI, since closing it from there raises inside AppKit.
- Every restored window then takes key during its attach-time raises, so a cold open waits for all of them
  (`WindowRegistry.isPresented`) before acting: a session link selects its row, and queued folders target
  `launchHandoffID`'s window, judged ready by its own store, then open there (or meet the remote refusal) and raise it.
