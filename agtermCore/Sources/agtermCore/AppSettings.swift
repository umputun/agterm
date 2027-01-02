import Foundation

/// The window's custom titlebar row state: `normal` stacks the session name over a second line,
/// `compact` is one short row, `hidden` drops the row and the traffic lights for a full-bleed terminal.
/// `TitlebarComposition` owns what each mode puts on those lines.
/// Raw-stored, resolved by `effectiveToolbarMode`. Top-level, unlike the nested sibling mode enums,
/// because the app target uses a bare `ToolbarMode`.
public enum ToolbarMode: String, Codable, Sendable, CaseIterable {
    case normal
    case compact
    case hidden
}

/// FlaggedViewLayout arranges the sidebar's flagged view: `flat` is one list labelled `session : workspace`,
/// `plain` the same list labelled by session name alone, `tree` nests them under their workspace rows.
/// App-wide, not per window. Raw-stored, resolved by `effectiveFlaggedViewLayout`.
public enum FlaggedViewLayout: String, Codable, Sendable, CaseIterable {
    case flat
    case plain
    case tree
}

/// SidebarDensity is the sidebar's row spacing: `standard` (raw "default") or `compact`, which tightens the
/// row padding, indent and info-line gap. App-wide. Raw-stored, resolved by `effectiveSidebarDensity`.
public enum SidebarDensity: String, Codable, Sendable, CaseIterable {
    case standard = "default"
    case compact

    /// displayName is the Settings picker's label for the value.
    public var displayName: String {
        switch self {
        case .standard: "Default"
        case .compact: "Compact"
        }
    }

    /// rowPadding is the vertical padding a row adds to its rounded font size.
    public var rowPadding: Double {
        switch self {
        case .standard: 15
        case .compact: 10
        }
    }

    /// indentPerLevel is the outline's horizontal step per nesting level.
    public var indentPerLevel: Double {
        switch self {
        case .standard: 14
        case .compact: 10
        }
    }

    /// titleLift raises the row name above the row's center. A centered text box leaves lowercase letters
    /// visibly low, which the compact row's tighter selection exposes.
    public var titleLift: Double {
        switch self {
        case .standard: 0
        case .compact: 1
        }
    }

    /// selectionInset is the gap between a selected row's highlight and its row edge, top and bottom.
    public var selectionInset: Double {
        switch self {
        case .standard: 1.5
        case .compact: 0.5
        }
    }

    /// infoLineSpacing is how far an info line lifts into the title band, and the padding under it.
    public var infoLineSpacing: Double {
        switch self {
        case .standard: 6
        case .compact: 4
        }
    }
}

/// SidebarWorkspaceWeight is the font weight of sidebar workspace names; `regular` matches session names.
public enum SidebarWorkspaceWeight: String, Codable, Sendable, CaseIterable {
    case light
    case regular
    case medium
    case semibold
    case bold

    /// displayName is the Settings picker's label for the value.
    public var displayName: String {
        self == .medium ? "Medium (default)" : rawValue.capitalized
    }
}

/// SessionInfoDisplay is where the sidebar draws a session's info line: in every sidebar view, only in the
/// flagged view, or nowhere. It gates drawing alone; the line, its expiry and its read-back stay either way.
/// App-wide. Raw-stored, resolved by `effectiveSessionInfoDisplay`.
public enum SessionInfoDisplay: String, Codable, Sendable, CaseIterable {
    case always
    case flagged
    case off

    /// displayName is the Settings picker's label for the value.
    public var displayName: String {
        switch self {
        case .always: "Always"
        case .flagged: "Flagged"
        case .off: "Off"
        }
    }
}

/// How the keyboard layout lock treats a layout switch made while agterm has the keyboard: `lock` switches
/// straight back, `switchOnFocus` leaves it until agterm loses the keyboard. Raw-stored, resolved by
/// `effectiveInputSourceMode`.
public enum InputSourceMode: String, Codable, Sendable, CaseIterable {
    case lock
    case switchOnFocus

    /// displayName is the Settings picker's label for the value.
    public var displayName: String {
        switch self {
        case .lock: "Lock"
        case .switchOnFocus: "Switch on focus"
        }
    }
}

/// Where a clicked web link from terminal output opens: the system `browser`, or a session web overlay at
/// full size (`overlay`), 95%, 75% or 50%. App-wide. Raw-stored, resolved by `effectiveLinkOpenMode`.
public enum LinkOpenMode: String, Codable, Sendable, CaseIterable {
    case browser
    case overlay
    case overlay95
    case overlay75
    case overlay50

    /// overlaySizePercent is the overlay's `--size-percent`; nil for full size and for `browser`.
    public var overlaySizePercent: Int? {
        switch self {
        case .browser, .overlay: nil
        case .overlay95: 95
        case .overlay75: 75
        case .overlay50: 50
        }
    }

    /// pageSizePercent is the size a file's page opens at, which `browser` leaves to agterm.
    public var pageSizePercent: Int? { self == .browser ? 95 : overlaySizePercent }
}

/// How a delivered notification bounces the Dock icon (`requestUserAttention`): `off`, `once` (one
/// `.informationalRequest`), or `untilFocused` (a `.criticalRequest` bouncing until agterm activates).
/// Raw-stored, resolved by `effectiveDockBounce`. Named `off`, not `none`, to dodge the `Optional.none`
/// collision at that call site (as `AutoFollowAttention.off`).
public enum DockBounce: String, Codable, Sendable, CaseIterable {
    case off
    case once
    case untilFocused
}

/// A toggleable title-bar or sidebar chrome element, persisted by raw name (an unknown stored name is
/// dropped, not fatal). Shown by default, and hiding adds its raw name to
/// `AppSettings.hiddenInterfaceElements`; a `hiddenByDefault` element inverts that, and showing it adds
/// its raw name to `AppSettings.shownInterfaceElements`.
public enum InterfaceElement: String, Codable, Sendable, CaseIterable {
    // title bar
    case sidebarToggle
    case backForward
    case workspaceName
    case sessionName
    case windowName
    case remoteHost
    case sessionContext
    case recentSessions
    case snoozed
    case scratch
    case split
    case overlayToggle
    case dashboard
    case quickTerminal
    case customCommands
    case updates
    // sidebar
    case newWorkspace
    case newSession
    case flaggedView
    case focusFilter
    case workspaceAddSession
    case workspaceIcons
    case sessionIcons
    case workspaceChevrons
    case sessionProgress

    /// Which chrome surface the element belongs to — the Settings tab groups the toggles by this.
    public enum Section: Sendable { case titleBar, sidebar }

    /// The surface this element lives on; the title bar for everything not listed as sidebar.
    public var section: Section {
        switch self {
        case .newWorkspace, .newSession, .flaggedView, .focusFilter, .workspaceAddSession, .workspaceIcons, .sessionIcons,
             .workspaceChevrons, .sessionProgress:
            return .sidebar
        default: return .titleBar
        }
    }

    /// Whether the element starts hidden, so its toggle reads off until the user opts in.
    public var hiddenByDefault: Bool {
        self == .customCommands || self == .workspaceName || self == .overlayToggle || self == .backForward || self == .snoozed
    }

    /// The human-facing toggle label shown in the Interface settings tab.
    public var displayName: String {
        switch self {
        case .sidebarToggle: return "Sidebar toggle"
        case .backForward: return "Back and forward"
        case .workspaceName: return "Workspace name"
        case .sessionName: return "Session name"
        case .windowName: return "Window name"
        case .remoteHost: return "Remote host"
        case .sessionContext: return "Session context"
        case .recentSessions: return "Recent sessions"
        case .snoozed: return "Snoozed sessions"
        case .scratch: return "Scratch terminal"
        case .split: return "Split view"
        case .overlayToggle: return "Hide overlays"
        case .dashboard: return "Dashboard"
        case .quickTerminal: return "Quick terminal"
        case .customCommands: return "Custom commands"
        case .updates: return "Update available"
        case .newWorkspace: return "New workspace"
        case .newSession: return "New session"
        case .flaggedView: return "Flagged view"
        case .focusFilter: return "Workspace filter"
        case .workspaceAddSession: return "Workspace add-session"
        case .sessionIcons: return "Session icons"
        case .workspaceIcons: return "Workspace icons"
        case .workspaceChevrons: return "Workspace chevrons"
        case .sessionProgress: return "Session progress"
        }
    }

    /// The hover help on the element's Settings label: what the element is and where it shows.
    public var help: String {
        switch self {
        case .sidebarToggle: return "Title-bar button that shows and hides the sidebar"
        case .backForward: return "Title-bar buttons that go back and forward through the sessions visited in the window"
        case .workspaceName: return "The workspace's name before the session name in the title bar, cut to 24 characters"
        case .sessionName: return "The active session's name in the title bar"
        case .windowName: return "The window's own name in the title bar, once the window is renamed"
        case .remoteHost: return "Cloud and host name in the title bar for a session served by another Mac or host"
        case .sessionContext: return "The line a program sets with agtermctl session context, saying what the session is about"
        case .recentSessions: return "Title-bar button listing the window's recently used sessions"
        case .snoozed: return "Title-bar button listing the snoozed sessions of every open window, dimmed while none is snoozed"
        case .scratch: return "Title-bar button that shows and hides the session's scratch terminal"
        case .split: return "Title-bar button that splits the session, and hides or shows its split"
        case .overlayToggle: return "Title-bar button that hides and shows the overlays on screen, dimmed while there are none"
        case .dashboard: return "Title-bar button that opens the dashboard of recently used sessions"
        case .quickTerminal: return "Title-bar button that opens the quick terminal"
        case .customCommands: return "Title-bar button listing the custom commands from keymap.conf"
        case .updates: return "Title-bar arrow that appears while a new version is waiting to install"
        case .newWorkspace: return "Sidebar footer button that adds a workspace"
        case .newSession: return "Sidebar footer button that adds a session"
        case .flaggedView: return "Sidebar footer button that switches between all sessions and the flagged ones"
        case .focusFilter: return "Sidebar footer button that limits the sidebar to the focused workspaces"
        case .workspaceAddSession: return "The + on a workspace row on hover, which adds a session to that workspace"
        case .workspaceIcons: return "The icon before a workspace's name. Hiding it also hides the focus mark"
        case .sessionIcons: return "The icon before a session's name. Hiding it also hides the split, flag, remote and tint marks"
        case .workspaceChevrons: return "The fold triangle on workspace rows. Hiding it moves every row left"
        case .sessionProgress: return "A thin bar under a session's name while its program reports progress"
        }
    }

    /// The section's elements as Settings lists them: the text-only ones first, so the glyph rows stay together.
    public static func settingsOrder(in section: Section) -> [InterfaceElement] {
        let all = allCases.filter { $0.section == section }
        return all.filter { $0.symbolName == nil } + all.filter { $0.symbolName != nil }
    }

    /// The SF Symbol the element's control shows at rest, shared by that control and its Settings toggle;
    /// nil for the text-only elements. A control with state-dependent glyphs uses it for its neutral state.
    public var symbolName: String? {
        switch self {
        case .sidebarToggle: return "sidebar.left"
        case .backForward: return "chevron.left"
        case .workspaceName, .sessionName, .windowName, .sessionContext: return nil
        case .remoteHost: return "cloud"
        case .recentSessions: return "clock.arrow.circlepath"
        case .snoozed: return "moon.zzz"
        case .scratch: return "rectangle"
        case .split: return "rectangle.split.2x1"
        case .overlayToggle: return "rectangle.on.rectangle"
        case .dashboard: return "rectangle.split.2x2"
        case .quickTerminal: return "terminal"
        case .customCommands: return "ellipsis.circle"
        case .updates: return "arrow.down.circle.fill"
        case .newWorkspace: return "rectangle.stack.badge.plus"
        case .newSession: return "plus.rectangle"
        case .flaggedView: return "flag"
        case .focusFilter: return "square.grid.2x2"
        case .workspaceAddSession: return "plus"
        case .sessionIcons: return "terminal"
        case .workspaceIcons: return "square.grid.2x2"
        case .workspaceChevrons: return "chevron.right"
        case .sessionProgress: return "rectangle.bottomthird.inset.filled"
        }
    }

    /// Which of the two title-bar trailing-cluster separators to draw, from each group's visible button
    /// count (A = recent-sessions + snoozed + attention, B = scratch + split, C = dashboard + quick-terminal +
    /// custom-commands): one sits ONLY where two groups that each still show 2+ buttons meet. Host-free so
    /// it is unit-testable.
    public static func titlebarGroupDividers(countA: Int, countB: Int, countC: Int) -> (afterA: Bool, afterB: Bool) {
        let afterA = countA >= 2 && countB >= 2
        let afterB = (countB >= 2 && countC >= 2) || (countA >= 2 && countC >= 2 && countB == 0)
        return (afterA, afterB)
    }
}

/// User-facing appearance settings, persisted independently of the workspace tree.
///
/// Every field is optional: nil means "use the default", and a file written before a field existed still
/// decodes. That optionality IS the forward-compat mechanism, so there is no version field — a bump would
/// only add a discard-on-mismatch path that wipes the user's settings. Enum-valued fields are raw strings
/// for the same reason, read back through an `effective…` accessor resolving an unknown (future-written)
/// value to the default rather than failing the whole decode. Only what `ghosttyConfigLines()` emits is a
/// ghostty key; every other field drives AppKit/SwiftUI chrome or app behavior.
public struct AppSettings: Codable, Equatable, Sendable {
    /// Where a new (⌘T) session opens. `home` is both the default and the nil case, so picking it clears
    /// the stored field and keeps `settings.json` minimal.
    public enum NewSessionDirectory: String, CaseIterable, Sendable {
        case home
        case currentSession
        case custom
    }

    /// NewSessionPlacement controls workspace insertion; an unset setting defaults to `end`.
    public enum NewSessionPlacement: String, CaseIterable, Sendable {
        case end
        case afterCurrent
    }

    /// The terminal cursor shape, carrying ghostty's own `cursor-style` values as raw names. There is no
    /// case for nil, which is a state of its own: it emits nothing, leaving whatever `cursor-style` the
    /// config chain resolves — agterm's bundled block, or the user's own `ghostty.conf` — in charge.
    ///
    /// ghostty's `block_hollow` is deliberately absent. An unfocused surface is already marked by drawing
    /// its cursor hollow, so a hollow block chosen as the RESTING shape makes focused and unfocused panes
    /// identical and costs that signal. It stays reachable from `ghostty.conf` for anyone who wants it.
    public enum CursorStyle: String, CaseIterable, Sendable {
        case block
        case bar
        case underline
    }

    /// The user-idle timeout after which the window's selection auto-follows to the oldest blocked
    /// session. `off` is both the default and the nil case, so picking it clears the stored field.
    public enum AutoFollowAttention: String, CaseIterable, Sendable {
        case off
        case s5
        case s10
        case s30
        case s60
        case m5

        /// Tolerant lookup shared by the Settings binding and the store fan-out: unknown or nil is `off`.
        public init(tolerant raw: String?) {
            self = AutoFollowAttention(rawValue: raw ?? "") ?? .off
        }

        /// The idle grace in seconds before the auto-follow fires, or nil when `off` (disabled).
        public var timeout: TimeInterval? {
            switch self {
            case .off: return nil
            case .s5: return 5
            case .s10: return 10
            case .s30: return 30
            case .s60: return 60
            case .m5: return 300
            }
        }
    }

    /// The out-of-the-box bundled theme, seeded by `SettingsStore.load()` on a fresh install. Distinct
    /// from `theme == nil`, which means ghostty's own built-in default (the picker's "default ghostty").
    public static let defaultTheme = "agterm"

    /// The pane/backdrop mute strength (0...10, 0 = no mute) used when `inactivePaneMuteStrength` is nil.
    public static let defaultInactivePaneMuteStrength = 5

    /// The sidebar background shift used when `sidebarBackgroundShift` is nil; 5 is the neutral center,
    /// where the sidebar matches the terminal background.
    public static let defaultSidebarBackgroundShift = 5

    /// The sidebar row-text point size used when `sidebarFontSize` is nil; matches macOS `.body` (13pt).
    public static let defaultSidebarFontSize: Double = 13

    /// The Settings stepper bounds, kept modest so the fixed-size row icons and status glyphs stay
    /// visually balanced against the text at either end.
    public static let sidebarFontSizeRange: ClosedRange<Double> = 9 ... 20

    /// The palette/switcher text point size used when `interfaceFontSize` is nil; matches macOS `.body`
    /// (13pt), the size those surfaces rendered at before the setting existed.
    public static let defaultInterfaceFontSize: Double = 13

    /// The Settings stepper bounds for the palette/switcher size. Same span as the sidebar's, for the
    /// same reason: their fixed-size status glyphs stay balanced against the text at either end.
    public static let interfaceFontSizeRange: ClosedRange<Double> = 9 ... 20

    /// Terminal font family name (e.g. `SF Mono`), or nil for the ghostty default.
    public var fontFamily: String?
    /// Default terminal font size in points, or nil for the ghostty default.
    public var fontSize: Double?
    /// The ghostty `theme` value: a bundled name (e.g. `Adwaita Dark`), or nil for the ghostty default.
    /// With `followSystemAppearance` on this is the LIGHT slot, else the single theme for both appearances.
    public var theme: String?
    /// The DARK-appearance slot, used only when `followSystemAppearance` is on. With `theme` it emits
    /// ghostty's dual `theme = light:NAME,dark:NAME`, which libghostty resolves on a color-scheme change.
    public var darkTheme: String?
    /// Whether the terminal follows the macOS Light/Dark appearance; nil/false = off, emitting one `theme`.
    public var followSystemAppearance: Bool?
    /// The cursor shape, a `CursorStyle` raw value resolved by `effectiveCursorStyle`; nil emits nothing
    /// and leaves the config chain deciding. A picked shape wins over a `cursor-style` in the user's own
    /// `ghostty.conf`, because the settings conf loads last — that IS the difference between nil and an
    /// explicit `.block`, which otherwise render the same cursor.
    public var cursorStyle: String?
    /// Whether the cursor blinks, mirroring ghostty's own `?bool` for the key: nil emits nothing and is a
    /// third state rather than "off" — the cursor blinks AND DEC mode 12 can still change it. Either
    /// explicit value takes DEC mode 12 away (`DECSCUSR` still wins over both), so all three are named in
    /// the picker instead of collapsing to a toggle that could not say "always blink".
    public var cursorBlink: Bool?
    /// Window background opacity in 0...1, nil = opaque. Composited at the AppKit window level, NOT by the
    /// ghostty renderer, which `ghosttyConfigLines()` pins fully transparent below 1.
    public var backgroundOpacity: Double?
    /// Background blur radius (private CGS window blur, 0...100), nil = none; visible only when
    /// `backgroundOpacity` < 1. Applied in the app target.
    public var backgroundBlur: Int?
    /// Window-only override of macOS Reduce Transparency; nil respects it.
    public var ignoreReduceTransparency: Bool?
    /// Whether to post macOS notification banners for terminal desktop notifications; nil = on. Gates only
    /// the OS banner — the sidebar unseen-count badge tracks notifications either way.
    public var notificationsEnabled: Bool?
    /// Whether the sidebar shows the red unseen-count badge (the session-row pill and the
    /// collapsed-workspace roll-up); nil = on. Render-only — the count keeps tracking while hidden.
    public var notificationBadgeEnabled: Bool?
    /// The custom titlebar row state, a `ToolbarMode` raw string; nil = compact. Resolved through
    /// `effectiveToolbarMode`, which also maps the legacy `compactToolbar` — writing a mode nils that key.
    public var toolbarMode: String?
    /// Legacy decode shim for the pre-`toolbarMode` two-state toggle: false = normal bar, true/nil =
    /// compact. Read only by `effectiveToolbarMode` when `toolbarMode` is unset.
    public var compactToolbar: Bool?
    /// Hex colors (`#RRGGBB`) for the agent-status glyph's three states; nil each means the built-in
    /// default (active a muted lavender-grey `#DBD9E6`, blocked system amber, completed system green).
    public var activeStatusColorHex: String?
    public var blockedStatusColorHex: String?
    public var completedStatusColorHex: String?
    /// Silhouettes for the agent-status glyph's three states, `StatusShape` raw strings resolved by
    /// `effectiveStatusShape(for:)`; nil each means the default plain circle, which is also what the
    /// Settings picker stores for Circle. A per-call `session.status --shape` overrides these.
    public var activeStatusShape: String?
    public var blockedStatusShape: String?
    public var completedStatusShape: String?
    /// Directory holding the user-editable `keymap.conf`, nil for `~/.config/agterm`. Resolved by
    /// `ConfigPaths.configDirectory(setting:stateDir:home:)`.
    public var configDirectory: String?
    /// Ghostty `mouse-scroll-multiplier`; nil means agterm's default of 3, which is ALWAYS emitted, so it
    /// also overrides a `mouse-scroll-multiplier` in the user's own `~/.config/ghostty/config`.
    public var mouseScrollMultiplier: Double?
    /// How strongly muted text is, 0...10 — on the inactive split pane, and on the backdrop behind a
    /// floating overlay or the quick terminal; nil means `defaultInactivePaneMuteStrength`. A SwiftUI
    /// overlay opacity (`muteOpacity(strength:)`).
    public var inactivePaneMuteStrength: Int?
    /// How much darker or lighter the sidebar background is than the terminal background, 0...10 with 5
    /// neutral; nil means `defaultSidebarBackgroundShift`. A SwiftUI wash (`sidebarShiftAmount`).
    public var sidebarBackgroundShift: Int?
    /// The global process-restore policy. nil is a pre-migration settings object and resolves through
    /// `restoreRunningCommand` until `migrateRestoreMode()` normalizes it.
    public var restoreMode: RestoreMode?
    /// Legacy decode shim. Migration clears it before any save so new files write only `restoreMode`.
    public var restoreRunningCommand: Bool?
    /// Whether agterm also loads the user's GLOBAL `~/.config/ghostty/config` over its bundled defaults.
    /// nil = off, so a config written for the standalone Ghostty.app does NOT silently change agterm; opt
    /// in to share one config across both. The agterm-scoped `~/.config/agterm/ghostty.conf` is ALWAYS
    /// loaded and is the place for overrides. Gates which files `loadConfig` reads.
    public var inheritGlobalGhosttyConfig: Bool?
    /// Whether the title bar shows the attention bell (window-wide non-idle status at a glance); nil = off.
    public var attentionButtonEnabled: Bool?
    /// Dock-bounce mode for a delivered notification, a `DockBounce` raw value; nil = `off`.
    /// `NotificationManager` reads its mirror and issues the matching `requestUserAttention`, a no-op
    /// while agterm is frontmost.
    public var dockBounce: String?
    /// System sound attached to a delivered desktop notification, nil/empty for silent. Delivered as
    /// `UNNotificationSound(named:)` on the banner content (`.aiff` appended when the name has no suffix),
    /// so it RIDES the banner: gated by `notificationsEnabled` and the macOS notification authorization,
    /// silenced by Do Not Disturb, unlike the badge and the Dock bounce. Only Settings previews `NSSound`.
    public var notificationSoundName: String?
    /// System sound played when a session enters `blocked` (resolved by `NSSound(named:)`), nil/empty for
    /// silent. A per-call `session.status --sound` overrides this.
    public var blockedStatusSoundName: String?
    /// Raw `StatusReset`: which keystroke clears a blocked or completed glyph. nil = `firstKey`, resolved by
    /// `effectiveStatusReset`.
    public var statusReset: String?
    /// badgeReset is the raw `StatusReset` for which keystroke clears a session's unseen badge, nil for
    /// `firstKey`.
    public var badgeReset: String?
    /// Whether a right-click pastes the clipboard (ghostty `right-click-action`); nil = on, since agterm
    /// forwards right-/middle-click to libghostty. agterm has no terminal context menu, so paste-or-off is
    /// the whole meaningful choice.
    public var rightClickPaste: Bool?
    /// workspaceRowClickExpands says whether clicking a workspace row folds it; nil = on. The disclosure
    /// triangle and the row icon fold regardless.
    public var workspaceRowClickExpands: Bool?
    /// Which directory a new (⌘T) session opens in, a `NewSessionDirectory` raw value; nil = `home`. Read
    /// by `AppActions.newSession()` through `resolveNewSessionCwd`.
    public var newSessionDirectory: String?
    /// The fixed directory used when `newSessionDirectory` is `custom`; nil/empty falls back to home.
    public var newSessionCustomDirectory: String?
    /// newSessionPlacement stores a `NewSessionPlacement` raw value; nil means `end`.
    public var newSessionPlacement: String?
    /// Whether a GUI session close (⌘W, the File/palette Close Session, the sidebar row's Close) confirms
    /// first; nil = off. Read on demand; the control channel's `session.close` never prompts.
    public var confirmCloseSession: Bool?
    /// Whether ⌘Q / menu Quit asks "Quit Agterm?" first; nil = on. Its "Don't ask again" box stores false.
    public var confirmQuit: Bool?
    /// Whether GUI closes keep a short undo grace period before final teardown; nil = on. When off they
    /// are immediate but still enter File > Open Recent.
    public var closeGraceUndoEnabled: Bool?
    /// The idle timeout that auto-follows the window's selection to the oldest blocked session, an
    /// `AutoFollowAttention` raw value; nil = `off`. Per-window, drives `AppStore`'s idle controller.
    public var autoFollowAttention: String?
    /// Whether auto-follow stays put on a running (`active`) session instead of pulling to a blocked one;
    /// nil/false = off. Only meaningful when `autoFollowAttention` is set.
    public var autoFollowStayOnActive: Bool?
    /// Whether attention navigation also stops on `active` sessions, not only blocked and completed ones;
    /// nil = off. Pushed into every window's `AppStore.attentionIncludesActive`.
    public var attentionIncludesActive: Bool?
    /// Whether attention navigation walks every open window, in window order, instead of the active one
    /// only; nil = off. GUI navigation only, `session.go` stays window-scoped. Pushed into every window's `AppStore.attentionNavigationAcrossWindows`.
    public var attentionNavigationAcrossWindows: Bool?
    /// The sidebar row-text point size, nil for `defaultSidebarFontSize`; the row height scales with it
    /// (`sidebarRowHeight(fontSize:)`). Independent of `interfaceFontSize`.
    public var sidebarFontSize: Double?
    /// The palette, picker and session-switcher text point size, nil for `defaultInterfaceFontSize`.
    /// Panel widths scale with it (`InterfaceMetrics`). Independent of `sidebarFontSize`.
    public var interfaceFontSize: Double?
    /// The share of the focused screen the quick-terminal panel takes, as a percentage; nil keeps the
    /// built-in size. `QuickTerminalMetrics.panelSize` resolves and clamps it.
    public var quickTerminalSizePercent: Int?
    /// Raw names of the default-shown chrome elements the user has HIDDEN (see `InterfaceElement`);
    /// nil/empty shows them all. Unknown names are dropped by `resolvedHiddenInterfaceElements`.
    public var hiddenInterfaceElements: [String]?
    /// Raw names of the `hiddenByDefault` chrome elements the user has SHOWN; nil/empty keeps them hidden.
    public var shownInterfaceElements: [String]?
    /// Whether, with more than one window open, only the frontmost shows its sidebar and every other
    /// collapses its own; nil = off. Visibility then follows window focus, so a manual per-window hide is
    /// transient — the frontmost window re-shows its sidebar on refocus.
    public var autoHideSidebarInactiveWindows: Bool?
    /// Raw `FlaggedViewLayout` for the sidebar's flagged view; nil = flat. Resolved by
    /// `effectiveFlaggedViewLayout`.
    public var flaggedViewLayout: String?
    /// sessionInfoDisplay is the raw `SessionInfoDisplay` for the sidebar info line; nil = always. Resolved by
    /// `effectiveSessionInfoDisplay`.
    public var sessionInfoDisplay: String?
    /// snoozeWakeMode is the raw `SnoozeWakeMode` a snooze takes when the request names none; nil = quiet.
    /// Resolved by `effectiveSnoozeWakeMode`.
    public var snoozeWakeMode: String?
    /// sidebarDensity is the raw `SidebarDensity`; nil = default. Resolved by `effectiveSidebarDensity`.
    public var sidebarDensity: String?
    /// sidebarWorkspaceWeight is the raw `SidebarWorkspaceWeight`; nil = medium.
    public var sidebarWorkspaceWeight: String?
    /// Raw `LinkOpenMode`; nil = browser. Resolved by `effectiveLinkOpenMode`.
    public var linkOpenMode: String?
    /// terminalInputSource is the keyboard input source id selected while an agterm window has the keyboard;
    /// nil = off.
    /// `InputSourceLock` owns when it is selected and restored.
    public var terminalInputSource: String?
    /// Raw `InputSourceMode`; nil = lock. Resolved by `effectiveInputSourceMode`.
    public var inputSourceMode: String?
    /// htmlOverlayZoom is the zoom of every web page, picture and PDF, nil for actual size; read it through
    /// `effectiveHtmlOverlayZoom`.
    public var htmlOverlayZoom: Double?
    /// viewerZoom is the size of every text viewer and review, nil for the terminal's size in Settings, or a rendered
    /// page's own; read it through `effectiveViewerZoom`.
    public var viewerZoom: Double?
    /// fileListWidth is the width of the list beside a page's text, a Files page's tree or a diff review's files, nil
    /// for the default; read it through `effectiveFileListWidth`.
    public var fileListWidth: Double?
    /// Whether the first-launch pointer at the Help menu extras has been shown; nil/false = not yet.
    /// Written once, by the launch that shows it. See `FirstRunWelcome`.
    public var welcomeShown: Bool?
    /// macIdleMinutes is how long without keyboard or mouse input this Mac counts as away for the phone, nil for no
    /// inactivity timer; read it through `effectiveMacIdleMinutes`.
    public var macIdleMinutes: Int?
    /// phonesUseTheme is whether phones draw sessions in the theme and cursor this Mac uses; nil/false = off, where
    /// a phone follows its own light or dark mode.
    public var phonesUseTheme: Bool?
    /// pairingSshd is the non-standard ssh server Add Phone pairs through, nil for the system sshd; read it through
    /// `resolved`, since a disabled entry keeps its fields.
    public var pairingSshd: PairingSshd?

    public init(fontFamily: String? = nil, fontSize: Double? = nil, theme: String? = nil,
                darkTheme: String? = nil, followSystemAppearance: Bool? = nil,
                cursorStyle: String? = nil, cursorBlink: Bool? = nil,
                backgroundOpacity: Double? = nil, backgroundBlur: Int? = nil,
                ignoreReduceTransparency: Bool? = nil, notificationsEnabled: Bool? = nil,
                toolbarMode: String? = nil, compactToolbar: Bool? = nil, notificationBadgeEnabled: Bool? = nil,
                activeStatusColorHex: String? = nil, blockedStatusColorHex: String? = nil,
                completedStatusColorHex: String? = nil, activeStatusShape: String? = nil,
                blockedStatusShape: String? = nil, completedStatusShape: String? = nil,
                configDirectory: String? = nil,
                mouseScrollMultiplier: Double? = nil, inactivePaneMuteStrength: Int? = nil,
                sidebarBackgroundShift: Int? = nil, restoreMode: RestoreMode? = nil,
                restoreRunningCommand: Bool? = nil,
                inheritGlobalGhosttyConfig: Bool? = nil, attentionButtonEnabled: Bool? = nil,
                dockBounce: String? = nil, notificationSoundName: String? = nil,
                blockedStatusSoundName: String? = nil, statusReset: String? = nil, badgeReset: String? = nil,
                rightClickPaste: Bool? = nil,
                workspaceRowClickExpands: Bool? = nil,
                newSessionDirectory: String? = nil, newSessionCustomDirectory: String? = nil,
                newSessionPlacement: String? = nil,
                confirmCloseSession: Bool? = nil, confirmQuit: Bool? = nil, closeGraceUndoEnabled: Bool? = nil,
                autoFollowAttention: String? = nil,
                autoFollowStayOnActive: Bool? = nil, attentionIncludesActive: Bool? = nil,
                attentionNavigationAcrossWindows: Bool? = nil, sidebarFontSize: Double? = nil,
                interfaceFontSize: Double? = nil, quickTerminalSizePercent: Int? = nil,
                hiddenInterfaceElements: [String]? = nil, shownInterfaceElements: [String]? = nil,
                autoHideSidebarInactiveWindows: Bool? = nil, flaggedViewLayout: String? = nil,
                linkOpenMode: String? = nil, terminalInputSource: String? = nil,
                htmlOverlayZoom: Double? = nil, welcomeShown: Bool? = nil, sessionInfoDisplay: String? = nil,
                sidebarDensity: String? = nil, inputSourceMode: String? = nil, macIdleMinutes: Int? = nil,
                pairingSshd: PairingSshd? = nil, sidebarWorkspaceWeight: String? = nil, phonesUseTheme: Bool? = nil,
                snoozeWakeMode: String? = nil, viewerZoom: Double? = nil, fileListWidth: Double? = nil) {
        self.viewerZoom = viewerZoom
        self.fileListWidth = fileListWidth
        self.snoozeWakeMode = snoozeWakeMode
        self.sidebarWorkspaceWeight = sidebarWorkspaceWeight
        self.macIdleMinutes = macIdleMinutes
        self.phonesUseTheme = phonesUseTheme
        self.pairingSshd = pairingSshd
        self.inputSourceMode = inputSourceMode
        self.sessionInfoDisplay = sessionInfoDisplay
        self.sidebarDensity = sidebarDensity
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        self.theme = theme
        self.darkTheme = darkTheme
        self.followSystemAppearance = followSystemAppearance
        self.cursorStyle = cursorStyle
        self.cursorBlink = cursorBlink
        self.backgroundOpacity = backgroundOpacity
        self.backgroundBlur = backgroundBlur
        self.ignoreReduceTransparency = ignoreReduceTransparency
        self.notificationsEnabled = notificationsEnabled
        self.toolbarMode = toolbarMode
        self.compactToolbar = compactToolbar
        self.notificationBadgeEnabled = notificationBadgeEnabled
        self.activeStatusColorHex = activeStatusColorHex
        self.blockedStatusColorHex = blockedStatusColorHex
        self.completedStatusColorHex = completedStatusColorHex
        self.activeStatusShape = activeStatusShape
        self.blockedStatusShape = blockedStatusShape
        self.completedStatusShape = completedStatusShape
        self.configDirectory = configDirectory
        self.mouseScrollMultiplier = mouseScrollMultiplier
        self.inactivePaneMuteStrength = inactivePaneMuteStrength
        self.sidebarBackgroundShift = sidebarBackgroundShift
        self.restoreMode = restoreMode
        self.restoreRunningCommand = restoreRunningCommand
        self.inheritGlobalGhosttyConfig = inheritGlobalGhosttyConfig
        self.attentionButtonEnabled = attentionButtonEnabled
        self.dockBounce = dockBounce
        self.notificationSoundName = notificationSoundName
        self.blockedStatusSoundName = blockedStatusSoundName
        self.statusReset = statusReset
        self.badgeReset = badgeReset
        self.rightClickPaste = rightClickPaste
        self.workspaceRowClickExpands = workspaceRowClickExpands
        self.newSessionDirectory = newSessionDirectory
        self.newSessionCustomDirectory = newSessionCustomDirectory
        self.newSessionPlacement = newSessionPlacement
        self.confirmCloseSession = confirmCloseSession
        self.confirmQuit = confirmQuit
        self.closeGraceUndoEnabled = closeGraceUndoEnabled
        self.autoFollowAttention = autoFollowAttention
        self.autoFollowStayOnActive = autoFollowStayOnActive
        self.attentionIncludesActive = attentionIncludesActive
        self.attentionNavigationAcrossWindows = attentionNavigationAcrossWindows
        self.sidebarFontSize = sidebarFontSize
        self.interfaceFontSize = interfaceFontSize
        self.quickTerminalSizePercent = quickTerminalSizePercent
        self.hiddenInterfaceElements = hiddenInterfaceElements
        self.shownInterfaceElements = shownInterfaceElements
        self.autoHideSidebarInactiveWindows = autoHideSidebarInactiveWindows
        self.flaggedViewLayout = flaggedViewLayout
        self.linkOpenMode = linkOpenMode
        self.terminalInputSource = terminalInputSource
        self.htmlOverlayZoom = htmlOverlayZoom
        self.welcomeShown = welcomeShown
    }

    /// The configured mode, including an object decoded from the legacy boolean schema.
    public var effectiveRestoreMode: RestoreMode {
        restoreMode ?? (restoreRunningCommand == true ? .rerun : .none)
    }

    /// Converts the legacy boolean in memory. Saving after this writes only the new enum key.
    public mutating func migrateRestoreMode() {
        restoreMode = effectiveRestoreMode
        restoreRunningCommand = nil
    }

    /// The hidden chrome elements, unknown (future-written) raw names dropped. The single read point.
    public var resolvedHiddenInterfaceElements: Set<InterfaceElement> {
        let hidden = Set((hiddenInterfaceElements ?? []).compactMap(InterfaceElement.init(rawValue:)))
        let shown = Set((shownInterfaceElements ?? []).compactMap(InterfaceElement.init(rawValue:)))
        return Set(InterfaceElement.allCases.filter { $0.hiddenByDefault ? !shown.contains($0) : hidden.contains($0) })
    }

    /// Whether a chrome element is hidden; an element absent from both persisted lists is at its default.
    public func isInterfaceElementHidden(_ element: InterfaceElement) -> Bool {
        resolvedHiddenInterfaceElements.contains(element)
    }

    /// The resolved titlebar row state: the explicit `toolbarMode` when a KNOWN raw value, else the legacy
    /// `compactToolbar` mapping. The single read point.
    public var effectiveToolbarMode: ToolbarMode {
        toolbarMode.flatMap(ToolbarMode.init(rawValue:)) ?? (compactToolbar == false ? .normal : .compact)
    }

    /// The window and the mute wash must agree on whether the backing is opaque.
    public static func windowReducesTransparency(system: Bool, ignoring: Bool) -> Bool {
        system && !ignoring
    }

    /// effectiveSessionInfoDisplay is the explicit `sessionInfoDisplay` when a KNOWN raw value, else `always`.
    public var effectiveSessionInfoDisplay: SessionInfoDisplay {
        sessionInfoDisplay.flatMap(SessionInfoDisplay.init(rawValue:)) ?? .always
    }

    /// effectiveSnoozeWakeMode is the explicit `snoozeWakeMode` when a KNOWN raw value, else quiet.
    public var effectiveSnoozeWakeMode: SnoozeWakeMode {
        snoozeWakeMode.flatMap(SnoozeWakeMode.init(rawValue:)) ?? .quiet
    }

    /// The resolved flagged-view layout: the explicit `flaggedViewLayout` when a KNOWN raw value, else `flat`.
    public var effectiveFlaggedViewLayout: FlaggedViewLayout {
        flaggedViewLayout.flatMap(FlaggedViewLayout.init(rawValue:)) ?? .flat
    }

    /// The resolved keyboard layout lock mode: the explicit `inputSourceMode` when a KNOWN raw value, else `lock`.
    public var effectiveInputSourceMode: InputSourceMode {
        inputSourceMode.flatMap(InputSourceMode.init(rawValue:)) ?? .lock
    }

    /// The resolved link-open mode: the explicit `linkOpenMode` when a KNOWN raw value, else `browser`.
    public var effectiveLinkOpenMode: LinkOpenMode {
        linkOpenMode.flatMap(LinkOpenMode.init(rawValue:)) ?? .browser
    }

    /// effectiveHtmlOverlayZoom is `htmlOverlayZoom` bounded to `HtmlZoom`'s range, the only read of the setting.
    public var effectiveHtmlOverlayZoom: Double { HtmlZoom.resolve(htmlOverlayZoom) }

    /// effectiveViewerZoom is `viewerZoom` bounded the same way.
    public var effectiveViewerZoom: Double { HtmlZoom.resolve(viewerZoom) }

    public var effectiveFileListWidth: Double { min(max(fileListWidth ?? 230, 140), 1200) }

    /// The resolved status-reset mode: the explicit `statusReset` when a KNOWN raw value, else `firstKey`.
    public var effectiveStatusReset: StatusReset {
        statusReset.flatMap(StatusReset.init(rawValue:)) ?? .firstKey
    }

    /// effectiveBadgeReset resolves `badgeReset`, an unknown raw value to `firstKey`.
    public var effectiveBadgeReset: StatusReset {
        badgeReset.flatMap(StatusReset.init(rawValue:)) ?? .firstKey
    }

    /// The resolved Dock-bounce mode: the explicit `dockBounce` when a KNOWN raw value, else `off`. The
    /// single read point.
    public var effectiveDockBounce: DockBounce {
        dockBounce.flatMap(DockBounce.init(rawValue:)) ?? .off
    }

    public var effectiveNewSessionPlacement: NewSessionPlacement {
        newSessionPlacement.flatMap(NewSessionPlacement.init(rawValue:)) ?? .end
    }

    /// The resolved cursor shape, or nil when unset OR when the stored raw name is one this version does
    /// not offer — a future shape, or a `block_hollow` written by hand. The single read point, so an
    /// unoffered value falls back to the config chain rather than being emitted from here.
    public var effectiveCursorStyle: CursorStyle? {
        cursorStyle.flatMap(CursorStyle.init(rawValue:))
    }

    /// The resolved glyph silhouette for one agent status: the configured raw name when a KNOWN
    /// `StatusShape`, else nil (the default plain circle). `idle` renders no glyph and has no shape. The
    /// single read point.
    public func effectiveStatusShape(for status: AgentStatus) -> StatusShape? {
        let raw: String?
        switch status {
        case .active: raw = activeStatusShape
        case .blocked: raw = blockedStatusShape
        case .completed: raw = completedStatusShape
        case .idle: return nil
        }
        return raw.flatMap(StatusShape.init(rawValue:))
    }

    /// statusColorHex is the configured color for one agent status, trimmed; nil for the default and for a
    /// value that is not a hex color.
    public func statusColorHex(for status: AgentStatus) -> String? {
        let stored: String? = switch status {
        case .active: activeStatusColorHex
        case .blocked: blockedStatusColorHex
        case .completed: completedStatusColorHex
        case .idle: nil
        }
        guard let hex = stored?.trimmingCharacters(in: .whitespaces), WatermarkConfig.isValidColorHex(hex) else { return nil }
        return hex
    }

    /// The working directory a new session opens in, resolving `newSessionDirectory` against the supplied
    /// `currentSessionCwd` (the focused-pane cwd of `AppStore.newSessionDirectorySource`) and home.
    /// An unknown/nil mode, a blank `currentSessionCwd`, or a blank custom path all fall back to home.
    /// Host-free so `AppActions` and the tests share one resolution.
    public func resolveNewSessionCwd(currentSessionCwd: String?, home: String) -> String {
        switch NewSessionDirectory(rawValue: newSessionDirectory ?? "") ?? .home {
        case .home:
            return home
        case .currentSession:
            guard let cwd = currentSessionCwd, !cwd.isEmpty else { return home }
            return cwd
        case .custom:
            guard let dir = newSessionCustomDirectory, !dir.isEmpty else { return home }
            return dir
        }
    }

    /// remoteNewSessionCwd is the directory a new session in a remote window asks its server for, nil for the
    /// server's default: the current row's directory and a custom directory are sent as they are, and home is the
    /// server account's own.
    public func remoteNewSessionCwd(currentSessionCwd: String?) -> String? {
        let cwd: String? = switch NewSessionDirectory(rawValue: newSessionDirectory ?? "") ?? .home {
        case .home: nil
        case .currentSession: currentSessionCwd
        case .custom: newSessionCustomDirectory
        }
        return cwd?.isEmpty == false ? cwd : nil
    }

    /// The SwiftUI overlay opacity for an inactive-pane mute strength, clamped and scaled by 0.08 (the
    /// default 5 → 0.4). The overlay is the terminal background color, so a higher opacity blends the
    /// pane's text further toward the background while leaving background pixels unchanged.
    public static func muteOpacity(strength: Int) -> Double {
        Double(min(10, max(0, strength))) * 0.08
    }

    /// The signed sidebar background shift, clamped and measured from the neutral center 5, so the
    /// endpoints are -0.30 (full lighten) and +0.30 (full darken). Positive darkens with a black wash,
    /// negative lightens with a white one; the magnitude is the wash opacity, composited over the window
    /// background by `WindowContentView.sidebarTintWash`.
    public static func sidebarShiftAmount(strength: Int) -> Double {
        Double(min(10, max(0, strength)) - 5) * 0.06
    }

    /// sidebarShifted is an sRGB color component (0...1) of the terminal background as the sidebar shows it,
    /// under the wash `shiftAmount` stands for.
    public static func sidebarShifted(_ component: Double, by shiftAmount: Double) -> Double {
        let opacity = min(1, abs(shiftAmount))
        return component * (1 - opacity) + (shiftAmount < 0 ? opacity : 0)
    }

    /// Bounds a raw sidebar row-text point size to `sidebarFontSizeRange`, so a stray persisted or
    /// out-of-range value can't produce a degenerate row.
    public static func clampSidebarFontSize(_ size: Double) -> Double {
        min(sidebarFontSizeRange.upperBound, max(sidebarFontSizeRange.lowerBound, size))
    }

    /// Bounds a raw palette/switcher point size to `interfaceFontSizeRange`.
    public static func clampInterfaceFontSize(_ size: Double) -> Double {
        min(interfaceFontSizeRange.upperBound, max(interfaceFontSizeRange.lowerBound, size))
    }

    /// The resolved quick-terminal share, or nil for the built-in size. The single read point, and the one
    /// the Settings picker binds: a stored value outside `QuickTerminalMetrics.sizePercentChoices` — hand
    /// edited, or written by a later version offering more of them — resolves to nil rather than being
    /// applied, so the picker can never show blank while the panel uses a size it has no row for.
    /// `panelSize` clamps its own argument as well; that guards a direct caller, this owns the setting.
    public var effectiveQuickTerminalSizePercent: Int? {
        guard let quickTerminalSizePercent,
              QuickTerminalMetrics.sizePercentChoices.contains(quickTerminalSizePercent) else { return nil }
        return quickTerminalSizePercent
    }

    /// effectiveMacIdleMinutes is the inactivity timer, nil for none, which a stored value outside
    /// `MacActivity.idleChoices` also resolves to.
    public var effectiveMacIdleMinutes: Int? {
        guard let macIdleMinutes, MacActivity.idleChoices.contains(macIdleMinutes) else { return nil }
        return macIdleMinutes
    }

    /// The resolved sidebar row-text size, clamped. The single read point.
    public var effectiveSidebarFontSize: Double {
        Self.clampSidebarFontSize(sidebarFontSize ?? Self.defaultSidebarFontSize)
    }

    /// The resolved palette/switcher text size, clamped. The single read point.
    public var effectiveInterfaceFontSize: Double {
        Self.clampInterfaceFontSize(interfaceFontSize ?? Self.defaultInterfaceFontSize)
    }

    /// The resolved sidebar density: the explicit `sidebarDensity` when a KNOWN raw value, else `standard`.
    public var effectiveSidebarDensity: SidebarDensity {
        sidebarDensity.flatMap(SidebarDensity.init(rawValue:)) ?? .standard
    }

    /// effectiveSidebarWorkspaceWeight is the weight the sidebar draws: medium for nil or an unknown raw value.
    public var effectiveSidebarWorkspaceWeight: SidebarWorkspaceWeight {
        sidebarWorkspaceWeight.flatMap(SidebarWorkspaceWeight.init(rawValue:)) ?? .medium
    }

    /// The outline row height: the clamped point size plus the density's vertical padding, so the default
    /// 13pt maps to a 28pt row (23pt compact). The row icon and status glyph keep their fixed 16pt.
    public static func sidebarRowHeight(fontSize: Double, density: SidebarDensity = .standard) -> Double {
        clampSidebarFontSize(fontSize).rounded() + density.rowPadding
    }

    /// The theme name that renders for the given appearance, the dark slot falling back to `theme`. Used
    /// only by the theme-palette badge/selection — emission composes the raw dual and lets ghostty pick
    /// the side.
    public func activeTheme(isDark: Bool) -> String? {
        guard followSystemAppearance == true else { return theme }
        return isDark ? (darkTheme ?? theme) : theme
    }

    /// The `key = value` lines for the set fields, for a file loaded via `ghostty_config_load_file`; unset
    /// or blank fields are omitted. Values are written raw — ghostty takes the whole line remainder as the
    /// value, so names with spaces (`3024 Night`, `SF Mono`) are NOT quoted; quotes would become part of
    /// the value.
    public func ghosttyConfigLines() -> [String] {
        var lines: [String] = []
        if let fontFamily, !fontFamily.isEmpty { lines.append("font-family = \(fontFamily)") }
        if let fontSize { lines.append("font-size = \(Self.format(fontSize))") }
        // when following, emit ghostty's dual conditional RAW and let libghostty resolve the active side
        // on a color-scheme change (it records the new state and asks the host to re-feed the config,
        // which the reload path does). no appearance input here — ghostty owns the switch.
        let light = theme.flatMap { $0.isEmpty ? nil : $0 }
        let dark = darkTheme.flatMap { $0.isEmpty ? nil : $0 }
        if followSystemAppearance == true, let light, let dark {
            lines.append("theme = light:\(light),dark:\(dark)")
        } else if let single = light ?? dark {
            lines.append("theme = \(single)")
        }
        // emitted only when picked, so everyone who never opens the picker keeps the bundled block — and
        // their own ghostty.conf `cursor-style` — exactly as before.
        if let cursorStyle = effectiveCursorStyle { lines.append("cursor-style = \(cursorStyle.rawValue)") }
        // both explicit values are emitted; nil is the third state, which emits nothing and leaves DEC
        // mode 12 able to drive the blink.
        if let cursorBlink { lines.append("cursor-style-blink = \(cursorBlink)") }
        // a translucent window composites its tint at the AppKit level, so the renderer must draw fully
        // transparent or the surface and the window stack two tints. at full opacity (or unset) it is
        // omitted and ghostty paints its own background.
        if let backgroundOpacity, backgroundOpacity < 1 { lines.append("background-opacity = 0") }
        // always 0: the window draws its own blur, and a `macos-glass-*` value from an earlier layer would
        // zero the surface alpha even at full opacity, hiding a session's background color.
        lines.append("background-blur = 0")
        // always emitted (nil = agterm's 3), so the default speed wins over ghostty's per-device defaults
        // (discrete 3 / precision 1). a bare value sets both the wheel and the trackpad.
        lines.append("mouse-scroll-multiplier = \(Self.format(mouseScrollMultiplier ?? 3))")
        // always emitted (nil = on); off emits `ignore` to hard-disable it. the settings conf loads last,
        // so this wins over a `right-click-action` in the user's own ghostty.conf.
        lines.append("right-click-action = \((rightClickPaste ?? true) ? "paste" : "ignore")")
        return lines
    }

    /// Integer sizes render without a trailing `.0` (`14`, not `14.0`); fractional sizes keep it.
    private static func format(_ size: Double) -> String {
        size == size.rounded() ? String(Int(size)) : String(size)
    }
}
