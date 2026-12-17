import agtermCore
import Foundation
import os
import SwiftUI

private let logger = Logger(subsystem: "com.umputun.agterm", category: "agtermApp")

@main
struct agtermApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self)
    private var appDelegate

    @Environment(\.openWindow) private var openWindow

    @State var library: WindowLibrary
    @State var actions: AppActions
    @State var palette = PaletteController()
    @State private var sessionSwitcher: SessionSwitcher
    @State private var paneShortcuts: PaneShortcuts
    @State private var undoCloseShortcut: UndoCloseShortcut
    @State private var globalHotkey: GlobalHotkey
    @State var settingsModel: SettingsModel
    @State private var hookController: HookController
    @State private var controlServer: ControlServer
    @State var liveReset: LiveResetCoordinator
    var updates: UpdateController { .shared }
    @State private var customCommandRunner: CustomCommandRunner
    @State private var appearanceObserver: SystemAppearanceObserver
    @State private var accessibilityObserver: SystemAccessibilityObserver
    @State private var wakeObserver: SystemWakeObserver
    @State private var linkObserver: RemoteLinkObserver

    /// Whether this launch owes the user the first-run welcome. Decided in `init()`, because the first
    /// launch writes its own window snapshot moments after the scene appears and that write would read back
    /// as prior state.
    private let welcomeDue: Bool
    private let zmxForegroundResolver: ZmxForegroundResolver?
    private let captureOnExit: AppDelegate.ExitCapture?

    /// The launch spawn queue and the routing of its grants, handed to both pane factories. It stays UNARMED
    /// here, so every pane spawns on request exactly as it did before pacing existed; a launch restore is
    /// what arms it.
    private let spawnRegistry: SpawnRegistry
    private let launchContext: LaunchSpawnContext
    /// The one-shot marker for a confirmed Live sessions reset, in the state directory; handed to the
    /// delegate on scene appear because the quit path is the only writer.
    private let liveResetMarkerStore: LiveResetMarkerStore

    /// The plain `WindowGroup`'s scene id, used by `openWindow(id:)` to spawn additional windows.
    private static let windowGroupID = "terminal"

    /// Held for the whole process; the kernel releases it at exit, a force-quit included.
    private static var stateDirectoryLock: StateDirectoryLock?

    /// Exits before anything reads or writes `directory` unless this process owns it. A lock that cannot
    /// be taken exits too: it does not show that no other process is using the directory.
    private static func claimStateDirectory(_ directory: URL) {
        let reason: String
        switch StateDirectoryLock.acquire(directory: directory) {
        case .owned(let lock):
            stateDirectoryLock = lock
            return
        case .heldByAnother:
            reason = "another instance is already running on \(directory.path); control it with agtermctl"
        case .unavailable(let detail):
            reason = "cannot claim the state directory: \(detail)"
        }
        logger.error("\(reason, privacy: .public)")
        FileHandle.standardError.write(Data("agterm: \(reason)\n".utf8))
        exit(1)
    }

    /// Which agterm this is, read from the bundle ONCE and shared by every surface that reports a version:
    /// the `TERM_PROGRAM_VERSION` of each spawned terminal, the `tree` payload, and the `version` command.
    /// Nothing below the app target reads `Bundle.main` — a hosted test would see its own host bundle and
    /// the projections would disagree.
    static let appIdentity: AppIdentity = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        return AppIdentity(version: version,
                           recordedCommit: Bundle.main.infoDictionary?["GitCommit"] as? String)
    }()

    /// The version paired with agterm's `TERM_PROGRAM` identity in every spawned terminal.
    private static let terminalProgramVersion = appIdentity.version

    /// Hosted XCTest loads the real executable before `setUp`, so its scheme sets isolated state/socket paths
    /// plus this sentinel pre-`init()`; the scene then mounts a placeholder — no surfaces, no server.
    static var isHostedUnitTest: Bool {
        ProcessInfo.processInfo.environment["AGTERM_HOSTED_TESTS"] == "1"
    }

    init() {
        LaunchTrace.shared.mark(.initEntry)
        // before NSApplicationMain restores: windows opt out, so state left by an unclean exit restores none and no launch window opens
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
        if !HtmlOverlayWebView.canSuppressFocusRequests {
            AppStore.sidebarPanelUnavailable = HtmlOverlayWebView.focusSuppressionUnavailable
        }
        #if DEBUG
        // in the environment, ahead of every reader of the variable and of every child that inherits it
        if let adopted = DebugStateDirectory.adopted(environment: ProcessInfo.processInfo.environment,
                                                     liveDirectory: PersistenceStore.defaultDirectory) {
            setenv(DebugStateDirectory.environmentKey, adopted, 1)
        }
        #endif
        let stateDirectory = ProcessInfo.processInfo.environment["AGTERM_STATE_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? PersistenceStore.defaultDirectory
        Self.claimStateDirectory(stateDirectory)
        liveResetMarkerStore = LiveResetMarkerStore(directory: stateDirectory)
        HtmlOverlayRegistry.shared.profile = BrowserProfile(directory: stateDirectory)
        // before anything else reads or writes the state directory (the lock adds only `agterm.lock`):
        // `WindowLibrary`'s bootstrap seeds a window and saves it, which would read as an earlier launch.
        let hadPriorState = FirstRunWelcome.hasPriorState(in: stateDirectory)
        // restoredRuntime's first GhosttyApp.shared touch loads this file once, so it must be current first;
        // the seeded default theme lives only in memory, never in settings.json.
        let settingsStore = SettingsStore(directory: stateDirectory)
        let launchSettings = settingsStore.load()
        _ = SettingsModel.writeGhosttyConfig(launchSettings)
        // the pacer exists before the library so the model can discard the key of a pane it removes before
        // that pane's window ever mounts; the registry that routes grants comes after
        let pacer = SpawnPacer()
        let restored = agtermApp.restoredRuntime(stateDirectory: stateDirectory, pacer: pacer,
                                                 flaggedLayout: launchSettings.effectiveFlaggedViewLayout)
        spawnRegistry = SpawnRegistry(pacer: pacer)
        let library = restored.library
        zmxForegroundResolver = restored.foregroundResolver
        launchContext = restored.spawnContext
        _library = State(initialValue: library)
        let actions = AppActions(library: library)
        _actions = State(initialValue: actions)
        // built before the control server so it can drive `keymap.reload`, safe since both need only the library.
        let settingsModel = SettingsModel(library: library, settingsStore: settingsStore)
        _settingsModel = State(initialValue: settingsModel)
        // here, not in the scene `.task`: the menu's first evaluation reads remotes through it, and a later
        // assignment invalidates nothing, leaving File ▸ Attach Remote disabled until an unrelated rebuild.
        actions.settingsModel = settingsModel
        captureOnExit = AppDelegate.makeExitCapture(
            settingsModel: settingsModel, zmxForeground: restored.daemonForeground)
        welcomeDue = FirstRunWelcome.isDue(welcomeShown: settingsModel.settings.welcomeShown,
                                           hasPriorState: hadPriorState)
        let controlServer = ControlServer(library: library, actions: actions, settingsModel: settingsModel,
                                          identity: Self.appIdentity,
                                          zmxForegroundResolver: restored.foregroundResolver,
                                          zmxDaemonForeground: restored.daemonForeground,
                                          zmxClient: restored.zmxClient,
                                          zmxOutdatedBefore: restored.zmxOutdatedBefore)
        _controlServer = State(initialValue: controlServer)
        actions.remoteAttacher = controlServer
        actions.companionDuplicator = controlServer
        LinkOpener.shared.mode = { settingsModel.settings.effectiveLinkOpenMode }
        LinkOpener.shared.selectSession = { [weak actions] id, origin, pane in
            actions?.followSessionLink(id, from: origin, pane: pane)
        }
        LinkOpener.shared.sessionName = { [weak library] id, origin, pane in
            guard let library, let target = library.sessionLinkTarget(id, from: origin, pane: pane) else { return nil }
            return library.store(for: target.windowID)?.session(withID: target.sessionID)?.displayName
        }
        controlServer.installRemoteLinkClicks()
        controlServer.installLinkOpeners()
        PasteTransfer.shared.text = { [weak controlServer] offer, surface in
            guard let controlServer else { return .failure(PasteFailure("control server is gone")) }
            return await controlServer.pasteText(offer, for: surface)
        }
        PasteTransfer.shared.refuse = { [weak controlServer] surface, reason in
            controlServer?.reportPasteRefusal(reason, for: surface)
        }
        let liveReset = LiveResetCoordinator(settingsModel: settingsModel,
                                             selection: { [weak controlServer] in controlServer?.liveResetSelection() })
        controlServer.liveReset = liveReset
        _liveReset = State(initialValue: liveReset)
        _sessionSwitcher = State(initialValue: SessionSwitcher(library: library, canSwitch: { actions.uiActionsEnabled }))
        _paneShortcuts = State(initialValue: PaneShortcuts(library: library, actions: actions))
        _undoCloseShortcut = State(initialValue: UndoCloseShortcut(actions: actions))
        _globalHotkey = State(initialValue: GlobalHotkey(settings: settingsModel))
        // built last: needs the keymap (settings), the action hub for built-in monitor binds, and the control
        // server's bound socket path for `{AGT_SOCKET}`.
        let customCommandRunner = CustomCommandRunner(
            library: library, settings: settingsModel, actions: actions,
            usage: CustomCommandUsageStore(directory: stateDirectory),
            socketProvider: { controlServer.resolvedSocketPath },
            failureHud: FailureHud(
                open: { [weak controlServer] sessionID, spec, pane in
                    guard let controlServer else { return "control server is gone" }
                    let response = controlServer.openCommandFailureHud(sessionID, spec: spec, pane: pane)
                    return response.ok ? nil : response.error ?? "refused without a reason"
                }))
        _customCommandRunner = State(initialValue: customCommandRunner)
        LinkOpener.shared.opener = { settingsModel.keymap.opener(forFile: $0) }
        LinkOpener.shared.runOpener = { [weak customCommandRunner] rule, location, surface in
            customCommandRunner?.runOpener(rule, location: location, surface: surface)
        }
        controlServer.remoteOpeners.rules = { settingsModel.keymap.openers }
        controlServer.remoteOpeners.launch = { [weak customCommandRunner] rule, location, surface, host in
            guard let customCommandRunner else { return "no command runner" }
            return customCommandRunner.runOpener(rule, location: location, surface: surface, host: host)
        }
        let openerStaging = controlServer.remoteOpeners.staging
        Task.detached(priority: .utility) { openerStaging.sweep() }
        // hooks.conf scripts: fed by the library's post-append observer, applied from the settings model.
        let hookController = HookController(library: library, settings: settingsModel,
                                            socketProvider: { controlServer.resolvedSocketPath })
        controlServer.hookStatus = { hookController.scheduler.status }
        _hookController = State(initialValue: hookController)
        // follows macOS light/dark via KVO on NSApp.effectiveAppearance; dependency-free, started in `.task`.
        _appearanceObserver = State(initialValue: SystemAppearanceObserver())
        // follows Reduce Motion / Reduce Transparency via NSWorkspace's accessibility-display notification,
        // fanning live changes to AppKit consumers; SwiftUI ones use Environment.
        _accessibilityObserver = State(initialValue: SystemAccessibilityObserver())
        // re-attempts surface creation on display wake: libghostty refuses to create one while the display
        // sleeps, which leaves a scheduled job's session realized-never and its --command unrun (#416).
        _wakeObserver = State(initialValue: SystemWakeObserver { [weak library] in library?.sweepSnoozes() })
        _linkObserver = State(initialValue: RemoteLinkObserver { [weak controlServer] in
            controlServer?.retryRemoteLinksNow()
            settingsModel.remotes.recheck()
        })
        // the library restored the model and ran the reap inside its init, and no window has mounted yet;
        // arm records expectations only, so nothing here waits on a view.
        if !Self.isHostedUnitTest {
            ForegroundAutosave(library: library, zmxForeground: restored.daemonForeground,
                               restoreMode: { settingsModel.settings.effectiveRestoreMode }).start()
            let plan = library.launchSpawnPlan()
            spawnRegistry.pacer.arm(order: plan.order, burst: plan.burst)
            spawnRegistry.pacer.onDrain = { drained in
                logger.debug("launch spawn queue drained in \(drained / .milliseconds(1), format: .fixed(precision: 0)) ms")
            }
            logger.debug("launch spawn queue armed with \(plan.order.count) panes, \(plan.burst.count) in the burst")
        }
        LaunchTrace.shared.mark(.initExit)
    }

    var body: some Scene {
        // a plain WindowGroup auto-opens one window at launch plus one per `openWindow(id:)`; value-based
        // `WindowGroup(for:)` can't bootstrap the first (no auto-open with SwiftUI restoration off). windows
        // claim the next open id off `WindowLibrary`'s claim queue (dedup-by-id); one past the set dismisses itself.
        WindowGroup(id: Self.windowGroupID) {
            if Self.isHostedUnitTest {
                HostedTestPlaceholder()
            } else {
                ContentView(
                    library: library,
                    makeSurface: {
                        Self.makeSurface(for: $0, store: $1,
                                         env: surfaceEnv(for: $0, pane: .left), services: surfaceServices)
                    },
                    makeSplitSurface: {
                        Self.makeSplitSurface(for: $0, store: $1,
                                              env: surfaceEnv(for: $0, pane: .right), services: surfaceServices)
                    },
                    makeOverlaySurface: {
                        Self.makeOverlaySurface(for: $0, store: $1, pane: $2, env: surfaceEnv(for: $0), library: library)
                    },
                    makeScratchSurface: { session, store in
                        // suppress the scratch's creation autoFocus when a caller's program overlay or the
                        // quick terminal is up — each renders above it and owns focus. A HUD renders
                        // above it too but owns nothing, so it must not hold focus off a scratch just shown.
                        let qtVisible = QuickTerminalController.shared.holdsKey
                        return Self.makeScratchSurface(for: session, store: store,
                                                       env: surfaceEnv(for: session, pane: .scratch),
                                                       suppressAutoFocus: session.coverOverlayVisible || qtVisible,
                                                       actions: actions)
                    },
                    captureOnExit: captureOnExit,
                    actions: actions,
                    palette: palette,
                    sessionSwitcher: sessionSwitcher
                )
                    .frame(minWidth: 640, minHeight: 400)
                    .task {
                        LaunchTrace.shared.mark(.sceneTask)
                        appDelegate.library = library
                        appDelegate.captureOnExit = captureOnExit
                        // `openWindow` lives only in the scene: hand it to the action hub for cross-window
                        // reveal and `window.new`/`window.select` (raise if on-screen, else claim + spawn).
                        // MUST precede `controlServer.start()`, or an early command finds it nil: ok, no window.
                        actions.openWindow = { id in
                            if WindowRegistry.shared.raise(id) { return }
                            library.enqueueClaim(id)
                            openWindow(id: Self.windowGroupID)
                        }
                        // start the control channel (idempotent); the delegate reference stops it + unlinks the
                        // socket on terminate.
                        appDelegate.controlServer = controlServer
                        controlServer.start()
                        LaunchTrace.shared.mark(.socket, "bound=\(controlServer.boundSocketPath != nil)")
                        // bind the app-level quick terminal (idempotent); its env needs the bound socket, so
                        // this follows `start()` like the surface environment does.
                        wireQuickTerminal(library: library)
                        // Ctrl-Tab session-switcher key monitors (idempotent).
                        sessionSwitcher.start()
                        // Ctrl-1/Ctrl-2 direct pane-focus key monitor (idempotent).
                        paneShortcuts.start()
                        // undo-close shortcut (idempotent); passes through text fields so native undo wins there.
                        undoCloseShortcut.start()
                        // the OS-registered quick-terminal chord (idempotent), re-registered on keymap reload.
                        // Must follow `wireQuickTerminal`, the hotkey being able to summon the panel at once.
                        globalHotkey.start()
                        // custom-command key monitor (idempotent): rebuilds its matcher from the keymap on
                        // `.agtermKeymapChanged`, removed on terminate via the delegate reference.
                        appDelegate.customCommandRunner = customCommandRunner
                        appDelegate.settingsModel = settingsModel
                        appDelegate.liveResetMarkerStore = liveResetMarkerStore
                        appDelegate.liveReset = liveReset
                        appDelegate.updates = updates
                        // hand the delegate the action hub and drain folders `open -a agterm /path` queued
                        // before the window store resolved.
                        appDelegate.actions = actions
                        // hooks apply BEFORE the drain: a queued `open -a agterm /path` creates a session, and a
                        // session.created hook must already be scheduled to see it (idempotent).
                        hookController.start()
                        // a hook on it calls back over the socket, so an unbound launch emits nothing
                        library.emitAppLaunched(ready: controlServer.boundSocketPath != nil)
                        appDelegate.drainPendingOpenDirectories()
                        customCommandRunner.start()
                        // seed the per-window settings into every open store now the model is wired: idempotent
                        // and order-independent of resolveStore/onAppear (later windows seed in resolveStore).
                        settingsModel.applyWindowSettingsToAllWindows()
                        actions.customCommandRunner = customCommandRunner
                        // the action hub opens the .themes palette for the "Select Theme…" launcher + menu.
                        actions.palette = palette
                        // register the notification delegate + request authorization (idempotent); the hub +
                        // library let a banner click reach the firing pane and stamp its window id in.
                        NotificationManager.shared.actions = actions
                        NotificationManager.shared.library = library
                        NotificationManager.shared.start()
                        let paneServices = surfaceServices
                        PaneLead.reattach = { old, claim in Self.reattachPane(old, claim: claim, services: paneServices) }
                        PaneLead.replace = { old, launch, lead in
                            Self.replacePane(old, launch: launch, lead: lead, cover: false, spawnFirst: true,
                                             services: paneServices)
                        }
                        PaneLead.roleChanged = { [library] view in
                            let store = (view.session ?? view.scratchOwner).flatMap { library.store(forSession: $0.id) }
                            store?.leadRoleChanged(pane: UUID(uuidString: view.paneToken))
                        }
                        PaneLead.reconnect = { old, cover, reclaim in
                            Self.reattachPane(old, claim: false, cover: cover, reclaim: reclaim, services: paneServices)
                        }
                        PaneLead.heldExit = { [weak server = controlServer] view in server?.remotePaneHeld(view) }
                        PaneLead.catalogChannel = { [weak server = controlServer] session, user in
                            server?.catalogPool(forSession: session)?.lease(user)
                        }
                        PaneLead.ownerRespawn = { [weak server = controlServer] session, daemon in
                            let prior = server?.priorLeader(daemon: daemon)
                            return { server?.ownerRespawned(session: session, daemon: daemon, prior: prior) }
                        }
                        PaneLead.waitToReconnect = { [weak server = controlServer, library] view, cover, reclaim in
                            guard let session = view.session, let store = library.store(holdingSession: session.id) else { return }
                            Self.remotePaneStopped(view, store: store, sessionID: session.id, library: library, attach: server)
                            server?.waitToReconnect(view, cover: cover, reclaim: reclaim)
                        }
                        // drive the Dock badge (via UNUserNotifications) from the app-wide unseen total — the
                        // sidebar pills' Session.unseenCount summed across windows.
                        DockBadgeController.shared.library = library
                        DockBadgeController.shared.start()
                        // keymap parse errors / conflicts from SettingsModel init — too early to post then,
                        // before registration. launch window only: `hasReopened` is false until `reopenWindows()`.
                        if !library.hasReopened, !settingsModel.keymapDiagnostics.isEmpty {
                            NotificationManager.shared.notifyKeymapDiagnostics(count: settingsModel.keymapDiagnostics.count)
                        }
                        if !library.hasReopened, !settingsModel.hooksDiagnostics.isEmpty {
                            NotificationManager.shared.notifyHooksDiagnostics(count: settingsModel.hooksDiagnostics.count)
                        }
                        if !library.hasReopened, settingsModel.remotes.issueCount > 0 {
                            NotificationManager.shared.notifyRemotesDiagnostics(count: settingsModel.remotes.issueCount)
                        }
                        // same for ghostty config diagnostics, recorded at boot by GhosttyApp.loadConfig
                        // (applicationDidFinishLaunching, before registration): same `hasReopened` gate.
                        if !library.hasReopened, GhosttyApp.shared.lastConfigDiagnosticsCount > 0 {
                            NotificationManager.shared.notifyConfigDiagnostics(count: GhosttyApp.shared.lastConfigDiagnosticsCount)
                        }
                        // same for the Live sessions reset, recorded by `restoredRuntime` before any window
                        if !library.hasReopened, let outcome = GhosttyApp.shared.liveResetOutcome {
                            NotificationManager.shared.notifyLiveResetOutcome(outcome)
                        }
                        // runs once via the library latch — the .task fires per window.
                        reopenWindows()
                        appDelegate.scheduleRestoredWindowReconciliation(reason: "scene-task")
                        // start appearance following last: `[.initial]` seeds the launch side once the
                        // eager-deck surfaces exist; idempotent, so per-window `.task` re-entry is safe.
                        appearanceObserver.start()
                        // consumers read current accessibility values at first render; this handles live flips.
                        accessibilityObserver.start()
                        wakeObserver.start()
                        linkObserver.start()
                        linkObserver.watchPath()
                        // last: a modal here blocks the rest of the task, and the window behind it should be
                        // fully wired before it opens. `presentOnce` latches, so the per-window .task is safe.
                        if welcomeDue { WelcomeAlert.presentOnce(settingsModel: settingsModel) }
                    }
            }
        }
        // chromeless: traffic lights float over ContentView's custom titlebar row, so no empty strip above it.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 900, height: 600)
        .windowResizability(.contentMinSize)
        .commands { appCommands }

        Settings {
            SettingsView(model: settingsModel)
        }
    }

    @MainActor
    private struct RestoredRuntime {
        let library: WindowLibrary
        let foregroundResolver: ZmxForegroundResolver?
        let daemonForeground: ZmxDaemonForeground?
        /// Handed to `ControlServer` so the zmx commands can list and kill. It used to live only inside the
        /// finalizer/reap closures, where nothing else could reach it.
        let zmxClient: ZmxClient?
        let spawnContext: LaunchSpawnContext
        /// zmxOutdatedBefore is this launch's `ZmxBuildRecord` cutoff.
        var zmxOutdatedBefore: Date?
    }

    /// What the launch reap learned before any window mounted, read by every pane factory: the daemon names
    /// observed alive, a scheduling hint only. A class because the inventory sink fills it inside
    /// `WindowLibrary.init`, before the runtime that carries it exists.
    @MainActor
    final class LaunchSpawnContext {
        var runningNames: Set<String>?
        /// The claimed pane identities the library inventoried during bootstrap; nil when incomplete.
        var launchInventory: Set<UUID>?
        /// Panes whose reset could not be confirmed: they attach with no replay and no durable command.
        var suppressedLaunchPayloads: Set<UUID> = []
    }

    /// Builds the window library and zmx foreground resolver for the state directory. Bootstrap
    /// migrates/recovers persisted windows and inventories claimed pane identities before surfaces mount.
    private static func restoredRuntime(stateDirectory: URL, pacer: SpawnPacer,
                                        flaggedLayout: FlaggedViewLayout) -> RestoredRuntime {
        guard !isHostedUnitTest else {
            return RestoredRuntime(library: WindowLibrary(directory: stateDirectory, paneFinalizer: nil,
                                                          flaggedLayout: flaggedLayout),
                                   foregroundResolver: nil, daemonForeground: nil, zmxClient: nil,
                                   spawnContext: LaunchSpawnContext())
        }
        let ghostty = GhosttyApp.shared
        let environment = ProcessInfo.processInfo.environment
        let executable = ZmxLaunch.executablePath(bundleURL: Bundle.main.bundleURL, environment: environment,
                                                  allowDebugOverride: ZmxLaunch.allowDebugOverride)
        let client = ZmxClient(executablePath: executable,
                              socketDirectory: ZmxSupport.socketDirectory(forStateDirectory: stateDirectory.path),
                              sweeper: ProcessSweeper())
        let foregroundResolver = ZmxForegroundResolver(leaderProvider: { client.sessionLeaderPIDs() })
        let context = LaunchSpawnContext()
        let library = WindowLibrary(
            directory: stateDirectory,
            paneFinalizer: {
                _ = client.kill(paneIdentities: $0)
                foregroundResolver.noteLifecycleChange()
            },
            launchInventorySink: { context.launchInventory = $0 },
            launchPaneDrop: { identities in
                for identity in identities { pacer.discard(identity) }
            },
            daemonProbe: ghostty.launchRestoreMode == .live ? { ZmxDaemonForeground.probe(directory: client.endpoint.socketDirectory, pane: $0) } : nil,
            flaggedLayout: flaggedLayout)
        // the reap waits for the library so a confirmed Live sessions reset can narrow its marker against the
        // current claims first; both finish before any window mounts
        let outdatedBefore = ZmxBuildRecord.launchCutoff(bundledID: Self.bundledZmxBuildID(), directory: stateDirectory)
        var consumer = LiveResetConsumer.Dependencies(markerStore: LiveResetMarkerStore(directory: stateDirectory),
                                                      probe: LiveAttributionProbe())
        consumer.outdatedBefore = outdatedBefore
        let launch = LaunchOrchestration.Inputs(library: library, client: client, resolver: foregroundResolver,
                                                context: context, launchDecision: ghostty.restoreLaunchDecision)
        if let outcome = LaunchOrchestration.run(launch, consumer: consumer) {
            ghostty.recordLiveResetOutcome(outcome)
        }
        return RestoredRuntime(library: library, foregroundResolver: foregroundResolver,
                               daemonForeground: .socket(directory: client.endpoint.socketDirectory), zmxClient: client,
                               spawnContext: context, zmxOutdatedBefore: outdatedBefore)
    }

    private static func bundledZmxBuildID() -> String? {
        guard let url = Bundle.main.url(forResource: "BUILD", withExtension: nil, subdirectory: "zmx") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    /// Opens the windows open at quit beyond the one SwiftUI auto-opened at launch (which claimed the launch
    /// id). Runs once via the library latch: `consumeReopen` seeds the claim queue, returning the extra count.
    @MainActor
    private func reopenWindows() {
        let extra = library.consumeReopen()
        for _ in 0..<extra { openWindow(id: Self.windowGroupID) }
    }

    /// Which pane a focus report should record, read from the surface's LIVE role so a swapped terminal
    /// updates the slot it now occupies. nil when the report is a focus LOSS, which records nothing.
    @MainActor
    static func focusedSplitState(_ focused: Bool, surface: GhosttySurfaceView?) -> Bool? {
        guard focused else { return nil }
        return surface?.isSplitPane ?? false
    }

    /// Persist a font-size change only from the surface currently in the PRIMARY role; a split-role or
    /// unresolved surface changes size live without writing the session's persisted value.
    @MainActor
    static func persistFontSize(_ size: Double, from surface: GhosttySurfaceView?, store: AppStore, sessionID: UUID) {
        guard surface?.isSplitPane == false else { return }
        store.setFontSize(sessionID, size)
    }

    /// App-owned services every pane factory wires into the view it builds.
    struct SurfaceServices {
        let library: WindowLibrary
        let actions: AppActions
        let zmxForegroundResolver: ZmxForegroundResolver?
        let spawnRegistry: SpawnRegistry?
        let launchContext: LaunchSpawnContext
    }

    private var surfaceServices: SurfaceServices {
        SurfaceServices(library: library, actions: actions, zmxForegroundResolver: zmxForegroundResolver, spawnRegistry: spawnRegistry,
                        launchContext: launchContext)
    }

    /// Surface factory: a libghostty-backed view for the session, spawning a login shell in its initial working
    /// directory. On shell exit the view calls back to close the owning session in the store.
    /// Internal rather than private: `SurfaceFactorySeedTests` drives it to pin the launch-seed wiring.
    @MainActor
    static func makeSurface(for session: Session, store: AppStore, env: [String: String],
                            services: SurfaceServices) -> GhosttySurfaceView {
        // GhosttyApp resolved resources and latched restore mode before WindowLibrary assembled the launch
        // inventory, so every later factory reads the same process policy and GHOSTTY_RESOURCES_DIR.
        let ghostty = GhosttyApp.shared
        // `initialCommand` (`session.new --command`) replaces the login shell and closes the session on its exit
        // (like kitty); it is the durable creation identity, re-emitted by every `snapshot()`. `foregroundCommand`,
        // a distinct child captured at quit, is consumed run-once; an exec-replacing command has a nil libghostty
        // foreground pid, so it is never captured and restores via the exec `command` path, keeping close-on-exit.
        // `LaunchSeedProvider` owns the precedence between them and resolves it at spawn time, not here, so
        // the pending slots stay on the session until the pane really spawns.
        // without the claim, so a lead another Mac took and used stays theirs; a restored pane names the attach it
        // led with, which zmx patch 0008 lets it take back from a leader that only filled the vacancy
        let lead = ZmxLeadAttachment(claim: false, reclaim: ZmxLeadBook.shared.pendingReclaim(pane: session.paneIdentity))
        let zmx = ZmxLaunch.wrapsLocally(mode: ghostty.launchRestoreMode, session: session)
            ? ZmxLaunch.configuration(paneIdentity: session.paneIdentity, pane: "primary", environment: env, lead: lead)
            : nil
        let disposition = ZmxLaunch.disposition(requested: ghostty.requestedRestoreMode,
                                                active: ghostty.launchRestoreMode, configuration: zmx)
        if disposition.backedByZmx {
            services.zmxForegroundResolver?.noteLifecycleChange()
            ZmxLeadBook.shared.begin(lead, pane: session.paneIdentity)
        }
        let view = GhosttySurfaceView(workingDirectory: session.localWorkingDirectory(reported: session.initialCwd,
                                                                                   homeDirectory: NSHomeDirectory()),
                                      fontSize: session.fontSize.map(Float.init),
                                      env: Self.surfaceEnv(disposition: disposition, fallback: env),
                                      backedByZmx: disposition.backedByZmx)
        let provider = LaunchSeedProvider.pane(session: session, pane: .left, disposition: disposition,
                                               policy: Self.launchSeedPolicy(ghostty, context: services.launchContext))
        view.launchSeed = provider
        services.spawnRegistry?.enqueue(view, key: session.paneIdentity, provider: provider)
        Self.wirePane(view, session: session, store: store, services: services)
        return view
    }

    /// The callbacks every session pane carries, whichever slot it sits in and whether a factory or a
    /// fresh attach built it. Each one reads the surface's LIVE role, so nothing here is slot-specific.
    @MainActor
    private static func wirePane(_ view: GhosttySurfaceView, session: Session, store: AppStore,
                                 services: SurfaceServices) {
        view.session = session
        if let title = GhosttyApp.shared.staticTitle { view.applyTitle(title) }
        let sessionID = session.id
        view.onExit = { [weak view] in
            guard let view else { return }
            Self.handlePaneExit(view, store: store, sessionID: sessionID, library: services.library)
        }
        view.onFocusChange = { [weak view] focused in
            guard let splitFocused = Self.focusedSplitState(focused, surface: view) else { return }
            store.session(withID: sessionID)?.splitFocused = splitFocused
            // focusing a pane means you've seen the session: clear the badge and any delivered banners.
            store.markSeen(sessionID)
            NotificationManager.shared.clearDelivered(sessionID: sessionID)
        }
        // focus-free half of the clear above: zoom hosting suppresses the focus report though the refocused
        // user is looking right at this surface.
        view.onClearUnseen = {
            store.markSeen(sessionID)
            NotificationManager.shared.clearDelivered(sessionID: sessionID)
        }
        Self.wireStatusClear(view, store: store, sessionID: sessionID)
        view.onUserInput = { keystroke in
            store.noteUserActivity()
            store.forwardSeenKeystroke(keystroke, forSession: sessionID)
            // typing in the session counts as seeing it, but its banners stay: a note that arrived
            // mid-typing would vanish on the next key before it could be read.
            guard (store.session(withID: sessionID)?.unseenCount ?? 0) > 0,
                  GhosttyApp.shared.badgeReset.clearsBadge(on: keystroke) else { return }
            store.clearUnseen(sessionID)
        }
        view.onFontSizeChange = { [weak view] size in
            Self.persistFontSize(size, from: view, store: store, sessionID: sessionID)
        }
        Self.wireSearchCallbacks(view, store: store, sessionID: sessionID, actions: services.actions)
        Self.wireProgress(view, sessionID: sessionID, library: services.library)
        // a remote pane draws its own notice over the kept screen, so Ghostty's prompt text stays off it
        view.consumesHeldExit = session.remoteHost != nil
        // a fresh attach owes nothing to an earlier one's end; a reopened catalog pane keeps its identity
        if session.remoteHost != nil, let pane = view.isSplitPane ? session.splitPaneIdentity : session.paneIdentity {
            RemoteEndBook.shared.clear(pane: pane)
        }
        view.onExitHeld = { [weak view] in
            guard let view else { return }
            // the wrapper is gone, so no key can end a wait; a replaced surface's late exit is not this pane's
            if let pane = UUID(uuidString: view.paneToken),
               view.session?.surface === view || view.session?.splitSurface === view {
                RemoteReconnectBook.shared.cancel(pane: pane)
                store.clearProgress(token: view.paneToken, reason: .exited)
            }
            Self.remotePaneStopped(view, store: store, sessionID: sessionID, library: services.library,
                                   attach: services.actions.remoteAttacher as? RemoteAttachLines)
            PaneLead.heldExit?(view)
        }
    }

    /// replacePane puts a surface built from `launch` in `old`'s slot and retires `old`, running none of
    /// the pane's close paths. `spawnFirst` creates the new surface at the old size BEFORE the free: libghostty
    /// routes a queued child-exit by surface address, and a surface created after it can take the old exit.
    /// Retiring keeps the old surface allocated until its threads have exited, without the main thread waiting on them.
    @MainActor
    static func replacePane(_ old: GhosttySurfaceView, launch: PaneReattach, lead: ZmxLeadAttachment, cover: Bool,
                            spawnFirst: Bool = false, services: SurfaceServices) -> GhosttySurfaceView? {
        guard let session = old.session, let store = services.library.store(forSession: session.id),
              let identity = old.isSplitPane ? session.splitPaneIdentity : session.paneIdentity
        else { return nil }
        // a dashboard cell's transient font is not the pane's: seeding from it would persist the small size
        let fontSize = old.dashboardFontOverride == nil ? old.currentFontSize() ?? session.fontSize : session.fontSize
        let view = GhosttySurfaceView(workingDirectory: launch.workingDirectory, fontSize: fontSize.map(Float.init),
                                      command: launch.command, waitAfterCommand: launch.wait,
                                      env: launch.environment, backedByZmx: old.backedByZmx)
        view.isSplitPane = old.isSplitPane
        Self.wirePane(view, session: session, store: store, services: services)
        view.dashboardFontOverride = old.dashboardFontOverride
        ZmxLeadBook.shared.begin(lead, pane: identity, reattaching: cover)
        if session.remoteHost != nil { RemoteRespawnBook.shared.attachStarted(pane: identity, session: session.id) }
        // the old client's exit must not close the pane the new one now owns
        _ = old.claimProcessExit()
        let hadFocus = old.window?.firstResponder === old
        // synchronously: the retired surface's END_SEARCH callback is dropped
        if session.searchSurface === old {
            session.searchActive = false
            session.searchNeedle = ""
            session.searchTotal = nil
            session.searchSelected = nil
            session.searchSurface = nil
        }
        store.clearProgress(token: old.paneToken, reason: .replaced)
        if old.isSplitPane { session.splitSurface = view } else { session.surface = view }
        if spawnFirst {
            view.frame = old.frame.isEmpty ? NSRect(x: 0, y: 0, width: 800, height: 600) : old.frame
            view.createSurface()
        }
        old.retireSurface()
        if old.backedByZmx { services.zmxForegroundResolver?.noteLifecycleChange() }
        if hadFocus { view.focusAfterReparent() }
        return view
    }

    /// Shell-exit handler for BOTH pane factories, dispatched on the surface's CURRENT role, not the factory that
    /// built it (role-aware like `onFocusChange`): a promoted split survivor (main slot, `isSplitPane` cleared) must
    /// run `closePrimaryPane`, or a re-split then a main-pane exit fires the stale `closeSplitPane` — its guard now
    /// passes with both slots live — tearing down the fresh right pane, stranding the session on the dead left.
    @MainActor
    static func handlePaneExit(_ view: GhosttySurfaceView, store: AppStore, sessionID: UUID,
                               library: WindowLibrary, alreadyFinalized: UUID? = nil) {
        guard let session = store.session(withID: sessionID), session.surface === view || session.splitSurface === view else { return }
        // the catalog owns a remote window's panes: an exit here attaches again, or keeps an ended row's screen
        if session.remotePresentation?.binding.catalogOwned == true {
            let pane = view.isSplitPane ? session.splitPaneIdentity : session.paneIdentity
            if !session.ended, !(pane.map(session.catalogPaneHeld) ?? false) { PaneLead.reattach?(view, false) }
            return
        }
        if view.isSplitPane {
            store.closeSplitPane(sessionID, alreadyFinalized: alreadyFinalized)
        } else {
            // the daemon's leader is read before the respawn replaces it, so its successor can be told apart
            let publishRespawn = view.backedByZmx ? view.zmxSessionName.flatMap { PaneLead.ownerRespawn?(sessionID, $0) } : nil
            // makeSplitSurface omits onFontSizeChange, but a promoted survivor is the sole pane and must persist
            // its own cmd +/-. a respawned parent gets a fresh primary surface, which wires its own.
            let outcome = store.closePrimaryPane(sessionID, alreadyFinalized: alreadyFinalized)
            if outcome == .respawned { publishRespawn?() }
            if outcome == .promoted {
                // a split promoted with no surface gets a primary view from the factory, which wires its own
                (store.session(withID: sessionID)?.surface as? GhosttySurfaceView)?.onFontSizeChange = { store.setFontSize(sessionID, $0) }
                // the same "session survived ⇒ its split was promoted" test, for a dashboard holding this
                // session by `<id>:right`. synchronous, so it lands before the reconcile onChange prunes the
                // cell; this is the only place that can tell promotion from the split's own shell exiting.
                library.windowID(for: store)
                    .flatMap { DashboardControllerRegistry.shared.controller(for: $0) }?
                    .promoteSplitMember(session: sessionID)
            }
        }
        // focus the surviving (now maximized) pane, else the session reselected to; the collapse/switch re-hosts
        // the target, hence the retry. `topmostSurface` prefers an overlay/scratch cover over the pane it hides.
        if let survivor = store.session(withID: sessionID) ?? store.activeSession,
           HtmlOverlayRegistry.shared.focusCover(of: survivor) { return }
        let target = store.session(withID: sessionID)?.topmostSurface ?? store.activeSession?.topmostSurface
        (target as? GhosttySurfaceView)?.focusAfterReparent()
    }

    /// This launch's replay policy, latched before the deck mounted: the rerun master switch, the user's
    /// `restore-denylist.conf` and the daemons the reap saw alive. Internal so a test can pin the last.
    @MainActor
    static func launchSeedPolicy(_ ghostty: GhosttyApp, context: LaunchSpawnContext) -> LaunchSeedPolicy {
        LaunchSeedPolicy(restoreEnabled: ghostty.restoreRunningCommand, denylist: ghostty.restoreDenylist,
                         runningNames: context.runningNames,
                         suppressedDaemons: Set(context.suppressedLaunchPayloads.map(ZmxSupport.daemonName(for:))),
                         receivingShell: ghostty.commandProgram ?? ZmxLaunch.passwordDatabaseLoginShell())
    }

    /// A wrapped pane's shell environment is zmx's own; every other disposition inherits the pane env.
    /// Fixed at construction like `backedByZmx`, because the disposition is.
    private static func surfaceEnv(disposition: ZmxLaunch.Disposition,
                                   fallback: [String: String]) -> [String: String] {
        guard case .wrapped(let zmx) = disposition else { return fallback }
        return zmx.environment
    }

    /// Wires the four `onSearch*` callbacks to the owning session's search fields, resolved live via `sessionID`.
    /// START toggles: with the bar open it sends `end_search` (the ⌘F-again close), letting the resulting END
    /// clear; else it opens the bar (seeding any returned needle) and pins THIS surface as `searchSurface`, the
    /// owner the bar's needle/navigate/close drive. END is the single clear point — fields, owner, bar, and first
    /// responder back to the visible terminal. TOTAL/SELECTED carry the count/index; both factories share it, so
    /// GUI and control pin the owner alike.
    @MainActor
    static func wireSearchCallbacks(_ view: GhosttySurfaceView, store: AppStore, sessionID: UUID,
                                    actions: AppActions) {
        view.isSearchable = true
        view.onSearchStart = { [weak view] needle in
            guard let session = store.session(withID: sessionID) else { return }
            if session.searchActive {
                // ⌘F-again close: end search on the PINNED owner, not the just-fired `view`, so a second ⌘F on
                // the OTHER split pane closes the original owner instead of stranding it in libghostty search.
                (session.searchSurface as? GhosttySurfaceView)?.endSearch()
                return
            }
            session.searchActive = true
            session.searchSurface = view
            if let needle, !needle.isEmpty { session.searchNeedle = needle }
        }
        view.onSearchEnd = {
            guard let session = store.session(withID: sessionID) else { return }
            session.searchActive = false
            session.searchNeedle = ""
            session.searchTotal = nil
            session.searchSelected = nil
            session.searchSurface = nil
            // refocus ONLY while this is still the selected session and no cover is up: `session.search --close
            // --target <background>` would otherwise make a hidden, opacity-0 surface first responder and steal
            // input from the visible session (hidden views CAN), and a cover owns focus. `topmostSurface` catches
            // the in-deck overlay/scratch (overlay > scratch > active pane) but not the quick-terminal panel,
            // so bail while that is up — it refocuses on hide; the retry outlasts the SwiftUI teardown.
            guard store.selectedSessionID == sessionID else { return }
            let windowID = actions.library.windowID(forSession: sessionID)
            guard !QuickTerminalController.shared.holdsKey else { return }
            // terminal zoom owns focus above the deck and zoom-enter ends an open search; this END lands a tick
            // later, so refocusing would steal first responder back from the zoomed terminal.
            guard windowID.flatMap({ TerminalZoomRegistry.shared.controller(for: $0) })?.target == nil else { return }
            // a control picker is the topmost modal: `session.search --to close` stays valid cleanup while one
            // is pending, but its async END must not return focus behind it.
            guard PickRegistry.shared.controller(for: windowID)?.modalPending != true else { return }
            actions.resignDismissedFieldEditor(for: windowID)
            if HtmlOverlayRegistry.shared.focusCover(of: session) { return }
            if let surface = session.topmostSurface as? GhosttySurfaceView, !surface.deferFocusToAsk() { surface.focusAfterReparent() }
        }
        view.onSearchTotal = { total in store.session(withID: sessionID)?.searchTotal = total }
        view.onSearchSelected = { selected in store.session(withID: sessionID)?.searchSelected = selected }
    }

    /// Wires the pane-scoped keystroke-clear: `keyDown` fires `onUserInputClearsStatus` unconditionally, and this
    /// closure hands it to `AppStore.clearStatus(by:)`, which clears only when the keystroke's OWN pane owns the
    /// status under the Status reset setting, read live from `GhosttyApp` so a Settings change applies to the
    /// next key. A block set from a background pane survives typing elsewhere. Main/split read
    /// the LIVE `isSplitPane` at keystroke time, so a promoted survivor clears as `.left`, matching its migrated
    /// status identity and `tree` addressing; a captured `.right` would clear the wrong pane and leave both panes
    /// `.right`-wired after a re-split. The scratch passes `fixedPane: .scratch`: never promoted, no `view.session`.
    @MainActor
    static func wireStatusClear(_ view: GhosttySurfaceView, store: AppStore, sessionID: UUID,
                                fixedPane: StatusPane? = nil) {
        view.onUserInputClearsStatus = { [weak view] keystroke in
            let pane = fixedPane ?? ((view?.isSplitPane ?? false) ? .right : .left)
            let reset = GhosttyApp.shared.statusReset
            if store.forwardStatusKeystroke(keystroke, pane: pane, forSession: sessionID) { return }
            // a status mirrored from an origin pane this Mac has no counterpart for is not this pane's to clear
            guard store.session(withID: sessionID)?.remotePresentation?.allowsKeystrokeStatusClear != false else { return }
            store.clearStatus(by: keystroke, pane: pane, reset: reset, forSession: sessionID)
        }
    }

    /// Split-pane surface factory: a second independent login shell in the session's current directory, wired as
    /// `isSplitPane` so its PWD/title reports go to `session.splitCwd`/`splitTitle` and its shell exit closes
    /// just the split (hide + teardown), not the session.
    /// Internal rather than private: `SurfaceFactorySeedTests` drives it to pin the launch-seed wiring.
    @MainActor
    static func makeSplitSurface(for session: Session, store: AppStore, env: [String: String],
                                 services: SurfaceServices) -> GhosttySurfaceView {
        // cwd is the persisted `initialSplitCwd` (a restored split keeps its own directory), else the session's
        // effectiveCwd, both through `Session.localWorkingDirectory`: the directory is the LOCAL launch's,
        // whether that is a shell or the attach-time ssh client. Font size matches the primary; env inherits
        // the parent's window/workspace/session ids.
        // Creation, capture and override precedence matches the primary.
        let ghostty = GhosttyApp.shared
        let lead = ZmxLeadAttachment(claim: false, reclaim: session.splitPaneIdentity.flatMap { ZmxLeadBook.shared.pendingReclaim(pane: $0) })
        let zmx = ZmxLaunch.wrapsLocally(mode: ghostty.launchRestoreMode, session: session)
            ? ZmxLaunch.configuration(paneIdentity: session.splitPaneIdentity, pane: "split", environment: env, lead: lead)
            : nil
        let disposition = ZmxLaunch.disposition(requested: ghostty.requestedRestoreMode,
                                                active: ghostty.launchRestoreMode, configuration: zmx)
        if disposition.backedByZmx {
            services.zmxForegroundResolver?.noteLifecycleChange()
            if let identity = session.splitPaneIdentity { ZmxLeadBook.shared.begin(lead, pane: identity) }
        }
        let cwd = session.localWorkingDirectory(reported: session.initialSplitCwd ?? session.effectiveCwd,
                                                homeDirectory: NSHomeDirectory())
        let view = GhosttySurfaceView(workingDirectory: cwd,
                                      fontSize: session.fontSize.map(Float.init),
                                      env: Self.surfaceEnv(disposition: disposition, fallback: env),
                                      backedByZmx: disposition.backedByZmx)
        let provider = LaunchSeedProvider.pane(session: session, pane: .right, disposition: disposition,
                                               policy: Self.launchSeedPolicy(ghostty, context: services.launchContext))
        view.launchSeed = provider
        services.spawnRegistry?.enqueue(view, key: session.splitPaneIdentity, provider: provider)
        view.isSplitPane = true
        Self.wirePane(view, session: session, store: store, services: services)
        return view
    }

    /// Overlay-terminal surface factory: an ephemeral surface running the session's `overlayCommand` in
    /// `overlayCwd` (default the session's current dir). NOT wired to the session (no `view.session`), so its
    /// PWD reports don't clobber the session cwd; on exit `onExit` → `closeOverlay` tears it down and hides it.
    ///
    /// `pane` picks WHICH slot supplies the command/cwd/wait/color and receives the exit status: nil is the
    /// session-wide overlay, `left`/`right` the pane-scoped one covering that split pane alone. The temp
    /// exit-code file is minted per call, so two pane overlays open at once never share one.
    ///
    /// A HUD occupies the session-wide slot with the bundled helper as its command: it spawns NON-FOCUSING
    /// and captures no exit status, since it is a message the app painted rather than a program the caller
    /// ran. Its body file is the helper's only input, deleted with the surface like the exit-code file.
    @MainActor
    static func makeOverlaySurface(for session: Session, store: AppStore, pane: OverlayPane?,
                                   env: [String: String], library: WindowLibrary) -> GhosttySurfaceView {
        let sessionID = session.id
        let spec = Self.overlaySpec(for: session, pane: pane)
        // the session-wide slot's occupant decides passivity; the body file is what that occupant needs
        let isHud = pane == nil && session.hudActive
        let hudFile = isHud ? session.hudFile : nil
        let codeFile = (NSTemporaryDirectory() as NSString).appendingPathComponent("agterm-ovl-\(UUID().uuidString).code")
        // an explicit `--cwd` is the caller's local choice; only the inherited default follows the remote rule.
        let context = OverlayLaunchContext(
            command: spec.command,
            cwd: OverlayLaunchContext.cwd(explicit: spec.cwd, session: session, homeDirectory: NSHomeDirectory()),
            sessionEnvironment: env)
        let fontSize = isHud ? session.hudFontSize ?? session.fontSize : session.fontSize
        let view = GhosttySurfaceView(workingDirectory: context.cwd,
                                      fontSize: fontSize.map(Float.init), command: OverlayCapture.surfaceCommand,
                                      waitAfterCommand: spec.wait, autoFocus: !isHud,
                                      env: context.localEnvironment(codeFile: codeFile, hudFile: hudFile))
        view.overlayCodeFile = codeFile
        view.hudBodyFile = hudFile
        // the panel was sized from an estimated cell before this surface existed; once it has a grid, and
        // whenever a config reload changes its cell, the refresh measures with the cell libghostty draws
        if isHud { view.onGridChange = { [weak session] in session?.onHudGeometryChange?() } }
        // the overlay's own background color (`session.overlay.open --background-color`), applied in
        // createSurface — the overlay is sessionless, so it can't read it off the session there.
        view.overlayBackgroundColorHex = spec.backgroundColor
        // record the exit status on teardown (always via destroySurface), so it survives a `session.overlay.close`
        // that bypasses onExit; a force-close removes the session first and no-ops here, where it is unqueryable.
        //
        // the pane arm's callbacks re-resolve their pane from the slot the surface CURRENTLY occupies, never
        // the captured `pane`: `closePrimaryPane` MOVES a right-pane overlay into the left slot without
        // rebuilding the view (`TerminalSurfaceHost.makeNSView` reuses a non-nil slot), so a captured `.right` would
        // close nothing, record the status where `session.overlay.result --pane left` can't read it, and leave
        // the promoted pane under a dead overlay forever. The captured value is the pre-realization fallback,
        // for the window between the open and the slot holding this surface.
        if let pane {
            let livePane: @MainActor () -> OverlayPane = { [weak view] in
                guard let view else { return pane }
                return store.session(withID: sessionID)?.paneOverlayRole(of: view) ?? pane
            }
            view.onExitCodeCaptured = { store.recordPaneOverlayExit(sessionID, pane: livePane(), code: $0) }
            view.onExit = { store.closePaneOverlay(sessionID, pane: livePane()) }
            view.onExitHeld = { [weak view] in
                if let view { store.clearProgress(token: view.progressToken, reason: .exited) }
                store.replicaOverlayHeld(forSession: sessionID, pane: livePane())
            }
            // a PANE overlay tracks its pane's focus like the pane itself does: clicking it moves
            // `splitFocused`, so the deck's per-pane focus gate keeps it active instead of resigning first
            // responder on the next update, and `focusedOverlayPane` (⌘W rung, search, `topmostSurface`)
            // agrees with what the user sees.
            view.onFocusChange = { focused in
                guard focused else { return }
                store.session(withID: sessionID)?.splitFocused = livePane() == .right
            }
        } else {
            // a HUD records nothing: its "program" is the app's own painter, so an exit status would put a
            // number `session.overlay.result` could report for a message nobody ran.
            if !isHud {
                view.onExitCodeCaptured = { store.recordOverlayExit(sessionID, code: $0) }
            }
            view.onExit = { store.closeOverlay(sessionID) }
            view.onExitHeld = { [weak view] in
                if let view { store.clearProgress(token: view.progressToken, reason: .exited) }
                store.replicaOverlayHeld(forSession: sessionID, pane: nil)
            }
        }
        // the HUD's helper is the app's own painter and never reports
        if !isHud { Self.wireProgress(view, sessionID: sessionID, library: library) }
        // typing is user activity: resets the auto-follow idle timer so an idle fire can't change the selection
        // (vanishing the overlay) mid-typing. destroySurface nils this, breaking the store->surface->closure cycle.
        view.onUserInput = { _ in store.noteUserActivity() }
        return view
    }

    /// The four fields the overlay factory reads, from the session-wide slot (`pane == nil`) or that pane's
    /// slot. `PaneOverlay` carries them for both kinds; the session-wide slot has no such value type and its
    /// extra `overlaySizePercent` is geometry the factory never reads. The empty pane fallback is unreachable
    /// — every mount site tests the same slot in the pass that reaches this factory — but keeps it total.
    @MainActor
    private static func overlaySpec(for session: Session, pane: OverlayPane?) -> PaneOverlay {
        guard let pane else {
            return PaneOverlay(command: session.overlayCommand ?? "", cwd: session.overlayCwd,
                               backgroundColor: session.overlayBackgroundColor, wait: session.overlayWait)
        }
        return session.paneOverlay(pane) ?? PaneOverlay(command: "")
    }

    /// The environment a tree surface (main / split / overlay / scratch) exposes to its shell: the `AGTERM_*`
    /// session facts plus agterm's identity (`TERM_PROGRAM`/`TERM_PROGRAM_VERSION`). The window id comes from the
    /// open store owning the session (split/overlay/scratch inherit it), the workspace from the session's owner.
    /// `AGTERM_SOCKET` is the path `ControlServer` will bind, resolved at init so a launch-window shell
    /// materializing before `start()` still sees it, honoring a test's `AGTERM_CONTROL_SOCKET` override, and
    /// replaced by an unbindable path when this instance refused it to another live one. `pane`
    /// injects `AGTERM_PANE` (`left`=main, `right`=split, `scratch`) so the hook wrapper forwards `--pane` and a
    /// background-pane status records which surface blocked; the overlay passes nil.
    @MainActor
    private func surfaceEnv(for session: Session, pane: StatusPane? = nil) -> [String: String] {
        var windowID: WindowInfo.ID?
        var workspaceID: UUID?
        if let resolvedWindowID = library.windowID(forSession: session.id) {
            windowID = resolvedWindowID
            if let workspace = library.store(for: resolvedWindowID)?.workspace(forSession: session.id) {
                workspaceID = workspace.id
            }
        }
        let paneIdentity: UUID? = switch pane {
        case .left: session.paneIdentity
        case .right: session.splitPaneIdentity
        case .scratch: UUID()
        case nil: nil
        }
        // a session-owned pane bakes its stable identity, so the hook resolves the surface's live slot after
        // promotion; scratch is ephemeral and gets one identity for the lifetime of its surface.
        return SurfaceEnvironment.session(sessionID: session.id, windowID: windowID,
                                          workspaceID: workspaceID, socketPath: controlServer.resolvedSocketPath,
                                          programVersion: Self.terminalProgramVersion,
                                          pane: pane, paneToken: paneIdentity?.uuidString)
    }

    /// The environment the quick terminal exposes — scratch, not in the tree and owned by no window, so its
    /// `AGTERM_*` values carry only enabled and socket facts, plus app identity.
    @MainActor
    func quickTerminalEnv() -> [String: String] {
        SurfaceEnvironment.quickTerminal(socketPath: controlServer.resolvedSocketPath,
                                         programVersion: Self.terminalProgramVersion)
    }

    /// The quick terminal's start directory: the active session's, through the remote rule, else HOME.
    @MainActor
    static func quickTerminalCwd(library: WindowLibrary?) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        guard let session = library?.activeStore?.activeSession else { return home }
        return session.localWorkingDirectory(reported: session.effectiveCwd, homeDirectory: home)
    }

    /// Bind the app's one quick terminal to the library. Every provider resolves through `activeStore` at
    /// call time rather than capturing a window, the panel outliving any particular one; `canShow` is what
    /// keeps it from being summoned into an app with no window left to return to.
    @MainActor
    func wireQuickTerminal(library: WindowLibrary) {
        let controller = QuickTerminalController.shared
        controller.cwdProvider = { [weak library] in Self.quickTerminalCwd(library: library) }
        controller.envProvider = { [self] in quickTerminalEnv() }
        // typing counts as activity, so an idle auto-follow fire can't reshuffle the active window's
        // selection behind the panel while the user types (mirrors the overlay/scratch).
        controller.onUserInput = { [weak library] in library?.activeStore?.noteUserActivity() }
        controller.focusAllowed = { [weak library] in
            PickRegistry.shared.controller(for: library?.activeWindowID)?.modalPending != true
        }
        // the global hotkey reaches the controller directly, with none of the `uiActionsEnabled` gating every
        // in-app path has, so the pick term belongs here. Only that term: refusing a system-wide summon
        // because some BACKGROUND window has a dashboard open would defeat the point of the chord.
        controller.canShow = { [weak library] in
            guard let library, !library.openIDs().isEmpty else { return false }
            return PickRegistry.shared.controller(for: library.activeWindowID)?.modalPending != true
        }
        controller.terminalColorProvider = { WindowContentView.resolvedTerminalColor() }
    }
}
