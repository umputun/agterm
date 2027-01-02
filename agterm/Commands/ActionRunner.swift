import agtermCore
import AppKit
import os

private let logger = Logger(subsystem: "com.umputun.agterm", category: "ActionRunner")

/// How the runner shows a failed command: posts the panel and answers nil, or the reason it did not open,
/// such as the slot holding a running program, which is never evicted for a message. Taking it down again
/// is the panel's own auto-hide.
struct FailureHud {
    let open: (_ sessionID: String, _ spec: HudSpec, _ pane: OverlayPane?) -> String?
}

/// A command's stderr, captured to a temp file so a failure can say what it printed.
///
/// A FILE rather than a pipe: a pipe's read end lives only as long as agterm, so a background process a
/// chord started would take SIGPIPE on its next write once the app quit, where inheriting `/dev/null` let it
/// run on. A file also needs no reader, so nothing can block on a full buffer and nothing of ours outlives
/// the command.
private struct StderrFile: @unchecked Sendable {
    let url: URL
    let handle: FileHandle

    /// Nil when the file cannot be created; the caller then sends stderr to `/dev/null` as before.
    init?() {
        url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-command-\(UUID().uuidString).err")
        guard FileManager.default.createFile(atPath: url.path, contents: nil),
              let handle = try? FileHandle(forWritingTo: url) else { return nil }
        self.handle = handle
    }

    /// The last `CommandFailure.tailLimit` bytes the command wrote, after which the file is removed. The cap
    /// is on the READ: the file itself holds everything written to it, and a background descendant that
    /// inherited it keeps growing the unlinked inode, whose space returns only when that process exits.
    func consume() -> [UInt8] {
        defer {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
        }
        guard let reader = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? reader.close() }
        let size = (try? reader.seekToEnd()) ?? 0
        // read the sampled interval, not to the end: a descendant appending between the two would otherwise
        // hand back everything it wrote as well.
        let wanted = min(size, UInt64(CommandFailure.tailLimit))
        try? reader.seek(toOffset: size - wanted)
        return [UInt8]((try? reader.read(upToCount: Int(wanted))) ?? Data())
    }
}

/// Runs built-in actions and launches custom commands in the invoking session's context.
@MainActor
final class ActionRunner {
    private let library: WindowLibrary
    private let actions: AppActions
    private let socketProvider: () -> String
    /// Posts the failure panel over the session a command fired in; the panel's own auto-hide takes it down.
    /// Injected rather than reached for: the control server owns the HUD path, and a test supplies a recorder.
    private let failureHud: FailureHud?

    /// How long a failure panel stays up: long enough to read a line, short enough that a message about a
    /// command that has already finished is not still sitting over the session minutes later.
    static let failureHudSeconds: TimeInterval = 10

    /// Run counts behind the title-bar popover's most-used section; every spawn path records into it.
    let usage: CustomCommandUsageStore

    init(library: WindowLibrary, actions: AppActions, usage: CustomCommandUsageStore,
         socketProvider: @escaping () -> String, failureHud: FailureHud? = nil) {
        self.library = library
        self.actions = actions
        self.usage = usage
        self.socketProvider = socketProvider
        self.failureHud = failureHud
    }

    enum ActionResult {
        case executed, disabled, declined
    }

    func isEnabled(_ action: Action) -> Bool {
        action.isEnabled(in: actions.actionContext)
    }

    /// Menu and keyboard actions can close an empty window and toggle an open
    /// palette. A palette row instead acts on the session or opens a new palette.
    @discardableResult
    func run(_ action: Action, in window: NSWindow?) -> ActionResult {
        let context = actions.actionContext
        if action == .reloadPage, !actions.ownsPageReloadShortcut(in: context) { return .declined }
        guard action.isEnabled(in: context) else { return .disabled }
        performMenuAction(action, in: window)
        return .executed
    }

    /// Menu items already check enablement. Reload Page can be clicked even when its shortcut is suppressed.
    func performMenuAction(_ action: Action, in window: NSWindow?) {
        switch action {
        case .closeSession: actions.closeActiveSessionOrWindow(window)
        case .showAttention: actions.toggleAttentionPalette()
        case .goToSnoozed: actions.toggleSnoozedPalette()
        default: actions.dispatch(action)
        }
    }

    /// Run a command fired from the PALETTE: context from the active session (the palette has no first
    /// responder to key off). No-op with no window/session — a session-scoped command with silently-empty
    /// tokens is unsafe (an empty `{AGT_SESSION_PWD}` turns `rm -rf …/*` into a root glob), so only the
    /// deliberate empty-window KEYBIND path fires a session-free launcher.
    func run(_ command: CustomCommand) {
        guard let store = library.activeStore, let session = store.activeSession else {
            logger.notice("custom command \"\(command.name, privacy: .public)\" fired with no active session; ignored")
            return
        }
        run(command, session: session, in: store)
    }

    /// run starts `command` for `session`, the palette's context taken from that session instead of the
    /// active one, in `pane` or else the focused one. `paneIdentity` is a pinned pane's id, which a hidden split
    /// has no surface to supply. Returns why the process did not start, nil once it has.
    @discardableResult
    func run(_ command: CustomCommand, session: Session, in store: AppStore, pane: OverlayPane? = nil,
             paneIdentity: UUID? = nil) -> String? {
        // the focus flag picks primary or split, gated on the split surface existing: right after
        // `session split on` the flag is already true while `splitSurface` is still nil.
        let onSplit = pane.map { $0 == .right } ?? (session.splitFocused && session.splitSurface != nil)
        let selectionSurface = (onSplit ? session.splitSurface : session.surface) as? GhosttySurfaceView
        return spawn(command, for: session, in: store, selectionSurface: selectionSurface, pane: onSplit ? .right : .left,
                     paneIdentity: paneIdentity)
    }

    /// Run a command fired by KEYBIND: context from the surface that had focus at key-down, so a chord from a
    /// split/scratch (or during a window-switch race) runs against THAT surface's session/cwd/window and reads
    /// its selection. A sessionless focused surface routes through `runFromSessionlessSurface`, a page through `runFromPage`.
    func runFromKeybind(_ command: CustomCommand, responder: NSResponder?) {
        guard let focusedSurface = responder as? GhosttySurfaceView else {
            if !runFromPage(command, responder: responder) { runNoSurface(command) }
            return
        }
        guard let session = focusedSurface.session, let store = library.store(owning: session) else {
            runFromSessionlessSurface(command, focusedSurface: focusedSurface)
            return
        }
        // the pane is the surface's identity, not the focus flag, so a chord reports the pane it was typed in
        // even before the flag catches up.
        let pane: CommandContext.Pane = (session.splitSurface as? GhosttySurfaceView) === focusedSurface ? .right : .left
        spawn(command, for: session, in: store, selectionSurface: focusedSurface, pane: pane)
    }

    /// runFromPage runs `command` for the terminal under the page holding `responder`, in whichever window owns it, with
    /// that terminal's selection. False when no open session holds such a page.
    private func runFromPage(_ command: CustomCommand, responder: NSResponder?) -> Bool {
        guard let page = HtmlOverlayRegistry.shared.overlay(holding: responder) else { return false }
        for windowID in library.openIDs() {
            guard let store = library.store(for: windowID), let place = store.htmlPagePlace(page.id) else { continue }
            let session = place.session
            switch place.pane ?? (session.scratchActive ? .scratch : session.focusedPane) {
            case .left: run(command, session: session, in: store, pane: .left)
            case .right: run(command, session: session, in: store, pane: .right)
            case .scratch:
                spawn(command, for: session, in: store, selectionSurface: session.scratchSurface as? GhosttySurfaceView, pane: .scratch)
            }
            return true
        }
        return false
    }

    /// Resolve the surface and its owning store together, since a session id can repeat across windows.
    /// The quick terminal has no session owner and keeps the active-session fallback.
    private func runFromSessionlessSurface(_ command: CustomCommand, focusedSurface: GhosttySurfaceView) {
        for windowID in library.openIDs() {
            guard let store = library.store(for: windowID) else { continue }
            for session in store.workspaces.flatMap(\.sessions) {
                guard let pane = sessionlessPane(of: focusedSurface, in: session) else { continue }
                spawn(command, for: session, in: store, selectionSurface: focusedSurface, pane: pane)
                return
            }
        }
        runNoSurface(command)
    }

    /// Which pane `session`'s sessionless surface reports as `$AGT_PANE`, nil when the surface is not one of
    /// them (the quick terminal). The scratch names itself; an overlay names the surface UNDERNEATH it, so a
    /// note taken in it still pastes back through `session type --pane` — the overlay's own buffer is
    /// `session overlay copy`/`text`, which `CommandContext.Pane` deliberately cannot spell.
    private func sessionlessPane(of surface: GhosttySurfaceView, in session: Session) -> CommandContext.Pane? {
        if (session.scratchSurface as? GhosttySurfaceView) === surface { return .scratch }
        let overlayPane = session.paneOverlayRole(of: surface)
        guard overlayPane != nil || session.sessionOverlayHolds(surface) else {
            return nil
        }
        // what is underneath is what `topmostSurface` resolves once this overlay closes, and that is the
        // SCRATCH whenever one is up: a session-wide overlay sits above it, and it in turn covers a pane
        // overlay. Naming a pane there routes the reply into a surface the user cannot see.
        // A zoomed scratch overlay stays up with its scratch hidden.
        if session.scratchActive || overlayPane == .scratch { return .scratch }
        guard let overlayPane else { return session.focusedPane == .right ? .right : .left }
        return overlayPane == .right ? .right : .left
    }

    /// Keybind fire with NO usable fired-from session — an emptied window, or focus off any surface. Uses the
    /// active session's context when one exists, like the palette, else `spawnSessionless`.
    private func runNoSurface(_ command: CustomCommand) {
        if library.activeStore?.activeSession != nil {
            run(command)
        } else {
            spawnSessionless(command)
        }
    }

    /// Fire `command` with a session-free context (the empty-window launcher path) — UNLESS its body names
    /// session-scoped tokens, which expand dangerously empty (an empty `{AGT_SESSION_PWD}` makes `rm -rf …/*`
    /// a root glob, defeating even the quoted `$AGT_X` form); that NO-OPS with a notice. A launcher naming
    /// only `AGT_SOCKET`/`AGT_WINDOW`/`AGT_PANE` still fires.
    private func spawnSessionless(_ command: CustomCommand) {
        guard !CommandContext.referencesSessionScopedContext(command.command) else {
            logger.notice("custom command \"\(command.name, privacy: .public)\" references session context but no session is active; ignored")
            return
        }
        spawn(command, context: sessionlessContext(), cwd: nil)
    }

    /// Spawn for a session pane: the context carries the pane's reported cwd raw, while the process starts
    /// where `Session.localWorkingDirectory` says, or in HOME when that is not a directory here: a deleted
    /// one, or a remote path reported through an `ssh` typed into a local session.
    @discardableResult
    private func spawn(_ command: CustomCommand, for session: Session, in store: AppStore,
                       selectionSurface: GhosttySurfaceView?, pane: CommandContext.Pane, paneIdentity: UUID? = nil) -> String? {
        var context = self.context(for: session, in: store, selectionSurface: selectionSurface, pane: pane)
        if let paneIdentity { context.paneID = paneIdentity.uuidString }
        let home = NSHomeDirectory()
        let cwd = session.localWorkingDirectory(reported: context.sessionPWD, homeDirectory: home)
        var isDirectory: ObjCBool = false
        let usable = FileManager.default.fileExists(atPath: cwd, isDirectory: &isDirectory) && isDirectory.boolValue
        return spawn(command, context: context, cwd: usable ? cwd : home)
    }

    /// Resolve every `{AGT_X}` token for the given session: ids + cwd + remote host from the model, names
    /// from the owning workspace/window, the selection from `selectionSurface`, the fired-from pane from the
    /// caller (`left`|`right`|`scratch`) with the token of the surface in that slot, the socket from the
    /// control server. The token is read from the slot, not from `selectionSurface`: for an overlay chord
    /// that view is the overlay itself, which has no token, while `pane` names the terminal underneath.
    func context(for session: Session, in store: AppStore, selectionSurface: GhosttySurfaceView?,
                 pane: CommandContext.Pane) -> CommandContext {
        let workspace = store.workspace(forSession: session.id)
        let windowID = library.windowID(for: store)
        let windowName = library.windowName(for: windowID)
        return CommandContext(
            sessionID: session.id.uuidString,
            sessionName: session.displayName,
            sessionPWD: session.cwd(for: pane),
            sessionHost: TerminalText.sanitized(session.remoteHost(for: pane) ?? ""),
            workspaceID: workspace?.id.uuidString ?? "",
            workspaceName: workspace?.name ?? "",
            windowID: windowID?.uuidString ?? "",
            windowName: windowName,
            pane: pane,
            paneID: session.paneToken(for: pane),
            selection: selectionSurface?.readSelection() ?? "",
            socket: socketProvider()
        )
    }

    /// A session-free `CommandContext` (an emptied window, or none open): every `{AGT_SESSION_*}`/
    /// `{AGT_WORKSPACE_*}` token and the selection resolve empty, window id/name come from the frontmost
    /// window if any, and the socket lets a launcher chord reach `agtermctl` for a fresh session.
    private func sessionlessContext() -> CommandContext {
        let windowID = library.activeWindowID
        return CommandContext(windowID: windowID?.uuidString ?? "", windowName: library.windowName(for: windowID),
                              socket: socketProvider())
    }

    /// Spawn the command with its `{AGT_X}` tokens expanded and `$AGT_*` exported, in `cwd` (nil for a sessionless
    /// launch), recording the run once it started.
    @discardableResult
    private func spawn(_ command: CustomCommand, context: CommandContext, cwd: String?) -> String? {
        let refusal = launch(command, line: context.expand(command.command), environment: context.environment(),
                             cwd: cwd, sessionID: context.sessionID)
        if refusal == nil { usage.record(command) }
        return refusal
    }

    /// runOpener runs an `open` rule on the file a ⌘-click named, with the clicked pane's context. The shell text
    /// runs as written: the context, terminal-derived values included, reaches it only as `$AGT_*` environment,
    /// with `$AGT_PATH` the file and `$AGT_LINE` its line or empty, and it starts in HOME. Returns why it did not start,
    /// nil once it has.
    @discardableResult
    func runOpener(_ opener: FileOpener, location: LinkPolicy.LinkLocation, surface: GhosttySurfaceView,
                   host: String? = nil) -> String? {
        guard let (session, store, pane) = clickedPane(surface) else {
            logger.notice("open rule \"\(opener.command.name, privacy: .public)\": the clicked pane is gone; nothing run")
            return "the clicked pane is gone"
        }
        let context = self.context(for: session, in: store, selectionSurface: nil, pane: pane)
        var environment = context.environment()
        environment["AGT_PATH"] = location.path
        environment["AGT_LINE"] = location.line.map(String.init) ?? ""
        let refusal = launch(opener.command, line: opener.command.command, environment: environment,
                             cwd: NSHomeDirectory(), sessionID: context.sessionID)
        if refusal == nil {
            store.emitOpenerRun(session: session, pane: pane.rawValue, path: location.path,
                                selector: opener.command.name, host: host)
        }
        return refusal
    }

    /// clickedPane resolves a clicked surface to its session, owning store and pane, nil for a surface no open
    /// session holds now (the quick terminal, a closed split).
    private func clickedPane(_ surface: GhosttySurfaceView) -> (Session, AppStore, CommandContext.Pane)? {
        // a closed split keeps its weak session pointer while the view lives, so only slot membership names a pane
        if let session = surface.session, let store = library.store(owning: session) {
            if (session.surface as? GhosttySurfaceView) === surface { return (session, store, .left) }
            if (session.splitSurface as? GhosttySurfaceView) === surface { return (session, store, .right) }
            return nil
        }
        for windowID in library.openIDs() {
            guard let store = library.store(for: windowID) else { continue }
            for session in store.workspaces.flatMap(\.sessions) {
                if let pane = sessionlessPane(of: surface, in: session) { return (session, store, pane) }
            }
        }
        return nil
    }

    /// localSessionEnvironment is what a command of the selected session runs with, nil when no session of this Mac is selected.
    func localSessionEnvironment() -> [String: String]? {
        guard let store = library.activeStore, let session = store.activeSession, session.remoteHost == nil else { return nil }
        let pane: CommandContext.Pane = session.focusedPane == .right ? .right : .left
        return Self.processEnvironment(adding: context(for: session, in: store, selectionSurface: nil, pane: pane).environment())
    }

    private static func processEnvironment(adding extra: [String: String]) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment.merging(extra) { _, new in new }
        environment["PATH"] = CommandPath.widened(environment["PATH"],
                                                  bundledCLIDirectory: CLIInstaller.bundledTool?
                                                      .deletingLastPathComponent().path)
        return environment
    }

    /// launch starts `line` as a detached `/bin/sh -c` with `extra` exported over the app environment, in `cwd`
    /// (nil inherits the app's). `PATH` is widened first (`CommandPath`): the app's own is launchd's, and `sh -c`
    /// runs no profile, so a bare `agtermctl` would exit 127. Only commands opting into failure panels capture
    /// stderr; a clean exit reports nothing, a failure reports through the notification and the panel.
    private func launch(_ command: CustomCommand, line: String, environment extra: [String: String], cwd: String?,
                        sessionID: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", line]
        process.environment = Self.processEnvironment(adding: extra)
        // detached commands must not inherit the app's launch-dependent stdio.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        let capture = command.errorHud ? StderrFile() : nil
        process.standardError = capture?.handle ?? FileHandle.nullDevice
        if command.errorHud, capture == nil {
            logger.error("custom command \"\(command.name, privacy: .public)\": stderr capture unavailable")
        }
        if let cwd, !cwd.isEmpty {
            process.currentDirectoryURL = URL(fileURLWithPath: cwd, isDirectory: true)
        }
        let name = command.name
        process.terminationHandler = { proc in
            let status = proc.terminationStatus
            // read and remove the file whatever the status, or a successful command leaks one per run.
            let detail = capture.map { CommandFailure.detail(fromTail: $0.consume()) } ?? nil
            guard status != 0 else { return }
            // the handler fires on an arbitrary queue; hop to the main actor to post.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.report(command: command, reason: "exit \(status)", detail: detail, sessionID: sessionID)
                }
            }
        }
        do {
            try process.run()
            return nil
        } catch {
            _ = capture?.consume()
            logger.error("custom command \"\(name, privacy: .public)\" failed to spawn: \(error.localizedDescription, privacy: .public)")
            // a command that never started has no exit status and no output of its own, so the launch error
            // is the whole diagnosis.
            report(command: command, reason: error.localizedDescription, detail: nil, sessionID: sessionID)
            return error.localizedDescription
        }
    }

    /// Banners keep their notification preference; the panel is per-command opt-in.
    private func report(command: CustomCommand, reason: String, detail: String?, sessionID: String) {
        NotificationManager.shared.notifyCommandFailure(name: command.name, detail: reason)
        guard command.errorHud, let failureHud, !sessionID.isEmpty else { return }
        let spec = HudSpec(message: CommandFailure.message(name: command.name, reason: reason), detail: detail,
                           position: command.errorPosition, hideAfter: Self.failureHudSeconds)
        if let refusal = failureHud.open(sessionID, spec, command.errorPane) {
            logger.notice("custom command \"\(command.name, privacy: .public)\" failed (\(reason, privacy: .public)); no failure panel: \(refusal, privacy: .public)")
        }
    }
}

extension WindowLibrary {
    /// store(owning:) matches by object identity because older snapshots can repeat a session id across windows.
    func store(owning session: Session) -> AppStore? {
        openIDs().lazy.compactMap { self.store(for: $0) }
            .first { $0.workspaces.contains { $0.sessions.contains { $0 === session } } }
    }
}
