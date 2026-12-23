import agtermCore
import AppKit

extension AppActions {
    enum Disposition {
        case dispatched, consumed, yielded
    }

    enum Invocation {
        case palette, alternative, primary(Chord)
    }

    /// The live facts behind `Action.isEnabled(in:)`. Read by the palette rows, by `perform(_:in:)`
    /// and by the menu items in `agtermApp+Menus`, so the three read one predicate over one set of facts.
    var actionContext: ActionContext {
        let activeStore = store
        return ActionContext(
            canRemoveWindow: library.canRemoveWindow,
            canRemoveWorkspace: activeStore?.canCloseWorkspace == true,
            hasFlaggedSessions: (activeStore?.clearableFlagCount ?? 0) > 0,
            sidebarShowsWorkspaceTree: activeStore?.showsOrdinaryTree == true,
            sidebarShowsWorkspaceRows: activeStore?.rendersWorkspaceRows(flaggedLayout: GhosttyApp.shared.flaggedViewLayout) == true,
            sidebarShowsFlaggedOnly: activeStore.map { !$0.showsOrdinaryTree } == true,
            activeSessionFlagged: activeStore?.activeSession?.flagged == true,
            hasMarkedWorkspaces: activeStore?.focusedWorkspaceIDs.isEmpty == false,
            activeWorkspaceMarked: activeStore?.isCurrentWorkspaceFocusMember == true,
            activeWorkspaceCollapsed: activeStore?.isCurrentWorkspaceCollapsed == true,
            canStepWorkspaces: activeStore?.canStepWorkspaces == true,
            canStepWindows: library.canStepWindows,
            canGoBack: activeStore?.canNavigateHistory(.back) == true,
            canGoForward: activeStore?.canNavigateHistory(.forward) == true,
            activeSessionHasSplit: activeStore?.activeSession?.hasSplit == true,
            activeSplitAxis: activeStore?.activeSession?.splitAxis,
            hasPendingClose: activeStore?.pendingCloseSummary != nil || activeStore?.remoteActions?.undoIDs.isEmpty == false
                || activeStore.flatMap(library.windowID(for:)).map { library.attachedUndos[$0] != nil } == true,
            hasRecentClosed: !(serverRecentItems.map(\.isEmpty)
                ?? (library.recentClosedItems.isEmpty && library.remoteRecentClosedItems.isEmpty)),
            hasActiveSession: activeStore?.activeSession != nil,
            attentionNavigationAcrossWindows: activeStore?.attentionNavigationAcrossWindows == true,
            hasSessions: activeStore?.workspaces.contains { !$0.sessions.isEmpty } == true,
            hasCurrentWorkspace: activeStore?.currentWorkspaceID != nil,
            hasRemotes: !configuredRemotes.isEmpty,
            terminalZoomActive: terminalZoomActive,
            dashboardOpen: frontmostDashboard?.isOpen == true,
            hasDashboardContent: activeStore?.recentSessions(limit: 1).isEmpty == false,
            pickerActive: pickActive(for: library.activeWindowID),
            activeSessionHasOverlay: activeStore?.activeSession?.hideableOverlaySlots(nil).isEmpty == false,
            activeSessionShowsPage: !quickTerminal.holdsKey && activeStore?.activeSession?.reloadablePage != nil,
            activeSessionIsPage: activeStore?.activeSession?.content == .page,
            activeSessionIsCompanion: activeStore?.activeSession?.parentID != nil,
            activeSessionIsRemote: activeStore?.activeSession?.remoteHost != nil,
            remoteWindow: activeStore?.catalogState != nil,
            remoteConnected: activeStore?.catalogState == .connected,
            remoteHasDetached: activeStore?.remoteActions?.mirror.detachedItems.isEmpty == false,
            marksBlocked: activeStore?.marksBlocked == true,
            activeWorkspaceIsRoot: activeStore?.isCurrentWorkspaceRoot == true,
            hasRootWorkspace: activeStore?.rootWorkspace != nil,
            hasSnoozed: hasSnoozedAcrossWindows,
            hasNavigableSessions: activeStore?.navigableSessions.isEmpty == false
        )
    }

    @discardableResult
    func perform(_ action: Action, in window: NSWindow?, source: Invocation = .alternative) -> Disposition {
        if case .primary(let chord) = source {
            if action == .toggleFullscreen {
                window?.toggleFullScreen(nil)
                return .dispatched
            }
            guard action.isEnabled(in: actionContext) else {
                if action == .undoClose || action == .reloadPage { return .yielded }
                return chord.mods.contains(.command) ? .consumed : .yielded
            }
        } else if !action.isEnabled(in: actionContext) {
            return .consumed
        }
        if case .palette = source {
            dispatch(action)
        } else {
            switch action {
            case .reloadPage where !pageReloadChordAllowed: return .yielded
            case .closeSession: closeActiveSessionOrWindow(window)
            case .showAttention: toggleAttentionPalette()
            case .goToSnoozed: toggleSnoozedPalette()
            default: dispatch(action)
            }
        }
        return .dispatched
    }

    private func dispatch(_ command: Action) {
        switch command {
        case .newWindow: newWindow()
        case .renameWindow: renameActiveWindow()
        case .deleteWindow: deleteActiveWindow()
        case .sessionPalette: toggleSessionPalette()
        case .commandPalette: toggleActionPalette()
        case .customCommandPalette: toggleCustomCommandPalette()
        case .newSession: newSession()
        case .newRootSession: newRootSession()
        case .newWorkspace: newWorkspace()
        case .openDirectory: openDirectory()
        case .renameSession: renameActiveSession()
        case .duplicateSession: duplicateActiveSession()
        case .newCompanion: newCompanionOfActiveSession()
        case .duplicateCompanion: duplicateActiveSessionAsCompanion()
        case .convertCompanion: convertActiveSessionToCompanion()
        case .renameWorkspace: renameActiveWorkspace()
        case .closeSession: closeActiveSession()
        case .reopenRecent: openLatestRecentClosed()
        case .undoClose: undoClose()
        case .clearStatus: clearActiveSessionStatus()
        case .previousSession: selectPreviousSession()
        case .nextSession: selectNextSession()
        case .previousAttentionSession: selectPreviousAttentionSession()
        case .nextAttentionSession: selectNextAttentionSession()
        case .previousWorkspace: selectPreviousWorkspace()
        case .nextWorkspace: selectNextWorkspace()
        case .previousWindow: selectPreviousWindow()
        case .nextWindow: selectNextWindow()
        case .firstSession: selectFirstSession()
        case .lastSession: selectLastSession()
        case .sessionBack: selectSessionBack()
        case .sessionForward: selectSessionForward()
        case .showAttention: openAttentionPalette()
        case .toggleSplit: toggleSplit()
        case .toggleHorizontalSplit: toggleHorizontalSplit()
        case .closeSplit: closeSplit()
        case .swapPanes: swapActiveSessionPanes()
        case .toggleScratch: toggleScratch()
        case .toggleOverlay: toggleOverlays()
        case .reloadPage: reloadPage()
        case .toggleTerminalZoom: toggleTerminalZoom()
        case .toggleSidebar: toggleSidebar()
        case .toggleFlag: toggleFlagActiveSession()
        case .focusWorkspace: focusActiveWorkspace()
        case .toggleSearch: toggleSearch()
        case .quickTerminal: toggleQuickTerminal()
        case .dashboard: toggleDashboard()
        case .toggleFullscreen: toggleFullscreen()
        case .increaseFontSize: increaseFontSize()
        case .decreaseFontSize: decreaseFontSize()
        case .resetFontSize: resetFontSize()
        case .selectTheme: openThemePalette()
        case .attachRemote: attachRemote()
        case .attachRemoteAttention: attachRemote(scope: .attention)
        case .newRemoteSession: newRemoteSession()
        case .openRemoteWindow: openRemoteWindow()
        case .detachedSessions: openDetachedSessions()
        case .editKeymap: editKeymap()
        case .reloadKeymap: reloadKeymap()
        case .editHooks: editHooks()
        case .reloadHooks: reloadHooks()
        case .editGhosttyConfig: editGhosttyConfig()
        case .reloadConfig: reloadGhosttyConfig()
        case .editRemotes: editRemotes()
        case .deleteWorkspace: deleteActiveWorkspace()
        case .toggleFlaggedView: toggleFlaggedView()
        case .clearFlagged: clearFlags()
        case .editFlaggedSessions: openFlaggedEditor()
        case .clearFocus: clearFocus()
        case .editFocusedWorkspaces: openFocusEditor()
        case .addWorkspaceToFocus: addActiveWorkspaceToFocus()
        case .toggleWorkspaceFilter: toggleFocusFilter()
        case .expandWorkspaces: expandAllWorkspaces()
        case .collapseWorkspaces: collapseOtherWorkspaces()
        case .toggleWorkspaceCollapse: toggleActiveWorkspaceCollapse()
        case .focusLeftPane: focusPane(.main)
        case .focusRightPane: focusPane(.split)
        case .snooze1h, .snooze4h, .snooze8h, .snooze1d, .snooze2d, .snooze1w:
            if let preset = command.snoozePreset { snoozeActiveSession(preset: preset) }
        case .goToSnoozed: openSnoozedPalette()
        }
    }
}
