import Foundation

/// The per-pane properties callers address a session's two terminals by, each kept in that pane's `TerminalBlock`. A page
/// row has no terminal: it answers nil or false and drops writes, except for the directory, which its `PageBlock` keeps.
/// State a view must not observe goes through the untracked references, or reading a surface would subscribe to swaps.
/// A split value set with no split terminal is dropped, since a title or cwd report can arrive after its pane closed.
/// Only a non-nil `splitInitialCommand` creates the terminal, for a caller that sets it before showing the split, and any
/// non-nil scratch value the scratch's.
extension Session {
    /// Stable process identity for the primary pane, nil on a page row. It follows a promoted split survivor.
    public var terminalIdentity: UUID? { terminal?.id }

    /// paneIdentity is `terminalIdentity` for a caller that knows the row is a terminal. A page row answers an identity
    /// that resolves to nothing, kept non-optional for agterm-linux.
    public var paneIdentity: UUID { split.firstIdentity }

    /// Stable process identity for an existing split pane, including a hidden split.
    public var splitPaneIdentity: UUID? { splitTerminal?.id }

    /// Live cwd from the latest OSC 7 / PWD report; the sidebar row refreshes. Persisted by `snapshot()` on
    /// quit + structural mutations only (OSC 7 fires constantly), so a crash loses cwd since the last save.
    public var currentCwd: String? {
        get { split.isPage ? split.pageCwd : terminal?.currentCwd }
        set {
            untrackedTerminal?.currentCwd = newValue
            if let newValue { split.setPageCwd(newValue) }
        }
    }

    /// initialCwd is where the primary shell starts; a respawned parent restarts from its last cwd.
    public internal(set) var initialCwd: String {
        get {
            access(keyPath: \.initialCwd)
            return split.pageCwd ?? terminal?.initialCwd ?? ""
        }
        set {
            withMutation(keyPath: \.initialCwd) { untrackedTerminal?.initialCwd = newValue }
            split.setPageCwd(newValue)
        }
    }

    /// Terminal title from the latest OSC 0/1/2 set-title report — shell `PROMPT_COMMAND`, ghostty shell
    /// integration, or a remote host over SSH; the sidebar row refreshes on change. Ephemeral, no save.
    public var oscTitle: String? {
        get { terminal?.title }
        set { untrackedTerminal?.title = newValue }
    }

    /// The split (right) pane's live cwd and title, reported by the surface flagged `isSplitPane`. Observed,
    /// ephemeral, nil with no split pane; while it has focus the sidebar row and title bar derive from these.
    public var splitCwd: String? {
        get { splitTerminal?.currentCwd }
        set { untrackedSplitTerminal?.currentCwd = newValue }
    }

    public var splitTitle: String? {
        get { splitTerminal?.title }
        set { untrackedSplitTerminal?.title = newValue }
    }

    /// The app-side surface (a `GhosttySurfaceView`), created lazily on first display and owned here so it
    /// survives sidebar/detail view churn.
    public var surface: (any TerminalSurface)? {
        get { untrackedTerminal?.surface }
        set { setPrimarySurface(newValue) }
    }

    /// The second pane's surface, created lazily on first split and, like `surface`, surviving view churn —
    /// hiding the split keeps the shell alive. Freed only on `closeSplit`/`closeSession`.
    public var splitSurface: (any TerminalSurface)? {
        get { untrackedSplitTerminal?.surface }
        set { untrackedSplitTerminal?.surface = newValue }
    }

    /// Where the split (right) pane re-spawns on restore (the split factory reads it), from the persisted
    /// `SessionSnapshot.splitCwd`, so each pane keeps its own cwd across a relaunch; nil for a fresh split,
    /// which seeds from `effectiveCwd`.
    public var initialSplitCwd: String? {
        get { untrackedSplitTerminal?.initialCwd }
        set { untrackedSplitTerminal?.initialCwd = newValue }
    }

    /// A command to run as the session's process instead of the login shell (kitty's `launch <cmd>`, ghostty's
    /// `command`), set via `session.new --command`. The surface factory reads it once; the session closes when
    /// the command exits. Persisted, so a command session — e.g. an `ssh …` shortcut, which escapes the
    /// foreground-pid capture because that pane's group is led by unreadable setuid-root `login` — re-runs it
    /// on restore in `rerun` launch mode (via `wasRestored`); a fresh session always runs it.
    public var initialCommand: String? {
        get { untrackedTerminal?.initialCommand }
        set { untrackedTerminal?.initialCommand = newValue }
    }

    /// Whether a `--command` session HOLDS its surface after the command exits — libghostty's "press any key
    /// to close" prompt, final output intact — instead of closing; set via `session.new --command … --wait`.
    /// The same libghostty `wait_after_command` `overlayWait` uses, applied to the PRIMARY surface; meaningful
    /// only with `initialCommand`. Persisted, so a restored session that re-runs its command holds again.
    public var commandWait: Bool {
        get { untrackedTerminal?.commandWait ?? false }
        set { untrackedTerminal?.commandWait = newValue }
    }

    /// The split pane's creation command, the split analogue of `initialCommand`. Persisted so a pane moved
    /// into the split role by a swap keeps its exec lifecycle across restore. Use `AppStore.openSplit` for new
    /// splits. Keep both setters until agterm-linux migrates from setting this command and `splitCommandWait` first.
    public var splitInitialCommand: String? {
        get { untrackedSplitTerminal?.initialCommand }
        set {
            if let split = untrackedSplitTerminal {
                split.initialCommand = newValue
            } else if let newValue {
                createSplitTerminal(initialCommand: newValue)
            }
        }
    }

    /// The split pane's hold-after-exit policy, meaningful only with `splitInitialCommand`, which is set first.
    public var splitCommandWait: Bool {
        get { untrackedSplitTerminal?.commandWait ?? false }
        set { untrackedSplitTerminal?.commandWait = newValue }
    }

    /// The main pane's foreground command (full argv) for restore-running-command, read once by the surface
    /// factory on a launch restore, then cleared. Persisted; nil at a prompt. Capture sites and the
    /// launch-only replay gate: `.claude/rules/settings.md`.
    public var foregroundCommand: [String]? {
        get { untrackedTerminal?.foregroundCommand }
        set { untrackedTerminal?.foregroundCommand = newValue }
    }

    /// The split (right) pane's foreground command (full argv), the split analogue of `foregroundCommand`.
    public var splitForegroundCommand: [String]? {
        get { untrackedSplitTerminal?.foregroundCommand }
        set { untrackedSplitTerminal?.foregroundCommand = newValue }
    }

    /// The main pane's PERSISTED restore-command override, set via `session.restore`. Tri-state: nil = no
    /// override (auto-capture), `""` = pinned to a plain shell (suppressing both the capture and
    /// `initialCommand`), `"cmd"` = run that shell line. STICKY, unlike the capture: never cleared on read, so
    /// it stays set until changed. Needs its OWN slot — sharing `foregroundCommand` would let
    /// the quit-time capture clobber it with the live process's argv.
    public var restoreCommand: String? {
        get { untrackedTerminal?.restoreCommand }
        set { untrackedTerminal?.restoreCommand = newValue }
    }

    /// The split (right) pane's persisted restore-command override, the split analogue of `restoreCommand`.
    public var splitRestoreCommand: String? {
        get { untrackedSplitTerminal?.restoreCommand }
        set { untrackedSplitTerminal?.restoreCommand = newValue }
    }

    /// The main pane's TRANSIENT override for its next spawn, copied from `restoreCommand` when the
    /// session is rebuilt from its snapshot (a launch, or a reopened session, workspace or window), consumed by
    /// `takePendingRestoreOverride(pane:)`, never persisted. A fresh or duplicated session starts nil. The
    /// ONLY restore-override state a surface factory may read: no command written over the socket enters it,
    /// so none executes in the session it was written to; a write only leaves `""` for a pane not started yet.
    public var pendingRestoreCommand: String? {
        get { untrackedTerminal?.pendingRestoreCommand }
        set { untrackedTerminal?.pendingRestoreCommand = newValue }
    }

    /// The split analogue of `pendingRestoreCommand`, seeded for a shown or hidden restored split; a hidden
    /// split keeps it until its pane is shown.
    public var pendingSplitRestoreCommand: String? {
        get { untrackedSplitTerminal?.pendingRestoreCommand }
        set { untrackedSplitTerminal?.pendingRestoreCommand = newValue }
    }

    /// The main pane's TRANSIENT captured foreground command for THIS launch, copied from the persisted
    /// `foregroundCommand` by an app-bootstrap restore and consumed by the surface factory. Never
    /// serialized by `snapshot()`, which is what makes the launch-time strip durable: the persisted field
    /// goes nil the moment the replay is armed, so no save landing before the surface spawns can write the
    /// argv back over the file the strip just cleaned.
    public var pendingForegroundCommand: [String]? {
        get { untrackedTerminal?.pendingForegroundCommand }
        set { untrackedTerminal?.pendingForegroundCommand = newValue }
    }

    /// The split analogue of `pendingForegroundCommand`, seeded for every surviving split (`hasSplit`),
    /// hidden included: a hidden split builds no right surface at bootstrap, so it consumes this only if it
    /// is later shown, and the exit capture writes it back untouched until then.
    public var pendingSplitForegroundCommand: [String]? {
        get { untrackedSplitTerminal?.pendingForegroundCommand }
        set { untrackedSplitTerminal?.pendingForegroundCommand = newValue }
    }

    /// The scratch terminal's surface: a login shell (or `scratchCommand`), created lazily on first show and
    /// kept alive across hides — non-nil means "alive, maybe hidden". Freed only on `closeScratch` (explicit
    /// close, the shell's own `exit`, or session/workspace/window teardown), after which a show spawns fresh.
    public var scratchSurface: (any TerminalSurface)? {
        get { split.untrackedScratch?.surface }
        set { scratchBlock(for: newValue)?.surface = newValue }
    }

    /// The scratch shell's own cwd: where a local scratch started, then each PWD it reports. Separate from
    /// `currentCwd` so a `cd` in the scratch never renames the row. Nil with no scratch; a departing scratch clears it.
    public var scratchCwd: String? {
        get { split.untrackedScratch?.currentCwd }
        set {
            guard let block = scratchBlock(for: newValue), block.currentCwd != newValue else { return }
            block.currentCwd = newValue
        }
    }

    /// The scratch analogue of `initialCommand` (`session.scratch --command`). RUN-ONCE: the scratch factory
    /// reads and clears it on spawn, so the next show is a plain shell. Never persisted.
    public var scratchCommand: String? {
        get { split.untrackedScratch?.initialCommand }
        set { scratchBlock(for: newValue)?.initialCommand = newValue }
    }

    // storing something makes the scratch pane; clearing a field never does, and never drops the pane or its overlay
    private func scratchBlock(for value: Any?) -> TerminalBlock? {
        value == nil ? split.untrackedScratch : split.installScratch()
    }

    /// The scratch's overlay, the analogue of `leftOverlay`: hiding the scratch keeps it running and closing the scratch
    /// ends it. With no scratch pane, a write to this or the two below is dropped.
    public var scratchOverlay: PaneOverlay? {
        get { split.scratchOverlay }
        set { split.setOverlay(newValue, pane: .scratch) }
    }

    /// The scratch overlay's surface (see `leftOverlaySurface`).
    public var scratchOverlaySurface: (any TerminalSurface)? {
        get { split.overlaySurface(.scratch) }
        set { split.setOverlaySurface(newValue, pane: .scratch) }
    }

    /// The scratch overlay program's exit status (see `leftOverlayExitCode`), which goes with the scratch.
    public var scratchOverlayExitCode: Int? {
        get { split.overlayExitCode(.scratch) }
        set { split.setOverlayExitCode(newValue, pane: .scratch) }
    }
}
