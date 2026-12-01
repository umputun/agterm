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
- Judge any change that can leave a long-standing visual artifact by what the user is left looking at,
  never by whether the mechanism is sound. A panel, badge, marker or overlay that outlives the thing it
  describes is a defect however correct the code that posted it. Give it a way to clear itself, and put
  that in the control API rather than in a private timer inside one caller, or every other caller ships
  the same artifact.
- For every new capability, propose useful control API/CLI coverage: protocol command and arguments,
  dispatch, `agtermctl`, read-back, and tests. Control-native features count; skip only chrome with nothing
  meaningful to drive.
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
  The one exception is the update button: it shows only while an update is waiting, and disappears otherwise.
- The HTML overlay displays a page over a session; it is not a browser.
  Moving within what the page was opened with is in scope: an HTML file's grant folder, a markdown file's link
  root, a URL page's origin, and any origin for a `--browse` page; a terminal click may replace a hidden clicked page.
  Features that make it a general browser (tabs, an address bar, links followed past those bounds) are declined.
  What a mouse-capturing program does with a click is that program's, not agterm's.
- A decline of a feature request that a custom command covers explains the extension model with the request
  as the worked example: README's "bind X yourself", `site/docs.html#extend`, the agent skill, the cookbook.
  It also points "can you add X" requests to Discussions ▸ Ideas instead of issues.
- Text a user reads (replies, docs, UI strings) names a sidebar entry a session or a companion;
  `row` is the rules files' internal shorthand and never appears there.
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
  It is idempotent after artifacts exist. zmx is the plain upstream pin plus `scripts/zmx-patches/`,
  whose README says what each patch is for and how to regenerate one.
  In an unpacked zmx tree inside another git checkout, `git apply` treats the tree as a subdirectory of
  that checkout, so it can skip the entire series and still exit 0:
  verify or regenerate the series outside the enclosing checkout.
  `scripts/zmx-patches/check.py <zmx> <previous zmx>` checks the upgrade from the previous release's zmx; pass
  `agterm.app/Contents/MacOS/zmx` from a published release's DMG. Against a zmx before 1.0 the new client must
  refuse `run`, `tail` and `write`; against a later one it must use them. A release predating `0008` keeps the reconnect
  a follower, so the reclaim check fails and the screen check reads the old leader's grid with the expected
  output; every other check is the upgrade verdict.
- Commands:
  - `scripts/run.sh`: setup, generate, Debug build, launch.
  - `scripts/build.sh`: setup, generate, Release build.
  - `cd agtermCore && swift test`: host-free tests; `scripts/test.sh` wraps it.
  - `scripts/test-app.sh`: isolated hosted AppKit tests.
  - `make prep|build|run|release|deploy|test|test-app|lint|clean`; `make dist VERSION=x.y.z [PUBLISH=1]`.
- `make lint` runs strict SwiftLint from the root. Root limits are 200-column lines, 1000-line source
  files, and 800-line types; test configs raise file/type limits to 2000 and inherit all other rules.
  Disabled/tuned rules reflect deliberate conventions. Zero findings are required.
- Every change must build, pass `swift test`, `make test-app`, and `make lint`.
- An intermittent CI failure is looked up in `docs/ci-flakes.md` by test name or log text before it is
  investigated, and gets an entry there once it is understood.
- Run each gate ONCE, at the end, and scope everything else to what changed: a new or changed test runs
  via `-only-testing:<Target>/<Class>/<test>`. Never re-run a whole XCUITest suite to verify a narrow
  change; `agtermUITests/ControlAPIUITests` alone is 82 methods and about 7.5 minutes, and tells you
  nothing the targeted run did not.
- The app build's Bundle helper executables phase runs `swift build` on `agtermCore/.build`, so any SwiftPM
  process holding that directory (a hung `swift test` included) stalls `xcodebuild` there with no output;
  check `ps` for one before reading a quiet build as compiling.
- Every `xcodebuild` hosted run, `make test-app` or `-only-testing`, rewrites `agtermCore/Package.resolved`'s Sparkle
  pin and hash; `xcodebuild -showBuildSettings` rewrites the hash.
  Revert it with `git checkout -- agtermCore/Package.resolved` before committing; it is never part of a
  feature change.
- An XCUITest or hosted test run that times out at runner init (`Timed out while enabling automation mode`)
  or waits with zero test cases started: see `.claude/rules/ui-tests.md` before retrying or restarting.
- A TCC-gated tool run from a shell in the live terminal (`screencapture`, XCUITest) can be denied after a
  deploy replaces the app under a running `agterm-session-host`, even with an existing grant.
  `codesign -v <pid>` reports the code on disk does not match, and tccd logs
  `Failed to match existing code requirement`. Check both before calling a permission missing;
  a Debug instance can capture its own view in-process instead.
- After the helper binary is replaced, nehelper refuses Local Network for about 30 s while it rebuilds its
  UUID cache (`Caching 0 UUID(s)`, then `Caching 1 UUID(s) for com.umputun.agterm`); retry a failed LAN
  probe after that before treating it as a failure.
- For maintainer work, ask before splitting a touched long file, except in an autopilot run, which splits
  it as needed and names the split in its report; never raise limits reflexively.
  Contributors need not refactor preexisting length; mention it without blocking or suggesting a limit bump.

## Worktrees and local builds

- Fetch `origin master` before creating a native Claude worktree so it forks the current remote tip.
  Do not manually `git worktree add`.
- Fresh worktrees lack ignored `GhosttyKit.xcframework`, `agterm/Resources/{ghostty,terminfo,zmx}`,
  `.ghostty-build-stamp`, and `.zmx-build-stamp`. Symlink all six from the main checkout instead of rebuilding;
  use absolute targets for resources. Each stamp makes its staged artifacts count as current. They remain
  untracked and disappear with worktree removal.
- Symlink an artifact set only while the main checkout's matching stamp equals what the worktree's
  `setup.sh` would write for that set: `GHOSTTY_REV` and the digest of
  `scripts/ghostty-patches/*.patch` for ghostty, and `ZMX_REV`, `ZMX_TARGET`, the Zig line
  and the digest of `scripts/zmx-patches/*.patch` for zmx, so a target
  or a patch change invalidates a set whose revision still matches. When either differs, remove that
  set's artifact and stamp links before setup runs and let it build locally. `setup.sh` writes stamps
  through symlinks while replacing linked artifacts with local files and directories, so a linked build
  leaves the main checkout claiming a build its artifacts never came from.
- A contributor PR is built on master's dependency pins, never its own older ones: merge fetched
  `origin/master` into its local branch before setup, and match stamps against that merged tree.
- After merge, verify the PR merge commit on fetched `origin/master`, then remove the worktree without
  changing the main checkout's branch. Squash/rebase makes removal report unmerged commits; after
  verification, discard the worktree safely. Native removal may leave a renamed branch, which must be
  deleted separately after checking the remote.
- A worktree removed under a live session leaves that session's custom commands starting in HOME, so one
  written with relative paths acts on HOME, not the repository. When ExitWorktree reports no active
  session, leave the removal to a session started in the main checkout.
- Before removing a worktree, and after any hosted or UI test run, run
  `lsappinfo list | grep -A4 agterm.debug`.
  An entry marked `exited-with-subordinates` that lists `relatedCoalitionPIDs` is held by those pids:
  identify them with `ps -p`, stop the ones that are leaked test processes, and report anything else to
  Eugene.
  An entry without `relatedCoalitionPIDs` right after a run can be transient; check again after a minute
  before acting, and report it to Eugene if it persists.
- Debug Swift code lives in `agterm.debug.dylib`; inspect it or object files, not the stub executable.
- For throwaway launch-time probes, append to a temp file. `NSLog` from `open -n` is unreliable; production
  logging uses `os.Logger`.
- An instance whose control socket is bound never enters App Nap: `ControlServer` holds a
  `userInitiatedAllowingIdleSystemSleep` activity for exactly that time (`control-api.md`).
  An instance not serving its socket (refused, or its bind failed) can still nap, about 70 to 95 s after it is hidden.
- `scripts/run.sh` activates an existing instance instead of loading a rebuild. Use a distinct isolated
  launch for current code.
- Stop an isolated Live-mode Debug instance and its daemons before rebuilding the same DerivedData.
  Rewriting the bundle's `zmx` or `agterm-session-host` under running daemons can trigger
  `SIGKILL (Code Signature Invalid)`; the reports go to `~/Library/Logs/DiagnosticReports/`.
  Foreground programs can survive without a tty; stop any survivors by pid.
- `make deploy` copies Release to `~/Applications`, whose app, PATH CLI, and installed hooks shadow Debug.
  Test fresh CLI/hooks with the Debug binary or redeploy and reinstall them. Debug uses
  `com.umputun.agterm.debug`, distinct from Release.
- A Debug build launched with `AGTERM_STATE_DIR` unset or empty adopts
  `~/Library/Application Support/agterm-debug` (`DebugStateDirectory`), exporting it so its shells and
  their `agtermctl` resolve the same socket. A non-empty value always wins, the live directory included.
  Config is not adopted: that launch reads the default config directory, `~/.config/agterm` unless the
  setting names another. Manual runs still pass a short `/tmp`
  directory: the adopted one is shared by every unisolated Debug launch and persists between them.
- A second instance on a state directory another process owns exits with status 1 before reading or
  writing anything there. `agtermApp.init` first takes an exclusive `flock` on `<stateDir>/agterm.lock`
  (`StateDirectoryLock`), and a lock it cannot take exits too. Every store save rewrites its whole file
  from memory, so a second loader once overwrote the owner's newer sessions with its stale tree (#741);
  `agterm --help` started one, since libghostty appends `Contents/MacOS` to every pane's PATH.
  A running build predating the lock holds no `agterm.lock`, so the first fixed launch beside one is
  unprotected: stop old instances before it.
- Instances on different state directories that share one `AGTERM_CONTROL_SOCKET` are separated by the
  socket lock instead. `ControlServer.init` takes an exclusive `flock` on `<socket>.lock` and `start`
  refuses to bind while another live instance holds it, logging `already served by another instance`.
  Ownership is settled at init so the launch window's first shell, whose environment is snapshotted
  before `start` runs, cannot bake the owner's path.
  A refused instance advertises `<socket>.unavailable` in `AGTERM_SOCKET`, so a command passing
  `--socket "$AGTERM_SOCKET"` fails rather than reaching the owner. A BARE `agtermctl` still reaches it:
  the CLI never reads that variable and resolves the default path.
- `lsof -p <pid> | grep agterm.sock` showing an fd on a socket path `ls` cannot find means an orphaned
  socket; a window scene that never bound one is a different fault. Reaching it now takes a build
  predating the lock, or the socket file being deleted by hand.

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
  Deployment replaces files but the user decides when to restart.
- Manual Debug UI work uses a separate `open -n` instance with isolated state and short socket. Address
  its CLI with `--socket` after the subcommand. Stop only its known PID with SIGTERM; clean quit triggers
  the visible quit-confirmation alert. Use clean quit only when testing its final cwd/running-command flush.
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
- `.ghostty-build-stamp` records the revision and patch digest the staged artifacts came from
  and is what decides a rebuild.
  Presence alone would serve an xcframework built from a different rev silently, so a `GHOSTTY_REV`
  change costs everyone exactly one libghostty rebuild and nobody keeps a stale core by accident.
- Setup stages the xcframework and `zig-out/share/{ghostty,terminfo}`. All are ignored build artifacts.
- Link the xcframework with `embed: false`; embedding breaks non-Developer-ID signatures.

## Module and callback boundaries

- `agtermCore` imports no GhosttyKit, AppKit, Metal, or CoreGraphics. Use Double-backed geometry and
  convert in the app target. Darwin Foundation can expose CG types that pass Debug/tests but crash Xcode
  26.5 Release WMO deserialization with an unresolved CoreFoundation cross-reference.
- Put model, persistence, parsing, validation, routing, response shaping, and static catalogs in
  `agtermCore`; keep the app target a side-effect adapter, continuing the #78 hoist series. Control uses `ControlDispatcher` plus
  `ControlActions`, with unmigrated commands returning nil to the app switch. Installers, status sound,
  and watermark follow the same split.
- `agtermCore` is a `.library` product consumed by the `agterm-linux` fork, so a `public` symbol may have
  a caller outside this repo and narrowing it can break that build.
  GitHub code search excludes forks by default; use `fork:true` or inspect a clone before concluding no
  downstream caller exists. The app target has no downstream consumer.
- `GhosttyCallbacks` is `@unchecked Sendable`, not `@MainActor`. C closures capture nothing and reach
  `GhosttyApp.shared`. Copy `char*` before hopping; every main-actor touch uses
  `DispatchQueue.main.async`.
- Wakeup coalesces through an `OSAllocatedUnfairLock` into one main-queue `ghostty_app_tick`. Painting is
  libghostty's own render thread, not an app callback: the embedded apprt cannot emit
  `GHOSTTY_ACTION_RENDER`, so agterm handles no draw action. Never restore the rejected continuous 120Hz
  poll or use `assumeIsolated`. See [[libghostty]] before advancing `GHOSTTY_REV`.
- `close_surface_cb` only recovers the view and dispatches; it never frees synchronously.
- A libdispatch callback closure written inside a `@MainActor` method inherits main-actor isolation, and
  libdispatch running it on another queue aborts under `dispatch_assert_queue`. Declare such closures
  `@Sendable` explicitly (`HookProcessRunner`'s `DispatchIO` cleanup and write handlers).
- Xcode 26.3 (Swift 6.2.4) can import `Thread`'s block as `@MainActor` when a WebKit block of the same signature is
  used (#1145). Swift 6.3 fixes the import, so CI does not catch it. Give the worker a separate `let` typed
  `@Sendable () -> Void` before passing it to `Thread`. An inline `@Sendable` closure can still inherit the wrong isolation.
- The session-wide overlay slot holds a caller's program, an HTML page, or a HUD. Raw `overlayActive` answers
  only "the slot is occupied"; a layer asking "does a cover own this session's input" reads
  `Session.coverOverlayVisible`, and one asking about the covering terminal surface reads
  `programOverlayVisible`; their `Active` forms answer occupancy, hidden or not. Deck gates, focus routing, zoom, and scratch focus all turn on that distinction,
  so never spell a predicate inline. `control-api.md` lists the sites.
- A terminal ask has a separate slot on `Session`, independent of the HUD/program overlay slot; see [[control-api]].
- A long-lived process spawned into a surface needs a stop condition of its own. A hard-killed app runs no
  teardown, and no SIGHUP reaches the process because the pty's session leader is the surviving `login`, so
  it outlives the app in whatever loop it was in. `hud.sh` takes the app's pid through its input file and
  exits on a builtin `kill -0`.
- A confirmed Live sessions reset (Help item or `zmx.reset`) is the one path that ends CLAIMED daemons at a
  Live launch: `LiveResetConsumer` consumes the marker before any kill and only narrows it, then the
  ordinary reap runs. Nothing arms it but the dialog or an explicit `--force` request; `control-api.md`
  owns the contract.
- Live-session reap follows the requested restore mode. A requested-live launch preserves claimed daemons
  when eligibility falls back to fresh shells; a deliberate Fresh shells or Re-run commands launch reaps
  every detached app daemon in the state directory. Semantic deletion kills the named daemon, while app and
  reopenable-window close only end attach clients. Keep reap, semantic kill, and leader refresh synchronous:
  launch ordering, termination finalization, and same-call tree foreground depend on their completion.
- Live fallback capture and replay are paired across two boundaries. Clean-exit capture reads each zmx-backed
  pane from the kernel under the exit deadline, never from `zmx list`. A restored factory consumes the pending argv only
  after `.wrapped` is established, then passes it to zmx as a create-only attach payload. A surviving daemon
  ignores it; a missing daemon runs it. Never add an app-side daemon preflight or consume on fallback.

## Cross-surface contracts

- A new user action is incomplete until protocol, dispatcher, CLI, and protocol/end-to-end tests exist.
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
- A recipe's Limits list only what the recipe causes or cannot do, never general agent behavior.
  State what the recipe guarantees before a side effect, so the side effect never reads as misrouting.
- agterm runs only on macOS, so POSIX portability is never a finding by itself. A shellcheck SC3xxx on a
  recipe is a CI lint gate, not a runtime defect: `/bin/sh` there is bash 3.2 and `printf %q` works.
  Never propose a bash shebang as the fix; the mac shell is zsh, and CI's `.zsh` path is `zsh -n`.

## Website

- `agterm.com` is the static `site/` directory on Cloudflare Pages with no build step or repository deploy
  config. Dashboard-owned wiring deploys every master push. Canonical URLs omit `.html` because Pages
  redirects with 308.
- Assets are self-hosted: CSS, latin woff2 fonts, WebP screenshots, 1200x630 social card, and favicons.
  Inline page styles come from a design-tool export whose source archive is on the maintainer's Desktop.
- Browsers cache `style.css` for 4 hours, so a page change that depends on a `style.css` change bumps the
  `?v=` on its `<link>` in every page, or cached visitors get new HTML with old CSS.
- Hero images must match the fixed `1187 / 696` ratio, about 1.70:1; capture dense dashboards at that
  ratio before WebP conversion; existing shots are 2374x1392. Dense shots (dashboard, agent pair) run
  230-305k at WebP quality 70, single-window shots 90-205k at 82.
  The index page's `#shots` grid is the one ordered list of full-window shots: its script pages the grid
  and rotates the hero through the same figures, so a shot is added or reordered there alone.
- Auto-fit feature grids can strand orphan cards. Use a fixed column count, explicit spans, and narrow
  media fallbacks as in `.surfaces-grid`.
- Demo and screenshot staging shows two or three agent statuses at most, and never notification badges
  next to statuses; they are alternative mechanisms.
- A screenshot may show the username, the hostname, the agent's plan and usage, and Claude Code or codex working
  on agterm itself with nothing private in it. A feature that serves agents is shown with real agents on agterm,
  other sessions with made-up output; never another project's content, private folder or host names.
  Start codex with `--no-daemon`: a bare `codex` runs its hooks in the background service, which reports no status.
- Site and README shots are staged by `agtermUITests/ScreenshotUITests` and captured with
  `scripts/screenshots.sh [method...]` into `build/screenshots`; the script sets
  `TEST_RUNNER_AGTERM_SCREENSHOTS=1`, without which the suite skips, and takes over the screen and
  keyboard. Retake a shot by rerunning its scene.
  A WKWebView's AX frame can span the whole document, so a scene positions its target relative to
  `app.windows.firstMatch.frame`; a scroll loop bounded by the web view's own frame can scroll past it.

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
- `libghostty.md`: surfaces, rendering, AppKit, theme, overlays, cursor.
- `app-icon.md`: adaptive Icon Composer build.
- `ci.md`: jobs, filters, coverage, badge.
- `release.md`: local signing, notarization, release, Homebrew, changelog.
