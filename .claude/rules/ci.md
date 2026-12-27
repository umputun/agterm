---
paths:
  - ".github/workflows/**"
---

## CI (`ci.yml`)

- `ci.yml` runs for pushes and PRs to `master` and once a night.
  Concurrency cancels the older run for the same PR, while each
  master push keys its group on the sha and completes. All macOS jobs use `macos-26`. Releases are local;
  see `.claude/rules/release.md`.
- CI repeats nothing the owner's local gate ran. `changes` sets `full` false on his same-repo PRs and on master
  pushes whose every commit he authored, and `test`, `coverage`, `hosted`, `ios` and SwiftLint skip.
  `linux`, `build`'s Release checks and the script lint have no local equivalent, so a master push runs them when its
  paths select them;
  `build` waits for that push, and only `linux`, `cookbook`, `relay` and the script lint run on his PRs.
  A push holding anyone else's commit, or one whose author GitHub does not know, runs every job its paths select, and
  a change to `ci.yml` runs them all.
  The session that merged watches the master run to green, and a red job there is still part of the task.
- A push by the owner should finish in about 5 minutes. A change that makes it slower says so and what it buys.
- The nightly run takes every Swift and iPhone job, skipped when the last nightly run that passed was on the same commit.
  It covers the owner's changes with CI's older Xcode in the test and iPhone jobs, moves the coverage number, and
  saves the caches contributor PRs restore.
- `docs/ci-flakes.md` records every investigated intermittent failure by test name and log text; read it
  before investigating a red run, and add an entry after one.
- Every job carries its own `timeout-minutes`, with generous headroom over observed runtime. A job without
  one inherits GitHub's 360-minute default, so a wedge can hold its check pending for six hours. Give a new
  job a cap in the commit that adds it.
- The `dorny/paths-filter` Swift set includes `**/*.swift`, `agtermCore/**`, `agterm/**`, `ios/**`, `plugins/**`,
  `.claude-plugin/**`, `.agents/**`, `project.yml`, `scripts/**`, both SwiftLint configs, and `ci.yml`.
  Keep all three plugin paths: `SkillInstallTests` checks the marketplace paths and agreement among
  the three versions. A skill/manifest-only release preflight commit
  must run `linux`, which holds that test, and an optimized `build`; a master push does both.
- `test`, `build` and `hosted` run in parallel and are each mostly compilation; merging any two puts
  both compiles on the critical path.
- `test` runs `swift test --enable-code-coverage` in `agtermCore`, exports lcov, and uploads it.
  It installs fish with Homebrew and sets `AGTERM_REQUIRE_FISH=1`, so a fish test fails rather than skips
  when fish is missing.
  It restores the zmx cache and runs `scripts/setup.sh --zmx-only`, which builds zmx on a miss without
  touching libghostty, so `SessionHostServerTests` attach to a real daemon in the same `swift test`.
  `AGTERM_REQUIRE_ZMX=1` fails `requiredFixturePrerequisitesArePresent` when zmx or the responsibility SPI
  is missing, since the fixtures themselves skip silently.
  It stages the shell integration with `scripts/setup-zmx-linux.sh --shell-integration`, cached by `GHOSTTY_REV`,
  and points `AGTERM_SHELL_INTEGRATION` at it: the job builds no libghostty, so `agterm/Resources/ghostty` is
  absent and the fish server pane would start without integration.
  It runs under `scripts/watchdog.sh`: past 600s the watchdog tries, within a 120s budget, to save the test
  processes' tree, open files and stacks, kills the tree, and the `test-hang` artifact carries what it got.
  A hang otherwise reaches only the job timeout, which records nothing.
  On any failure the job also saves the last 45 minutes of the `com.umputun.agterm` unified log, capped at
  120s, into that artifact: the server's presentation streams log their close reasons only there.
  A prior `swift build --build-tests --enable-code-coverage` step compiles outside it, so compile time on a
  slow runner does not count against the 600s; `swift test` with the same flag reuses that build. The
  35-minute job cap leaves room for a slow build plus the watchdog's 600s and 120s.
  `coverage` downloads it for best-effort Coveralls.
  It also compiles `agtermCore` for the iOS Simulator, where the iPhone app uses it, under the `ios` filter.
- `linux` builds and tests `agtermCore` in the `swift:6.3.2-noble` container on ubuntu-24.04, the
  toolchain agterm-server ships on, under the Swift filter. It installs jq, which the Codex, Claude and Copilot status
  hooks read JSON with on Linux, and runs as an unprivileged user because root passes the
  permission checks several tests expect to fail.
  It builds the x86_64 musl zmx with the Zig tarball `ZIG_LINUX_VERSION` names, checked against
  `ZIG_LINUX_SHA256`, through `scripts/setup.sh --zmx-only` into `build/linux/x86_64`, cached by `ZMX_REV`,
  that version and the patch digest, stages the shell integration from ghostty's
  source at `GHOSTTY_REV` with `scripts/setup-zmx-linux.sh --shell-integration`, installs fish, and runs with
  `AGTERM_REQUIRE_ZMX=1 AGTERM_REQUIRE_FISH=1` so `ServerLifecycleTests` drive real zsh, fish and bash panes rather
  than skip.
  Its `swift test` runs under `scripts/watchdog.sh` as container root, with only the test command under
  `runuser`: past 600s the watchdog takes lldb stacks of `agtermCorePackageTests.xctest` first, within 300s,
  and the `test-hang-linux` artifact carries them. lldb needs the container's `--cap-add=SYS_PTRACE` to attach
  to another user's process. The 45-minute cap covers the build plus both watchdog budgets.
  Darwin-only behavior keeps its tests behind
  `#if canImport(Darwin)` beside the code; everything else runs on both platforms.
- The `linux` job's container, `docker run --rm -v DIR:/src:ro swift:6.3.2-noble swiftc -typecheck /src/x.swift`, also reproduces on this Mac an
  error that only CI's older Swift reports, for code cut down to need no Apple framework.
- `build` and `hosted` each restore separate revision-keyed caches for libghostty and zmx, including each
  build stamp, and install xcodegen. A zmx pin change does not rebuild libghostty. A libghostty cache miss
  also runs the teardown patch's Zig tests inside `setup.sh`, and a zmx miss runs zmx's own `zig build test`;
  bump the `ghosttykit-vN` or `zmx-vN` key when its gate changes, since a hit skips it. `build` runs Release
  `scripts/build.sh`, the surface teardown script and the entitlement assertions.
  `ios` runs `scripts/test-ios.sh`, the only CI coverage of `ios/`, with ghostty-vt cached on `GHOSTTY_REV`,
  the ghostty patches and `setup-ios.sh`, only when the `ios` filter matches: `ios/**`, `agtermCore/**`,
  `agterm/AppIcon.icon/**` (the iPhone app's icon), `scripts/setup.sh` (the ghostty pin), the ghostty patches,
  `setup-ios.sh`, `test-ios.sh`, `ci.yml`, and what `ios/project.yml` takes from the Mac app: `agterm/Views/**`,
  `LoopbackPort.swift` and the markdown folder. The push relay's `register-body.json` is in it because
  `PushEnrollmentTests` reads it. A Mac file added to `ios/project.yml` from elsewhere joins the filter.
  On full runs, build runs
  SwiftLint (`swiftlint lint --strict`, every warning fails) before compiling. The teardown script fails
  only on a control call unanswered for 60 s, and has no eight-producer case, removed after sustained runner
  contention. `build.sh` and `release.sh` both pass `ARCHS=arm64`, so CI compiles the same slices the shipped
  app does. Both app builds run under `scripts/with-helper-prebuild.sh`, which starts the helper products before
  the app compile; the helper phase that otherwise builds them after the app still runs. Both build in
  `agtermCore/.build/helpers`, Debug for a Debug app (`AGTERM_HELPER_CONFIG=debug` in `hosted`) and Release
  otherwise, and CI saves that directory per configuration.
  On the owner's ordinary pushes `build` keeps the Release configuration but turns the optimizer off
  (`-Onone`, incremental) and takes Debug helpers. Optimized, a change to `agtermCore` recompiles it and then the app as
  whole modules, and Release helpers compile `agtermCore` once more beside them. One such change took 405 s to build
  with an optimized app and Debug helpers, and 124 s without the optimizer in a trial with warm caches. The
  `AGTERM_HELPER_CONFIG` build setting carries the helper choice to the helper phase. Full runs and the version bump
  before a release optimize the Release app and its helpers, so an error only the optimizer reports first shows there.
  CI sets `AGTERM_HELPER_HASHING=1` in the
  environment for the prebuild and as a build setting for the phase, which adds
  `-enable-incremental-file-hashing`; Xcode 26.0's Swift 6.2 lacks the flag, so local builds leave it off.
  `hosted` runs the Debug tests `scripts/test-app.sh` runs and needs nothing from `build`; it builds the
  bundled helpers itself. Staging and `xcodebuild build-for-testing` run in steps of their own, since one
  cache-hit run spent 1412s building and testing, and only `xcodebuild test-without-building` runs under the
  watchdog, at 600s, with `WATCHDOG_RUNNER` naming the DerivedData test host, which xcodebuild launches
  outside the command's process tree. The
  `hosted-test-hang` artifact adds the xcresult under `build/DerivedData/Logs/Test`. The 35-minute job cap mirrors `test`'s. Keep both app builds: an optimized Release exercises the whole-module optimizer and its SIL-deserializer
  failure. Debug provides `ENABLE_TESTABILITY` for `DockMenuTests`'s `@testable import agterm`. Do not
  enable testability in the notarized Release app.
- `hosted` sets the runner account's login shell to zsh, installs fish, and passes
  `TEST_RUNNER_AGTERM_REQUIRE_FISH=1` to `xcodebuild test-without-building`.
  Its last step switches the login shell to fish with `dscl` and runs only
  `SessionHostFishSeamTests/testPlainLoginShellStartsIntegratedFish`, without rebuilding, with
  `TEST_RUNNER_AGTERM_REQUIRE_FISH_LOGIN_SHELL=1`; the seam fails its login-shell check before the switch.
- The compilation, SwiftPM, helper and package-checkout caches save only on a master push or the nightly run; a full
  run saves about 3.7 GB against the repository's 10 GB quota, an ordinary push by the owner an estimated 0.9 GB.
  All but the package checkouts end their key in the commit SHA
  and restore by prefix. A PR restores matching entries and writes none, falling back to master's.
  The Xcode compilation cache (`build/cas`, one each for Debug, optimized and unoptimized Release) needs reuse, so CI
  keeps the DerivedData path. The SwiftPM `.build` caches in `test` and `linux` and the helper build pass `-enable-incremental-file-hashing`,
  since a fresh checkout gives every source a new mtime. `build` alone saves the package checkouts, keyed on
  `project.yml` and the package manifest and lockfile.
- Three entitlement assertions run, all because a wrong entitlement set stays green. The first two read
  the built Release app. The first guards issue #396: `--deep` with `--entitlements` stamps the app's TCC
  entitlements onto bundled helpers. `scripts/release.sh` repeats it after its
  Developer ID re-sign, which runs after CI's copy and is not covered by it.
  The helper check covers `agtermctl`, zmx and `agterm-session-host` and also verifies their signatures. Use
  `codesign -d --entitlements -`; the `:-` spelling is deprecated and warns.
- The second pins the ad-hoc Release app's set to the seven TCC keys plus `disable-library-validation`, which an
  ad-hoc app needs to load `Sparkle.framework`, so neither a JIT exception nor a dropped TCC key can ship. The
  notarized app's strict set is checked by `scripts/release.sh` after its Developer ID re-sign. It ignores `com.apple.security.get-task-allow`, which the
  ad-hoc "Sign to Run Locally" identity adds and the Developer ID re-sign drops. It compares `key=value`
  through `jq ... tojson`, not key names: a key set to `<false/>` is not granted and macOS treats it as
  absent, and codesign accepts `<string>true</string>`, which is not a Boolean and renders identically to
  one without `tojson`. Changing the set means editing that list in the same commit.
- The third reads the entitlements files rather than a build, and derives the others from the shipping file:
  Debug must be the shipping set plus exactly the three exceptions, `agterm-adhoc.entitlements` the shipping set
  plus exactly `disable-library-validation`. Without it a
  TCC key added to the shipping file and missed in the Debug one leaves every job green, and Debug
  silently unable to prompt for that permission.
- Debug and ad-hoc Release builds sign from their own entitlements files, and the Developer ID sign in
  `scripts/release.sh` from `agterm/agterm.entitlements`. `agterm/agterm-debug.entitlements` adds
  `disable-library-validation`, `allow-jit` and `allow-unsigned-executable-memory`: Debug is ad-hoc signed
  and split into a stub plus `agterm.debug.dylib`, and `agtermTests` loads an ad-hoc `.xctest` into that
  app, so library validation would reject both on a Team-ID mismatch. The Release bundle JIT-links
  nothing and its only embedded library, `Sparkle.framework`, shares the app's Developer ID team, so
  `agterm/agterm.entitlements` carries none of the three. The re-sign in
  `project.yml` reads `$CODE_SIGN_ENTITLEMENTS` rather than a literal path, so it follows the
  configuration. Restoring a literal path there would re-sign Debug from the shipping file, stripping the
  three exceptions and breaking the ad-hoc `.xctest` load in `make test-app`.
- A separate `cookbook: ["cookbook/**"]` filter gates the Linux `cookbook` job. Recipe-only changes run
  no macOS jobs. Keep `.github/workflows/ci.yml` in every filter: the inline checks must run when it
  changes; its Swift membership also runs macOS jobs.
- A `relay` filter (`push-relay/**`, `ci.yml`) gates the Linux `relay` job, which runs the push relay's
  `node --test` suite on Node 26. It installs with `npm ci --ignore-scripts`: the tests import only
  `@peculiar/x509` and `reflect-metadata`, and workerd's install script fetches a runtime they never start.
  It deploys nothing.
- A `shell` filter (`**/*.sh`, `ci.yml`) gates the Linux `shell` job, which runs `shellcheck` on each tracked `.sh`
  outside `cookbook/`. The version is the runner image's, so an image update can fail it on an untouched script.
- The cookbook job builds nothing. It compares the `cookbook/README.md` table and recipe directories in
  both directions; requires kebab-case directories, a `README.md` with all six exact
  (`grep -qxF`) headings and an `Author: [@login](https://github.com/login)` line, and shebangs for `.sh`/`.zsh`/`.fish`/`.py`; runs `shellcheck` on `.sh`; parses
  `.zsh` with `zsh -n` and `.fish` with `fish --no-execute`; runs `ruff check` on `.py`; and runs every
  `test_*.py` regression script through `python3`. `shellcheck` is preinstalled. Install absent `zsh` and `fish`
  together before the shell gates, and install `ruff` through `pipx` because the runner's python is
  externally managed.
- Recipes are not shell-only. A language gains a gate by adding its extension to the shebang glob plus a
  lint or parse step; until then it merges unchecked, which is why `cookbook/CONTRIBUTING.md` tells a
  contributor to flag any other language in the pull request. Keep that file, `cookbook/README.md` and
  this bullet in step when the set changes.
- Keep explicit `shell: bash` on every cookbook validation step with a pipeline or process substitution.
  It supplies bash process substitution and `bash -eo pipefail`; default `bash -e` can hide a failed
  `find` behind successful `xargs -r`. Use `-print0 | xargs -0 -r` for whitespace and empty matches,
  plus `-n1` for `zsh -n` because it parses only its first path.
  Keep `[ -d "$d" ] || continue` so an empty recipe tree does not
  turn the unexpanded glob into directory `*`.
- The two-way index scan accepts only lines starting with `|`, so prose links/comments cannot satisfy it
  and deleted directories leave stale rows. It is line-based, so keep fenced sample rows in
  `cookbook/CONTRIBUTING.md`, never `cookbook/README.md`. Executable-bit policy is per recipe and belongs
  in `cookbook/CONTRIBUTING.md` plus local verification, not CI.
- Coveralls runs on Linux because `coverallsapp/github-action@v2` uses a blocked Homebrew tap on macOS but
  a prebuilt Linux binary. The macOS test job strips `$GITHUB_WORKSPACE/` from absolute lcov `SF:` paths
  before transfer. A bad rewrite prints `🚨 Nothing to report` but exits green. Lcov upload, artifact
  download, and Coveralls submission all use `continue-on-error`; inspect the Coveralls build/API after
  changing this path. Core and hosted tests still gate their own jobs.
- CI runs `agtermTests` against the real `TEST_HOST`, with launch-time state/config/socket isolation and
  `AGTERM_HOSTED_TESTS=1` to suppress shells and the control server. It does not run `agtermUITests`.
  The badge is the `agtermCore` lines run by the core or the app-hosted tests: Coveralls merges the two uploads
  (`parallel`, then `parallel-finished`), and the app target's own code is left out.
