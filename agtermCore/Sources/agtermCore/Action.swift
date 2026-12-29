/// A command shared by menus, key bindings and the action palette. Bindable cases use the
/// spelling accepted by keymap.conf. The palette has its own presentation order.
public enum Action: String, CaseIterable, Sendable {
    case newWindow = "new_window", renameWindow = "rename_window", deleteWindow = "delete_window"
    case previousWindow = "previous_window", nextWindow = "next_window"
    case newWorkspace = "new_workspace", renameWorkspace = "rename_workspace", deleteWorkspace = "delete_workspace"
    case newSession = "new_session", newRootSession = "new_root_session", openDirectory = "open_directory"
    case renameSession = "rename_session"
    case duplicateSession = "duplicate_session", newCompanion = "new_companion", duplicateCompanion = "duplicate_companion",
         convertCompanion = "convert_companion"
    case closeSession = "close_session", reopenRecent = "reopen_recent", undoClose = "undo_close", clearStatus = "clear_status"
    case increaseFontSize = "increase_font_size", decreaseFontSize = "decrease_font_size", resetFontSize = "reset_font_size"
    case toggleSplit = "toggle_split", toggleHorizontalSplit = "toggle_horizontal_split"
    case toggleScratch = "toggle_scratch", toggleTerminalZoom = "toggle_terminal_zoom", toggleOverlay = "toggle_overlay"
    case reloadPage = "reload_page"
    case openFiles = "open_files"
    case toggleSearch = "toggle_search"
    case toggleSidebar = "toggle_sidebar", selectTheme = "select_theme", toggleFullscreen = "toggle_fullscreen"
    case toggleFlaggedView = "toggle_flagged_view", toggleFlag = "toggle_flag", focusWorkspace = "focus_workspace"
    case toggleWorkspaceFilter = "toggle_workspace_filter"
    case previousWorkspace = "previous_workspace", nextWorkspace = "next_workspace"
    case toggleWorkspaceCollapse = "toggle_workspace_collapse"
    case focusLeftPane = "focus_left_pane", focusRightPane = "focus_right_pane"
    case previousSession = "previous_session", nextSession = "next_session"
    case previousVisibleSession = "previous_visible_session", nextVisibleSession = "next_visible_session"
    case previousAttentionSession = "previous_attention_session", nextAttentionSession = "next_attention_session"
    case firstSession = "first_session", lastSession = "last_session"
    case sessionBack = "session_back", sessionForward = "session_forward"
    case quickTerminal = "quick_terminal", sessionPalette = "session_palette", commandPalette = "command_palette"
    case customCommandPalette = "custom_command_palette", showAttention = "show_attention"
    case dashboard = "dashboard"
    case attachRemote = "attach_remote", openRemoteWindow = "open_remote_window", detachedSessions = "detached_sessions"
    case newRemoteSession = "new_remote_session", attachRemoteAttention = "attach_remote_attention"
    case editFlaggedSessions = "edit_flagged_sessions", editFocusedWorkspaces = "edit_focused_workspaces"
    case snooze1h = "snooze_1h", snooze4h = "snooze_4h", snooze8h = "snooze_8h", snooze1d = "snooze_1d", snooze2d = "snooze_2d",
         snooze1w = "snooze_1w", goToSnoozed = "go_to_snoozed"

    case closeSplit, swapPanes, editKeymap, reloadKeymap, editHooks
    case reloadHooks, editGhosttyConfig, reloadConfig, editRemotes, clearFlagged
    case clearFocus, addWorkspaceToFocus, expandWorkspaces, collapseWorkspaces

    /// Order used by the starter config and keymap.list, including actions without a default.
    public static let bindable = allCases.filter(\.isBindable)

    /// Whether keymap.conf accepts the action. No default: once released, a name accepted by mistake cannot be
    /// taken back without breaking users' files.
    public var isBindable: Bool {
        switch self {
        case .closeSplit, .swapPanes, .editKeymap, .reloadKeymap, .editHooks, .reloadHooks,
             .editGhosttyConfig, .reloadConfig, .editRemotes, .clearFlagged, .clearFocus, .addWorkspaceToFocus,
             .expandWorkspaces, .collapseWorkspaces:
            false
        case .newWindow, .renameWindow, .deleteWindow, .previousWindow, .nextWindow,
             .newWorkspace, .renameWorkspace, .deleteWorkspace,
             .newSession, .newRootSession, .openDirectory, .renameSession,
             .duplicateSession, .newCompanion, .duplicateCompanion, .convertCompanion,
             .closeSession, .reopenRecent, .undoClose, .clearStatus,
             .increaseFontSize, .decreaseFontSize, .resetFontSize,
             .toggleSplit, .toggleHorizontalSplit, .toggleScratch, .toggleTerminalZoom, .toggleOverlay,
             .reloadPage, .openFiles, .toggleSearch, .toggleSidebar, .selectTheme, .toggleFullscreen,
             .toggleFlaggedView, .toggleFlag, .focusWorkspace, .toggleWorkspaceFilter,
             .previousWorkspace, .nextWorkspace, .toggleWorkspaceCollapse, .focusLeftPane, .focusRightPane,
             .previousSession, .nextSession, .previousVisibleSession, .nextVisibleSession,
             .previousAttentionSession, .nextAttentionSession,
             .firstSession, .lastSession, .sessionBack, .sessionForward,
             .quickTerminal, .sessionPalette, .commandPalette, .customCommandPalette, .showAttention, .dashboard,
             .attachRemote, .openRemoteWindow, .detachedSessions, .newRemoteSession, .attachRemoteAttention,
             .editFlaggedSessions, .editFocusedWorkspaces,
             .snooze1h, .snooze4h, .snooze8h, .snooze1d, .snooze2d, .snooze1w, .goToSnoozed:
            true
        }
    }

    /// Whether a direct shortcut can repeat while held. Leader sequences use their own --repeat flag.
    public var isRepeatable: Bool {
        switch self {
        case .previousSession, .nextSession, .previousVisibleSession, .nextVisibleSession,
             .previousAttentionSession, .nextAttentionSession,
             .previousWorkspace, .nextWorkspace, .previousWindow, .nextWindow,
             .sessionBack, .sessionForward, .increaseFontSize, .decreaseFontSize:
            true
        default:
            false
        }
    }

    /// A bindable action can have no shipped shortcut and still accept a user mapping.
    public var defaultChord: Chord? {
        switch self {
        case .newWindow: return Chord(mods: [.command, .option], key: "n")
        case .newWorkspace: return Chord(mods: [.command, .shift], key: "n")
        case .newSession: return Chord(mods: [.command], key: "n")
        case .openDirectory: return Chord(mods: [.command], key: "o")
        case .closeSession: return Chord(mods: [.command], key: "w")
        case .reopenRecent: return Chord(mods: [.command, .shift], key: "t")
        case .undoClose: return Chord(mods: [.command], key: "z")
        case .increaseFontSize: return Chord(mods: [.command], key: "+")
        case .decreaseFontSize: return Chord(mods: [.command], key: "-")
        case .resetFontSize: return Chord(mods: [.command], key: "0")
        case .toggleSplit: return Chord(mods: [.command], key: "d")
        case .toggleHorizontalSplit: return Chord(mods: [.command, .shift], key: "d")
        case .toggleScratch: return Chord(mods: [.command], key: "j")
        // shadows libghostty's default write_screen_file:paste, as ⌘J shadows its scroll_to_selection
        case .toggleOverlay: return Chord(mods: [.command, .shift], key: "j")
        case .reloadPage: return Chord(mods: [.command], key: "r")
        case .toggleTerminalZoom: return Chord(mods: [.command, .shift], key: "return")
        case .toggleSearch: return Chord(mods: [.command], key: "f")
        case .toggleSidebar: return Chord(mods: [.command, .control], key: "s")
        case .toggleFullscreen: return Chord(mods: [.command, .control], key: "f")
        case .toggleFlag: return Chord(mods: [.command, .shift], key: "f")
        case .quickTerminal: return Chord(mods: [.control], key: "`")
        case .sessionPalette: return Chord(mods: [.control], key: "p")
        case .commandPalette: return Chord(mods: [.control, .shift], key: "p")
        case .customCommandPalette: return Chord(mods: [.control, .shift], key: "o")
        case .showAttention: return Chord(mods: [.control, .shift], key: "i")
        case .dashboard: return Chord(mods: [.command, .shift], key: "g")
        case .attachRemote: return Chord(mods: [.command, .shift], key: "r")
        case .attachRemoteAttention: return Chord(mods: [.command, .option, .shift], key: "r")
        case .focusLeftPane: return Chord(mods: [.command, .option], key: "left")
        case .focusRightPane: return Chord(mods: [.command, .option], key: "right")
        case .previousSession: return Chord(mods: [.command, .option], key: "up")
        case .nextSession: return Chord(mods: [.command, .option], key: "down")
        case .previousAttentionSession: return Chord(mods: [.control, .option], key: "up")
        case .nextAttentionSession: return Chord(mods: [.control, .option], key: "down")
        case .sessionBack: return Chord(mods: [.command], key: "[")
        case .sessionForward: return Chord(mods: [.command], key: "]")
        case .closeSplit, .swapPanes, .editKeymap, .reloadKeymap, .editHooks, .reloadHooks,
             .editGhosttyConfig, .reloadConfig, .editRemotes, .clearFlagged, .clearFocus, .addWorkspaceToFocus,
             .expandWorkspaces, .collapseWorkspaces,
             .renameWindow, .deleteWindow, .renameWorkspace, .deleteWorkspace, .renameSession, .duplicateSession, .newCompanion, .duplicateCompanion, .convertCompanion,
             .clearStatus, .previousVisibleSession, .nextVisibleSession, .firstSession, .lastSession, .selectTheme, .toggleFlaggedView, .focusWorkspace,
             .toggleWorkspaceFilter, .previousWorkspace, .nextWorkspace, .toggleWorkspaceCollapse,
             .previousWindow, .nextWindow, .editFlaggedSessions, .editFocusedWorkspaces, .openRemoteWindow, .detachedSessions,
             .newRemoteSession, .newRootSession, .openFiles,
             .snooze1h, .snooze4h, .snooze8h, .snooze1d, .snooze2d, .snooze1w, .goToSnoozed:
            return nil
        }
    }
}
