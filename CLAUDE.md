# agterm project notes

agterm is a native macOS SwiftUI terminal on libghostty with a workspace-to-session sidebar.
Read `site/docs.html` for product behavior and `ARCHITECTURE.md` for modules, surface ownership, and
C-boundary concurrency before changing the bridge.
`README.md` is the product synopsis, not the reference.

## Working norms

- For nonstandard or risky UI requests, first explain the AppKit/SwiftUI cost and offer the standard
  alternative. Proceed if the user still prefers the custom behavior.
- Design every UI behavior to be consistent and unsurprising: a key or gesture does one thing for what the user
  is looking at and never reaches a layer hidden behind the visible one.
  A rule whose exceptions depend on state the user cannot see on screen is a defect: propose the single rule,
  and ask before adding a case.
  Existing behavior next to the change that breaks this rule is a defect to fix with it, not a pre-existing one:
  name it with its fix as a question, never as out of scope.
  A control that already exists elsewhere in the app (a search bar, a button, a picker) looks and behaves the same
  in the new place: reuse its component, and show the user the rendered result before writing tests.
- Users must not be surprised: a review, plan or proposal keeps the shipped default and offers new behavior as an
  option that is off until asked for.
  A changed default is never the recommended choice; list it last, with what it breaks for existing users.
- The iPhone app follows the Mac's visual rules: order, icons, labels, colors and status marks.
  A difference needs a reason that comes from iOS or from data the phone is not sent; a phone or sidebar change
  checks the other side.
- Keep keyboard handling for particular languages simple.
  Special cases such as Vietnamese input are best effort when full support would add significant complexity.
- A change to how the phone feels under the finger (scrolling, gestures, animation) is judged by Eugene on an
  ad-hoc build on his phone (`.claude/rules/local-builds.md`), installed as soon as a candidate exists;
  simulator numbers only size it.
- Check a gesture change in the simulator before building for the phone: `axe swipe` sends real touches to a
  booted simulator, aimed at a throwaway hosted harness with temporary logging.
  A real `UIPanGestureRecognizer` reports zero translation at `.began` (iOS 26.5), so a direction decided there
  must read `velocity(in:)`.
- In SwiftUI an outer `accessibilityHidden(false)` makes VoiceOver read views hidden inside it, by
  `accessibilityHidden(true)` or by `opacity(0)`.
  Put a conditional `accessibilityHidden` on each view that hides, never on a container around hidden ones.
- A web page's text selection handles are pan gestures on views inside the `WKWebView`.
  A gesture added over a page must not make those wait for it, or a slow handle drag triggers it instead of
  extending the selection; test a slow drag, since a fast one passes.
- To take a swipe from iOS's own Back over a page, turn its recognizers off at touch-down and on again when the
  touch ends, as `PageSwipe` does.
  Making Back wait for the page's gesture let an edge swipe leave at once in 4 of 8 runs on a real page, and
  `WKWebView`'s `allowsBackForwardNavigationGestures` did nothing from the edge.
- Judge any change that can leave a long-standing visual artifact by what the user is left looking at,
  never by whether the mechanism is sound. A panel, badge, marker or overlay that outlives the thing it
  describes is a defect however correct the code that posted it. Give it a way to clear itself, and put
  that in the control API rather than in a private timer inside one caller, or every other caller ships
  the same artifact.
- For every new capability, propose useful control API/CLI coverage: protocol command and arguments,
  dispatch, `agtermctl`, and read-back. Control-native features count; skip only chrome with nothing
  meaningful to drive.
- agtermCore and the app stay agent-agnostic: features hang off agterm's own events (status, holds, notifications),
  never an agent's name. Agent-specific knowledge lives in the hook adapters the installers write and in the hidden
  agtermctlKit commands they exec: `agent-question` parses Claude's hook payload there and hands
  agterm only a generic `ask.agent`.
- A remote session, attached from another Mac or served by an agterm-server Linux host, is a normal view,
  not an extra.
  Every new or changed capability that works locally works there too: design the remote path (presentation,
  page serving, control routing) together with the local one, and a missing remote path is part of the task.
  The only exception is one Eugene approves in a direct AskUserQuestion that explains what would not work
  remotely, why, and what supporting it would cost; a plan line, PR note or peer's agreement is not that
  approval.
- For each hideable titlebar/sidebar element, ask whether it should join host-free `InterfaceElement` and
  Settings > Interface. Never add that preference without approval.
  A control enabled there stays visible and is disabled when it cannot act; never show or hide it by state.
  Two exceptions: the update button shows only while an update is waiting, and a workspace's triangle only while the
  workspace has rows.
- The HTML overlay displays a page over a session; it is not a browser.
  Moving within what the page was opened with is in scope: an HTML file's grant folder, a markdown file's link
  root, a URL page's origin, and any origin for a `--browse` page; a terminal click may replace a hidden clicked page.
  Features that make it a general browser (tabs, an address bar, links followed past those bounds) are declined.
  What a mouse-capturing program does with a click is that program's, not agterm's.
- Text viewers (source, log, diff, markdown) are one viewer with several formats: the same bar, keys and Find, with a
  format's own list (a diff's files, a markdown file's headings) behind the same control.
  They are part of the terminal, so copy-on-select and colors follow its settings, and text starts at its size.
  The font keys then change one size all viewers and reviews share, never the terminal's or a web page's.
  A change to one format is made for, and checked on screen in, every format it applies to.
- A decline of a feature request that a custom command covers explains the extension model with the request
  as the worked example: README's "bind X yourself", `site/docs.html#extend`, the agent skill, the cookbook.
  It also points "can you add X" requests to Discussions ▸ Ideas instead of issues.
- Text a user reads (replies, docs, UI strings) names a sidebar entry a session or a companion;
  `row` is the rules files' internal shorthand and never appears there.
  It places a session by its workspace or parent session, never by its directory on disk.
- Custom forks are not supported. An answer, recipe or decision is made for agterm itself and is never limited or
  adjusted for what a reporter's fork has or lacks. agterm-linux stays in view only as `agtermCore`'s downstream
  consumer (module boundaries below).
- When adding a process that runs user commands or reparents a session, weigh its effect on macOS TCC
  attribution per service, up front. The responsible process is not always TCC's authorization subject:
  the #574 microphone test recorded `agterm-session-host` as responsible, `com.umputun.agterm` as the
  subject, and access allowed. Check each service rather than assuming one answer covers all of them. A
  passive `AXIsProcessTrusted` false can also be a stale grant, not a code bug: a stored grant may require
  a specific old cdhash (an ad-hoc build's requirement is a bare cdhash), so verify the row's full
  requirement against the running binary before suspecting attribution.
- Start Swift work with the relevant skills: `swiftui-expert` for UI/AppKit/Observation/rendering,
  `swift-testing-expert` for tests, and `swift-concurrency` for actors, Sendable, async, and C callbacks.
- “Show me” means build and launch a separate interactive Debug instance, not a screenshot. Use isolated
  state and socket paths, leave it running, and explain how to reach the feature.
- An isolated state dir also redirects config to `<stateDir>/config`. Copy
  `keymap.conf`, `ghostty.conf`, and `restore-denylist.conf` when real custom behavior is required.
  Set only a short `/tmp` `AGTERM_STATE_DIR` so app and inherited CLI derive the same socket.
  Prepend the Debug app's `Contents/MacOS` to PATH for custom commands; login shells may restore the
  deployed CLI, so manual commands should use the Debug binary's full path.
- `open -n` passes the caller's environment to the app, including inherited `CLAUDE*` markers and
  live-terminal `AGTERM_*`/`GHOSTTY_*` variables; a `claude` started in that instance warns that transcript
  saving is off.
  Launch through `env -u NAME ...` naming every such variable, which drops `AGTERM_STATE_DIR` too, so pass
  the isolated one back with `open -n --env AGTERM_STATE_DIR=...`; verify with `ps eww -p <pid>`.
- `agtermctl window select` on a Debug instance only records its frontmost window; it does not activate the app,
  so `NSApp.keyWindow` stays elsewhere and a key-window-gated command such as `insert` refuses
  `window is not the key window`. Bring the running instance forward with the same
  `env -u ... open --env AGTERM_STATE_DIR=...` call on its bundle path.
  To check `insert` without that, retry it in a loop while a zero-length `app_drag` clicks into the field, which makes
  the window key for a moment.
- A shortcut sent to a Debug instance in the background (`app_key`) skips `KeyboardMonitor`, since `NSApp.keyWindow` is
  nil there, and the menu runs it instead. A check of whether agterm or a page gets a key passes or fails for the wrong
  reason: bring the instance forward for it, which takes the user's keyboard, so ask first.
- Showing the quick terminal on a Debug instance (`quick show`) takes the user's keyboard, whatever he is typing in.
  Ask first and say how long it takes, and never repeat it in a loop.
  Another window taking the keyboard back in the middle of the check makes it fail with no bug in the code.
- A fresh isolated state dir reads as a first launch and opens the welcome alert.
  `mkdir -p "$AGTERM_STATE_DIR/windows"` before launching to skip it: `FirstRunWelcome.hasPriorState`
  looks for `settings.json`, `workspaces.json`, or `windows` before the app writes anything.
  Leave the marker out only when the welcome itself is under test.
- The control socket starts in the launch window's scene task; never leave a socket wait unbounded.
  If the isolated socket still does not answer 10 s after launch, check whether a window rendered and the
  socket path is right; comparing with a foreground launch tells a background-only failure apart.
  `agtermApp.init` registers `ApplePersistenceIgnoreState` because AppKit saved state left by an unclean exit
  otherwise suppresses that window, and with it the socket.
- `agtermctl` never reads `AGTERM_SOCKET`; it resolves `--socket`, then `AGTERM_STATE_DIR`, then
  `~/Library/Application Support/agterm`. A shell inside the live terminal therefore defaults onto the
  live socket, and exporting a short `AGTERM_STATE_DIR` is what keeps inherited commands off it.
- After launching an instance for manual testing, do not touch it. For an assisted experiment, announce
  every action. Ask before acting when unclear.
- A check that needs another app in front when an open event reaches a Debug instance (a URL or a Finder
  open) runs from a companion of this session in the live agterm, typed with `session type` and read with
  `session text`, never handed to Eugene.
- With the phone leading a pane, run `agtermctl session lead --target <id> --socket <isolated>` on the Mac to show the
  phone's take-back card; `session type` sends input without taking the lead.
- Put nontrivial work in an isolated worktree and remove it after merge. See the build section for artifact
  links and cleanup.
- Comments and docs are liabilities kept short. Keep only non-obvious constraints, rejected alternatives,
  or reasons the obvious implementation fails. Never narrate code, repeat a fact across surfaces, use a
  paragraph where a clause works, or preserve change history. Own each contract once and cross-reference it.
  If 25 lines of logic seem to need 100 lines of comment, fix the code.
- A doc comment longer than the body it documents is wrong. The usual cause is writing it to justify a
  review fix rather than to document the code, which belongs in the commit message.
- Test comments are rare and one line. Add one only when neither the test name nor setup reveals the goal.
  Never label arrange/act/assert, restate an assertion, or explain why a test exists.
- Review severity follows user-visible consequences: critical for data loss or broken primary paths, major
  for wrong results or broken secondary paths, minor otherwise. Documentation inaccuracies are never
  critical or major. Documentation-heavy review findings usually call for less prose.

## Toolchain and gates

- Xcodegen creates the app project; Xcode 26 builds it. Call `xcodegen`, `xcodebuild`, and `swift`
  directly through repository scripts; `mise` is unused.
- Swift 6 `agtermCore` uses complete concurrency checking and has no Xcode/libghostty dependency.
- `scripts/setup.sh` builds pinned libghostty and zmx with Homebrew `zig@0.17` and uses Xcode's
  Metal Toolchain.
  It is idempotent after artifacts exist; `libghostty.md` and `zmx.md` own the pins and patch series.
- Nothing agterm builds, runs or depends on may come from codeberg.org, not even as a fallback: it is often down.
  Take the same code from another host, checked by the same hash.
  Check every move of `GHOSTTY_REV` or `ZMX_REV` with that site blocked, as `libghostty.md` describes.
- Commands:
  - `scripts/run.sh`: setup, generate, Debug build, launch.
  - `scripts/build.sh`: setup, generate, Release build.
  - `cd agtermCore && swift test`: host-free tests; `scripts/test.sh` wraps it.
  - `scripts/test-app.sh`: isolated hosted AppKit tests.
  - `scripts/test-ios.sh`: iPhone app tests on a simulator plus an unsigned device build; `scripts/setup-ios.sh` builds its
    libghostty-vt.
  - `make prep|build|run|release|deploy|test|test-app|test-ios|lint|clean`; `make dist VERSION=x.y.z [PUBLISH=1]`.
- Text written into the phone's compose editor through accessibility in Device Hub does not reach its SwiftUI binding
  until a real keystroke arrives; one arrow key after the write synced it.
- iPhone dictation is tested on a real phone, since the simulator has no speech model: a UI test taps the keyboard's
  microphone while the Mac says the words with `say`.
  The phone stays unlocked beside the Mac.
- A simulator build made with `CODE_SIGNING_ALLOWED=NO` has no keychain access, so pairing fails with `KeychainError`
  error 1. Build it without that flag; `ios/project.yml` signs simulator builds ad hoc.
- An iPhone build made for an iOS 26 simulator aborts at launch on an iOS 17 one with
  `Library not loaded: @rpath/libswiftCompatibilitySpan.dylib`: run `build-for-testing` with the iOS 17 simulator as
  the destination. Archives carry the library.
- A static render of an iPhone screen needs no pairing, which writes the real `~/.ssh/authorized_keys` that
  `AGTERM_STATE_DIR` does not isolate: a throwaway hosted test in `ios/Tests` serves fake windows and workspaces to the
  real `HostSessions` through `TestSSHServer` and `CatalogFixture`, hosts the view in the test app's window and saves a
  `drawHierarchy` PNG. Run it with `-only-testing` on a simulator of its own and delete it after.
  Run `xcodegen generate` in `ios/` after adding or deleting the file: without it the run executes 0 tests and still
  ends with `TEST SUCCEEDED`.
  A worktree needs `ios/ghostty-vt.xcframework` and its stamp first; copy both from a checkout whose stamp matches.
- Quitting Device Hub shuts down every booted simulator, other sessions' included.
  Shut down only your own simulator, by its id, and leave Device Hub open while another one is booted.
- Device Hub's shared clipboard copies the Mac's clipboard into the simulator and overrides `xcrun simctl pbcopy`,
  an empty Mac clipboard included. Put a value on the Mac with `pbcopy`, then push it with Edit ▸ Send Clipboard.
- Computer use on Device Hub stalled in `app_*` calls; one sequence got clicks through, for reasons not established:
  full-screen control, a `screenshot` call before each click (the call fails, the next click lands), clicks through
  `computer_batch` at 2x screen coordinates, and the window read with `screencapture -l <window id>`.
- A drag test on a Debug instance can run in the background: `app_drag` on a link in an overlay page starts a real
  AppKit drag.
  The window must be visible on the current Space, or the drag starts and no view receives it, which looks like a
  refusal.
  Send one drag per call and always include a drop that should be accepted.
  It cannot leave the window, so a Finder drag needs full-screen control.
- About 160 ms after `app_drag` releases, the tool clicks just outside the window's corner, and a web page clears its
  selection on that click. Judge a selection highlight by `screencapture -l <window id>` frames taken during the drag.
  In a hosted test `takeSnapshot(configuration: nil)` leaves the selection out of the picture; pass a
  `WKSnapshotConfiguration()`.
- When `app_click` reports `ok (AXPress ...)`, it sent an accessibility press.
  Read back the state to see whether the control acted.
  A zero-length `app_drag` on the same point is a real mouse click; check both on a control built on a tap gesture.
- A firewall such as Little Snitch rules on each simulator install path. After a reinstall, if sshd logs a connection and
  sends its version string but receives nothing back, ask Eugene to check for a firewall prompt for the new app path.
- `make lint` runs strict SwiftLint from the root. Root limits are 200-column lines, 1000-line source
  files, and 800-line types; test configs raise file/type limits to 2000 and inherit all other rules.
  Disabled/tuned rules reflect deliberate conventions. Zero findings are required.
- The gate for every code change is all of `make test`, `make test-app` and `make lint`, run once at the end and never
  narrowed to what changed; a change touching `ios/`, `agtermCore`, a Mac file `ios/project.yml` takes, the ghostty
  pin, Zig formula or patches, `setup-ios.sh`, `test-ios.sh` or the push relay's `register-body.json` also passes
  `make test-ios`.
  Run `make test-ios` on its own: beside `make test` it failed once with `Could not resolve package dependencies`.
- XCUITests take the user's keyboard and focus, so they are not in the gate.
  Run only the ones covering what the change touches (`-only-testing:<Target>/<Class>/<test>`), and only after asking.
- A direct `xcodebuild test` of the iPhone app runs under the simulator lock `scripts/test-ios.sh` takes, or on a
  simulator of its own: an install from a second run kills the first one's test host, which shows as
  `Test crashed with signal kill` on whatever test was running.
- An `-only-testing` filter naming a Swift Testing function needs its parentheses (`.../PaneSessionTests/name()`).
  Without them that test is silently not run and the run passes on whatever else matched, so a mutation check misleads.
- An intermittent CI failure is looked up in `docs/ci-flakes.md` by test name or log text before it is
  investigated, and gets an entry there once it is understood.
- The app build's Bundle helper executables phase runs `swift build` on `agtermCore/.build`, so any SwiftPM
  process holding that directory (a hung `swift test` included) stalls `xcodebuild` there with no output;
  check `ps` for one before reading a quiet build as compiling.
- CI builds with an older Xcode than this Mac, and a SwiftUI `body` that compiles here can fail there as too complex to
  type-check, first on master, or for the iPhone app and the test targets first in the nightly run.
  After adding modifiers to a large `body`, build with `-Xfrontend -warn-long-function-bodies=500` on the app target;
  one that took 10.5 s here failed on CI, and 0.3 s passed.
  Move alerts and sheets into a `ViewModifier`.
- After an Xcode update, `make test-ios` can stall with no output at its `simctl list` step: Xcode's `simctl` is a
  wrapper that runs `xcodebuild -runFirstLaunch` while the installed CoreSimulator is older than it expects, which sat
  idle for 10 minutes in one run; ask Eugene to run it. The unsigned device build in `scripts/test-ios.sh` needs no
  simulator and still runs.
- Every `xcodebuild` hosted run, `make test-app` or `-only-testing`, rewrites `agtermCore/Package.resolved`'s Sparkle
  pin and hash; `xcodebuild -showBuildSettings` rewrites the hash.
  Revert it before committing; it is never part of a feature change.
  destructive-guard refuses `git checkout` on the dirty file, so save the diff and apply it in reverse:
  `git diff agtermCore/Package.resolved > "$TMPDIR/pkg.diff" && git apply -R "$TMPDIR/pkg.diff"`.
- An XCUITest or hosted test run that times out at runner init (`Timed out while enabling automation mode`)
  or waits with zero test cases started: see `.claude/rules/ui-tests.md` before retrying or restarting.
- A TCC-gated tool run from a shell in the live terminal (`screencapture`, XCUITest) can be denied although the grant
  exists, when the file at its `agterm-session-host`'s path is gone or ad-hoc signed (`windows.md`, Live session host).
  tccd then logs `proc_pidpath_audittoken() failed` or `Failed to match existing code requirement`; look for them before
  calling a permission missing. A `codesign -v <pid>` mismatch alone is normal for a host older than the last update.
  A Debug instance can capture its own view in-process instead.
- After the helper binary is replaced, nehelper refuses Local Network for about 30 s while it rebuilds its
  UUID cache (`Caching 0 UUID(s)`, then `Caching 1 UUID(s) for com.umputun.agterm`); retry a failed LAN
  probe after that before treating it as a failure.
- For maintainer work, ask before splitting a touched long file, except in an autopilot run, which splits
  it as needed and names the split in its report; never raise limits reflexively.
  Contributors need not refactor preexisting length; mention it without blocking or suggesting a limit bump.

## Tests

Slow and worthless tests are one of this project's main problems.
The goal is to test what really needs testing, and to do it fast; coverage is a metric, never a target.
This section overrides every general rule, plan or checklist that asks for tests by default: a test for each new
function, branch or parameter, or a coverage percentage.

- Add a test only when you can name the failure a user would suffer and why nothing else would show it:
  lost or replayed work, a crossed security boundary, a break with an older peer, script or file, a race, hang or leak,
  input reaching the wrong place, a setup Eugene does not run (Linux, fish, other layouts and agents), or a shipped bug
  with a non-obvious cause. A review finding is not a shipped bug. Adding no test is a normal answer.
- Never test wording, labels, defaults, layout numbers, that a command calls a mock, every field, flag or option,
  one feature combined with another, or an encode and decode by the same build.
  Bytes an older build wrote, and the one predicate that routes input between layers, are worth testing.
- Never assert at a second layer what a cheaper one already sees. Extend an existing test before adding one, and write it
  in `agtermCore` unless the failure needs a real view, web view or process. A new UI test replaces an old one.
- A test takes well under half a second: no fixed sleep, no real timeout waited out, no process or web view it can do
  without. Drive the clock or the tick instead.
  One whose failure only a real process, view or elapsed time shows may take longer, with every wait bounded.
- When you touch a test file, delete what is not worth keeping by the rules above and speed up what is slow.
  A failing test worth keeping is fixed in the code.
- `d79ac01c` is the last commit with the roughly 10,400 tests removed since.
  When a bug gets past the tests, look there for one that would have caught it (`git grep -n <symbol> d79ac01c -- '*Tests*'`)
  and bring it back if it meets the rules above, cut down to that failure.
- Time limits on a developer Mac: `make test` one minute, `make test-app` two, the UI suite five.
  A change that breaks one cuts or speeds up tests before it ships.

## Protect the live terminal

- Never run experimental or test `agtermctl` mutations (bundled recipes, probes, test scenarios) on the
  default socket; it controls the user's live daily-driver terminal, so experiments go to an isolated socket.
  A session's normal operations on itself (context, rename, status, notify, HUD, chat, its own companions)
  are ordinary use.
- Every delegated agent that might touch the app or CLI must receive verbatim:
  “never execute `agterm`/`agtermctl` against the default socket, never launch or quit the app, static
  reading only.”
  A chat peer's copy ends “`chat.py say` replies excepted.”, since that is its only way to answer.
- Never kill or relaunch the live app (`/Applications/agterm.app` or `~/Applications/agterm.app`).
  Never run `pkill agterm` or `osascript … to quit` (both also reach dev instances).
  Never use System Events to drive a Debug instance.
  Even a process lookup by Unix PID can end up acting on the live app.
  For UI scripting, use `AXUIElementCreateApplication` with the verified Debug PID and act only on
  its controls.
  Deployment replaces files but the user decides when to restart.
- Manual Debug UI work uses a separate `open -n` instance with isolated state and short socket. Address
  its CLI with `--socket` after the subcommand.
  The session that starts a Debug instance, server or simulator owns its whole teardown as soon as its testing
  ends, not at PR time: reuse one instance per build, stop its known PID with SIGTERM, `launchctl remove` its
  `com.umputun.agterm.debug.session-host.*` label in Live mode, end its `zmx` daemons, delete its `/tmp` state,
  and confirm with `ps` and `lsappinfo` that nothing of it is left.
  Clean quit triggers the visible quit-confirmation alert; use it only when testing the final cwd/running-command flush.
- To see a disconnected remote session without a second host, launch the isolated Debug instance once, stop it,
  add a saved row to its `windows/<id>.json` under `.workspaces[0].attached` with `origin.host` set to an
  unresolvable name such as `agterm-check.invalid`, and launch it again.
  The pane then waits to reconnect.
- A stopped Debug instance can leave its Dock tile; a click on it relaunches the bundle with no
  `AGTERM_STATE_DIR`, which a current build answers from `agterm-debug` and a build predating
  `DebugStateDirectory` answers from the live state and daemons. After SIGTERM, confirm the tile is gone
  with `lsappinfo list | grep agterm.debug` and tell Eugene when one lingers.
- A manual-test pane opens in `$HOME`, and a pane restored from a daemon keeps whatever directory it had.
  Never type a bare `claude` into one. Always send `cd <dir> && claude` with a directory Claude Code
  already trusts, `~/dev.umputun/agterm` by default. A session rooted at `$HOME` treats every dotfile and
  repo as its project, and it stops on the folder-trust prompt, which is never yours to answer.
- Never run the Help ▸ Install installers (agent hooks, CLI, agent skill) from a Debug or worktree
  instance, and never invoke `AgentHooksInstaller` in a manual run. They write `~/.config/agterm/`,
  `~/.claude/settings.json`, and `~/.codex/`, which `AGTERM_STATE_DIR` does not isolate, and bake
  `Bundle.main`'s `agtermctl` path into the installed wrappers. A Debug install silently repoints the
  user's live hooks at DerivedData, and removing the worktree leaves them dead with no error.
  Verify installer behavior through `agtermCore` tests, or redeploy Release and reinstall from it.
- Unix socket paths cap near 104 bytes. A long scratch path lets the app launch while control bind fails.
- Use absolute repo-root paths for existence checks. Tool cwd persists across calls and often drifts into
  `agtermCore`.
- CI and release mechanics live in `.claude/rules/ci.md` and `release.md`. `CHANGELOG.md` is release-only;
  feature PRs update relevant product, skill, or engineering docs instead.

## Module and callback boundaries

- `agtermCore` imports no GhosttyKit, AppKit, Metal, or CoreGraphics. Use Double-backed geometry and
  convert in the app target. Darwin Foundation can expose CG types that pass Debug/tests but crash Xcode
  26.5 Release WMO deserialization with an unresolved CoreFoundation cross-reference.
  Darwin Foundation also re-exports Observation: a file calling `withObservationTracking` without
  `import Observation` passes on macOS and fails only the Linux core tests build.
- Put model, persistence, parsing, validation, routing, response shaping, and static catalogs in
  `agtermCore`; keep the app target a side-effect adapter, continuing the #78 hoist series. Control uses `ControlDispatcher` plus
  `ControlActions`, with unmigrated commands returning nil to the app switch. Installers, status sound,
  and watermark follow the same split.
- `agtermCore` is a `.library` product consumed by the `agterm-linux` fork, so a `public` symbol may have
  a caller outside this repo and narrowing it can break that build.
  GitHub code search excludes forks by default; use `fork:true` or inspect a clone before concluding no
  downstream caller exists. The app target has no downstream consumer.
  Replace a public symbol agterm-linux calls in two steps: add the new one and move our own callers, then remove
  the old one after agterm-linux has moved to it.
  Until then a short comment on the old one names agterm-linux.
- A libdispatch callback closure written inside a `@MainActor` method inherits main-actor isolation, and
  libdispatch running it on another queue aborts under `dispatch_assert_queue`. Declare such closures
  `@Sendable` explicitly (`HookProcessRunner`'s `DispatchIO` cleanup and write handlers).
- Xcode 26.3 (Swift 6.2.4) can import `Thread`'s block as `@MainActor` when a WebKit block of the same signature is
  used (#1145). Swift 6.3 fixes the import, so CI does not catch it. Give the worker a separate `let` typed
  `@Sendable () -> Void` before passing it to `Thread`. An inline `@Sendable` closure can still inherit the wrong isolation.
- The session-wide overlay slot holds a caller's program, a session panel, an HTML page, or a HUD. Raw `overlayActive` answers
  only "the slot is occupied"; a layer asking "does a cover own this session's input" reads
  `Session.coverOverlayVisible`, and one asking about the covering terminal surface reads
  `programOverlayVisible`; their `Active` forms answer occupancy, hidden or not. Deck gates, focus routing, zoom, and scratch focus all turn on that distinction,
  so never spell a predicate inline. `control-api.md` lists the sites.
- A terminal ask has a separate slot on `Session`, independent of the HUD/program overlay slot; see [[control-api]].
- A long-lived process spawned into a surface needs a stop condition of its own. A hard-killed app runs no
  teardown, and no SIGHUP reaches the process because the pty's session leader is the surviving `login`, so
  it outlives the app in whatever loop it was in.

## Cross-surface contracts

- A new user action is incomplete until its protocol, dispatcher, and CLI handling exist.
  Toolbar/footer, menu, and control share the same action/store seam. Call out genuine visual-only exemptions.
- A state-setting command must expose its result on `ControlSessionNode`, window node, or tree top level.
  Examples include background, unseen, status and overrides, flag, split focus/ratio, overlay size,
  sidebar state/mode, workspace focus, quick visibility, geometry, fullscreen, zoom, and minimize.
  A deliberate exemption is recorded where the command's own contract lives, never left implicit; the
  captured restore slots are the one today, in `control-api.md`'s Restore section.
- Event arguments must appear in `EventFormatter.human`, not only JSON payloads.
- Control API, keymap, and model changes also update bundled
  `plugins/agterm/skills/agterm/`, the sole source for installed Claude/Codex copies.
  A capability agents should discover unprompted needs a trigger in SKILL.md's `description` and a section
  or pointer there; a reference.md entry alone is insufficient for discovery.
- `site/docs.html` is the canonical user guide and `site/commands.html` the canonical command reference.
  `README.md` is the product synopsis: pitch, install, the model, and the control-API demo.
  `site/llms.txt` is the crawler-oriented summary and discovery index.
  These three facts stay synchronized across every surface that states them: the install commands, the
  minimum macOS version, and the positioning claim
  (`a simply good terminal with a full control API`).
  The command count is NOT one of them and must not become one: no surface states a total, which is what
  keeps a new command off every page that merely mentions the catalog. `control-api.md` owns that rule.
  The positioning claim must stay consistent in substance, not byte-identical: `site/index.html`'s title and
  social tags insert `macOS` for search intent, and `site/llms.txt` carries a libghostty-based variant.
- `site/docs.html` is the complete user reference, written for people: every behavior, setting, flag, file format,
  env var and JSON field a user sees or scripts against, organized by task in short paragraphs, lists and tables,
  with screenshots for anything visual.
  The mechanism behind a behavior (which process answers what, transport, internal limits) goes in
  `.claude/rules` or `ARCHITECTURE.md`, never the guide. One body text color.
- `site/index.html` reflects major features and current `softwareVersion`; `site/commands.html` mirrors
  every command, arguments, and read-back field.
- `cookbook/` is not a synchronized surface. Recipes pin a minimum version;
  its CI checks structure and shell hygiene, not current API parity.
- Every recipe names its author on an `Author:` line and in the index's author column.
  A recipe by another author is his published work, not code the project owns.
  An issue asking to fix or change one gets a pointer to `cookbook/CONTRIBUTING.md#bugs-and-improvements` and is
  closed; bugs in @umputun's recipes follow normal bug handling.
  Review of a contributed recipe asks only three things: it does no harm, deliberately or accidentally; it does what it claims;
  and it follows `cookbook/CONTRIBUTING.md`.
  Edge cases, minor bugs, and other small findings never block the PR: approve and merge, leaving a note
  for the contributor. That note is where a recipe finding ends: never file it in `docs/backlog/`, which
  is for code the project owns, and never edit a recipe's prose unprompted.
- A custom command or recipe ends every outcome the user would wonder about (success, refusal, failure) in a HUD or
  notification. Its output goes nowhere, so a printed error or an exit status is a silent failure.
  When the session it reports to may be gone, fall back to a notification that needs no session.
- A recipe's Limits list only what the recipe causes or cannot do, never general agent behavior.
  State what the recipe guarantees before a side effect, so the side effect never reads as misrouting.
- agterm runs only on macOS, so POSIX portability is never a finding by itself. A shellcheck SC3xxx on a
  recipe is a CI lint gate, not a runtime defect: `/bin/sh` there is bash 3.2 and `printf %q` works.
  Never propose a bash shebang as the fix; the mac shell is zsh, and CI's `.zsh` path is `zsh -n`.
- A recipe's jq runs on the stock `/usr/bin/jq` 1.7.1, whose grammar rejects an unparenthesized `+` or `|` in an
  object value (`{k: a + b | c}`) that Homebrew jq 1.8 accepts, so the recipe aborts before doing anything.
  Parenthesize such values and check filters with `/usr/bin/jq`.

## Path-scoped rules

Read the matching `.claude/rules/*.md` before subsystem work, including cross-cutting hub-file changes.
Keep these notes in semantic lines: one sentence per line, split long clauses near 100 columns, keep code
spans intact, and format long catalogs as lists.

- `sidebar.md`: outline, reorder, flagged/focus views, scoped navigation, reconciliation, persistence.
- `menu-actions.md`: actions, menus, split panes, navigation, palettes, MRU, rename, search.
- `windows.md`: window library, restoration, quick terminal, active-store resolution, quit, controls.
- `control-api.md`: protocol layers, catalog, addressing, CLI/hooks/skill installers.
- `settings.md`: settings model/UI, Ghostty config emission, translucency.
- `theme-picker.md`: preview/commit/cancel and seeded default.
- `keymap.md`: keymap parser, built-ins, custom commands/tokens, reload/edit.
- `notifications.md`: OSC/control notifications, suppression, reveal, badges, status.
- `ui-tests.md`: launch isolation including FB11763863, AppKit/XCUITest traps, cadence.
- `tests.md`: shared state, clocks, waits, ptys and stubs that keep any suite from flaking on CI.
- `libghostty.md`: surfaces, rendering, AppKit, theme, overlays, cursor, callbacks, the `GHOSTTY_REV` pin.
- `app-icon.md`: adaptive Icon Composer build.
- `ci.md`: jobs, filters, coverage, badge.
- `release.md`: local signing, notarization, release, Homebrew, changelog.
- `zmx.md`: the zmx pin, its patch series, the upgrade check, and reading zmx logs.
- `site.md`: agterm.com deploy, assets, hero images and screenshot staging.
- `local-builds.md`: read before creating, building in or removing a worktree, launching a Debug instance, or
  deploying.
