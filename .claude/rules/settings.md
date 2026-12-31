---
paths:
  - "agterm/SettingsModel.swift"
  - "agterm/Views/SettingsView.swift"
  - "agterm/Views/AppearanceSettingsView.swift"
  - "agterm/SettingsCatalog.swift"
  - "agterm/Views/WindowAppearance.swift"
  - "agterm/NSColor+AgtermHex.swift"
  - "agtermCore/Sources/agtermCore/AppSettings.swift"
  - "agtermCore/Sources/agtermCore/QuickTerminalMetrics.swift"
  - "agtermCore/Sources/agtermCore/SettingsStore.swift"
  - "agtermUITests/SettingsUITests.swift"
---

## Settings

- `AppSettings` is a versionless Codable value in `agtermCore`; optional fields provide forward
  compatibility. `SettingsStore` writes `<stateDir>/settings.json` and follows `AGTERM_STATE_DIR`.
  Store enum-like settings as raw strings and resolve unknown values to defaults rather than failing the
  file.
- Theme slots and following are owned by the theme-picker rule. `ToolbarMode` is
  `normal|compact|hidden`, stored raw; nil defaults compact. Normal adds cwd, hidden removes titlebar and
  traffic lights but leaves an invisible roughly 3-point drag strip above the first row at padding 6.
  Hidden also drops the title/terminal hairline both columns draw: `titlebarHeight` is 0 there, so the line
  would sit on the window's top edge separating nothing and read as a rendering artifact.
  `effectiveToolbarMode` falls back through legacy `compactToolbar` (`false` = normal, nil/true = compact);
  writing a mode clears the legacy field.
- Default-on nil fields are `notificationsEnabled`, `notificationBadgeEnabled`, `rightClickPaste`, `confirmQuit`, and
  `workspaceRowClickExpands`, whose mirror gates the sidebar row-click toggle only ([[sidebar]]).
  Default-off nil fields include attention button, Dock bounce, global config inheritance, close
  confirmation, auto-follow, attention-includes-active, attention-across-windows, hidden inactive sidebars,
  and interface hiding.
  `restoreMode` defaults to `none`; the legacy `restoreRunningCommand` boolean migrates to `rerun` or `none`.
- `newSessionPlacement` (nil = `end`) applies only to New Session: `AppActions.newSession()` and the
  workspace row's New Session and "+", through `AppActions.resolvedNewSessionIndex`. It inserts after the
  selection only when that lives in the destination workspace. Open Directory, folder drops, and
  `open -a agterm <dir>` keep appending; `session new` keeps its own `--after`/`--before` rules.
  Deliberate control exemption, like `newSessionDirectory`: no command sets or reads it.
- `sidebarFontSize` and `interfaceFontSize` are separate settings, both 9...20 default 13, read through
  `effectiveSidebarFontSize`/`effectiveInterfaceFontSize`. Neither falls back to the other: the sidebar
  is a density knob, the palette a readability one.
  `sidebarFontSize` drives sidebar rows and their height (clamped size + 15, so 13 gives 28).
  The list beside a Files page's or a diff review's text follows it through `ListRows`, always at the compact row height.
  `interfaceFontSize` drives the palette/picker, the session switcher, and the title-bar popover rows
  that share `SessionSwitcherRow`; `InterfaceMetrics` derives the secondary (subtitle/badge) and
  shortcut sizes plus the panel scale from it, anchored so 13 reproduces the previously hardcoded
  `.caption`/`.callout` and the 520x320 palette, with derived text floored at 8pt. Panel widths and
  heights are then fitted to the window (`fittedPanelWidth`, `panelOffset`, `fittedPanelHeight`): the
  scaled width and the centering offset each grow unbounded and compound, and a panel wider than the
  window less the inset clips at the right edge. Never hand a height cap to `.frame(maxHeight:)` around
  a panel: a `ScrollView` renders at the height it is offered, and a stack centers inside it and drops
  down the window. Measure the content and set an exact height (`measuredPanelHeight`), or pass
  `alignment: .top`. Neither is testable at the view layer — hosted tests do not render SwiftUI and
  XCUITest cannot hold Ctrl for the switcher — so verify these by eye.
  Status glyphs stay fixed for both settings; the palette's search icon scales with the field it sits in.
  Unfocused-terminal mute and sidebar tint are 0...10 with neutral/default 5.
  `muteOpacity` maps 0/5/10 to 0/0.4/0.8. `sidebarShiftAmount` maps the endpoints to signed +/-0.30;
  below 5 uses white, above 5 black, behind the transparent sidebar only, never the title strip/text.
- `ghosttyConfigLines()` emits raw `key = value` with no quoting, including spaced names such as
  `3024 Night`. It always owns and emits `mouse-scroll-multiplier` (nil = 3 for wheel and trackpad),
  `right-click-action` (nil/on = paste, off = ignore) and `background-blur = 0`, overriding earlier config
  layers. The first two Settings controls map defaults back to nil; right-click changes reload surfaces.
  The blur pin has no control: the window draws its own blur, and a `macos-glass-*` value zeroes every
  surface's background alpha even at full opacity, hiding a session's background color.
  The settings conf loads last among the top-level config sources, but `ghostty_config_load_recursive_files`
  expands `config-file` includes AFTER it, so an included value for a SCALAR key replaces what Settings
  wrote — `cursor-style`, `font-size`, `right-click-action` and the rest.
  `font-family` is ghostty's `RepeatableString` and ACCUMULATES instead, so the merge rule is per key and
  not a single precedence order.
  Never tell a user a picked value beats their `ghostty.conf`; it beats a scalar key written directly in it.
- Non-Ghostty settings update app mirrors and `.agtermAppearanceChanged`, not surfaces. The mute wash
  fades text toward terminal color; with transparency it also tints the see-through area. Sidebar tint
  composes over opaque or blurred backgrounds; AppKit must leave the sidebar unfilled.
- `quickTerminalSizePercent` is the quick-terminal panel's share of its screen, nil for the built-in size.
  `QuickTerminalMetrics` owns the arithmetic, the offered choices and the clamp; [[windows]] owns why a set
  percentage replaces the points cap instead of raising it. Mirrored to `GhosttyApp` like `toolbarMode`,
  and read when the panel is framed, so no appearance broadcast is involved.
- `inactivePaneMuteStrength` drives the inactive split pane and the backdrop behind a floating overlay and
  the quick terminal, so its label names both. [[libghostty]] owns how those washes render.
- Status colors default to active `#DBD9E6`, system amber, and system green. Shapes are raw
  `StatusShape` strings resolved only by `effectiveStatusShape(for:)`; nil and circle render identically.
  `SettingsModel` pushes both into `GhosttyApp`, then `.agtermAppearanceChanged` makes
  `reapplyStatusGlyphs()` update both sidebar and attention list. Per-call `session.status` color/shape
  overrides win.
- Blocked sound is nil/"None" by default and previews through `StatusSoundPlayer`. On a transition into
  blocked, the server plays it only when no non-empty per-call `--sound` exists; repeated blocked does
  not replay. `AgentStatus.effectiveSound` owns precedence. Reset clears colors, shapes, and sound, not
  auto-follow.
- Auto-follow choices are Disabled, 5s, 10s, 30s, 60s, and 5m, plus the guard against leaving a running
  session.
- `attentionIncludesActive` makes attention navigation also stop on `active` sessions; `needsAttention`,
  auto-follow, the bell and pane reveal are unchanged. `SettingsModel.applyWindowSettings` pushes it with
  auto-follow into every store; read back as top-level `tree.attentionIncludesActive`, no setter. Reset
  leaves it, as it leaves auto-follow.
- `snoozeWakeMode` (Notifications ▸ Snoozed sessions) is raw like the other enum-like settings, an unknown value
  resolving to quiet; `SettingsModel` pushes it to every store, and a new snooze without `wake` takes it. Read back
  as top-level `tree.snoozeWakeMode`, no setter. The titlebar button is `InterfaceElement.snoozed`, off by default,
  disabled while nothing is snoozed rather than hidden.
- `attentionNavigationAcrossWindows` makes GUI attention navigation walk every open window
  (`WindowLibrary.attentionStep`, [[menu-actions]]). Pushed into every store the same way and read back as
  top-level `tree.attentionNavigationAcrossWindows`, no setter; `session.go` stays window-scoped. Reset
  leaves it.
- Notification badges gate only the sidebar pill/workspace roll-up and Dock total; counts keep tracking
  while hidden. Banners are a separate `notificationsEnabled` mirror, and neither gates agent status.
- `SettingsModel` saves and writes last-loaded `ghostty-settings.conf`. Reload app/surfaces and clear
  per-session font zoom only when generated text changes. Opacity/blur are mirrored directly to window
  chrome. Slider ticks preview without save and debounce persistence about 0.3 seconds; mouse release
  flushes, and debouncing still catches keyboard changes.
- Keep each successful replacement config in `GhosttyApp.config`; `update_config` has no ownership
  contract, so freeing it risks a crash and the rare leak is accepted.
- `.agtermAppearanceChanged` is required because terminal color is not observable; it updates
  `terminalColor`, quick-terminal backing, title/window appearance, and non-observable chrome mirrors.
- Settings is a 540x750 seven-tab SwiftUI scene with explicit selection defaulting General, preventing
  `com_apple_SwiftUI_Settings_selectedTabIndex` persistence. General holds Mouse and Sessions; the
  global-Ghostty-config toggle and its hint close Sessions, since a third section made the tab scroll.
  Appearance holds Terminal and Window. Interface groups `InterfaceElement`s two per row, the Multiple Windows
  toggle filling the half-cell the Sidebar section's odd element count leaves, so an even count needs a new home
  for it; the Session info picker (`sessionInfoDisplay`, owned by [[sidebar]]) takes the section's last row.
  The tab is full at 540x750: the quick terminal's panel size moved to General's Sessions section to make room
  for `backForward`; the tab must still fit without scrolling.
  Notifications holds banner/badge/badge reset/attention/bounce/sound. Agent Status holds colors/shapes, sound,
  status reset, Navigation (attention-includes-active, attention-across-windows, auto-follow), and Reset,
  and must not scroll. Key Mapping holds the keyboard layout and its mode,
  config directory, diagnostics, and Reload. Phones holds the paired phones, Add Phone…, Remove, the non-standard ssh server
  section, the theme switch and the Alerts inactivity timer, and must not scroll, the sshd fields shown included.
- Every Settings label carries a one-line `.help` on its label `Text`, never on the control: a Toggle or
  Picker takes the trailing-label form, a slider or stepper row its own `Text`, an `InterfaceElement` its
  `help`. A button whose caption is the action gets none. A new control adds its label's help.
- Every change that adds or moves a Settings control checks that its tab does not scroll: scroll the
  tab's last control and require it not to move, and look at the tab.
  Check the tallest layout the tab can show, including conditional controls and hints.
  To capture it, have a throwaway XCUITest write `window.screenshot().pngRepresentation` to
  `NSTemporaryDirectory()` and read it from
  `~/Library/Containers/com.umputun.agtermUITests.xctrunner/Data/tmp`; xcresult attachment export
  returned 60-byte stubs.
- `statusReset` stores a raw `StatusReset` (`firstKey`|`enter`|`never`), nil for the default `firstKey`,
  resolved by `effectiveStatusReset` and mirrored to `GhosttyApp.statusReset`, which the surface factories'
  keystroke-clear closure reads at keystroke time. Reset to defaults clears it with the glyph settings.
- `badgeReset` stores a raw `StatusReset` the same way, resolved by `effectiveBadgeReset` and mirrored to
  `GhosttyApp.badgeReset` for `wirePane`'s input closure ([[notifications]]). Its picker sits in the
  Notifications tab, so Agent Status's Reset leaves it alone.
- Keep titlebar construction in `WindowContentView+Titlebar.swift` so `WindowContentView.swift` remains
  below the 1000-line limit. The Appearance tab lives in `AppearanceSettingsView.swift` for the same reason.
- Keep Agent Status shape pickers in a trailing-aligned 80-point column wider than the 64.5...68-point
  buttons; centered alignment leaves the cluster about 38 points inboard. Keep color wells aligned.
  The pickers' trailing edge lines up with Sound's and the wells stay aligned at the widest shape. Offer exactly `StatusShape.allCases`;
  circle maps to nil. Use fresh non-template palette-colored `NSImage`s at
  `StatusIconView.glyphPointSize`; template/SwiftUI tint does not survive into the popup. Do not cache
  per-drag tint images. Derive both bindings from the row's `AgentStatus`. Keep display names as option
  AX labels and picker AX values.
- Keep captions only for facts labels cannot carry: the blur/Reduce Transparency hint and Ghostty config
  path. The blur hint states that opacity must be below 100%. Settings descriptions are one short line,
  never a mini-manual.
- **Window translucency is one AppKit layer.** Below opacity 1, make the window non-opaque, set terminal
  color with alpha, hide `NSTitlebarBackgroundView`, and call dynamically resolved
  `CGSSetWindowBackgroundBlurRadius`; absence is a no-op. `ghosttyConfigLines()` pins renderer opacity to
  0, and renderer blur to 0 at every opacity. At opacity 1, restore opaque rendering.
  Reduce Transparency temporarily forces opaque, unblurred windows/panels without changing saved settings
  or config.
- `ignoreReduceTransparency` (default off) exempts the WINDOW from that rule, never palettes or the switcher,
  whose system material the user never chose. `AppSettings.windowReducesTransparency` is the one rule:
  `WindowAppearance.sync` gets it resolved through `Chrome`, and the mute wash and Settings hint call it too.
  Mirrored through `setWindowTranslucency`; GUI-only, like opacity and blur.
- On macOS 26, find the wrapping `NSContainerConcentricGlassEffectView` by walking from
  `agterm-sidebar-scroll`; for translucent windows use clear style plus terminal tint. Its Liquid Glass
  blur is not pixel-identical to CGS blur. Reapply on key/main/fullscreen and appearance changes.
  `SystemAccessibilityObserver` bridges workspace accessibility changes to every window; SwiftUI's
  environment independently makes palettes/switcher opaque and changes the hint.
- `configDirectory` resolution is explicit setting, else `<AGTERM_STATE_DIR>/config` unless that
  directory is the `agterm-debug` sibling (`DebugStateDirectory.configStateDirectory`), else
  `~/.config/agterm`. It contains keymap, scoped Ghostty config, and restore denylist. Seed starter files
  only when absent. Keymap starter documents every action/default and token but rebinds nothing; reload
  posts `.agtermKeymapChanged`, never a surface config update.
- Ghostty layers are bundled defaults, optional `~/.config/ghostty/config`, always-loaded scoped
  `<configDir>/ghostty.conf`, then UI settings. Each overrides the previous; standalone Ghostty never
  reads the scoped file. `resolveConfigInputs()` must load settings once before `SettingsModel` exists and
  thread the scoped URL/inherit flag to config loading and selection-color resolution.
- Seed scoped `ghostty.conf` as comments only, including docs URL, commented option-as-alt, and UI-wins
  note. Edit Config opens it with the shared editor command in a 95% overlay, records original contents,
  and reloads on close only if changed, preserving zoom after a no-op edit.
- File/palette Reload Config and `config.reload` always re-read external sources, return/cache total
  libghostty diagnostics across all sources, clear all session zoom, post appearance change, and notify
  non-zero diagnostics. A config-directory change reloads both co-located files. Launch also reports
  cached diagnostics.
- **Process restore mode is frozen at launch; capture follows the configured next mode.** `none` restores fresh shells, `rerun` uses the captured-command path
  below, and `live` is zmx-backed. Settings changes apply after restart. A live request falls back to
  `none` when the bundled executable, the bundled zsh or fish integration, or the Live shell is unsupported
  (the password-database login shell, replaced by an absolute zsh or fish `command` that `GhosttyApp` reads
  with the restore decision), and Settings reports the reason. The requested-live latch still claims persisted daemons during fallback; only
  a deliberate `none` or `rerun` launch reaps them. Factories, control status, and reap read the immutable
  requested or active mode. Exit capture and `restore.capture` read the configured next-launch mode.
- **Command replay is launch-scoped; capture runs at two exits, on demand and every 5 minutes.**
  `AppDelegate.captureForegroundCommands` runs at three points: `applicationWillTerminate` before
  `saveAllChecked()`, the LAST window's `willClose` before its surface teardown, which precedes
  `applicationWillTerminate` and is therefore the only point where a close-the-last-window exit's
  commands are still readable, and `restore.capture` on demand. A system shutdown/restart/logout
  reaches `applicationWillTerminate` like any quit since #447. The on-demand arm changes nothing else: it fills the same
  slots, persists through `saveAllOpenChecked`, and replay stays launch-only and one-shot.
  The two automatic exit arms run when the configured mode is `rerun` or `live`. The on-demand arm remains
  rerun-only: it refuses when `none` or `live` is configured and names that mode. Deliberately unlike a
  `session.restore` pin, which saves future rerun or live policy, with an explanatory note in `none`, because a
  pin outlives the mode and a capture only goes stale.
  The `willClose` arm alone is guarded by `openIDs() == [windowID]` and skipped under `isTerminating`.
  A NON-last close captures nothing AND clears both persisted slots plus the pending pair: a launch
  restore can't tell that window's file from one open at exit, so its argv could replay via the
  never-windowless reopen fallback, and on demand a capture can now have written argv there mid-run.
  Ordinary and rerun argv comes from `ghostty_surface_foreground_pid`, `sysctl(KERN_PROCARGS2)`, and
  host-free parsing. Wrapped argv capture never runs `zmx list`, which probes daemons one at a time with up
  to 1 s each (#1042): `ZmxDaemonForeground` reads each daemon's pid from its socket (`LOCAL_PEERPID`,
  answered by the kernel while the daemon is stopped), takes its one terminal-owning child
  (`ZmxDaemonLeader`) and parses that terminal's foreground group the same way.
  It connects only to a daemon it has not matched yet: a connection to a stopped daemon stays in its queue of 128, and
  once that is full `zmx list`, `attach` and `kill` read the refusal as a dead daemon and delete the socket. A live hidden split is
  captured while its backing surface exists; an ordinary or rerun hidden split remains nil.
  At exit a live pane with no surface yet is read through its daemon too, under the autosave's directory rule, and what
  the daemon answers outranks the pending argv, an idle shell included: that argv is from the previous run.
  A lookup miss leaves that pane unread and no other; once the deadline passes, no further pane read starts.
  A launch that quits before its scene mounts runs the capture too (`AppDelegate.flushUnmountedLaunch`, #1352) and saves
  only windows holding sessions, since one whose file could not be read is an empty tree over an intact file.
  Strip login `-` before shell recognition; a known shell with only flags is idle and omitted, while
  scripts/payload args remain, including `/bin/sh <script>`.
  System shutdown, restart, and logout skip quit confirmation so `applicationWillTerminate` can capture
  commands and flush stores. Force quit preserves earlier snapshots/cwd but skips this exit path.
  Replay arms ONLY on a launch restore: `session(from:launchRestore:)` copies
  `foregroundCommand`/`splitForegroundCommand` under `launchRestore` alone, so a mid-run window reopen or
  Recent Closed reopen never replays a capture. `session(from:)` arms the `session.restore` pins on every
  rebuild, both reopens included, since the rebuilt session gets new surfaces.
  Consumption is one-shot AND durable, and that rests on WHERE the launch arms it.
  `session(from:launchRestore:)` seeds the TRANSIENT `pendingForegroundCommand`/
  `pendingSplitForegroundCommand`, which `snapshot()` does not serialize, and leaves the persisted fields
  nil; `loadStore` strips the file in the same step.
  So no save landing between arming and the surface spawning can write the argv back — several do land
  there (`applyInactiveWindowSidebarHiding`, the debounced save `reselectIfSelectionHidden` schedules),
  and arming the persisted fields instead would let any of them resurrect it.
  A crash can then cost a restore but never repeat one; a failed strip disarms the pending slots rather
  than leaving a replay nothing recorded.
  Anything else that must cancel an armed replay clears those slots too, never the persisted fields:
  `recoverOrphanedWindows`, `Session.clearPendingRestoreOverrides` on the soft-close round trip, and
  `restore.clear`, which the socket can receive before the later windows' decks have mounted.
  The pending pair is consumed on the first PERMITTED surface-creation attempt, not at view construction
  (`LaunchSeedProvider`): while a pane waits on its launch spawn permit the argv and pin stay on the
  session, so `restore.clear` disarms it and a clean quit re-captures it across that window. The on-demand
  arm (`restore.capture`) keeps its rerun-only boundary.
  Against STALE files from older builds, `loadStore` also rewrites a snapshot that carried captures on a
  mid-run reopen, and `recoverOrphanedWindows` drops captures while the sticky override still arms
  (a corrupt index must not re-execute a closed window's last command).
- `ForegroundAutosave` fills the same slots every 5 minutes while the configured mode is `rerun` or `live`, for the exits
  that run no code: a crash, a force quit, SIGTERM, a power loss. It has no setting, command or read-back by decision.
  Its samples differ from the other captures because nobody is asking for them and a replay starts in the pane's directory:
  - only a program whose kernel cwd is the directory the next launch starts the pane in is kept, compared by device and inode;
  - the slot carries that directory (`TerminalBlock.sampledDirectory`), and `savedForegroundCommand` leaves a sample out of a
    save once the pane has moved. Writing the slot any other way drops the stamp, so exit and on-demand captures are exempt;
  - a failed pid lookup keeps the previous sample; a shell, an unreadable argv or another directory clears it;
  - a Live pane is read through its daemon, so a split hidden since the launch counts. With no daemon either, its waiting
    command stays out of the file and a second crash before it is shown loses it: saved, it could replay after it already ran;
  - under `none` only stamped slots are cleared.
- A captured command whose directory is gone is dropped when the pane spawns (`LaunchSeedProvider`), whichever capture wrote
  it: the pane then starts in `$HOME`. The creation command or pin still applies.
- Restore captured argv only in `rerun` or a wrapped `live` pane, and only when basename is absent from user
  `restore-denylist.conf`, seeded with `tmux`, `screen`, and `zellij`. A control character anywhere in the
  argv also refuses, matching what `session.restore set` rejects a pin for: the line is typed, so the line
  editor reads the byte before the shell parser and quoting cannot protect it. U+FFFD refuses with it,
  since `parseProcArgs` decodes lossily and replaying it would run a different argument. A `!` refuses when
  the line is typed into csh or tcsh (`LaunchSeedPolicy.receivingShell`: ghostty `command`'s program, else
  the account's login shell), which expand history even inside single quotes; Live's zsh and fish wrappers
  keep it literal, and a deliberate pin is not checked. All refuse at RENDER, keeping `hadForeground` true so a stale `initialCommand` stays preempted.
  Loading a snapshot skips the dispatcher, so both sinks of a pin, `restoreInput` and `ZmxLaunch.surfaceSeed`,
  refuse a control character through `CommandRestore.pinnedLine`; a new replay-time check goes there.
  Feed captured argv once through
  shell-quoted `config.initial_input` in rerun mode, then nil it. A wrapped live pane consumes the pending
  argv only after configuration succeeds and passes it as a create-only zmx attach payload. An existing
  daemon ignores the payload; a missing daemon runs it, then starts the final integrated login shell.
  Fallback never consumes. Only one foreground process from a typed pipeline/compound command can be captured.
- `session.new --command` persists durable `initialCommand` and restores through shell-replacing
  `config.command`; fresh creation always runs, restored creation honors `rerun`, and captured
  foreground wins. Do not consume `initialCommand`; remove it only when primary exit promotes a split.
  `restore.capture`, `restore.clear` and tree foreground fields are the control surface; the tree fields
  report the live process, not the captured slot, which [[control-api]] keeps read-back-free by design.
- `newSessionDirectory` is raw `home|currentSession|custom`, with fixed custom path. Unknown/blank/missing
  values fall back home. Every GUI creation path resolves once from the `focusedCwd` of
  `newSessionDirectorySource`: the selection only when it is in the destination workspace, else that
  workspace's most recent session (its first when none is recent); only an empty workspace takes the
  selection. Setters save only. Control `session.new --cwd` remains explicit and ignores this setting.
- `cursorStyle` is a raw string that `effectiveCursorStyle` recognizes only as `block|bar|underline`, and
  `cursorBlink` is ghostty's own `?bool`. Unlike the two keys above, neither is emitted unconditionally:
  only a RECOGNIZED style emits `cursor-style`, and `cursorBlink` emits whenever it is non-nil.
  nil, and any unoffered name including ghostty's real `block_hollow`, resolve to nil and emit nothing,
  leaving the config chain to pick the shape — an unknown value is stored yet still silent.
  `block_hollow` is excluded because an unfocused surface is already marked by drawing its cursor hollow.
  nil `cursorBlink` is a third state rather than off: the cursor blinks AND DEC mode 12 can still change it,
  while either explicit value takes DEC mode 12 away. `DECSCUSR` wins over all three.
- `inheritGlobalGhosttyConfig` defaults off. It changes which files load, so its setter saves then reloads
  unconditionally; it is not a config line or live mirror. Scoped config always loads.
- `attentionButtonEnabled` defaults off and mirrors to `GhosttyApp` for live titlebar redraw. Its three
  states belong to notifications.md; it opens an already-controllable attention surface.
- `DockBounce` is raw `off|once|untilFocused`, nil/unknown = off. `off`, not `none`, avoids
  `Optional.none`. Mirror it to `NotificationManager` for the next notification, without appearance
  redraw. The picker maps off to nil; behavior belongs to notifications.md.
- `notificationSoundName` is nil/empty silent. Mirror it to `NotificationManager`; it attaches to
  delivered banners in OSC/control paths and follows notification authorization/Focus. Picker None maps
  nil and previews.
- `confirmCloseSession` defaults off and is read on demand, without a mirror. Prompt only for GUI active
  close and sidebar row close; skip under XCUITest. Control `session.close` must never prompt.
- `confirmQuit` defaults on (nil) and is read on demand. Off (false) skips only the plain quit alert, never
  "Restart to update?"; the alert's "Don't ask again" box writes false only when Quit is chosen, and its
  text names Settings ▸ General as where to turn it back on.
- `hiddenInterfaceElements` stores raw names and preserves unknown values while toggling known ones; empty
  maps nil. Titlebar cases are `sidebarToggle`, `backForward`, `workspaceName`, `sessionName`, `windowName`, `remoteHost`,
  `sessionContext`, `recentSessions`, `snoozed`, `scratch`, `split`, `dashboard`, `quickTerminal`, `customCommands`,
  `overlayToggle`, `updates`;
  sidebar cases are `newWorkspace`, `newSession`, `flaggedView`, `focusFilter`, and row-level
  `workspaceAddSession`, `workspaceIcons`, `sessionIcons`, `workspaceChevrons` ([[sidebar]] owns its layout) and
  `sessionProgress`, which hides only the row's progress bar ([[control-api]] Progress).
  The two icon toggles show the glyph their rows
  draw, so they share it with `focusFilter` and `quickTerminal`.
  A `hiddenByDefault` case (`backForward`, `workspaceName`, `customCommands`, `overlayToggle` and `snoozed`) is governed by
  `shownInterfaceElements` instead, the same shape with the opposite sense, and its name in the hidden list is ignored. Attention
  has its separate default-off setting.
  `updates` is one of the two state-shown controls (CLAUDE.md): its button sits at the far right outside the group counts and
  shows only while `UpdateFlow.showsIcon` holds, a scheduled find Sparkle left to it; hiding the element hides the
  button and leaves Sparkle silent until Check for Updates, `update check` or a later launch's check.
  The other is a workspace's triangle, shown only while the workspace has rows ([[sidebar]]).
  `Info.plist` sets `SUAllowsAutomaticUpdates` false: Sparkle's silent download bypasses its user driver on the find,
  so the button stays hidden while the staged update waits for a quit or Sparkle's week-long impatient re-offer.
  `workspaceName` leads the identity as `workspace — session — window`, looked up from the ACTIVE SESSION
  (`workspace(forSession:)`, never `currentWorkspaceID`, which an empty workspace can hold while the old
  session stays selected). `TitlebarComposition` caps it at `workspaceNameLimit` characters with an
  ellipsis, display only, because the identity is one tail-truncated text and an uncapped prefix would
  push the session name off the bar. The OS window title (`WindowTitleSync`) does not carry it.
- `InterfaceElement` owns section, display name, and the resting glyph its control and Settings toggle
  share; the tab lists `settingsOrder(in:)`, text-only elements first. Mutate the raw set, then push
  resolved known values to `GhosttyApp`. SwiftUI gates with `shows(_:)`; the AppKit row "+" checks the
  mirror on hover. Titlebar group dividers appear only between adjacent groups that each retain at least
  two buttons, as computed by `titlebarGroupDividers`. Add a case/render gate only after user approval.
- `autoHideSidebarInactiveWindows` defaults off. On every become-key/main, not resign,
  `WindowLibrary.applyInactiveWindowSidebarHiding()` shows the active window and hides other open
  sidebars, even when frontmost id was pre-set. Enabling applies immediately. While on, manual hide is
  transient and refocus shows it; turning off leaves current hidden states. Persisted visibility changes
  already refresh the window-list cache.
- `welcomeShown` records that the first-run Help-extras alert has been shown; the launch that shows it
  writes true before running any installer. `FirstRunWelcome.isDue` also requires no prior-launch state
  (`settings.json`, `workspaces.json`, `windows/`) in the state directory, so an upgrading user whose
  settings predate the flag never sees it. Decide it in `agtermApp.init()`: the first launch saves its own
  window within a second of the scene appearing, which would read back as prior state.
  `WelcomeAlert` suppresses itself under XCUITest.
- `flaggedViewLayout` is a raw `FlaggedViewLayout` (`flat`|`plain`|`tree`), nil for the default `flat`, resolved by
  `effectiveFlaggedViewLayout` and mirrored to `GhosttyApp.flaggedViewLayout`. App-wide, never per window.
  Every sidebar Coordinator picks it up on `.agtermAppearanceChanged`, and only one showing the flagged view
  rebuilds. The picker sits at the bottom of the General tab's Sessions section: the Interface tab is full at
  540x750. A grouped Form scrolls, so an
  overflowing tab still reports every control hittable, and its last text can sit inside the window while
  the section's bottom inset does not, so check that scrolling the tab does not move the closing hint.
  The control catalog carries it as `sidebar.flagged-layout` ([[control-api]]).
- `sidebarDensity` is a raw `SidebarDensity` (`default`|`compact`), nil for the default, resolved by
  `effectiveSidebarDensity` and mirrored to `GhosttyApp.sidebarDensity`; app-wide. `SidebarDensity` owns every
  metric it changes, and [[sidebar]] owns how a mounted outline applies them. Its picker shares a row with Sidebar font
  size in Appearance, which must not scroll with Follow system appearance on; Theme and that toggle share a row
  for the same reason.
  The control catalog carries it as `sidebar.density`.
- `sidebarWorkspaceWeight` is a raw `SidebarWorkspaceWeight` (`light`…`bold`), nil for `medium`, resolved by
  `effectiveSidebarWorkspaceWeight` and mirrored to `GhosttyApp.sidebarWorkspaceWeight`; app-wide. It sets only the
  workspace name's font weight, and `RowContent.workspaceWeight` reloads those rows on a change. Its picker sits under
  that row in Appearance. The control catalog carries it as `sidebar.workspace-weight`.
- `terminalInputSource` is a macOS input source id, nil = off. `InputSourceLock` in `agtermCore` decides and
  `TerminalInputSource` is the only caller of Text Input Source selection: it selects the id while agterm
  is active and any of its windows is key, whatever holds first responder there (terminals, pages, palettes,
  ask dialogs, rename fields, Settings, alerts), in `lock` reselects on every source-change notification, and
  restores the earlier source otherwise and in `applicationWillTerminate`.
  One app-wide rule, because a responder-scoped lock released in some text fields and not others.
  Key window alone is not enough: a long-running instance was measured enforcing over other apps with
  agterm in the background, the window still reporting key unidentified. `isActive` is true while the
  quick panel is key over another app (measured), so the gate keeps it, and activation edges are observed
  alongside key-window ones. The source-change notification reaches agterm while it is inactive and another
  app is frontmost (measured), so the observer needs no suspension override.
  Selection is system-wide and macOS restores nothing itself (measured with the per-document input source
  option off), so a crash leaves the current source selected; never persist the baseline to restore at the next
  launch, which would overwrite a later choice made elsewhere.
  `inputSourceMode` is a raw `InputSourceMode`, nil = `lock`, set on `InputSourceLock.mode` with the id.
  `switchOnFocus` selects the id on entry and when the configured id changes (`engagedTarget`), leaves
  manual switches alone, and restores the earlier source when agterm loses the keyboard, as `lock` does.
  A refused selection keeps that span in switch mode, since the earlier source is still owed,
  and drops it in lock mode, which retries from the current source.
  Its `Mode` picker sits under the layout picker and is disabled while the layout is Off.
  Deliberate control exemption, like `newSessionPlacement`: no command sets or reads either.
- `linkOpenMode` is raw `LinkOpenMode`, nil = `browser`, read through `effectiveLinkOpenMode` at each link
  click; nothing renders from it. Its picker sits in the General tab's Mouse section, and
  the tab must not scroll. The control catalog carries it as
  `browser.links` ([[control-api]]).
- `macIdleMinutes` is the Settings ▸ Phones inactivity timer, nil = off, read through `effectiveMacIdleMinutes`, which
  resolves any value outside `MacActivity.idleChoices` to off. Off leaves away to the lock and display sleep, since a Mac
  kept awake never sleeps its display. `ControlServer.macInUse` reads it on every check, so no mirror exists; it
  decides phone alert deferral and hold admission alike. Deliberate control exemption, like `newSessionDirectory`: no
  command sets or reads it.
- `pairingSshd` is the Phones tab's non-standard ssh server choice (`PairingSshd`), nil or disabled for the system sshd; it stores
  the fields as entered and `resolved` validates them, so an invalid entry shows its problem and disables Add Phone.
  `PhonesSettings.select` takes each save through the tab's `.task(id:)`, validates it at once and drops any probe
  still running; the probe follows once the edit settles (400 ms), so typing a port dials none of its prefixes.
  Add Phone resolves it again (`pairing()`), so a program or config gone since the probe is refused, and the sheet
  and its invites keep that one identity.
  `phone pair` never reads it and takes `--sshd`/`--sshd-config` instead, so a GUI edit cannot change what a script
  pairs through. Deliberate control exemption, like `macIdleMinutes`.
- `phonesUseTheme` is the Phones tab's "Use this Mac's theme on phones", nil = off, so a phone follows its own light or
  dark mode. Its setter posts `.agtermAppearanceChanged`, which publishes the look or `.empty` ([[control-api]]).
  Deliberate control exemption, like `macIdleMinutes`.
- `viewerZoom` is the size factor of every text viewer and review (`HtmlPageKind.isText`), `htmlOverlayZoom` that of
  every other page; both nil = 1, which is the terminal's size in Settings for native text and actual size for the rest.
  They stay apart, so sizing a review never resizes a web page the user keeps open.
  Only the font commands step them, through `SettingsModel.stepZoom`, which saves and mirrors to `HtmlOverlayRegistry`
  without `persistAndApply`: nothing else renders it, so a keypress must not broadcast an appearance change.
  No Settings control.
- These settings are GUI-only unless the control catalog explicitly says otherwise. Do not add settings
  commands merely to mirror chrome; user actions already have control coverage.
