---
paths:
  - "scripts/setup.sh"
  - "scripts/run.sh"
  - "scripts/build.sh"
  - "Makefile"
  - "agtermCore/Sources/agtermCore/StateDirectoryLock.swift"
  - "agtermCore/Sources/agtermCore/DebugStateDirectory.swift"
---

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
  If a stopped Debug instance this session started still shows `exited-with-subordinates` with no live process,
  check its `loadedJobs` for `com.umputun.agterm.debug.session-host.*`.
  If `launchctl list` shows no PID for that exact label, run `launchctl remove <label>`.
  A live PID there is the instance's sessions, which outlive the app by design; once the instance is done,
  `launchctl remove <label>` stops that host too.
- Debug Swift code lives in `agterm.debug.dylib`; inspect it or object files, not the stub executable.
- For throwaway launch-time probes, append to a temp file. `NSLog` from `open -n` is unreliable; production
  logging uses `os.Logger`.
- An instance whose control socket is bound never enters App Nap: `ControlServer` holds a
  `userInitiatedAllowingIdleSystemSleep` activity for exactly that time (`control-api.md`).
  An instance not serving its socket (refused, or its bind failed) can still nap, about 70 to 95 s after it is hidden.
- `scripts/run.sh` activates an existing instance instead of loading a rebuild. Use a distinct isolated
  launch for current code.
- Eugene keeps the deployed agterm on its own macOS desktop, and a Debug window belongs there, never on the desktop he is
  using for something else.
  Open one only while a window of the deployed agterm is on screen: this prints how many are.
  If the count is zero, wait and rerun the check before launching.
  The Debug bundle id is pinned to that desktop in `com.apple.spaces`, which is not proven to place its windows.
  ```bash
  osascript -l JavaScript -e 'ObjC.import("CoreGraphics"); ObjC.import("AppKit");
    var pids = ObjC.unwrap($.NSRunningApplication.runningApplicationsWithBundleIdentifier("com.umputun.agterm")).map(a => a.processIdentifier);
    ObjC.deepUnwrap(ObjC.castRefToObject($.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, 0)))
      .filter(w => pids.includes(w.kCGWindowOwnerPID) && w.kCGWindowLayer == 0).length'
  ```
- Stop an isolated Live-mode Debug instance and its daemons before rebuilding the same DerivedData.
  Rewriting the bundle's `zmx` or `agterm-session-host` under running daemons can trigger
  `SIGKILL (Code Signature Invalid)`; the reports go to `~/Library/Logs/DiagnosticReports/`.
  Foreground programs can survive without a tty; stop any survivors by pid.
- `make deploy` copies Release to `~/Applications`, whose app, PATH CLI, and installed hooks shadow Debug.
  Test fresh CLI/hooks with the Debug binary or redeploy and reinstall them. Debug uses
  `com.umputun.agterm.debug`, distinct from Release.
- `make deploy` signs with the keychain's Developer ID through `scripts/sign.sh`, as `release.sh` does, and installs
  ad-hoc without one. The Accessibility and Screen Recording grants a released build earned require that team
  signature, so an ad-hoc deploy fails them with `Failed to match existing code requirement` though the toggles
  show on. tccd checks the bundle on disk, so a signed redeploy satisfies them at once for agterm itself; a Live pane
  needs one relaunch, which refreshes the copy its host runs from (`windows.md`, Live session host).
  A signed deploy needs Apple's timestamp server; unreachable, signing fails before the installed app is touched.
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
- A real-iPhone check installs an ad-hoc export directly, not TestFlight. `ios/project.yml` signs manually, so
  archive Release with `DEVELOPMENT_TEAM=H7K73622CK CODE_SIGN_STYLE=Automatic CODE_SIGN_IDENTITY="Apple Development"`
  and `-allowProvisioningUpdates`, export with method `release-testing`, `-allowProvisioningUpdates` and
  `-allowProvisioningDeviceRegistration`, then `xcrun devicectl device install app`.
  It covers push alerts too: the relay enrolls ad-hoc builds (category 5, `push-relay/src/index.js`).
  Pass `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` on the archive so `devicectl device info apps` shows
  which build the phone runs.
  An `xcodebuild` run that finds the account's keychain login missing removes the account from Xcode, and the export
  fails with `No Accounts`: Eugene signs in again in Xcode ▸ Settings ▸ Apple Accounts, and the export then works.
  When the command-line export fails with `No Accounts` (DVTDeveloperAccountManager logs `missing Xcode-Username`)
  while Xcode ▸ Settings ▸ Accounts shows the team, `open -a Xcode <archive>` and Eugene exports it from
  Organizer ▸ Distribute App ▸ Release Testing; install that .ipa.
  The archive's own .app is development-signed (`aps-environment` development), which the push relay rejects.
  An "Unable to Verify App" that a retry does not clear was once a stuck Secure Enclave attestation,
  fixed by restarting the phone.
  The export fails while the Mac screen is locked; wait for the unlock, which
  `ioreg -n Root -d1 -a | plutil -extract IOConsoleUsers.0.CGSSessionScreenIsLocked raw -` reports as anything but `true`.
  To check push on the installed build, ask Eugene a real AskUserQuestion at once while he locks the phone; the alert
  reaching the lock screen is the pass.
- A TestFlight archive is built from the release tag's commit after `scripts/setup-ios.sh` and `xcodegen generate` in
  `ios/`, with `ios/Package.resolved` swapped into `agtermCore/Package.resolved` and restored after, as
  `scripts/test-ios.sh` does. Archive Release for `generic/platform=iOS` with `-onlyUsePackageVersionsFromResolvedFile`,
  `-allowProvisioningUpdates`, the ad-hoc signing overrides above, `MARKETING_VERSION` set to the release and a
  date-based `CURRENT_PROJECT_VERSION` (`202612151`).
  Upload only after `release.sh --publish`: a phone on the new build can rewrite its key line on an older host, which
  then cannot list or remove it, so hosts must be able to update first.
- Claude does every App Store Connect step through `agent-browser --session asc --headed`, never Safari: adding
  testers, and after an upload adding the build to the `Beta testers` group, filling What to Test from the release's
  iPhone changelog entries and submitting it for review.
  Eugene signs in there once, and the login lives only in that running browser, so never `close` that session.
  After an agent-browser update, the next call restarts its daemon (`Daemon version mismatch detected, restarting...`)
  and drops the login.
  Computer use cannot do it: it grants browsers view-only access.
- After an upload, wait for `Ready to Submit` under the version's own heading on the TestFlight builds page: a
  processed build leaves the Build Uploads table, so a wait on its `Processing` row there never ends.
  Then Add Group on that build ▸ `Beta testers` opens What to Test, and Submit for Review there finishes it.
  What to Test is an editable `div`, not a `textarea`: `agent-browser fill` works on its snapshot ref only.
- A TestFlight upload (`-exportArchive` with method `app-store-connect`, destination `upload`) runs with
  `PATH=/usr/bin:/bin:/usr/sbin:/sbin`: Homebrew's `rsync` earlier in PATH fails the export with `Copy failed`.
  `Failed to Use Accounts` with Xcode ▸ Settings ▸ Accounts signed in means the command line sees no account
  (`DVTDeveloperAccountManagerAppleIDLists` empty): `open -a Xcode <archive>` and Eugene uploads from
  Organizer ▸ Distribute App ▸ App Store Connect.
  An export with `testFlightInternalTestingOnly` true yields an `INTERNAL_ONLY` build that App Store Connect never lets
  into an external group; an external-tester build exports with it false, and invites go out only after Test
  Information is filled and the build passes Beta App Review.
- The phone pairs with a Debug instance through a private sshd: a `/tmp` fixture with its own host key and
  `AuthorizedKeysFile`, `SetEnv AGTERM_STATE_DIR=<state> AGTERM_SSH_FIXTURE=<fixture>`, listening on loopback
  and the LAN address on port 2422 (Docker holds 2222).
- Launch that instance with both variables (`open -n --env AGTERM_STATE_DIR=... --env AGTERM_SSH_FIXTURE=...`):
  without the fixture it looks for paired phones in the real `~/.ssh/authorized_keys` and sends no alerts.
- A Claude Code driving that instance uses hook copies under the state dir passed with `--settings`, never
  Help ▸ Install.
  The copied `agterm-claude-question.sh` looks for a paired phone in the real `~/.ssh/authorized_keys`; point it
  at `$AGTERM_SSH_FIXTURE/.ssh/authorized_keys`, and set `AGTERMCTL` to the Debug bundle's `agtermctl` on each hook
  command, since `agent-question` checks pairing again; otherwise every Claude question stays in the terminal.
- `AGTERM_SSH_FIXTURE` exists only in Debug builds, and the `agtermctl` on PATH is Release.
  Run `phone pair --address <LAN IP> --port 2422` with the Debug bundle's `agtermctl` by full path and both
  variables; the Release one ignores the fixture and edits the real keys file.
- The phone's commands run the PATH `agtermctl`, and `~/.zshenv` puts Homebrew's Release one first, so a command
  newer than it answers "too old". Give the fixture a `ForceCommand` script that prepends the Debug bundle's
  `Contents/MacOS` and runs `"$SSH_ORIGINAL_COMMAND"` with `/bin/sh -c`; a running phone link keeps the old config
  until the app reconnects.
  `phone pair` refuses an sshd with `ForceCommand`: pair against a copy of the config without it, then restart sshd
  with the full config.
- Before creating the sessions the phone should open, run the Debug `agtermctl restore mode live --socket
  <state>/agterm.sock` and relaunch: a Mac host must be in Live mode, and a pane joins zmx only when it is created.
