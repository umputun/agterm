---
paths:
  - "agtermUITests/**/*.swift"
  - "agtermTests/**/*.swift"
---

## Application-hosted tests (`agtermTests/`)

These run inside the app, so a mistake can kill the host instead of failing an assertion.

- The run draws nothing on screen. `HostedWindowHider`, the test bundle's principal class, makes every
  window created after bundle load start at `alphaValue` 0; the launch window predates it and is covered
  by `HostedTestPlaceholder`. Windows stay ordered in and key-eligible, so `isVisible` assertions hold.
  `isKeyWindow` still reads false after `makeKeyAndOrderFront`, since the host never activates the app, while
  `firstResponder` tracks; a key-window gate cannot be exercised there.
  A test that needs an opaque window sets `alphaValue` itself. View captures (`cacheDisplay`,
  `ImageRenderer`, `WKWebView.takeSnapshot`) are unaffected; a screen-composite capture would be blank.
  A popped-up `NSMenu` is a window-server surface outside `NSApp.windows`, so the hook cannot reach it.
  A hosted test records the popup request instead, and leaves the
  menu actually opening to `agtermUITests`.
- **Set `isReleasedWhenClosed = false` on every test-owned `NSWindow`.** The initializer defaults true;
  `close()` can over-release a window still held by `registeredWindows`/`WindowRegistry`, then crash at
  the main-queue autorelease-pool pop. xcodebuild reports `Restarting after unexpected exit, crash, or
  test timeout`, may restart and finish, and can fail only on CI or after unrelated tests alter reuse.
  `orderOut(nil)` is safe.
- For a dead host, inspect `xcrun xcresulttool get test-results tests --path <xcresult>`.
  `~/.local/state/ghostty/crash/*.ghosttycrash` is a sentry envelope: split its header and
  item-header/payload pairs, write the minidump attachment as `.dmp`, then run
  `lldb -b -o "bt all" -c <dmp>`. CI discards both sources, so temporarily upload the crash directory
  and `build/DerivedData/Logs/Test/*.xcresult` under `if: failure()`, then remove the step.
- **A menu fixture needs `NSMenuItem.usesUserKeyEquivalents = false` in `setUp`, restored in `tearDown`.**
  AppKit substitutes an App Shortcut from System Settings by menu-item title as soon as the item joins a
  menu, a detached one included, replacing the key equivalent and mask the test just set. Titles like
  "Paste and Match Style", "Zoom" and "Close" are real system commands, so a developer who rebound one
  fails on his machine alone while CI stays green. `defaults read -g NSUserKeyEquivalents` names the
  bindings. Suppress the substitution rather than renaming fixtures: `StockMenuChordTests` needs the
  real "Close" to test chord ownership, and the substitution matches invented titles just as readily.
- In a hosted `NSHostingView`, neither `NSWindow.sendEvent` nor a direct `mouseDown`/`mouseUp` on the
  hit-tested view fired `onTapGesture`, not even on a plain `Color` (2026-11-23).
  Pin the gesture's action in a hosted test; check pointer delivery in `agtermUITests`,
  or in an isolated Debug instance when it needs a live fixture.
- A hosted probe of hover (`NSTrackingArea`) needs a window that really gets it.
  In a borderless `NSWindow` away from the pointer a sidebar cell's `trackingAreas` stayed empty and
  `updateTrackingAreas` never ran; a floating non-activating `NSPanel` placed under the real pointer got both.
  Check that `trackingAreas` is not empty before concluding anything, and move the panel, never the user's pointer.
- A simulated mouse move opens no tooltip over a web page on macOS 27.3, though the real pointer does: AppKit opens it
  from its own tracking event.
  Judge a missing tooltip with the real pointer.
- A picture of the sidebar comes from the real `WorkspaceSidebar` in an `NSHostingView`.
  A hand-built `SidebarOutlineView` keeps its column at the default 100 points and cuts names the app shows whole.
- `NSWindow.sendEvent` skips the key-equivalent pass `NSApplication` runs first, and on macOS 26 it turns an
  unclaimed `⌘.` straight into `cancelOperation:` with no `keyDown`; macOS 27 still sends it to `keyDown`.
  A hosted test sending a ⌘ chord offers it to `window.performKeyEquivalent` first, as
  `HtmlPageTestCase.sendKey` does. The owner's ordinary PRs and pushes skip the hosted job, so a hosted test
  that fails only on CI's macOS 26 may first fail in the nightly run; a throwaway branch with a push-triggered
  workflow runs it there first.
- Never pass a fake `NSDraggingInfo` to `WKWebView`'s own `performDragOperation`: the host exits with code 1 at
  the start of the next test. Assert what agterm decides before handing over (`HtmlOverlayFileDrop.admits`, the
  `draggingEntered` answer).
- A hosted `_killWebContentProcess` on a page's web view never reaches `webViewWebContentProcessDidTerminate`;
  call the delegate method directly. The document is still alive then, so its scripts keep running.
- Never stub `GhosttyApp`; its handler is the only crash record.
- `AGTERM_HOSTED_TESTS=1`, set by the `agtermTests` scheme, renders `HostedTestPlaceholder`, skips the
  launch `NSApp.activate()`, and skips the scene task that assigns `appDelegate.library`; it stays nil.
  The placeholder makes its window transparent and click-through and keeps it ordered in:
  ordering out the launch window exited the host before XCTest connected.
  SwiftUI's `@NSApplicationDelegateAdaptor` also makes
  `NSApp.delegate as? AppDelegate` nil, so obtain the delegate another way. The local placeholder window
  exists (`NSApp.windows.count == 1`, title "Agterm"), but another-process CI launch may hit FB11763863
  and create none.

## UI tests

- `agtermUITests/` launches the real app and drives UI behavior unavailable to host-free tests.
  Run with `xcodebuild test -project agterm.xcodeproj -scheme agterm -destination 'platform=macOS'`.
- Default UI-test launches bypass live-session wrapping through the existing UI-test sentinel. Only
  `ZmxLiveUITests` and `ScreenshotUITests` opt in (`enablesZmxForUITest`, which sets
  `AGTERM_UITEST_ENABLE_ZMX=1`); each kills its exact test daemons in teardown through the shared
  `reapTestDaemons` in `agtermUITests/ZmxTestDaemons.swift`, so none leak into later tests.
- Pass a temporary `AGTERM_STATE_DIR` in the launch environment; `agtermApp.restoredStore()` honors it.
  Verify the native `Open Directory...` panel manually.
- **Use `app.launchForUITest()`, never `app.launch()`.** FB11763863 on macOS 15+/Xcode 16+, including
  Xcode 26, can leave a
  process-launched SwiftUI `WindowGroup` with a Dock icon and AX elements but no `NSWindow`, task, or
  `onAppear`; activation/order-front APIs cannot create the missing window.
  `AppDelegate.bringUITestWindowsForward` responds by reopening
  `Bundle.main.bundleURL`. `launchForUITest()` sets `AGTERM_UITEST_FORCE_SIDEBAR_VISIBLE` in the
  environment, not arguments, launches, and activates. Keep Settings non-restorable because reopen
  retriggers restoration. Diagnose with timed `NSApp.windows.count` logging; persistent zero means
  "never created". See [[reference_swiftui-windowgroup-no-window-xcuitest]].
- Use retrying `settingsControl(tab:control:)`; reopen can leave a non-key Settings window that drops the
  first tab click.
- For Metal/transient state absent from AX, assert an observable side
  effect, such as `tty>$M/<name>` identifying the focused pane.
- Type short strings: XCUITest takes about 2.5 s to type a full temp path.
  The marker directory goes into `launchEnvironment["M"]`, and `ControlAPITestCase.keyboardTTY(to:)` types it.
- One launch covers a whole flow: a step that starts where another test ends joins that test instead of
  repeating its launch and setup.
- A launch's appearance side comes from `AGTERM_UITEST_FORCE_APPEARANCE`; poll `debug.appearance` for the
  side the app last applied.
- For OSC titles, type literal `printf '\\033]2;TITLE\\007'; cat`; let the session shell expand escapes.
  `cat` prevents the next prompt from clearing the title. Raw ESC/BEL bytes can trigger line-editor
  keystrokes. Read display name from the `session-row` static text's value, and subtitle from
  `palette-subtitle`'s value. Assert cwd against `/Users/`, not the runner's different home.
  `tree --json` exposes raw `title`.
- `ReorderUITests.dragRow` must select the source and drain the run loop, drag between normalized
  coordinates, and use mouse-native
  `click(forDuration:thenDragTo:withVelocity:thenHoldForDuration:)`. Element-to-element targets the
  recycled cell text; touch `press(forDuration:thenDragTo:)` delivers AppKit dragging intermittently.
  Run one drag per fresh launch. For failures, log `validateDrop`/`acceptDrop`: no events means the
  gesture never started; wrong `dest` means delegate resolution. Query the last 90s of unified logs.
- **Never run XCUITests while the user is testing a handed-off build.** They activate apps and send real
  keyboard/mouse events even in the background. Run them before handoff or after the user finishes.
  Host-free tests are safe.
- XCUITests are outside the gate (`CLAUDE.md`), and the suite stays under five minutes, so a new UI test
  replaces an old one. Per-method preamble is about 0.1 seconds; if it returns to 18-25 seconds the
  scheme's `preferredScreenCaptureFormat` has regressed to
  `screenRecording`, whose per-method video startup made a full run take 2.5 hours.
  Target exact affected methods with one
  `-only-testing:agtermUITests/<Class>/<method>` each. Ask for it whenever focus, shortcut, native dialog or
  launch wiring changes, a refactor included: the gate cannot see those break. Recommend a class/broader run
  only for changed cross-cutting behavior such as launch, signing/bundle, eager-deck, or scene/window wiring.
- After changing a test, run `build-for-testing`; app-only `xcodebuild build` leaves a stale XCUITest
  bundle for `test-without-building`. A stale assertion may appear as `Executed 0 tests` plus restart and
  a named failure. Read the xcresult failure message, or use `xcodebuild test`.
- Palette identifiers propagate to text children, so a subtitle row can have duplicate matches whose
  `firstMatch` title is not hittable. Click
  `allElementsBoundByIndex.first { $0.isHittable } ?? matches.firstMatch`, but keep lazy `firstMatch` for
  existence waits: eager resolution fails before the row exists. Fast `Not hittable: StaticText` is this
  issue, not the slow occlusion timeout.
- For `.segmented` Picker, click the labeled descendant. For a default/menu Picker, click the picker then
  `app.menuItems["X"]`. Update the interaction when changing style.
- XCUITest-synthesized clicks do not fire a SwiftUI `Button` inside `NSPopover`; a real click makes the
  popover key. Test open and contents, then verify selection manually and through host-free APIs. Put AX
  ids on rows, not a parent that would override descendant ids. Retry opening only while no row is
  visible, since the popover can dismiss before the first snapshot. See [[menu-actions]].
- `Failed to synthesize event: Timed out while synthesizing event` or `Unable to find hit point` after
  about 90 seconds, with no assertion, indicates window occlusion such as HazeOver. The observed keyboard
  failure occurred about 64 seconds after synthesis began and the same test passed in about 13 seconds
  without HazeOver. Quit overlays and
  clear covered/minimized/other-Space windows before debugging the test. FB11763863 instead has no
  window/AX tree. The same timeout also came from typing that hid the app under test: on 2026-10-18
  `typeText` keys arrived as Command chords (Cmd-M minimized it, Cmd-H hid it, the rest reached the live
  agterm the run was launched from and opened its Open Directory panel), while
  `typeKey(_:modifierFlags: [])` was unaffected. [Unverified] where the stuck Command came from.
  A window ordered out or an unexpected Open panel seconds into typing means stop the run; do not rerun
  it on the same desktop.
- `XCUIApplication.terminate()` does not call `applicationWillTerminate`. Use ⌘Q plus
  `wait(for: .notRunning, timeout:)` for restore-command or quit-flush tests; XCUITest auto-skips the
  quit-confirm modal. `MultiWindowUITests` survives hard termination only because structural saves
  already persist the open set. Use a temp file, not unreliable `NSLog`, to instrument the callback.
- Dismiss Settings by the close button of `app.windows.containing(.any, identifier: <a control on the
  tab>)`. ⌘W also closes it and leaves the deck alone (issue #401, pinned by
  `SettingsUITests.testCommandWClosesTheSettingsWindowNotTheSession`), but only while Settings is KEY —
  the reopen path above can leave it open and non-key, where ⌘W reaches the terminal window behind it
  and takes a session with it.
- `ghostty_surface_foreground_pid` is `tcgetpgrp`, so it returns the foreground process GROUP id. Under a
  job-control shell that leader IS the program; a `--command` pane has no such shell and its leader is
  unreadable setuid-root `login`, which is why the tree read descends to the leader's children and the
  restore capture does not (see [[control-api]]). Restore skips only a known idle
  shell with no payload arguments except flags; shell scripts and `sh -c` payloads are captured. Use
  blocking `tee <file>` as the e2e marker and prove relaunch by delete/recreate.
  `RestoreCommandUITests.testRestoreReRunsShellScriptWrapper` uses `sh -c 'tee ...; true'` so `sh` remains
  foreground. Do not execute a script from the runner's sandboxed temp dir; the app can write there but
  cannot exec it.
- The runner's sandbox grants `network.client` only, so an `NWListener` in the test fails `bind` with
  EPERM. A test needing an HTTP server has the app run it in a background session
  (`session.new` with `/usr/bin/python3 -m http.server PORT --bind 127.0.0.1 --directory DIR`) and polls
  it from the runner as a client.
- A file URL the sandboxed runner writes to `NSPasteboard.general` never reaches the app, but PNG data does:
  a paste test that needs a real menu seeds an image-only board, and leaves Finder URLs to hosted tests.

## Runs from a shell in the live terminal

- **An XCUITest run started from a shell inside a live agterm window can die at runner init** with
  `Failed to initialize for UI testing ... Timed out while enabling automation mode` after 60s, before any
  test case runs. The block is at runner initialization, so app code under test cannot reach it; it is not
  a defect in the diff under test. The timeout is intermittent: one retry passed on the same stale host
  minutes after a failure (2026-09-26), so retry once before treating it as blocking.
  [Unverified] cause: TCC attributes the authorization to the responsible process, the `agterm-session-host`
  hosting that shell (`ps` shows its path, `windows.md` says where it runs from); when an update replaced
  that file after the process launched, the running image stops matching the file and tccd logs
  `IDENTITY_ATTRIBUTION: Failed to copy signing info for <pid> ... #-67034` (errSecCSStaticCodeChanged) in
  the same window. The correlation is measured; the causal link to the timeout is not. Diagnose with
  `log show --predicate 'subsystem == "com.apple.TCC"' --last 6m --style compact` plus
  `ps -p <pid> -o lstart` against the binary's mtime. If the retry also fails, diagnose the attribution
  issue before considering a restart; restarting agterm is Eugene's decision, never the agent's.
  Hosted `agtermTests` can be blocked over the same period (2026-10-02): the host waits in
  `_prepareTestConfigurationAndIDESession` with zero test cases started, and `xcodebuild` logs
  `Connection peer refused channel request for "dtxproxy:XCTestManager_IDEInterface:..."` two minutes after
  connecting. Both runners recovered once Eugene allowed the pending authorization, with the same stale
  session host and the same `testmanagerd` still running, so neither needs a restart. SIP refuses
  `launchctl kickstart -k` on `testmanagerd`. [Unverified] which authorization that was.
  One measured cause (2026-11-30) is a pending authentication request: coreauthd logged `evaluatePolicy:2` with
  the option `2 = "Enable UI Automation"` for `/usr/libexec/testmanagerd` in the timed-out run's window, and
  tccd logged no `-67034`. `automationmodetool` with no argument says whether Automation Mode needs
  authentication. When that request is in the log (subsystem `com.apple.LocalAuthentication`), ask Eugene to be at the
  keyboard for the retry; the next run with him there passed.
- A multi-display placement report is reproduced here, never handed to Eugene.
  `CGConfigureDisplayOrigin` with `CGCompleteDisplayConfiguration(.forSession)` stacks the two displays or
  changes which one is main for the login session only; restore it afterwards.
  A `CGEvent` click at the control's AX frame, with `CGWindowListCopyWindowInfo` samples of the Debug pid's
  layer-101 windows, shows where a menu opens and whether it moves.
  Computer-use full-screen screenshots failed there with `CU screenshot backstop` (#1203, 2026-12-10).
