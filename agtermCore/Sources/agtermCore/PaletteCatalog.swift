/// The UI facts behind `PaletteCommand.isVisible(in:)` (which rows are relevant at all) and
/// `isEnabled(in:)` (which of them can run right now).
public struct PaletteContext: Sendable, Equatable {
    public let canRemoveWorkspace: Bool
    public let hasFlaggedSessions: Bool
    public let sidebarShowsWorkspaceTree: Bool
    /// Whether the sidebar has workspace ROWS to fold: the ordinary tree, or flagged mode under the tree
    /// layout. Wider than `sidebarShowsWorkspaceTree`, which workspace stepping still keys on. An init call
    /// that omits it takes `sidebarShowsWorkspaceTree`, so a caller with no flagged tree keeps its fold commands.
    public let sidebarShowsWorkspaceRows: Bool
    /// sidebarShowsFlaggedOnly is whether the sidebar shows less than the ordinary tree, the flagged view or a projection,
    /// so the flagged toggle reads Show All Sessions and leads back to the tree.
    public let sidebarShowsFlaggedOnly: Bool
    public let activeSessionFlagged: Bool
    /// Whether ANY workspace is MARKED in the focus set — membership, NOT whether the filter is applied
    /// (`workspaceFilter`): the marked set is what Clear Focus empties and Toggle Workspace Filter applies.
    public let hasMarkedWorkspaces: Bool
    /// Whether the CURRENT workspace is already marked, so "Add Workspace to Focus" can hide instead of
    /// offering a silent no-op (the sidebar row's item has a clicked row and flips to "Remove from Focus").
    /// The ONLY term that entry keys on, matching the View-menu twin — marking is offered in either mode.
    public let activeWorkspaceMarked: Bool
    /// Whether the CURRENT workspace's sidebar subtree is folded, so the collapse toggle can name what the
    /// keystroke will do. `AppStore.isCurrentWorkspaceCollapsed`: what the ROW shows, deliberately not the
    /// persisted `!isExpanded` the `collapsed` tree read-back reports.
    public let activeWorkspaceCollapsed: Bool
    /// Whether more than one workspace is visible, i.e. whether a workspace step has anywhere to go.
    /// `navigateWorkspace` no-ops below that, so without this term the menu item and the mapped key stay
    /// live while provably doing nothing.
    public let canStepWorkspaces: Bool
    /// Whether more than one window is OPEN, i.e. whether a window step has anywhere to go. `WindowLibrary`,
    /// not the store: window stepping is app-global, so this is the one term here that outlives the frontmost
    /// window's own state.
    public let canStepWindows: Bool
    /// Whether Back/Forward has a reachable target in the frontmost window's history (`AppStore.canNavigateHistory`).
    public let canGoBack: Bool
    public let canGoForward: Bool
    public let activeSessionHasSplit: Bool
    public let activeSplitAxis: SplitAxis?
    public let hasPendingClose: Bool
    public let hasRecentClosed: Bool
    /// Whether the frontmost window has an active session at all.
    public let hasActiveSession: Bool
    /// Whether attention navigation walks every open window, so an empty frontmost window can still step.
    public let attentionNavigationAcrossWindows: Bool
    /// hasSessions includes sessions created without selecting one.
    public let hasSessions: Bool
    /// Whether it has a current workspace — nil only with no store, since a window always keeps one.
    public let hasCurrentWorkspace: Bool
    /// hasRemotes is whether `remotes.conf` lists a machine to attach from.
    public let hasRemotes: Bool
    public let terminalZoomActive: Bool
    public let dashboardOpen: Bool
    /// hasDashboardContent says the MRU grid has a recent terminal session in scope to open over.
    /// defaults to true to keep Dashboard enabled for callers without recency information.
    public let hasDashboardContent: Bool
    /// pickerActive covers either a control picker or an ask dialog in the window.
    public let pickerActive: Bool
    /// activeSessionHasOverlay says the active session holds a program or page that can be hidden or shown.
    public let activeSessionHasOverlay: Bool
    /// activeSessionShowsPage says the active session shows a page that takes the reload chord (`Session.reloadablePage`).
    public let activeSessionShowsPage: Bool
    /// activeSessionIsPage says the active session is a page session, which has no terminal.
    public let activeSessionIsPage: Bool
    /// activeSessionIsCompanion says the active session already sits under a parent.
    public let activeSessionIsCompanion: Bool
    /// activeSessionIsRemote says the active session is attached from another Mac.
    public let activeSessionIsRemote: Bool

    /// remoteWindow is whether the frontmost window mirrors a server, whose rows change only on that server.
    public let remoteWindow: Bool
    /// remoteConnected is whether that server can be asked now; false for a local window too.
    public let remoteConnected: Bool
    /// remoteHasDetached is whether that window has a detached session or workspace to reattach.
    public let remoteHasDetached: Bool
    /// marksBlocked is whether flag changes are its server's and it cannot be asked now.
    public let marksBlocked: Bool
    /// activeWorkspaceIsRoot is whether new sessions land in the root, which no workspace-only command acts on.
    public let activeWorkspaceIsRoot: Bool
    /// hasRootWorkspace is whether the window has a root container, empty or not; a server window's catalog may mark none.
    public let hasRootWorkspace: Bool
    /// hasSnoozed is whether any open window holds a snoozed session.
    public let hasSnoozed: Bool
    /// hasNavigableSessions is whether session navigation has somewhere to land, which a snooze can leave true with
    /// nothing selected.
    public let hasNavigableSessions: Bool
    /// focusNoun is what the focus commands name.
    public var focusNoun: String { activeWorkspaceIsRoot ? ControlWorkspaceNode.rootLabel : "Workspace" }
    /// Any cover over the deck. Behind it a keystroke or a menu pick must not mutate what it hides, so all
    /// but a handful of commands go dead; `PaletteCommand.isEnabled(in:)` owns which.
    public var modalActive: Bool { terminalZoomActive || dashboardOpen || pickerActive }

    public init(canRemoveWorkspace: Bool = false,
                hasFlaggedSessions: Bool = false,
                sidebarShowsWorkspaceTree: Bool = false, sidebarShowsWorkspaceRows: Bool? = nil,
                sidebarShowsFlaggedOnly: Bool = false,
                activeSessionFlagged: Bool = false,
                hasMarkedWorkspaces: Bool = false,
                activeWorkspaceMarked: Bool = false,
                activeWorkspaceCollapsed: Bool = false,
                canStepWorkspaces: Bool = false,
                canStepWindows: Bool = false,
                canGoBack: Bool = false,
                canGoForward: Bool = false,
                activeSessionHasSplit: Bool = false,
                activeSplitAxis: SplitAxis? = nil,
                hasPendingClose: Bool = false,
                hasRecentClosed: Bool = false,
                hasActiveSession: Bool = false,
                attentionNavigationAcrossWindows: Bool = false,
                hasSessions: Bool = false,
                hasCurrentWorkspace: Bool = false,
                hasRemotes: Bool = false,
                terminalZoomActive: Bool = false,
                dashboardOpen: Bool = false,
                hasDashboardContent: Bool = true,
                pickerActive: Bool = false,
                activeSessionHasOverlay: Bool = false,
                activeSessionShowsPage: Bool = false,
                activeSessionIsPage: Bool = false,
                activeSessionIsCompanion: Bool = false,
                activeSessionIsRemote: Bool = false,
                remoteWindow: Bool = false,
                remoteConnected: Bool = false,
                remoteHasDetached: Bool = false,
                marksBlocked: Bool = false,
                activeWorkspaceIsRoot: Bool = false,
                hasRootWorkspace: Bool = false,
                hasSnoozed: Bool = false,
                hasNavigableSessions: Bool = false) {
        self.hasSnoozed = hasSnoozed
        self.hasNavigableSessions = hasNavigableSessions
        self.activeSessionIsPage = activeSessionIsPage
        self.activeSessionIsCompanion = activeSessionIsCompanion
        self.activeSessionIsRemote = activeSessionIsRemote
        self.remoteWindow = remoteWindow
        self.remoteConnected = remoteConnected
        self.remoteHasDetached = remoteHasDetached
        self.marksBlocked = marksBlocked
        self.activeWorkspaceIsRoot = activeWorkspaceIsRoot
        self.hasRootWorkspace = hasRootWorkspace
        self.canRemoveWorkspace = canRemoveWorkspace
        self.hasFlaggedSessions = hasFlaggedSessions
        self.sidebarShowsWorkspaceTree = sidebarShowsWorkspaceTree
        self.sidebarShowsWorkspaceRows = sidebarShowsWorkspaceRows ?? sidebarShowsWorkspaceTree
        self.sidebarShowsFlaggedOnly = sidebarShowsFlaggedOnly
        self.activeSessionFlagged = activeSessionFlagged
        self.hasMarkedWorkspaces = hasMarkedWorkspaces
        self.activeWorkspaceMarked = activeWorkspaceMarked
        self.activeWorkspaceCollapsed = activeWorkspaceCollapsed
        self.canStepWorkspaces = canStepWorkspaces
        self.canStepWindows = canStepWindows
        self.canGoBack = canGoBack
        self.canGoForward = canGoForward
        self.activeSessionHasSplit = activeSessionHasSplit
        self.activeSplitAxis = activeSplitAxis
        self.hasPendingClose = hasPendingClose
        self.hasRecentClosed = hasRecentClosed
        self.hasActiveSession = hasActiveSession
        self.attentionNavigationAcrossWindows = attentionNavigationAcrossWindows
        self.hasSessions = hasSessions
        self.hasCurrentWorkspace = hasCurrentWorkspace
        self.hasRemotes = hasRemotes
        self.terminalZoomActive = terminalZoomActive
        self.dashboardOpen = dashboardOpen
        self.hasDashboardContent = hasDashboardContent
        self.pickerActive = pickerActive
        self.activeSessionHasOverlay = activeSessionHasOverlay
        self.activeSessionShowsPage = activeSessionShowsPage
    }
}

/// Static action-palette rows, in the same order the macOS palette presents them before dynamic rows.
public enum PaletteCommand: String, CaseIterable, Sendable {
    case newSession, newRootSession, newWorkspace, openDirectory
    case renameSession, duplicateSession, newCompanion, duplicateCompanion, convertCompanion, renameWorkspace, closeSession, reopenRecent, undoClose, clearStatus
    case previousSession, nextSession, previousAttentionSession, nextAttentionSession
    case previousWorkspace, nextWorkspace
    case previousWindow, nextWindow
    case firstSession, lastSession, sessionBack, sessionForward, showAttention
    case toggleSplit, toggleHorizontalSplit, closeSplit, swapPanes, toggleScratch, toggleOverlay, reloadPage, toggleTerminalZoom
    case toggleSidebar, toggleFlag, focusWorkspace
    case find, quickTerminal, dashboard, toggleFullscreen
    case increaseFontSize, decreaseFontSize, resetFontSize, selectTheme
    case attachRemote, attachRemoteAttention, openRemoteWindow, detachedSessions, newRemoteSession
    case editKeymap, reloadKeymap, editHooks, reloadHooks, editGhosttyConfig, reloadConfig, editRemotes
    case deleteWorkspace, toggleFlaggedView, clearFlagged, editFlaggedSessions, clearFocus, editFocusedWorkspaces
    case addWorkspaceToFocus, toggleWorkspaceFilter
    case expandWorkspaces, collapseWorkspaces, toggleWorkspaceCollapse, focusLeftPane, focusRightPane
    case snooze1h, snooze4h, snooze8h, snooze1d, snooze2d, snooze1w, goToSnoozed

    /// Whether the command can RUN right now — the single owner of menu enablement, read by the menu item's
    /// `.disabled(…)`, by the palette row (which stays listed but renders inert) and by the key monitor's
    /// `AppActions.perform(_:in:)`, so a built-in's menu chord and its `keymap.conf` alternatives cannot
    /// diverge. Relevance, then the modal cover, then the presence terms.
    public func isEnabled(in context: PaletteContext) -> Bool {
        guard isVisible(in: context), !isCoveredByModal(context) else { return false }
        if context.activeSessionIsPage, Self.terminalOnly.contains(self) { return false }
        if context.remoteWindow, Self.localOnly.contains(self) { return false }
        if context.remoteWindow, !context.remoteConnected, Self.sentToServer.contains(self) { return false }
        if context.marksBlocked, self == .toggleFlag || self == .clearFlagged { return false }
        switch self {
        case .renameSession, .duplicateSession, .clearStatus, .toggleFlag, .toggleSplit,
             .toggleHorizontalSplit, .toggleScratch,
             .find, .snooze1h, .snooze4h, .snooze8h, .snooze1d, .snooze2d, .snooze1w:
            return context.hasActiveSession
        case .previousSession, .nextSession, .firstSession, .lastSession:
            return context.hasActiveSession || context.hasNavigableSessions
        case .goToSnoozed:
            return context.hasSnoozed
        case .previousAttentionSession, .nextAttentionSession:
            return context.hasActiveSession || context.hasNavigableSessions || context.attentionNavigationAcrossWindows
        case .newCompanion, .duplicateCompanion:
            return context.hasActiveSession
        case .editKeymap, .editHooks, .editGhosttyConfig, .editRemotes:
            // the editor opens as an overlay over the active session, so a window with none has nowhere to show it
            return context.hasActiveSession
        case .convertCompanion:
            // a remote row is converted where it runs: by its server or by the host it was attached from
            return context.hasActiveSession && !context.activeSessionIsCompanion
        case .swapPanes:
            return context.hasActiveSession && context.activeSessionHasSplit
        case .toggleOverlay:
            return context.hasActiveSession && context.activeSessionHasOverlay
        case .reloadPage:
            return context.hasActiveSession && context.activeSessionShowsPage
        case .renameWorkspace, .toggleWorkspaceCollapse:
            return context.hasCurrentWorkspace && !context.activeWorkspaceIsRoot
        case .deleteWorkspace:
            return !context.activeWorkspaceIsRoot
        case .focusWorkspace, .addWorkspaceToFocus, .editFocusedWorkspaces:
            return context.hasCurrentWorkspace
        case .newRootSession:
            return context.hasRootWorkspace
        case .editFlaggedSessions:
            return context.hasSessions
        case .previousWorkspace, .nextWorkspace:
            // a step needs somewhere to go, so a lone visible workspace disables rather than no-ops
            return context.hasCurrentWorkspace && context.canStepWorkspaces
        case .previousWindow, .nextWindow:
            // same rule one level up: a single open window has nowhere to step to
            return context.canStepWindows
        case .sessionBack:
            return context.canGoBack
        case .sessionForward:
            return context.canGoForward
        case .attachRemote, .attachRemoteAttention, .newRemoteSession:
            return context.hasRemotes && context.hasCurrentWorkspace
        case .openRemoteWindow:
            return context.hasRemotes
        case .detachedSessions:
            return context.remoteWindow && context.remoteHasDetached
        case .dashboard:
            return context.dashboardOpen || context.hasDashboardContent
        default:
            return true
        }
    }

    /// sentToServer are the actions a remote window asks its server for; close stays, since detaching needs no server.
    private static let sentToServer: Set<PaletteCommand> = [
        .newSession, .newRootSession, .newWorkspace, .renameSession, .duplicateSession, .newCompanion, .renameWorkspace,
        .toggleSplit, .toggleHorizontalSplit, .closeSplit, .swapPanes, .toggleScratch, .duplicateCompanion, .convertCompanion,
    ]

    /// localOnly make a shell or a row on this Mac, which a remote window shows only from its server.
    private static let localOnly: Set<PaletteCommand> = [.openDirectory, .attachRemote, .attachRemoteAttention, .reopenRecent, .newRemoteSession]

    // terminal zoom stays: it exits a zoom of another session's terminal, and entering one over a page finds none
    private static let terminalOnly: Set<PaletteCommand> = [
        .toggleSplit, .toggleHorizontalSplit, .closeSplit, .swapPanes, .toggleScratch, .find,
        .focusLeftPane, .focusRightPane, .duplicateCompanion,
        .editKeymap, .editHooks, .editGhosttyConfig, .editRemotes,
    ]

    /// Whether a cover blocks the command. Most menu items mirror the whole cover; the font sizes, both
    /// reloads, terminal zoom and Close Session carry no modal term at all, and Dashboard carries every
    /// cover but its own grid, its item being that grid's escape hatch.
    private func isCoveredByModal(_ context: PaletteContext) -> Bool {
        switch self {
        case .increaseFontSize, .decreaseFontSize, .resetFontSize,
             .reloadKeymap, .reloadHooks, .reloadConfig, .toggleTerminalZoom, .closeSession:
            return false
        case .dashboard:
            return context.terminalZoomActive || context.pickerActive
        case .swapPanes:
            return context.pickerActive
        default:
            return context.modalActive
        }
    }

    /// Whether the command's row is worth listing at all. Deliberately WIDER than `isEnabled(in:)`: the
    /// palette lists Rename Session with no session open, showing it inert, while the menu item disables.
    public func isVisible(in context: PaletteContext) -> Bool {
        switch self {
        case .deleteWorkspace:
            return context.canRemoveWorkspace
        case .toggleFlaggedView:
            return context.sidebarShowsFlaggedOnly || context.hasFlaggedSessions
        case .clearFlagged:
            return context.hasFlaggedSessions
        case .clearFocus, .toggleWorkspaceFilter:
            // nothing marked means nothing to clear and nothing to filter to, and the store refuses to enable
            // an empty set — the state the bottom-bar toggle renders disabled in, so the two surfaces agree.
            return context.hasMarkedWorkspaces
        case .addWorkspaceToFocus:
            // hidden only where it would be a silent no-op: the current workspace is already a member (the
            // row menu flips to "Remove from Focus" instead, having a clicked row, while this keyless entry
            // targets `currentWorkspaceID`). NOT gated on sidebar mode — membership is model state the tree
            // applies the moment it is shown again, and every sibling is mode-agnostic: the View-menu item,
            // Focus Workspace, Toggle Workspace Filter, Clear Focus, the `focus_workspace` keybind,
            // `workspace.focus`/`workspace.filter`. the row gate belongs to expand/collapse, whose rows
            // the flat flagged list never renders.
            return !context.activeWorkspaceMarked
        case .expandWorkspaces, .collapseWorkspaces, .toggleWorkspaceCollapse:
            // these fold workspace ROWS, which the flat flagged list does not render.
            return context.sidebarShowsWorkspaceRows
        case .previousWorkspace, .nextWorkspace:
            // ordinary tree only, narrower than the row gate above: `AppStore.canStepWorkspaces` owns why.
            return context.sidebarShowsWorkspaceTree
        case .focusLeftPane, .focusRightPane, .closeSplit:
            // `hasSplit`, not `isSplit`: a hidden pane is alive and still reported, the state Close Split
            // exists for.
            return context.activeSessionHasSplit
        case .undoClose:
            return context.hasPendingClose
        case .reopenRecent:
            return context.hasRecentClosed
        default:
            return true
        }
    }

    public var title: String {
        title(in: PaletteContext())
    }

    public func title(in context: PaletteContext) -> String {
        switch self {
        case .newSession: return "New Session"
        case .newRootSession: return "New Top-Level Session"
        case .newWorkspace: return "New Workspace"
        case .openDirectory: return "Open Directory…"
        case .renameSession: return "Rename Session"
        case .duplicateSession: return "Duplicate Session"
        case .newCompanion: return "New Companion"
        case .duplicateCompanion: return "Duplicate as Companion"
        case .convertCompanion: return "Convert to Companion"
        case .renameWorkspace: return "Rename Workspace"
        case .closeSession: return "Close Session"
        case .reopenRecent: return "Reopen Last Closed Item"
        case .undoClose: return "Reopen Closed Item"
        case .clearStatus: return "Clear Status"
        case .previousSession: return "Previous Session"
        case .nextSession: return "Next Session"
        case .previousAttentionSession: return "Previous Attention Session"
        case .nextAttentionSession: return "Next Attention Session"
        case .previousWorkspace: return "Previous Workspace"
        case .nextWorkspace: return "Next Workspace"
        case .previousWindow: return "Previous Window"
        case .nextWindow: return "Next Window"
        case .firstSession: return "First Session"
        case .lastSession: return "Last Session"
        case .sessionBack: return "Back"
        case .sessionForward: return "Forward"
        case .showAttention: return "Show Attention"
        case .toggleSplit: return "Toggle Vertical Split"
        case .toggleHorizontalSplit: return "Toggle Horizontal Split"
        case .closeSplit: return "Close Split"
        case .swapPanes: return "Swap Panes"
        case .toggleScratch: return "Toggle Scratch"
        case .toggleOverlay: return "Toggle Overlays"
        case .reloadPage: return "Reload Page"
        case .toggleTerminalZoom: return "Toggle Terminal Zoom"
        case .toggleSidebar: return "Toggle Sidebar"
        case .toggleFlag: return context.activeSessionFlagged ? "Unflag Session" : "Flag Session"
        case .focusWorkspace: return "Focus \(context.focusNoun)"
        case .find: return "Find…"
        case .quickTerminal: return "Quick Terminal"
        case .dashboard: return "Dashboard"
        case .toggleFullscreen: return "Toggle Full Screen"
        case .increaseFontSize: return "Increase Font Size"
        case .decreaseFontSize: return "Decrease Font Size"
        case .resetFontSize: return "Actual Font Size"
        case .selectTheme: return "Select Theme…"
        case .attachRemote: return "Attach Remote…"
        case .attachRemoteAttention: return "Attach Remote Attention…"
        case .openRemoteWindow: return "Open Remote Window…"
        case .detachedSessions: return "Detached Sessions…"
        case .newRemoteSession: return "New Remote Session…"
        case .editKeymap: return "Edit Keymap"
        case .reloadKeymap: return "Reload Keymap"
        case .editHooks: return "Edit Hooks"
        case .reloadHooks: return "Reload Hooks"
        case .editGhosttyConfig: return "Edit ghostty.conf"
        case .reloadConfig: return "Reload Config"
        case .editRemotes: return "Edit Remotes"
        case .deleteWorkspace: return "Delete Workspace"
        case .toggleFlaggedView: return context.sidebarShowsFlaggedOnly ? "Show All Sessions" : "Show Flagged Sessions"
        case .clearFlagged: return "Clear Flagged"
        case .editFlaggedSessions: return "Edit Flagged Sessions…"
        case .clearFocus: return "Clear Focus"
        case .editFocusedWorkspaces: return "Edit Focused Workspaces…"
        case .addWorkspaceToFocus: return "Add \(context.focusNoun) to Focus"
        case .toggleWorkspaceFilter: return "Toggle Workspace Filter"
        case .expandWorkspaces: return "Expand Workspaces"
        case .collapseWorkspaces: return "Collapse Workspaces"
        case .toggleWorkspaceCollapse: return context.activeWorkspaceCollapsed ? "Expand Workspace" : "Collapse Workspace"
        case .focusLeftPane: return context.activeSplitAxis == .topBottom ? "Focus Top Pane" : "Focus Left Pane"
        case .focusRightPane: return context.activeSplitAxis == .topBottom ? "Focus Bottom Pane" : "Focus Right Pane"
        case .snooze1h, .snooze4h, .snooze8h, .snooze1d, .snooze2d, .snooze1w:
            return "Snooze for \(SessionSnooze.presetTitle(snoozePreset ?? ""))"
        case .goToSnoozed: return "Go to Snoozed…"
        }
    }

    public var builtinAction: BuiltinAction? {
        switch self {
        case .newSession: return .newSession
        case .newRootSession: return .newRootSession
        case .newWorkspace: return .newWorkspace
        case .openDirectory: return .openDirectory
        case .renameSession: return .renameSession
        case .duplicateSession: return .duplicateSession
        case .newCompanion: return .newCompanion
        case .duplicateCompanion: return .duplicateCompanion
        case .convertCompanion: return .convertCompanion
        case .renameWorkspace: return .renameWorkspace
        case .closeSession: return .closeSession
        case .reopenRecent: return .reopenRecent
        case .undoClose: return .undoClose
        case .clearStatus: return .clearStatus
        case .previousSession: return .previousSession
        case .nextSession: return .nextSession
        case .previousAttentionSession: return .previousAttentionSession
        case .nextAttentionSession: return .nextAttentionSession
        case .previousWorkspace: return .previousWorkspace
        case .previousWindow: return .previousWindow
        case .nextWindow: return .nextWindow
        case .nextWorkspace: return .nextWorkspace
        case .toggleWorkspaceCollapse: return .toggleWorkspaceCollapse
        case .firstSession: return .firstSession
        case .lastSession: return .lastSession
        case .sessionBack: return .sessionBack
        case .sessionForward: return .sessionForward
        case .showAttention: return .showAttention
        case .toggleSplit: return .toggleSplit
        case .toggleHorizontalSplit: return .toggleHorizontalSplit
        case .toggleScratch: return .toggleScratch
        case .toggleOverlay: return .toggleOverlay
        case .reloadPage: return .reloadPage
        case .toggleTerminalZoom: return .toggleTerminalZoom
        case .toggleSidebar: return .toggleSidebar
        case .toggleFlag: return .toggleFlag
        case .focusWorkspace: return .focusWorkspace
        case .find: return .toggleSearch
        case .quickTerminal: return .quickTerminal
        case .dashboard: return .dashboard
        case .toggleFullscreen: return .toggleFullscreen
        case .increaseFontSize: return .increaseFontSize
        case .decreaseFontSize: return .decreaseFontSize
        case .resetFontSize: return .resetFontSize
        case .selectTheme: return .selectTheme
        case .deleteWorkspace: return .deleteWorkspace
        case .toggleFlaggedView: return .toggleFlaggedView
        case .toggleWorkspaceFilter: return .toggleWorkspaceFilter
        case .focusLeftPane: return .focusLeftPane
        case .focusRightPane: return .focusRightPane
        case .attachRemote: return .attachRemote
        case .attachRemoteAttention: return .attachRemoteAttention
        case .openRemoteWindow: return .openRemoteWindow
        case .detachedSessions: return .detachedSessions
        case .newRemoteSession: return .newRemoteSession
        case .editFlaggedSessions: return .editFlaggedSessions
        case .editFocusedWorkspaces: return .editFocusedWorkspaces
        case .snooze1h: return .snooze1h
        case .snooze4h: return .snooze4h
        case .snooze8h: return .snooze8h
        case .snooze1d: return .snooze1d
        case .snooze2d: return .snooze2d
        case .snooze1w: return .snooze1w
        case .goToSnoozed: return .goToSnoozed
        case .editKeymap, .reloadKeymap, .editHooks, .reloadHooks, .editGhosttyConfig, .reloadConfig, .editRemotes,
             .clearFlagged, .clearFocus, .addWorkspaceToFocus, .expandWorkspaces, .collapseWorkspaces,
             .closeSplit, .swapPanes:
            return nil
        }
    }
}

extension PaletteCommand {
    /// snoozePreset is the `SessionSnooze.presets` name a snooze row applies; nil for every other row.
    public var snoozePreset: String? {
        switch self {
        case .snooze1h: "1h"
        case .snooze4h: "4h"
        case .snooze8h: "8h"
        case .snooze1d: "1d"
        case .snooze2d: "2d"
        case .snooze1w: "1w"
        default: nil
        }
    }
}
