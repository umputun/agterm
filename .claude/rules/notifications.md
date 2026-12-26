---
paths:
  - "agterm/Notifications/NotificationManager.swift"
  - "agtermCore/Sources/agtermCore/Notifications.swift"
  - "agtermCore/Sources/agtermCore/AgentStatus.swift"
---

## Notifications

- OSC 9/777 reaches `GHOSTTY_ACTION_DESKTOP_NOTIFICATION`; copy its call-scoped C strings immediately,
  recover the `GhosttySurfaceView`, and call `NotificationManager.notify`. `GHOSTTY_ACTION_RING_BELL`
  is not a notification source.
- OSC 9;4 progress is not a notification: it raises no badge, banner or sound. [[control-api]] Progress owns it.
- `NotificationManager` is an `@MainActor` singleton and `@preconcurrency`
  `UNUserNotificationCenterDelegate`. It resolves `Session` and `PaneRole` by surface identity, applies
  suppression, always increments `unseenCount`, and posts only when `bannersEnabled`. Authorization is
  best-effort; request `[.alert, .badge, .sound]` from the scene task. `willPresent` returns
  `[.banner, .list, .sound]`. `clearDelivered` removes `TerminalNotification.sessionIdentities` on focus:
  the three pane IDs and the control slot.
- `send(toSession:)`, used by `notify`, shares badge, banner, bounce and sound behavior but deliberately
  skips focus suppression and posts under `controlIdentity`, its own slot per session, so a pane's OSC
  banner cannot replace an explicit note (#770). Repeated notes still replace each other.
- Log every post and suppression at `.notice`, including the focus and banners-off gates (#286).
  Lower levels are not persisted by default, so post-event `log show --last 30m` depends on notice.
  When banners are off, return
  `ControlNotify.bannersOffNote` in `result.text`; plain `ok` cannot distinguish suppression from failure.
  This follows the `session.restore` note precedent; there is no runtime settings command.
- A snoozed session's delivery is held while `AppStore.snoozeHoldsDelivery` says so (snoozed and not showing; context
  visibility and the selected-until-left hold never release it). Every delivery point counts first and asks it before
  banner, bounce, sound or push: `NotificationManager.snoozeHolds` (logged at `.notice`), the control
  `notify` arm and agterm-server's, which return `ControlNotify.snoozedNote`, the phone push and held-question paths in
  `AppStore+AgentAsk`, auto-follow's blocked consume, and a presenting viewer's sound (`playRemoteSound`). An origin
  publishes a control notify to its subscribed viewers and a status sound to the presenting viewer before its own gate,
  and each viewer gates delivery on its own snooze. Raw status, unseen counts and events keep updating, and nothing replays at return.
  Badge sums filter per session before summing (`countedUnseen`, one `snoozeHeldIDs` pass per count): both trees'
  badges, `WindowLibrary.totalUnseenCount`, and the folded marks `companionsByStatus` and
  `companionsNeedingAttention`. Snoozing drops a pending deferred push (`PhonePush.suppress`), so an unsnooze never sends
  a late one.
- Suppress only when `TerminalNotification.shouldDeliver` sees both an active app and the firing surface
  as the key window's first responder. Do not use `AppActions.focusedSurface()`: its active-session
  fallback mistakes sidebar focus for viewing the pane.
- `TerminalNotification.identity` encodes `"<windowID>:<sessionID>:<paneRole>"`, coalescing repeats and
  carrying the click target without `userInfo`; `parseIdentity` decodes the control slot's `notify` suffix
  to `.main`. `didReceive` activates the app and calls `AppActions.reveal`: select
  the session, clear its badge, derive its workspace, focus the pane, and raise its window through
  `WindowRegistry.raise`, which deminiaturizes first. Unknown sessions only activate; a missing split
  falls back to primary. Activation and first-responder changes do not order a background window front.
  XCUITest cannot drive the notification delegate, so verify clicks and the raise manually. Internal `reveal` composes controllable selection and is keep-in-sync exempt.

## Badges

- `Session.unseenCount` is observed but excluded from `SessionSnapshot`. `BadgeView` draws an accent
  capsule capped at `99+`, role `.staticText`, ID `notify-badge`; workspace rows roll up descendant counts.
  Dependency reads plus `snapshotBadges`/`reloadChangedBadgeRows` limit reloads to changed rows.
- Selection and pane focus clear unseen state and delivered banners. App activation does not transition
  the retained first responder, which caused #155; the `didBecomeKey` observer therefore calls
  `clearUnseenOnRefocus` only when `liveFocus` says this pane is the key window's first responder.
- A keystroke or dictated insert in a main or split pane clears a nonzero unseen count through that pane's
  `onUserInput`, so a `notify` aimed at the session being typed in does not stick (#945). The key's kind and
  `StatusReset.clearsBadge(on:)` under the Badge reset setting decide it: any key, a submit only, or never.
  It leaves delivered banners alone, or the next key would pull a banner that just arrived. `session.type`
  never fires `onUserInput`, so injected input clears nothing.
- A pane swap clears delivered banners for that session. Notification identifiers encode the pane role and
  cannot be retagged in place, so leaving them delivered would make a later click reveal the wrong terminal.
  The unseen count is unchanged.
- `notificationBadgeEnabled` gates session, workspace, and Dock counts through `effectiveUnseen`, including
  `RowContent.unseen` so toggles reload rows. It never gates the agent-status glyph.
- `DockBadgeController` shows host-free `WindowLibrary.totalUnseenCount`. Use
  `UNUserNotificationCenter.setBadgeCount`, not `NSApp.dockTile.badgeLabel`, which stores but does not draw
  agterm's value. The modern API preserves the adaptive icon, so never override `applicationIconImage`.
  Clear the OS-persistent badge in `applicationWillTerminate`; `willClose` cannot do this because
  `isTerminating` makes `closeWindow` a no-op.
- `apply()` observes and re-arms on `totalUnseenCount`. Explicitly refresh after window close, control
  `window.close`, and `ContentView.resolveStore` reopen; observe `.agtermAppearanceChanged` for the
  non-observable toggle. This derived chrome is keep-in-sync exempt.

## Bounce and sound

- `DockBounce` is `off`, `once`, or `untilFocused`, with nil resolving to `off`; avoid `none` because it
  collides with `Optional.none`. `once` requests `.informationalRequest`; `untilFocused` uses
  `.criticalRequest`, which macOS cancels on activation, so no cancellation bookkeeping is needed.
  Bounce after every unseen increment in OSC and control paths, independent of banners. Both requests are
  no-ops while frontmost, so no extra app-active gate is needed.
- `SettingsModel.applyDockBounce` mirrors the setting into `NotificationManager`; it is neither a Ghostty
  key nor rendered chrome. The GUI-only picker is keep-in-sync exempt. Bounce is visually verified.
- `notificationSoundName` is nil/empty for silence or a system sound name. Attach it as
  `UNNotificationSound` to both OSC and control banners; do not use raw `NSSound` (#232). Sound must obey
  banners, authorization, and Focus, unlike badge and bounce. Assume `.aiff` without an extension;
  `default` and `beep` use `.default`. Same-pane requests coalesce, and `StatusSoundPlayer` throttling is
  irrelevant except for picker preview.
- `SettingsModel.applyNotificationSound` mirrors the next-delivery value. The Notifications picker maps
  None to nil and previews choices. It is keep-in-sync exempt; per-call sound remains
  `session.status --sound`.

## Agent status

- `StatusIconView`, an `NSImageView` beside `BadgeView`, draws every non-idle session as an SF Symbol
  in a 16pt slot at 13pt, with no selected-row hiding. Idle collapses its width to zero; a zero-count badge
  also collapses, with the inter-item gap owned by the badge.
- Default states share `circle.fill` and differ by tint. Discussion #277 rejected marked circles because
  their interior marks are illegible at row size. `AgentStatus.symbolName(override:configured:)` resolves
  per-call shape, configured status shape, then `circle`; require both arguments so omitted settings fail
  compilation. The set is `circle`, `square`, `triangle`, `triangle-down`, `play`, `diamond`, `capsule`,
  `seal`, `star`, `bolt`, `bell`, `checkmark`. `seal` reads close to circle and `bell` is also the titlebar
  Attention glyph; both are kept deliberately. `hexagon`/`octagon`/
  `pentagon` resemble circle, `app` duplicates square, `rhombus` duplicates diamond, and `drop` draws
  visibly larger than the rest at this size.
  A raw value is the public name and is never renamed once released; `symbolName` maps it to the symbol,
  `"<raw>.fill"` except `triangle-down`'s `arrowtriangle.down.fill` and `checkmark`, which has no fill
  variant (#940). Its stroke is `isStroke` and every renderer draws it heavy: at regular weight it paints
  about a third of `bolt.fill`, the lightest filled shape, and heavy was picked by eye in a real row.
  `displayName` is the picker label.
  A viewer older than a shape throws on it, so `PresentationHub.acceptedShapes` clears a shape outside the
  set the subscriber's kinds name: `original` without `status.shapes`, `expanded` without
  `status.checkmark`. A shape added later needs the same gate under a new kind.
  Keep `ControlArgs.shape`, website command docs, and agent skill lists synchronized; CLI and dispatcher
  validation derive from `validNamesList`/`validNamesPhrase`.
- `GhosttyApp.statusColor(for:override:)` similarly resolves per-call `#rrggbb`, configured status color,
  then the muted lavender-grey `#DBD9E6`, system amber, or system green defaults. SwiftUI `StatusGlyph`
  uses the same shape and tint helpers.
- The glyph is `.staticText`, ID `agent-status`, accessibility value equal to the state. Color and shape
  are not accessibility-observable, so end-to-end tests assert command and `tree` state, not pixels.
  `RowContent.agentIndicator` and the update dependency read restrict reloads to changed rows.
- Blink adds an opacity `CABasicAnimation` only while visible and when Reduce Motion is off.
  `SystemAccessibilityObserver` translates the workspace notification to
  `.agtermAccessibilityDisplayOptionsChanged`, and the sidebar reapplies visible glyphs. Dashboard pills
  gate their SwiftUI repeat with `accessibilityReduceMotion`. Retain `blink` so both resume when re-enabled.
- `completed --auto-reset` clears the session entered in `AppStore.selectSession` and the session left in
  `selectedSessionID`'s observer, so a new session, an undo or a reopen clears it too; hooks cannot infer
  agterm selection. `restoringSelection` (a reload, or another Mac's change under `preservingSelection`)
  and a `headless` store (agterm-server, whose selection nobody looks at) skip the departure clear.
- Window and server snapshots keep a primary or split pane's shown completion by pane UUID and the shell of the
  daemon it ran in when written, by pid and `ProcessRecord.started` (`Session.completionLeader`, read from
  `daemonProbe`), until cleared; a shell whose start cannot be read is unknown, so a reused pid never matches.
  No probe, no running daemon, or a mounted surface that is no zmx client saves none.
  It returns, without a status event or sound, only while that daemon still runs the pane: another shell under the
  same identity (a restart, a respawn, a hidden pane whose shell ended before its first attach) never takes it.
  A restore holds it in `Session.unsettledCompletion` until `settleRestoredCompletions` compares the leader, and
  `paneAttached`, on a pane's role report, clears a shown one whose attach found another leader.
  A settled one keeps `Session.statusRestored` until the next write. It is announced only as `tree.changed`, which
  `session wait` re-reads, and sent as `PresentationStatus.restored` to a viewer listing `status.restored`, which
  shows it without a status event and keeps the flag; an older viewer gets idle in its place.
  The block of a review put back on its session (launch, a reopened window, a row attached again) carries the same flag.
  Promoting its split re-tags any completion in place (`promoteSplit`), keeping its time and leader.
  The app settles once after the launch reap, or at once for a window reopened later; an unreadable socket counts
  as gone, since nothing settles it again. The server settles on every listing; a record it cannot read
  (`clients` nil) waits for a later listing.
  A confirmed kill of a pane with no surface (`daemonKilled`) clears it, and a dropped one is saved away.
  A clear whose save fails leaves the old snapshot on disk (`snapshotUnsaved`) until a later save succeeds: a crash
  in between brings the completion back while the same shell still runs.
- Clear Status is the first row-menu item when non-idle and also appears in the menu bar and palette.
  Row menus target their node; global surfaces call `clearActiveSessionStatus`; all set an empty indicator.
- Mark for Attention is the row-menu item for idle targets, with no menu bar, palette or keymap form.
  `AppStore.markForAttention` sets a plain `completed` on the idle ones and skips the rest, so a live
  status is never overwritten. No `autoReset`, or visiting the session would undo the mark.
  Untagged, it reads as the primary pane's: right or scratch typing leaves it.
- `GhosttySurfaceView.keyDown` always calls `onUserInputClearsStatus(isInterrupt:)`. Main `.left`, split
  `.right`, and scratch `.scratch` factories own the pane-scoped decision, allowing scratch to clear
  without `view.session`. `AgentIndicator.clearedBy` takes the key's kind (`InterruptKeystroke.classify`:
  interrupt, submit for a bare Return or keypad Enter, else other) and the `StatusReset` mode: blocked and
  completed clear on any key under `firstKey`, on submit alone under `enter`, never under `never`;
  under `enter` an interrupt also clears blocked, so a cancelled prompt does not stay blocked; active
  clears on interrupt in every mode; and only when the key's pane owns the status. Thus foreground typing
  cannot clear another pane's status. An interrupt also ends its own pane's retained activity when the row
  shows another pane's status (`AppStore.clearStatus(by:)`).
- `session.type` fires that same clear through `GhosttySurfaceView.injectAsUserInput`, the input a blocked
  agent was waiting for having arrived. Injected text classifies as submit when it carries a newline and
  other otherwise, never interrupt, like the AX insert, and an EMPTY payload clears nothing — `inject` queues no keystrokes yet still returns true. Unlike the AX insert it does not
  fire `onUserInput`: that stamps the user as present and holds off auto-follow, which a script typing into
  a background pane must not do. `quick.type` keeps plain `inject`; the quick terminal is no session and
  carries no glyph.
- While a session is blocked, a `session.status` write from another pane that is not itself `blocked` leaves the
  block shown: no status change, no `statusChangedAt` restamp, no control event. Otherwise one pane's
  `PostToolUse`-driven `active` erases the other's block seconds after it is set, which is
  `cookbook/two-agent-chat`. The write still counts as that pane's activity and plays its sound
  (`AppStore.applyControlStatus`, [[control-api]] owns the activity rule). `blocked` passes so a second pane can
  report its own; `idle` does NOT, because two bundled hooks emit it unprompted from their own pane — Codex's
  `session-start` and the shell integration's `_ags_precmd`. Panes compare AFTER `AgentIndicator.normalizedPane`,
  or a promoted survivor's baked `.right` fails to match the `.left` its own block is stored as. Internal clears
  end only their pane's status and show what another pane still runs (`showRemainingActivity`).
- A Claude subagent shares its main agent's pane, so pane precedence cannot separate them. The Claude adapter
  instead posts a subagent's `active` with `--if-idle`, which applies only to an idle row; its `blocked`
  still applies. Accepted gaps: the main agent's activity can replace a subagent's block, and a block the
  answering key leaves in place (a digit under `enter`, any key under `never`) stays until main's next event.
- Two blocks in one session still collapse: the second pane's `blocked` replaces the first, and clearing it
  from that pane leaves nothing. Only per-pane status storage fixes that; discussion #517 tracks it.
- Interrupt means Esc (`keyCode == 53`) or bare Ctrl-C: control with no command/option/shift and either
  character `c` or physical key code 8. Physical matching covers non-Latin layouts; character matching
  covers Dvorak; excluding shift preserves Ctrl-Shift-C.
- On pane teardown, `closeSplit`, `closePrimaryPane`, and `closeScratch` clear status and activity owned by the
  removed `.right`, `.left`/nil, or `.scratch` pane, respectively, as they do search state.
- Input clearing covers an Esc/Ctrl-C decline and completed re-engagement, and clears active on an
  interrupt, so a cancel no status hook reports still clears. A prompt `PermissionRequest` does not
  cover turns blocked only through `Notification[permission_prompt]`, about six seconds after the last
  keystroke.
  The main thread's `PostToolUse` reasserts `active --blink` after an answered prompt; a subagent's is
  `--if-idle` and cannot. cmux can observe its
  own permission UI and herdr scrapes PTY state; agterm does neither.
- `AgentIndicator.statusPane` also directs GUI selections needing attention. Attention and ordinary
  navigation, palettes, sidebar and Dock rows, and idle auto-follow use
  `revealActiveBlockedPane` to select split, reveal scratch, or target primary. Idle and active preserve
  current pane choice, and a plain visit keeps the one chosen in a hidden split (see [[menu-actions]]).
  Control `session.go next-attention|prev-attention` changes only selection; pane
  reveal remains a GUI/auto-follow concern.

## Titlebar attention

- With `attentionButtonEnabled` off by default, `customTitlebar` places a bell after recent sessions and
  before scratch/split/quick-terminal controls. It derives live state from
  `WindowLibrary.attentionAcrossWindows`, every open window's non-idle sessions in one
  `AppStore.attentionPrecedes` order: empty is disabled `bell` at about 0.35 opacity; non-blocked is
  enabled `bell` in `chromeText`; any blocked is enabled `bell.fill` in `blockedStatusColor`. There is no
  count or pulse. That getter reads a private open-set version the library bumps on every store load and
  drop, because `stores` is observation-ignored and a background window closing changes neither
  `windows` nor `frontmostWindowID`.
- Clicking opens the mouse popover of `SessionPopoverRow`s with `StatusGlyph`, ordered
  blocked, active, completed, subtitled by `attentionSubtitle` (window name first once more than one
  window is open). Selection closes the popover, then `AppActions.selectAttention` on the next turn:
  it rechecks the owning window's modal gate, raises it through `WindowRegistry.raise` plus
  `takeFrontmost` when it is not the active one, and reveals the tagged blocked pane through
  `revealActiveBlockedPane` exactly as the per-window path does. Ctrl-Shift-I, Navigate > Go to
  Attention, and Show Attention in the palette retain the searchable keyboard surface over the same
  list. The Dock menu stays scoped to its captured window.
- The button ID is `attention-button`, with help and value `none`, `attention`, or `blocked`.
  `WindowContentView` mirrors `GhosttyApp.attentionButtonEnabled` into state and refreshes on
  `.agtermAppearanceChanged`, not `model.settings`. This mouse form of controllable attention selection is
  keep-in-sync exempt.
