// adapted from thdxg/macterm (MIT)

import agtermCore
import AppKit
import Foundation
import GhosttyKit
import os

private let logger = Logger(subsystem: "com.umputun.agterm", category: "GhosttyApp")

/// Manages the libghostty application lifecycle: init, config, tick loop.
@MainActor
final class GhosttyApp {
    static let shared = GhosttyApp()

    private(set) var app: ghostty_app_t?
    private(set) var config: ghostty_config_t?
    /// Parse diagnostics from the most recent `loadConfig`, reset each load, across ALL sources (bundled
    /// defaults, `~/.config/ghostty/config`, the agterm-scoped `ghostty.conf`, the UI settings conf) —
    /// libghostty attributes none to a file. `reloadConfig` surfaces it for the Reload Config /
    /// `config.reload` warning; the Console log names the offending line.
    private(set) var lastConfigDiagnosticsCount = 0
    /// What the launch's Live sessions reset did, recorded before any window mounts and posted from the
    /// window task once notifications are registered; nil when no marker was consumed.
    private(set) var liveResetOutcome: LiveReset.Outcome?

    func recordLiveResetOutcome(_ outcome: LiveReset.Outcome) {
        liveResetOutcome = outcome
    }
    /// Terminal background from the resolved config; tints the window so the title bar blends with the
    /// terminal instead of the default titlebar material. Nil when unread.
    private(set) var terminalBackgroundColor: NSColor?
    /// Terminal foreground from the resolved config. The chrome (sidebar rows, title-bar text + buttons) uses
    /// it so non-terminal text tracks the theme, not the system label color. Nil when unread.
    private(set) var terminalForegroundColor: NSColor?
    /// terminalPalette is the 16 ANSI colors of the resolved config as `#rrggbb`, by slot; empty when unread.
    private(set) var terminalPalette: [String] = []
    /// The config's `split-divider-color`, nil when unset.
    private(set) var configuredSplitDividerColor: NSColor?
    /// terminalCursor is the effective raw `cursor-color` (nil when unset or a cell color), `cursor-style` and
    /// `cursor-style-blink`, for a viewer that draws its own cursor.
    private(set) var terminalCursor: (color: String?, style: String?, blink: Bool?) = (nil, nil, nil)

    var presentationAppearance: PresentationAppearance {
        PresentationAppearance(foreground: terminalForegroundColor.map(Self.hex), background: terminalBackgroundColor.map(Self.hex),
                               sidebarBackground: sidebarBackgroundColor.map(Self.hex), cursor: terminalCursor.color,
                               palette: terminalPalette, cursorStyle: terminalCursor.style, cursorBlink: terminalCursor.blink)
    }

    /// The color `SplitRatioAccessor` paints the split divider with: the configured key, else the theme.
    var splitDividerColor: NSColor {
        Self.splitDividerColor(configured: configuredSplitDividerColor, background: terminalBackgroundColor,
                               foreground: terminalForegroundColor)
    }

    /// The configured color, else the background moved a tenth toward the foreground: the opaque form of
    /// the `chromeText.opacity(0.1)` the titlebar hairline and sidebar divider use. Opaque because AppKit's
    /// own divider still draws beneath the strip and a translucent one would mix with it. Mixed in sRGB, as
    /// that compositing is; `blended(withFraction:of:)` mixes in calibrated RGB and lands lighter. With no
    /// background read yet it is AppKit's own divider color.
    static func splitDividerColor(configured: NSColor?, background: NSColor?, foreground: NSColor?) -> NSColor {
        if let configured { return configured }
        guard let bg = background?.usingColorSpace(.sRGB),
              let fg = (foreground ?? .labelColor).usingColorSpace(.sRGB) else { return .separatorColor }
        func mix(_ from: CGFloat, _ toward: CGFloat) -> CGFloat { from + (toward - from) * 0.1 }
        return NSColor(srgbRed: mix(bg.redComponent, fg.redComponent), green: mix(bg.greenComponent, fg.greenComponent),
                       blue: mix(bg.blueComponent, fg.blueComponent), alpha: 1)
    }

    /// Reads `split-divider-color` from a resolved config.
    static func configuredSplitDividerColor(from config: ghostty_config_t) -> NSColor? {
        color(from: config, key: "split-divider-color")
    }

    /// sidebarBackgroundColor is the terminal background with the Sidebar Tint applied, as an opaque window shows it.
    var sidebarBackgroundColor: NSColor? {
        guard let bg = terminalBackgroundColor?.usingColorSpace(.sRGB) else { return nil }
        let amount = AppSettings.sidebarShiftAmount(strength: sidebarBackgroundShift)
        func shifted(_ component: CGFloat) -> CGFloat { AppSettings.sidebarShifted(component, by: amount) }
        return NSColor(srgbRed: shifted(bg.redComponent), green: shifted(bg.greenComponent), blue: shifted(bg.blueComponent), alpha: 1)
    }

    /// Whether the active theme reads as dark, by perceived luminance of the WASHED sidebar background (theme
    /// background plus sidebar-tint wash) — the color the disclosure triangle sits on, so a strong tint pushing
    /// a near-threshold theme past the midpoint still classifies right. Pins AppKit-drawn chrome to the theme,
    /// not the macOS appearance, so a light theme under dark mode draws dark, visible chrome. Dark when unread.
    var terminalThemeIsDark: Bool {
        guard let bg = terminalBackgroundColor?.usingColorSpace(.sRGB) else { return true }
        let shiftAmount = AppSettings.sidebarShiftAmount(strength: sidebarBackgroundShift)
        return ThemeBrightness.isDark(red: Double(bg.redComponent), green: Double(bg.greenComponent),
                                      blue: Double(bg.blueComponent), shiftAmount: shiftAmount)
    }
    /// The theme's `selection-background`; the selected sidebar row's pill uses it to match the terminal's own
    /// selection. Nil when the theme doesn't set it.
    private(set) var terminalSelectionBackgroundColor: NSColor?
    /// The selected sidebar row's text: theme `selection-foreground`, else a black/white contrast of the
    /// selection-background when only that is set. Nil if neither is set.
    private(set) var terminalSelectionForegroundColor: NSColor?
    /// Window translucency the chrome composites at the AppKit level — background opacity (0...1) + CGS blur
    /// radius, opaque by default. NOT ghostty-resolved: `WindowAppearance.sync` reads, `SettingsModel` writes.
    private(set) var windowOpacity: Double = 1
    private(set) var windowBlurRadius: Int = 0
    private(set) var ignoreReduceTransparency = false
    /// Title-bar row state: normal stacks the cwd subtitle, compact is one short row, hidden drops the row and
    /// the traffic lights for a full-bleed terminal; defaults `.compact` (a nil `settings.toolbarMode`). NOT
    /// ghostty-resolved: `SettingsModel` writes, the reader (`WindowContentView` / `WindowAppearance.sync`)
    /// mirrors it into view state, the re-render rides `.agtermAppearanceChanged` — the settings-mirrored
    /// pattern the properties below share.
    private(set) var toolbarMode: ToolbarMode = .compact
    /// Whether the sidebar draws the red unseen-notification count badge. The sidebar Coordinator reads it
    /// (gating the count to 0 when off); settings-mirrored like `toolbarMode`.
    private(set) var notificationBadgeEnabled: Bool = true
    /// Which keystroke clears a blocked or completed glyph; read at keystroke time by the surface factories'
    /// status-clear closure. Settings-mirrored like `toolbarMode`.
    private(set) var statusReset: StatusReset = .firstKey
    /// badgeReset mirrors the setting for `wirePane`'s input closure, read at keystroke time.
    private(set) var badgeReset: StatusReset = .firstKey
    /// workspaceRowClickExpands mirrors the setting for `handleSingleClick`; on by default. The disclosure
    /// triangle, which AppKit toggles natively, and the row icon ignore it.
    private(set) var workspaceRowClickExpands: Bool = true
    /// The persisted choice and effective mode frozen before the first surface. An ineligible live request
    /// falls back to fresh shells without releasing its daemon claims. Settings changes never mutate either
    /// latch, so later sessions, reap, and reopened windows use the same launch policy.
    let restoreLaunchDecision: RestoreLaunchDecision
    var requestedRestoreMode: RestoreMode { restoreLaunchDecision.requested }
    var launchRestoreMode: RestoreMode { restoreLaunchDecision.active }
    var liveRestoreUnavailableReason: String? { restoreLaunchDecision.liveUnavailableReason }
    /// The Live pane shell ghostty `command` names, latched with the restore decision it feeds. A running
    /// daemon keeps the shell it started with, so a reload switching it would mislabel those panes.
    let liveCommandShell: String?
    /// commandProgram is the program ghostty `command` starts, shell or not, nil when the setting is absent.
    let commandProgram: String?
    var restoreRunningCommand: Bool { launchRestoreMode == .rerun }
    static func capturesForegroundOnExit(mode: RestoreMode) -> Bool { mode == .rerun || mode == .live }
    /// Whether the window title bar shows the attention bell icon; off by default. The title bar reads it via
    /// `WindowContentView`'s mirrored chrome state; settings-mirrored like `toolbarMode`.
    private(set) var attentionButtonEnabled: Bool = false
    /// Which title-bar / sidebar chrome elements are hidden, empty by default. `WindowContentView` gates each
    /// element from its mirror; settings-mirrored like `toolbarMode`.
    private(set) var hiddenInterfaceElements: Set<InterfaceElement> = []
    /// Whether only the frontmost window shows its sidebar, collapsing every other open window's; off by
    /// default. `WindowAccessor.reportFrontmost` reads it per frontmost change to gate the `WindowLibrary`.
    private(set) var autoHideSidebarInactiveWindows: Bool = false
    /// How every window's flagged sidebar view arranges its sessions; the sidebar Coordinator reads it per
    /// rebuild and on `.agtermAppearanceChanged`.
    private(set) var flaggedViewLayout: FlaggedViewLayout = .flat
    /// sessionInfoDisplay is where every sidebar draws info lines; read per row and reconciled on
    /// `.agtermAppearanceChanged`.
    private(set) var sessionInfoDisplay: SessionInfoDisplay = .always
    /// Program basenames NOT to re-run on restore: the parsed user-editable `restore-denylist.conf` (seeded
    /// with the terminal multiplexers), read at launch only; consulted via `CommandRestore.shouldRestore`.
    private(set) var restoreDenylist: Set<String> = []
    /// Inactive-pane and panel-backdrop text mute strength on the 0...10 scale.
    /// `WindowContentView.muteWashOpacity` reads it (via `AppSettings.muteOpacity`); settings-mirrored
    /// like `toolbarMode`.
    private(set) var inactivePaneMuteStrength: Int = AppSettings.defaultInactivePaneMuteStrength
    /// How much darker/lighter the sidebar background is than the terminal (0...10, 5 = neutral). `ContentView`
    /// renders the wash via `AppSettings.sidebarShiftAmount`; settings-mirrored like `toolbarMode`.
    private(set) var sidebarBackgroundShift: Int = AppSettings.defaultSidebarBackgroundShift
    /// The sidebar row-text point size. The sidebar Coordinator reads it for each row's font and the derived
    /// row height (via `AppSettings.sidebarRowHeight`); settings-mirrored like `toolbarMode`.
    private(set) var sidebarFontSize: CGFloat = CGFloat(AppSettings.defaultSidebarFontSize)
    /// The sidebar row spacing; the Coordinator reads it with `sidebarFontSize`. Settings-mirrored.
    private(set) var sidebarDensity: SidebarDensity = .standard
    private(set) var sidebarWorkspaceWeight: SidebarWorkspaceWeight = .medium
    /// The sizes the palette/picker and session switcher derive from the separate `interfaceFontSize`,
    /// resolved once per settings change rather than per row.
    private(set) var interfaceMetrics = InterfaceMetrics(fontSize: AppSettings.defaultInterfaceFontSize)
    /// The share of the focused screen the quick-terminal panel takes, as a percentage; nil = the built-in
    /// size. `QuickTerminalController` reads it when it frames the panel; settings-mirrored like `toolbarMode`.
    private(set) var quickTerminalSizePercent: Int?
    /// The base terminal font size in points (the Settings default; nil → the ghostty built-in). The renderer
    /// never reads it — it is the size a session with a nil `session.fontSize` reverts to, which the dashboard
    /// font-override clear needs to recognize its own async CELL_SIZE report (`pendingFontRestore`).
    private(set) var baseFontSize: Double = DashboardLayout.ghosttyDefaultFontSize
    /// copiesSelection is whether `copy-on-select` puts a mouse selection on the system clipboard, which a native
    /// text page follows like the terminal; `true` is the private selection pasteboard and leaves it alone.
    private(set) var copiesSelection = false
    /// The Settings terminal font family; nil leaves it to the Ghostty config, which cannot be read back.
    private(set) var baseFontFamily: String?
    /// The agent-status glyph colors — active defaults to a muted lavender-grey (`#DBD9E6`), blocked/completed
    /// to system orange/green. `StatusIconView` reads them when building the glyph, `SettingsModel` writes
    /// them (from the user's hex or the default); settings-mirrored like `toolbarMode`.
    static let defaultActiveStatusColor: NSColor = NSColor(agtermHex: "#DBD9E6") ?? .systemBlue
    private(set) var activeStatusColor: NSColor = GhosttyApp.defaultActiveStatusColor
    private(set) var blockedStatusColor: NSColor = .systemOrange
    private(set) var completedStatusColor: NSColor = .systemGreen
    /// The agent-status glyph silhouettes, nil meaning the built-in plain circle. The two render sites read
    /// them through `statusSymbolName(for:override:)`, `SettingsModel` writes them (tolerantly decoded from
    /// `AppSettings`); settings-mirrored like `toolbarMode`.
    private(set) var activeStatusShape: StatusShape?
    private(set) var blockedStatusShape: StatusShape?
    private(set) var completedStatusShape: StatusShape?
    let callbacks = GhosttyCallbacks()
    private var resourcesDir: String?

    private init() {
        let resolvedResources = Self.resolveResources()
        let (initialSettings, restoreModeKnown) = Self.settingsStore().loadChecked()
        let configInputs = Self.resolveConfigInputs(settings: initialSettings)
        let command = Self.resolveCommand(configInputs)
        let commandShell = command.flatMap(ZmxSupport.commandShell(fromCommand:))
        let restoreDecision = initialSettings.effectiveRestoreMode.launchDecision(
            liveUnavailableReason: ZmxLaunch.liveUnavailableReason(commandShell: commandShell),
            modeKnown: restoreModeKnown)
        restoreLaunchDecision = restoreDecision
        liveCommandShell = commandShell
        commandProgram = command.flatMap(ZmxSupport.commandProgram(fromCommand:))
        resourcesDir = resolvedResources
        let booted = ghostty_init(UInt(CommandLine.argc), CommandLine.unsafeArgv) == GHOSTTY_SUCCESS
        // libghostty adopts the user's numeric locale; CoreSVG mis-sizes symbols with decimal commas.
        // reset before the first symbol lookup, which caches its geometry. ensureLocale runs inside
        // ghostty_init ahead of its own fallible steps, so a failed init can leave the locale adopted.
        setlocale(LC_NUMERIC, "C")
        guard booted else {
            logger.error("ghostty_init failed")
            return
        }
        guard let cfg = loadConfig(configInputs) else {
            logger.error("ghostty_config_new failed")
            return
        }

        var rt = ghostty_runtime_config_s()
        rt.userdata = Unmanaged.passUnretained(self).toOpaque()
        rt.supports_selection_clipboard = true
        rt.wakeup_cb = { _ in GhosttyApp.shared.callbacks.wakeup() }
        rt.action_cb = { _, target, action in GhosttyApp.shared.callbacks.action(target: target, action: action) }
        rt.read_clipboard_cb = { ud, loc, state, mimes, mimesLen, list in
            GhosttyApp.shared.callbacks.readClipboard(.init(
                userdata: ud, location: loc, state: state,
                mimes: mimes, mimesLen: UInt(mimesLen), list: list))
        }
        rt.confirm_read_clipboard_cb = { ud, confirm, state, request in
            GhosttyApp.shared.callbacks.confirmReadClipboard(ud: ud, confirm: confirm, state: state, request: request)
        }
        rt.write_clipboard_cb = { ud, location, content, len, confirm in
            GhosttyApp.shared.callbacks.writeClipboard(
                ud: ud, location: location, content: content, len: UInt(len), confirm: confirm)
        }
        rt.close_surface_cb = { ud, _ in GhosttyApp.shared.callbacks.closeSurface(ud: ud) }

        guard let createdApp = ghostty_app_new(&rt, cfg) else {
            logger.error("ghostty_app_new failed")
            ghostty_config_free(cfg)
            return
        }
        app = createdApp
        config = cfg
        // libghostty reads the keyboard layout once and keeps it; the default for Option as Alt depends on it
        NotificationCenter.default.addObserver(forName: NSTextInputContext.keyboardSelectionDidChangeNotification,
                                               object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { ghostty_app_keyboard_changed(GhosttyApp.shared.app) }
        }
        progressStyle = Self.readProgressStyle(cfg)
        // boot: no surface yet, so the NSApp read is the only side source and nothing rendered can disagree.
        resolveThemeColors(from: cfg, inputs: configInputs, isDark: Self.currentIsDark())
        // no poll timer (like Ghostty.app/conterm): ticks come from libghostty wakeups, coalesced in
        // GhosttyCallbacks.wakeup, and the renderer thread paints on its own — idle costs nothing.
    }

    func tick() {
        guard let app else { return }
        ghostty_app_tick(app)
    }

    /// Re-side the APP config to the launch appearance, BEFORE the first surface is created.
    ///
    /// `Surface.init` rebuilds a surface's config whenever the app's conditional state differs from the
    /// config's, and that rebuild replays the config FILES only: it carries `working-directory` over and
    /// drops the per-surface `env_vars`, `initial_input` and `command` the host set on the struct. A
    /// host-built config always resolves LIGHT, so on a dark launch with a dual `theme = light:,dark:`
    /// every surface created before the first re-feed spawns with no `AGTERM_*`, no restore replay and no
    /// `session.new --command` (#260). Only the `update_config` round trip re-sides the stored app config
    /// — after it the states match and surfaces keep what they were built with. The KVO appearance reload
    /// does the same thing but is debounced, so it lands well after the launch restore.
    ///
    /// Must run where `NSApp` exists (`GhosttyApp` is built before that, so its own read is always light)
    /// and before any scene mounts, which is why `applicationDidFinishLaunching` calls it.
    func syncLaunchColorScheme() {
        guard let app, Self.currentIsDark(), let config else { return }
        ghostty_app_set_color_scheme(app, GHOSTTY_COLOR_SCHEME_DARK)
        ghostty_app_update_config(app, config)
        // the reply carries the config libghostty APPLIED; take and free it so the box holds no stale clone.
        if let derived = callbacks.takeDerivedAppConfig() { ghostty_config_free(derived) }
    }

    /// setColorScheme records the system appearance in libghostty, which answers `CSI ?996n` and
    /// mode 2031 from it.
    func setColorScheme(isDark: Bool) {
        guard let app else { return }
        ghostty_app_set_color_scheme(app, isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
    }

    /// Set the window translucency the chrome applies. `SettingsModel` calls this and every setter below at
    /// launch and on each change; the window re-syncs on `.agtermAppearanceChanged`.
    func setWindowTranslucency(opacity: Double, blurRadius: Int, ignoreReduceTransparency: Bool) {
        windowOpacity = opacity
        windowBlurRadius = blurRadius
        self.ignoreReduceTransparency = ignoreReduceTransparency
    }

    var windowReducesTransparency: Bool {
        AppSettings.windowReducesTransparency(
            system: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            ignoring: ignoreReduceTransparency)
    }

    func setToolbarMode(_ mode: ToolbarMode) {
        toolbarMode = mode
    }

    func setNotificationBadgeEnabled(_ enabled: Bool) {
        notificationBadgeEnabled = enabled
    }

    func setWorkspaceRowClickExpands(_ enabled: Bool) {
        workspaceRowClickExpands = enabled
    }

    func setAttentionButtonEnabled(_ enabled: Bool) {
        attentionButtonEnabled = enabled
    }

    func setStatusReset(_ mode: StatusReset) {
        statusReset = mode
    }

    func setBadgeReset(_ mode: StatusReset) {
        badgeReset = mode
    }

    func setHiddenInterfaceElements(_ elements: Set<InterfaceElement>) {
        hiddenInterfaceElements = elements
    }

    func setAutoHideSidebarInactiveWindows(_ enabled: Bool) {
        autoHideSidebarInactiveWindows = enabled
    }

    func setFlaggedViewLayout(_ layout: FlaggedViewLayout) {
        flaggedViewLayout = layout
    }

    func setSessionInfoDisplay(_ display: SessionInfoDisplay) {
        sessionInfoDisplay = display
    }

    func setRestoreDenylist(_ denylist: Set<String>) {
        restoreDenylist = denylist
    }

    func setInactivePaneMuteStrength(_ strength: Int) {
        inactivePaneMuteStrength = strength
    }

    func setSidebarBackgroundShift(_ strength: Int) {
        sidebarBackgroundShift = strength
    }

    func setBaseFontSize(_ size: Double?) {
        baseFontSize = size ?? DashboardLayout.ghosttyDefaultFontSize
    }

    func setBaseFontFamily(_ family: String?) {
        baseFontFamily = family
    }

    func setSidebarFontSize(_ size: Double) {
        // clamp so both readers (row font AND row height) see an in-range value: the Settings stepper bounds
        // 9...20, but a hand-edited settings.json must not draw a giant font in the clamped row
        // (sidebarRowHeight clamps its own copy).
        sidebarFontSize = CGFloat(AppSettings.clampSidebarFontSize(size))
    }

    func setSidebarDensity(_ density: SidebarDensity) {
        sidebarDensity = density
    }

    func setSidebarWorkspaceWeight(_ weight: SidebarWorkspaceWeight) {
        sidebarWorkspaceWeight = weight
    }

    /// `InterfaceMetrics` clamps its own input, so a hand-edited out-of-range value lands in range here too.
    func setInterfaceFontSize(_ size: Double) {
        interfaceMetrics = InterfaceMetrics(fontSize: size)
    }

    /// `QuickTerminalMetrics.panelSize` clamps what it is given, so the raw setting is stored as-is.
    func setQuickTerminalSizePercent(_ percent: Int?) {
        quickTerminalSizePercent = percent
    }

    /// Set the agent-status glyph colors from the user's hex settings; nil or malformed → the system default.
    func setAgentStatusColors(activeHex: String?, blockedHex: String?, completedHex: String?) {
        activeStatusColor = NSColor(agtermHex: activeHex) ?? GhosttyApp.defaultActiveStatusColor
        blockedStatusColor = NSColor(agtermHex: blockedHex) ?? .systemOrange
        completedStatusColor = NSColor(agtermHex: completedHex) ?? .systemGreen
    }

    func setAgentStatusShapes(active: StatusShape?, blocked: StatusShape?, completed: StatusShape?) {
        activeStatusShape = active
        blockedStatusShape = blocked
        completedStatusShape = completed
    }

    /// The SF Symbol for a status glyph, honoring a per-call shape OVERRIDE from `session.status --shape` (on
    /// the `AgentIndicator`). Precedence — override, else this status's Settings shape, else the
    /// plain circle — lives in host-free `AgentStatus.symbolName(override:configured:)`; this supplies only the
    /// mirrored Settings value. Shared by the sidebar `StatusIconView` and SwiftUI `StatusGlyph` against drift.
    func statusSymbolName(for status: AgentStatus, override shape: StatusShape?) -> String {
        status.symbolName(override: shape, configured: configuredStatusShape(for: status))
    }

    /// The symbol weight for a status glyph, resolved with the same precedence as `statusSymbolName`.
    func statusSymbolWeight(for status: AgentStatus, override shape: StatusShape?) -> NSFont.Weight {
        Self.symbolWeight(status.shape(override: shape, configured: configuredStatusShape(for: status)))
    }

    /// The weight one shape draws at: heavy for a stroke glyph, so its ink matches the filled silhouettes.
    static func symbolWeight(_ shape: StatusShape) -> NSFont.Weight {
        shape.isStroke ? .heavy : .regular
    }

    private func configuredStatusShape(for status: AgentStatus) -> StatusShape? {
        switch status {
        case .active: activeStatusShape
        case .blocked: blockedStatusShape
        case .completed: completedStatusShape
        case .idle: nil
        }
    }

    /// The configured tint for a status glyph. `idle` never renders a glyph (filtered out before any glyph is
    /// built), so its `.clear` is a benign unused default.
    func statusColor(for status: AgentStatus) -> NSColor {
        switch status {
        case .active: return activeStatusColor
        case .blocked: return blockedStatusColor
        case .completed: return completedStatusColor
        case .idle: return .clear
        }
    }

    /// The tint for a status glyph, honoring a per-call `#rrggbb` OVERRIDE from `session.status --color` (set
    /// on the `AgentIndicator`); a valid override wins, nil or malformed falls back to the
    /// Settings-configured `statusColor(for:)`.
    func statusColor(for status: AgentStatus, override hex: String?) -> NSColor {
        NSColor(agtermHex: hex) ?? statusColor(for: status)
    }

    // MARK: - Config

    /// Path to agterm's generated ghostty config (font/size/theme from the Settings window), in the same state
    /// directory as the workspace snapshot (honors `AGTERM_STATE_DIR` for tests).
    static var settingsConfigURL: URL {
        let dir = ProcessInfo.processInfo.environment["AGTERM_STATE_DIR"]
            .map { URL(fileURLWithPath: $0, isDirectory: true) } ?? PersistenceStore.defaultDirectory
        return dir.appendingPathComponent("ghostty-settings.conf")
    }

    /// ConfigInputs is the agterm-scoped `ghostty.conf` URL and whether to inherit the global ghostty
    /// config, resolved from one `settings.json` read per config build. It reads `settingsStore()` itself
    /// because `loadConfig` runs before any `SettingsModel` exists; `ConfigPaths` owns the precedence.
    struct ConfigInputs {
        let scopedURL: URL
        let inheritGlobalConfig: Bool
    }

    static func resolveConfigInputs() -> ConfigInputs {
        resolveConfigInputs(settings: settingsStore().load())
    }

    private static func resolveConfigInputs(settings: AppSettings) -> ConfigInputs {
        let configDir = ConfigPaths.configDirectory(
            setting: settings.configDirectory,
            stateDir: DebugStateDirectory.configStateDirectory(environment: ProcessInfo.processInfo.environment,
                                                               liveDirectory: PersistenceStore.defaultDirectory),
            home: FileManager.default.homeDirectoryForCurrentUser)
        return ConfigInputs(scopedURL: ConfigPaths.ghosttyConfigPath(configDirectory: configDir),
                            inheritGlobalConfig: settings.inheritGlobalGhosttyConfig ?? false)
    }

    /// The persisted settings store, rooted the SAME way `agtermApp.init` builds it: `AGTERM_STATE_DIR` when
    /// set (test isolation), else Application Support — the SAME `settings.json` the active `SettingsModel`
    /// reads. A bare `SettingsStore()` would read the app-support file even under `AGTERM_STATE_DIR` isolation,
    /// ignoring (or leaking in) an explicit `configDirectory` and pointing the two at different `ghostty.conf`.
    private static func settingsStore() -> SettingsStore {
        ProcessInfo.processInfo.environment["AGTERM_STATE_DIR"]
            .map { SettingsStore(directory: URL(fileURLWithPath: $0, isDirectory: true)) } ?? SettingsStore()
    }

    /// Rebuilds the config (re-reading the agterm settings file) and broadcasts it to the app and the given
    /// live surfaces. Keeps the new config as `self.config`; the previous one is never freed — `update_config`
    /// has no documented ownership contract and settings changes are rare, so leaking beats risking a
    /// use-after-free. Returns the rebuilt config's diagnostic count (0 = clean) so Reload Config can warn.
    @discardableResult
    func reloadConfig(surfaces: [GhosttySurfaceView], isDark: Bool) -> Int {
        // no app (pre-`ghostty_app_new`) or a failed config allocation: nothing was re-read, so report the last
        // known count. Both unreachable in practice — boot precedes any reload, allocation fails only on OOM.
        guard let app else { return lastConfigDiagnosticsCount }
        let inputs = Self.resolveConfigInputs()
        guard let newConfig = loadConfig(inputs) else { return lastConfigDiagnosticsCount }
        // re-assert the app + each surface's light/dark scheme from the authoritative `isDark` (KVO-delivered,
        // else `currentIsDark()`) BEFORE feeding the config: libghostty re-resolves a dual `theme =
        // light:,dark:` against the recorded conditional state, so a stale side derives the wrong theme.
        // Setting the APP scheme too keeps a ZERO-surface reload chrome-correct — the CONFIG_CHANGE clone below
        // resolves to `isDark`, re-siding the sidebar/titlebar on a dark launch before any surface exists.
        // Each set no-ops when unchanged; the config re-feed is what re-renders.
        ghostty_app_set_color_scheme(app, isDark ? GHOSTTY_COLOR_SCHEME_DARK : GHOSTTY_COLOR_SCHEME_LIGHT)
        for surface in surfaces { surface.syncColorScheme(isDark: isDark) }
        ghostty_app_update_config(app, newConfig)
        // ghostty answers update_config with a synchronous app-target CONFIG_CHANGE carrying the config it
        // APPLIED (the dual theme resolved to the current appearance side). Read the chrome colors from THAT
        // clone: newConfig is always finalized with the default LIGHT conditional state, so reading it in dark
        // mode tints the sidebar/titlebar light while the terminal renders dark. Nil without a conditional.
        let derivedConfig = callbacks.takeDerivedAppConfig()
        for surface in surfaces { surface.applyConfig(newConfig) }
        config = newConfig
        progressStyle = Self.readProgressStyle(newConfig)
        // refresh the chrome colors BEFORE the watermark re-assert below: a default-tinted `.text` watermark
        // re-renders its PNG from `terminalForegroundColor`, so a stale foreground lags one reload behind a
        // theme change. The selection colors re-side from the passed-in `isDark`, never re-read from a view.
        resolveThemeColors(from: derivedConfig ?? newConfig, inputs: inputs, isDark: isDark)
        if let derivedConfig { ghostty_config_free(derivedConfig) }
        // restore per-surface overrides after the shared config broadcast
        for surface in surfaces {
            surface.reapplySessionConfigIfNeeded()
            if let staticTitle, surface.session != nil { surface.applyTitle(staticTitle) }
        }
        return lastConfigDiagnosticsCount
    }

    /// Inputs of the most recent config load, cached so `refreshSelectionColors` can re-resolve the selection
    /// colors after a live color change without a full config reload.
    private var lastConfigInputs: ConfigInputs?

    /// Re-read the chrome colors from a resolved config; called at init and on every settings reload.
    /// `background`/`foreground` come from the config, the selection colors via `resolveSelectionColors`.
    private func resolveThemeColors(from config: ghostty_config_t, inputs: ConfigInputs, isDark: Bool) {
        lastConfigInputs = inputs
        terminalBackgroundColor = Self.color(from: config, key: "background")
        terminalForegroundColor = Self.color(from: config, key: "foreground")
        terminalPalette = Self.palette(from: config)
        configuredSplitDividerColor = Self.configuredSplitDividerColor(from: config)
        terminalCursor = (Self.resolveCursorColor(inputs, isDark: isDark), Self.string(from: config, key: "cursor-style"),
                          Self.bool(from: config, key: "cursor-style-blink"))
        copiesSelection = ["clipboard", "both"].contains(Self.string(from: config, key: "copy-on-select"))
        refreshSelectionColors(isDark: isDark)
    }

    /// Re-resolve the selection chrome colors for the given appearance side, so the selected-row pill follows a
    /// light/dark theme flip. `isDark` is explicit at every call site (the reload threads the KVO-delivered
    /// side) — no defaulted appearance read a future caller could pick up. No-op until a config has loaded.
    func refreshSelectionColors(isDark: Bool) {
        guard let inputs = lastConfigInputs else { return }
        let (selectionBackground, selectionForeground) = Self.resolveSelectionColors(
            ghosttyConfigPath: inputs.scopedURL.path, inheritGlobalConfig: inputs.inheritGlobalConfig,
            isDark: isDark)
        terminalSelectionBackgroundColor = selectionBackground
        terminalSelectionForegroundColor = selectionForeground
            ?? selectionBackground.map(Self.contrastingText(for:))
    }

    /// Whether the app is currently in the dark appearance. `NSApp` is an implicitly-unwrapped global still nil
    /// during the very early `GhosttyApp.shared` init (it boots from `restoredRuntime`, before AppKit wires
    /// `NSApp`), so chain through it safely; that early window resolves no theme (ghostty picks the side from
    /// the color scheme set at surface creation), so the light default there is harmless.
    static func currentIsDark() -> Bool {
        guard let appearance = NSApp?.effectiveAppearance else { return false }
        return appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    /// resolveSelectionColors re-reads `loadConfig`'s sources and the active theme file, because
    /// `ghostty_config_get` cannot return the optional `selection-*` keys. `config-file` includes are not
    /// followed, so a `selection-*` behind one is missed.
    private static func resolveSelectionColors(ghosttyConfigPath: String, inheritGlobalConfig: Bool,
                                               isDark: Bool) -> (NSColor?, NSColor?) {
        let config = configSources(ghosttyConfigPath: ghosttyConfigPath, inheritGlobalConfig: inheritGlobalConfig)
            .flatMap(keyValues(ofFileAt:))
        let theme = themePairs(of: config, isDark: isDark)
        func color(_ key: String) -> NSColor? {
            GhosttyConfigText.lastSetting(of: key, in: config, parse: parseHexColor)
                .over(GhosttyConfigText.lastSetting(of: key, in: theme, parse: parseHexColor))
        }
        return (color("selection-background"), color("selection-foreground"))
    }

    /// themePairs reads the theme file `config` names, found as libghostty finds it. The settings conf carries the
    /// raw dual `theme = light:,dark:` (ghostty picks the terminal side itself), so this picks the appearance side.
    private static func themePairs(of config: [(key: String, value: String)], isDark: Bool) -> [(key: String, value: String)] {
        let themeName = GhosttyConfigText.lastSetting(of: "theme", in: config) { $0 }.over(.unset) ?? ""
        let side = ThemeName.resolved(from: themeName, isDark: isDark)
        let candidates = ThemeName.candidatePaths(
            for: ThemeName.expandingHome(side, home: NSHomeDirectory()),
            userThemesDirectory: ThemeName.userThemesDirectory(
                environment: ProcessInfo.processInfo.environment, home: NSHomeDirectory()),
            bundledThemesDirectory: Bundle.main.url(forResource: "ghostty", withExtension: nil)?
                .appendingPathComponent("themes", isDirectory: true).path)
        return candidates.first { FileManager.default.fileExists(atPath: $0) }.map(keyValues(ofFileAt:)) ?? []
    }

    /// resolveCursorColor reads `cursor-color` by hand, because `ghostty_config_get` cannot return a color that may
    /// be `cell-foreground` or `cell-background`; those, like an unset key, resolve to nil. Any other value is passed
    /// raw for the viewer's own ghostty color parser, which takes the X11 names and `rgb:` forms this side cannot.
    private static func resolveCursorColor(_ inputs: ConfigInputs, isDark: Bool) -> String? {
        let sources = configSources(ghosttyConfigPath: inputs.scopedURL.path,
                                    inheritGlobalConfig: inputs.inheritGlobalConfig)
        let pairs = GhosttyConfigText.keyValues(loading: sources, home: NSHomeDirectory()) {
            try? String(contentsOfFile: $0, encoding: .utf8)
        }
        func parse(_ value: String) -> String?? {
            value == "cell-foreground" || value == "cell-background" ? .some(nil) : .some(value)
        }
        let theme = GhosttyConfigText.lastSetting(of: "cursor-color", in: themePairs(of: pairs, isDark: isDark), parse: parse)
        return GhosttyConfigText.lastSetting(of: "cursor-color", in: pairs, parse: parse).over(theme) ?? nil
    }

    private static func hex(_ color: NSColor) -> String {
        let srgb = color.usingColorSpace(.sRGB) ?? color
        return String(format: "#%02x%02x%02x", Int((srgb.redComponent * 255).rounded()),
                      Int((srgb.greenComponent * 255).rounded()), Int((srgb.blueComponent * 255).rounded()))
    }

    /// configSources lists the files `loadConfig` reads before its `config-file` includes, in its order.
    private static func configSources(ghosttyConfigPath: String, inheritGlobalConfig: Bool) -> [String] {
        var sources: [String] = []
        if let defaults = Bundle.main.url(forResource: "ghostty-defaults", withExtension: "conf") {
            sources.append(defaults.path)
        }
        if inheritGlobalConfig {
            sources.append((NSHomeDirectory() as NSString).appendingPathComponent(".config/ghostty/config"))
        }
        sources.append(ghosttyConfigPath)
        sources.append(settingsConfigURL.path)
        return sources
    }

    /// resolveCommand reads ghostty `command` from every config source and include and returns the final raw
    /// value, so callers classify it: an earlier supported one must not outlive a later unsupported one.
    private static func resolveCommand(_ inputs: ConfigInputs) -> String? {
        let sources = configSources(ghosttyConfigPath: inputs.scopedURL.path,
                                    inheritGlobalConfig: inputs.inheritGlobalConfig)
        let pairs = GhosttyConfigText.keyValues(loading: sources, home: NSHomeDirectory()) {
            try? String(contentsOfFile: $0, encoding: .utf8)
        }
        guard case .value(let command) = GhosttyConfigText.lastSetting(of: "command", in: pairs, parse: { $0 }) else {
            return nil
        }
        return command
    }

    /// keyValues reads a config file's pairs; a missing or unreadable file yields none.
    private static func keyValues(ofFileAt path: String) -> [(key: String, value: String)] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return GhosttyConfigText.keyValues(in: text)
    }

    /// Parse a `#rrggbb` or `#rgb` hex color (with or without the leading `#`) to an opaque sRGB `NSColor`,
    /// or nil if it isn't a valid hex triplet.
    private static func parseHexColor(_ value: String) -> NSColor? {
        var hex = value.hasPrefix("#") ? String(value.dropFirst()) : value
        if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
        guard hex.count == 6, let int = UInt32(hex, radix: 16) else { return nil }
        return NSColor(srgbRed: CGFloat((int >> 16) & 0xFF) / 255.0,
                       green: CGFloat((int >> 8) & 0xFF) / 255.0,
                       blue: CGFloat(int & 0xFF) / 255.0,
                       alpha: 1)
    }

    /// Black or white, whichever contrasts better with `color` by WCAG relative luminance — used by the
    /// selected-row text when the theme sets a selection-background but no selection-foreground, and by the
    /// dashboard status pill over an arbitrary fill. Gamma-linearized luminance, not a raw luma average: a
    /// plain cutoff reads a saturated mid-tone like `systemGreen` as "dark" and picks unreadable white-on-green.
    static func contrastingText(for color: NSColor) -> NSColor {
        let c = color.usingColorSpace(.sRGB) ?? color
        func linear(_ v: CGFloat) -> Double {
            let d = Double(v)
            return d <= 0.03928 ? d / 12.92 : pow((d + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(c.redComponent) + 0.7152 * linear(c.greenComponent)
            + 0.0722 * linear(c.blueComponent)
        // 0.179 is the crossover where contrast against black equals contrast against white.
        return luminance > 0.179 ? .black : .white
    }

    /// A per-surface config: the SAME base files as `loadConfig` plus an overlay (a session's
    /// `background-image*` + font-size lines, from `WatermarkConfig.overlayText`) written to a temp file,
    /// loaded LAST so it wins over the settings conf, then deleted (`load_file` reads synchronously). The
    /// caller (`GhosttySurfaceView`) owns and frees the returned config. An empty overlay yields the plain base
    /// config (used to CLEAR a watermark). `lastConfigDiagnosticsCount` is preserved so a per-surface build
    /// can't clobber what `config.reload` reports. Nil on allocation failure.
    func configWithOverlay(_ overlayText: String) -> ghostty_config_t? {
        var overlayPath: String?
        if !overlayText.isEmpty {
            let tmp = (NSTemporaryDirectory() as NSString).appendingPathComponent("agterm-wm-\(UUID().uuidString).conf")
            do {
                try overlayText.write(toFile: tmp, atomically: true, encoding: .utf8)
                overlayPath = tmp
            } catch {
                logger.warning("watermark overlay write failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        let savedCount = lastConfigDiagnosticsCount
        let cfg = loadConfig(Self.resolveConfigInputs(), extraOverlayPath: overlayPath)
        lastConfigDiagnosticsCount = savedCount
        if let overlayPath { try? FileManager.default.removeItem(atPath: overlayPath) }
        return cfg
    }

    /// Their ssh wrappers require a `ghostty` CLI absent from agterm's bundle.
    private static let unsupportedShellFeatures: Set<String> = ["ssh-env", "ssh-terminfo"]

    /// Applies the override after recursive includes so no user config can re-enable these features.
    private func forceUnsupportedShellFeaturesOff(_ cfg: ghostty_config_t) {
        let key = "shell-integration-features"
        var bits: UInt32 = 0
        guard key.withCString({ ghostty_config_get(cfg, &bits, $0, UInt(key.utf8.count)) }) else {
            logger.warning("could not read \(key, privacy: .public); leaving ssh shell features as configured")
            return
        }
        let value = ShellIntegrationFeatures.overrideValue(resolvedBits: bits,
                                                          disabled: Self.unsupportedShellFeatures)
        let tmp = (NSTemporaryDirectory() as NSString).appendingPathComponent("agterm-sif-\(UUID().uuidString).conf")
        do {
            try "shell-integration-features = \(value)\n".write(toFile: tmp, atomically: true, encoding: .utf8)
        } catch {
            logger.warning("shell-integration-features override write failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        tmp.withCString { ghostty_config_load_file(cfg, $0) }
        try? FileManager.default.removeItem(atPath: tmp)
    }

    /// progressStyle is the config's `progress-style`: libghostty forwards every OSC 9;4 report whatever it says,
    /// so the host drops them while it is false.
    private(set) var progressStyle = true

    static func readProgressStyle(_ cfg: ghostty_config_t) -> Bool {
        let key = "progress-style"
        var value = true
        return key.withCString { ghostty_config_get(cfg, &value, $0, UInt(key.utf8.count)) } ? value : true
    }

    /// The static `title` of the user's config, nil when unset. libghostty drops EVERY OSC title while that
    /// key is set, the role reports a pane's zmx client sends as titles included, and the daemon enforces a
    /// role the app would then never learn. So the key is cleared in every config build and agterm applies
    /// it instead: to a pane when it is built, in place of each title a program sets, and on a reload.
    private(set) var staticTitle: String?

    private func clearStaticTitle(_ cfg: ghostty_config_t) {
        let key = "title"
        var value: UnsafePointer<CChar>?
        let read = key.withCString { ghostty_config_get(cfg, &value, $0, UInt(key.utf8.count)) }
        staticTitle = read ? value.map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 } : nil
        guard staticTitle != nil else { return }
        let tmp = (NSTemporaryDirectory() as NSString).appendingPathComponent("agterm-title-\(UUID().uuidString).conf")
        do {
            try "title =\n".write(toFile: tmp, atomically: true, encoding: .utf8)
        } catch {
            logger.warning("title override write failed: \(error.localizedDescription, privacy: .public)")
            return
        }
        tmp.withCString { ghostty_config_load_file(cfg, $0) }
        try? FileManager.default.removeItem(atPath: tmp)
    }

    private func loadConfig(_ inputs: ConfigInputs, extraOverlayPath: String? = nil) -> ghostty_config_t? {
        guard let cfg = ghostty_config_new() else { return nil }

        // app defaults (terminal padding, etc.) first, so the scoped and opted-in global configs override them.
        if let defaults = Bundle.main.url(forResource: "ghostty-defaults", withExtension: "conf") {
            defaults.path.withCString { ghostty_config_load_file(cfg, $0) }
        }

        // the user's GLOBAL ~/.config/ghostty/config is OFF by default — a config written for the standalone
        // Ghostty.app must not silently change agterm. libghostty does NOT read the XDG config on its own, so
        // load it explicitly when opted in; `config-file` includes resolve below.
        if inputs.inheritGlobalConfig {
            let userPath = (NSHomeDirectory() as NSString).appendingPathComponent(".config/ghostty/config")
            if FileManager.default.fileExists(atPath: userPath) {
                userPath.withCString { ghostty_config_load_file(cfg, $0) }
            } else {
                logger.info("inherit on, but no user ghostty config at \(userPath, privacy: .public)")
            }
        }

        // agterm-scoped ghostty.conf (beside keymap.conf), ALWAYS loaded regardless of the inherit toggle:
        // after the optional global config so it wins over that and the bundled defaults for any key, but
        // BEFORE agterm's UI settings so the Settings picker still wins for what it manages. Skipped when
        // absent; the seeded starter is comment-only, so a fresh install is a no-op.
        let scopedPath = inputs.scopedURL.path
        if FileManager.default.fileExists(atPath: scopedPath) {
            scopedPath.withCString { ghostty_config_load_file(cfg, $0) }
        }

        // agterm's own settings conf, loaded last so every key `ghosttyConfigLines()` emits wins.
        let settingsConf = Self.settingsConfigURL.path
        if FileManager.default.fileExists(atPath: settingsConf) {
            settingsConf.withCString { ghostty_config_load_file(cfg, $0) }
        }

        ghostty_config_load_recursive_files(cfg)
        // a per-surface overlay, loaded LAST so it wins over everything above, the `config-file` includes the
        // line before expands too: one of those restating a key would otherwise outrank it. Only
        // `configWithOverlay` passes it, the app/global build leaves it nil.
        if let extraOverlayPath, FileManager.default.fileExists(atPath: extraOverlayPath) {
            extraOverlayPath.withCString { ghostty_config_load_file(cfg, $0) }
        }
        forceUnsupportedShellFeaturesOff(cfg)
        clearStaticTitle(cfg)
        ghostty_config_finalize(cfg)

        let diagCount = ghostty_config_diagnostics_count(cfg)
        lastConfigDiagnosticsCount = Int(diagCount)
        for i in 0 ..< diagCount {
            let diag = ghostty_config_get_diagnostic(cfg, i)
            if let msg = diag.message {
                logger.warning("config: \(String(cString: msg), privacy: .public)")
            }
        }
        return cfg
    }

    private static func palette(from config: ghostty_config_t) -> [String] {
        var palette = ghostty_config_palette_s()
        let key = "palette"
        guard key.withCString({ ghostty_config_get(config, &palette, $0, UInt(key.utf8.count)) }) else { return [] }
        return withUnsafeBytes(of: palette.colors) { raw in
            raw.bindMemory(to: ghostty_config_color_s.self).prefix(16).map { String(format: "#%02x%02x%02x", $0.r, $0.g, $0.b) }
        }
    }

    /// A named color key (e.g. `background`, `foreground`) from the resolved config as an opaque `NSColor`,
    /// or nil if the key isn't set.
    private static func color(from config: ghostty_config_t, key: String) -> NSColor? {
        var color = ghostty_config_color_s()
        let got = key.withCString { ghostty_config_get(config, &color, $0, UInt(key.utf8.count)) }
        guard got else { return nil }
        return NSColor(srgbRed: CGFloat(color.r) / 255.0,
                       green: CGFloat(color.g) / 255.0,
                       blue: CGFloat(color.b) / 255.0,
                       alpha: 1)
    }

    /// string reads an enum key's case name, as `ghostty_config_get` reports it.
    private static func string(from config: ghostty_config_t, key: String) -> String? {
        var value: UnsafePointer<CChar>?
        guard key.withCString({ ghostty_config_get(config, &value, $0, UInt(key.utf8.count)) }) else { return nil }
        return value.map { String(cString: $0) }
    }

    private static func bool(from config: ghostty_config_t, key: String) -> Bool? {
        var value = false
        return key.withCString { ghostty_config_get(config, &value, $0, UInt(key.utf8.count)) } ? value : nil
    }

    var hudLinkSettings: HudLinkClick.Settings {
        guard let config else { return .init() }
        return .init(detected: Self.bool(from: config, key: "link-url") ?? true,
                     explicit: Self.bool(from: config, key: "link-osc8") ?? true,
                     previews: Self.string(from: config, key: "link-previews") ?? "true")
    }

    // MARK: - Resources

    /// Candidate ghostty resource dirs, highest priority first. agterm ships its own (from setup.sh) at
    /// `Contents/Resources/ghostty`, mirroring a real Ghostty.app, with the compiled terminfo DB at the sibling
    /// `Contents/Resources/terminfo`; the installed Ghostty.app dirs are dev-checkout fallbacks.
    private static let resourcePaths: [String] = {
        var paths: [String] = []
        if let resources = Bundle.main.resourceURL?.path {
            paths.append(resources + "/ghostty")
        }
        paths.append("/Applications/Ghostty.app/Contents/Resources/ghostty")
        paths.append(NSHomeDirectory() + "/Applications/Ghostty.app/Contents/Resources/ghostty")
        return paths
    }()

    private static func resolveResources() -> String? {
        // resolve from our own candidates (bundle first), ignoring any inherited GHOSTTY_RESOURCES_DIR: a stale
        // one shadows our complete bundle and leaves libghostty deriving a broken TERMINFO. TERMINFO itself is
        // never set here — libghostty overwrites it at shell spawn with dirname(GHOSTTY_RESOURCES_DIR)/terminfo,
        // clobbering any setenv, and our .../Resources/ghostty makes that land on the terminfo we ship beside it.
        let resolver = GhosttyResourceResolver(
            candidates: Self.resourcePaths,
            fileExists: { FileManager.default.fileExists(atPath: $0) }
        )
        guard let dir = resolver.resolve() else {
            unsetenv("GHOSTTY_RESOURCES_DIR")
            return nil
        }
        setenv("GHOSTTY_RESOURCES_DIR", dir, 1)
        return dir
    }
}

extension Notification.Name {
    /// Posted after a settings-driven config reload, so the SwiftUI chrome (the quick-terminal backing) and the
    /// AppKit window appearance (title bar + window background → sidebar) re-read the new
    /// `GhosttyApp.terminalBackgroundColor` at once instead of waiting for the window to re-key.
    static let agtermAppearanceChanged = Notification.Name("agterm.appearanceChanged")

    /// Posted by `SystemAppearanceObserver` (app-level KVO on `NSApplication.effectiveAppearance`) on every
    /// macOS light/dark change and once at launch, carrying the resolved `isDark` in userInfo. `SettingsModel`
    /// then re-resolves the active side of a `theme = light:,dark:` pair and rewrites+reloads the config — the
    /// pinned libghostty doesn't switch the dual conditional at runtime, so agterm drives the swap. KVO
    /// delivers the settled value across sleep/wake, unlike per-view `viewDidChangeEffectiveAppearance`, which
    /// wedges. System→settings, vs settings→chrome above.
    static let agtermSystemAppearanceChanged = Notification.Name("agterm.systemAppearanceChanged")

    /// Posted by `SystemAccessibilityObserver` on a macOS accessibility display-option change. AppKit consumers
    /// re-read Reduce Transparency / Reduce Motion from `NSWorkspace`; SwiftUI views use their native
    /// accessibility environment values.
    static let agtermAccessibilityDisplayOptionsChanged =
        Notification.Name("agterm.accessibilityDisplayOptionsChanged")

    /// Posted by `SystemWakeObserver` when the displays wake. `ghostty_surface_new` returns NULL while the
    /// display is asleep, so a session created in that window realizes no surface — the `--command` never runs
    /// and every later call reports `session not realized` (#416). Nothing re-attempts on a schedule, because
    /// the deck's retries all ride SwiftUI layout, which does not run for an off-display window. UNREALIZED
    /// surfaces re-attempt creation here; a realized one is left alone.
    static let agtermScreensDidWake = Notification.Name("agterm.screensDidWake")

    /// Posted when a window becomes frontmost (async, via the window's didBecomeKey), so the control server can
    /// refresh its cached `window.list` — its `active` flag would otherwise stay stale until the next command.
    static let agtermWindowFrontmostChanged = Notification.Name("agterm.windowFrontmostChanged")

    /// Posted by `WindowRegistry` when a window's NSWindow attaches or detaches, so the control server can
    /// refresh its cached `window.list`. A window is "open" (its store loaded) well before its NSWindow exists,
    /// so `window.new` caches a node with no `geometry`/`fullscreen`/`zoomed`/`minimized` and nothing else
    /// refreshes it: `newWindow()` pre-sets `frontmostWindowID`, so the first `didBecomeKey` is a no-change
    /// skipping `.agtermWindowFrontmostChanged`, and a new window has no saved frame, so no `didMove`/
    /// `didResize` fires either.
    static let agtermWindowAttachmentChanged = Notification.Name("agterm.windowAttachmentChanged")

    /// Posted after a GUI action finishes changing a `window.list` field that no other observed
    /// notification reflects.
    static let agtermWindowCatalogChanged = Notification.Name("agterm.windowCatalogChanged")

    /// KeyboardMonitor rebuilds its matcher and the palette refreshes its commands after a keymap reload.
    /// Menu shortcuts observe the keymap directly.
    static let agtermKeymapChanged = Notification.Name("agterm.keymapChanged")
    /// Posted after `hooks.conf` is (re)loaded and reparsed, so the hook scheduler applies the new definitions.
    static let agtermHooksChanged = Notification.Name("agterm.hooksChanged")
}
