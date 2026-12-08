import Testing
@testable import agtermCore

struct PaletteCatalogTests {
    @Test func titlesMatchThePaletteSourceOrder() {
        #expect(PaletteCommand.allCases.map(\.title) == [
            "New Session",
            "New Top-Level Session",
            "New Workspace",
            "Open Directory…",
            "Rename Session",
            "Duplicate Session",
            "New Companion",
            "Duplicate as Companion",
            "Convert to Companion",
            "Rename Workspace",
            "Close Session",
            "Reopen Last Closed Item",
            "Reopen Closed Item",
            "Clear Status",
            "Previous Session",
            "Next Session",
            "Previous Attention Session",
            "Next Attention Session",
            "Previous Workspace",
            "Next Workspace",
            "Previous Window",
            "Next Window",
            "First Session",
            "Last Session",
            "Back",
            "Forward",
            "Show Attention",
            "Toggle Vertical Split",
            "Toggle Horizontal Split",
            "Close Split",
            "Swap Panes",
            "Toggle Scratch",
            "Toggle Overlays",
            "Toggle Terminal Zoom",
            "Toggle Sidebar",
            "Flag Session",
            "Focus Workspace",
            "Find…",
            "Quick Terminal",
            "Dashboard",
            "Toggle Full Screen",
            "Increase Font Size",
            "Decrease Font Size",
            "Actual Font Size",
            "Select Theme…",
            "Attach Remote…",
            "Attach Remote Attention…",
            "Open Remote Window…",
            "Detached Sessions…",
            "New Remote Session…",
            "Edit Keymap",
            "Reload Keymap",
            "Edit Hooks",
            "Reload Hooks",
            "Edit ghostty.conf",
            "Reload Config",
            "Edit Remotes",
            "Delete Workspace",
            "Show Flagged Sessions",
            "Clear Flagged",
            "Edit Flagged Sessions…",
            "Clear Focus",
            "Edit Focused Workspaces…",
            "Add Workspace to Focus",
            "Toggle Workspace Filter",
            "Expand Workspaces",
            "Collapse Workspaces",
            "Collapse Workspace",
            "Focus Left Pane",
            "Focus Right Pane",
        ])
    }

    @Test func catalogHasTheExpectedStaticCommandCount() {
        #expect(PaletteCommand.allCases.count == 70)
    }

    @Test func idsRoundTripThroughRawValue() {
        for command in PaletteCommand.allCases {
            #expect(PaletteCommand(rawValue: command.rawValue) == command)
        }
    }

    @Test func contextTitlesMatchToggleState() {
        #expect(PaletteCommand.toggleFlag.title(in: PaletteContext(activeSessionFlagged: false)) == "Flag Session")
        #expect(PaletteCommand.toggleFlag.title(in: PaletteContext(activeSessionFlagged: true)) == "Unflag Session")
        #expect(PaletteCommand.toggleFlaggedView.title(in: PaletteContext(sidebarShowsFlaggedOnly: false)) == "Show Flagged Sessions")
        #expect(PaletteCommand.toggleFlaggedView.title(in: PaletteContext(sidebarShowsFlaggedOnly: true)) == "Show All Sessions")
        #expect(PaletteCommand.focusLeftPane.title(in: PaletteContext(activeSplitAxis: .topBottom)) == "Focus Top Pane")
        #expect(PaletteCommand.focusRightPane.title(in: PaletteContext(activeSplitAxis: .topBottom)) == "Focus Bottom Pane")
        #expect(PaletteCommand.toggleWorkspaceCollapse.title(in: PaletteContext(activeWorkspaceCollapsed: false)) == "Collapse Workspace")
        #expect(PaletteCommand.toggleWorkspaceCollapse.title(in: PaletteContext(activeWorkspaceCollapsed: true)) == "Expand Workspace")
    }

    @Test func focusTitlesNameTheTopLevelSessionsWhenTheyAreTheActiveContainer() {
        let root = PaletteContext(activeWorkspaceIsRoot: true)
        #expect(PaletteCommand.focusWorkspace.title(in: PaletteContext()) == "Focus Workspace")
        #expect(PaletteCommand.focusWorkspace.title(in: root) == "Focus Top-Level Sessions")
        #expect(PaletteCommand.addWorkspaceToFocus.title(in: PaletteContext()) == "Add Workspace to Focus")
        #expect(PaletteCommand.addWorkspaceToFocus.title(in: root) == "Add Top-Level Sessions to Focus")
    }

    @Test func newTopLevelSessionRunsOnlyInAWindowWithARoot() {
        let rootOnly = PaletteContext(hasCurrentWorkspace: true, activeWorkspaceIsRoot: true, hasRootWorkspace: true)
        #expect(PaletteCommand.newRootSession.isEnabled(in: rootOnly))
        #expect(!PaletteCommand.newRootSession.isEnabled(in: PaletteContext(hasCurrentWorkspace: true)))
        #expect(PaletteCommand.newRootSession.isEnabled(in: PaletteContext(remoteWindow: true, remoteConnected: true, hasRootWorkspace: true)))
        #expect(!PaletteCommand.newRootSession.isEnabled(in: PaletteContext(remoteWindow: true, remoteConnected: true)))
        #expect(!PaletteCommand.newRootSession.isEnabled(in: PaletteContext(remoteWindow: true, hasRootWorkspace: true)))
        #expect(!PaletteCommand.newRootSession.isEnabled(in: PaletteContext(pickerActive: true, hasRootWorkspace: true)))
        #expect(PaletteCommand.newRootSession.builtinAction == .newRootSession)
    }

    @Test func clearFlaggedVisibleOnlyWhenSomethingIsFlagged() {
        #expect(!PaletteCommand.clearFlagged.isVisible(in: PaletteContext(hasFlaggedSessions: false)))
        #expect(PaletteCommand.clearFlagged.isVisible(in: PaletteContext(hasFlaggedSessions: true)))
    }

    @Test func flaggedToggleVisibleWithFlagsOrWhileAlreadyInFlaggedView() {
        #expect(!PaletteCommand.toggleFlaggedView.isVisible(in: PaletteContext()))
        #expect(PaletteCommand.toggleFlaggedView.isVisible(in: PaletteContext(hasFlaggedSessions: true)))
        #expect(PaletteCommand.toggleFlaggedView.isVisible(in: PaletteContext(sidebarShowsFlaggedOnly: true)))
    }

    @Test func workspaceFoldCommandsShowWheneverTheSidebarHasWorkspaceRows() {
        let ordinaryTree = PaletteContext(sidebarShowsWorkspaceTree: true, sidebarShowsWorkspaceRows: true)
        let flaggedTree = PaletteContext(sidebarShowsWorkspaceRows: true, sidebarShowsFlaggedOnly: true)
        let flaggedFlat = PaletteContext(sidebarShowsFlaggedOnly: true)
        for command in [PaletteCommand.expandWorkspaces, .collapseWorkspaces, .toggleWorkspaceCollapse] {
            #expect(command.isVisible(in: ordinaryTree))
            #expect(command.isVisible(in: flaggedTree))
            #expect(!command.isVisible(in: flaggedFlat))
        }
        #expect(!PaletteCommand.toggleWorkspaceCollapse.isEnabled(
            in: PaletteContext(sidebarShowsWorkspaceRows: true, hasCurrentWorkspace: false)))
    }

    // regression: the agterm-linux fork builds its context without `sidebarShowsWorkspaceRows`; a `false`
    // default hid its three fold commands in the ordinary tree.
    @Test func workspaceFoldCommandsStayVisibleForACallerThatOmitsTheRowsArgument() {
        let legacyTree = PaletteContext(sidebarShowsWorkspaceTree: true)
        let legacyFlagged = PaletteContext(sidebarShowsFlaggedOnly: true)
        for command in [PaletteCommand.expandWorkspaces, .collapseWorkspaces, .toggleWorkspaceCollapse] {
            #expect(command.isVisible(in: legacyTree))
            #expect(!command.isVisible(in: legacyFlagged))
        }
    }

    @Test func workspaceStepCommandsShowOnlyInTheOrdinaryTree() {
        let ordinaryTree = PaletteContext(sidebarShowsWorkspaceTree: true, sidebarShowsWorkspaceRows: true)
        let flaggedTree = PaletteContext(sidebarShowsWorkspaceRows: true, sidebarShowsFlaggedOnly: true)
        for command in [PaletteCommand.previousWorkspace, .nextWorkspace] {
            #expect(command.isVisible(in: ordinaryTree))
            #expect(!command.isVisible(in: flaggedTree))
            #expect(!command.isVisible(in: PaletteContext(sidebarShowsFlaggedOnly: true)))
            #expect(!command.isEnabled(in: PaletteContext(sidebarShowsWorkspaceTree: true, hasCurrentWorkspace: false)))
        }
    }

    // a step below two visible workspaces cannot move, and `isEnabled` is the single run-now predicate, so
    // it has to say so rather than leaving a live item that no-ops. Folding one workspace still works.
    @Test func workspaceStepsDisableWithNowhereToStep() {
        let alone = PaletteContext(sidebarShowsWorkspaceTree: true, sidebarShowsWorkspaceRows: true, canStepWorkspaces: false, hasCurrentWorkspace: true)
        let several = PaletteContext(sidebarShowsWorkspaceTree: true, canStepWorkspaces: true, hasCurrentWorkspace: true)
        for command in [PaletteCommand.previousWorkspace, .nextWorkspace] {
            #expect(!command.isEnabled(in: alone))
            #expect(command.isEnabled(in: several))
            #expect(command.isVisible(in: alone), "still listed, just inert")
        }
        #expect(PaletteCommand.toggleWorkspaceCollapse.isEnabled(in: alone))
    }

    // the same rule one level up, on the LIBRARY rather than the store: one open window has nowhere to step.
    // unlike the workspace pair these stay live in flagged mode, windows having no sidebar rows to render.
    @Test func windowStepsDisableWithOneOpenWindow() {
        let alone = PaletteContext(canStepWindows: false)
        let several = PaletteContext(canStepWindows: true)
        for command in [PaletteCommand.previousWindow, .nextWindow] {
            #expect(!command.isEnabled(in: alone))
            #expect(command.isEnabled(in: several))
            #expect(command.isVisible(in: alone), "still listed, just inert")
            #expect(command.isEnabled(in: PaletteContext(canStepWindows: true, hasActiveSession: false,
                                                         hasCurrentWorkspace: false)),
                    "app-global: no session or workspace of its own to require")
            #expect(!command.isEnabled(in: PaletteContext(canStepWindows: true, terminalZoomActive: true)),
                    "an ordinary modal cover still blocks it")
        }
    }

    @Test func historyStepsEnableOnTheirOwnDirection() {
        #expect(PaletteCommand.sessionBack.isEnabled(in: PaletteContext(canGoBack: true)))
        #expect(!PaletteCommand.sessionBack.isEnabled(in: PaletteContext(canGoForward: true)))
        #expect(PaletteCommand.sessionForward.isEnabled(in: PaletteContext(canGoForward: true)))
        #expect(!PaletteCommand.sessionForward.isEnabled(in: PaletteContext(canGoBack: true)))
        #expect(PaletteCommand.sessionBack.isVisible(in: PaletteContext()), "still listed, just inert")
        #expect(!PaletteCommand.sessionBack.isEnabled(in: PaletteContext(canGoBack: true, pickerActive: true)))
        #expect(PaletteCommand.sessionBack.builtinAction == .sessionBack)
        #expect(PaletteCommand.sessionForward.builtinAction == .sessionForward)
    }

    @Test(arguments: [PaletteCommand.deleteWorkspace, .renameWorkspace, .toggleWorkspaceCollapse])
    func workspaceOnlyCommandsDisableOnTheRoot(_ command: PaletteCommand) {
        let named = PaletteContext(canRemoveWorkspace: true, sidebarShowsWorkspaceTree: true, hasCurrentWorkspace: true)
        let root = PaletteContext(canRemoveWorkspace: true, sidebarShowsWorkspaceTree: true, hasCurrentWorkspace: true,
                                  activeWorkspaceIsRoot: true)
        #expect(command.isEnabled(in: named))
        #expect(!command.isEnabled(in: root))
    }

    @Test func workspaceAndSplitCommandsFollowTheirPredicates() {
        #expect(!PaletteCommand.deleteWorkspace.isVisible(in: PaletteContext(canRemoveWorkspace: false)))
        #expect(PaletteCommand.deleteWorkspace.isVisible(in: PaletteContext(canRemoveWorkspace: true)))
        #expect(!PaletteCommand.clearFocus.isVisible(in: PaletteContext(hasMarkedWorkspaces: false)))
        #expect(PaletteCommand.clearFocus.isVisible(in: PaletteContext(hasMarkedWorkspaces: true)))
        #expect(!PaletteCommand.focusLeftPane.isVisible(in: PaletteContext(activeSessionHasSplit: false)))
        #expect(PaletteCommand.focusRightPane.isVisible(in: PaletteContext(activeSessionHasSplit: true)))
        #expect(!PaletteCommand.closeSplit.isVisible(in: PaletteContext(activeSessionHasSplit: false)))
        #expect(PaletteCommand.closeSplit.isVisible(in: PaletteContext(activeSessionHasSplit: true)))
        #expect(PaletteCommand.swapPanes.isVisible(in: PaletteContext()))
        #expect(!PaletteCommand.swapPanes.isEnabled(
            in: PaletteContext(activeSessionHasSplit: false, hasActiveSession: true)))
        #expect(PaletteCommand.swapPanes.isEnabled(
            in: PaletteContext(activeSessionHasSplit: true, hasActiveSession: true)))
        #expect(!PaletteCommand.undoClose.isVisible(in: PaletteContext(hasPendingClose: false)))
        #expect(PaletteCommand.undoClose.isVisible(in: PaletteContext(hasPendingClose: true)))
        #expect(!PaletteCommand.reopenRecent.isVisible(in: PaletteContext(hasRecentClosed: false)))
        #expect(PaletteCommand.reopenRecent.isVisible(in: PaletteContext(hasRecentClosed: true)))
    }

    @Test func workspaceFocusEntriesFollowTheMarkedSet() {
        // membership is model state the tree applies as soon as it is shown, so marking is offered in
        // EITHER mode; the entry targets `currentWorkspaceID`, so on a member it would be a silent no-op.
        let tree = PaletteContext(sidebarShowsWorkspaceTree: true)
        let flagged = PaletteContext(sidebarShowsFlaggedOnly: true)
        #expect(PaletteCommand.addWorkspaceToFocus.isVisible(in: tree))
        #expect(PaletteCommand.addWorkspaceToFocus.isVisible(in: flagged))
        #expect(!PaletteCommand.addWorkspaceToFocus.isVisible(
            in: PaletteContext(sidebarShowsWorkspaceTree: true, activeWorkspaceMarked: true)))
        #expect(!PaletteCommand.addWorkspaceToFocus.isVisible(
            in: PaletteContext(sidebarShowsFlaggedOnly: true, activeWorkspaceMarked: true)))
        #expect(PaletteCommand.addWorkspaceToFocus.isVisible(
            in: PaletteContext(sidebarShowsWorkspaceTree: true, hasMarkedWorkspaces: true)))
        // the same empty-set rule the bottom-bar toggle renders as disabled.
        #expect(!PaletteCommand.toggleWorkspaceFilter.isVisible(in: PaletteContext(hasMarkedWorkspaces: false)))
        #expect(PaletteCommand.toggleWorkspaceFilter.isVisible(in: PaletteContext(hasMarkedWorkspaces: true)))
        // both titles are static — the marked set is read off the sidebar, not the palette row.
        #expect(PaletteCommand.addWorkspaceToFocus.title(in: tree) == "Add Workspace to Focus")
        #expect(PaletteCommand.toggleWorkspaceFilter.title(in: PaletteContext(hasMarkedWorkspaces: true)) == "Toggle Workspace Filter")
    }

    /// Everything present, nothing covering: every command's menu item is live here.
    private static let live = PaletteContext(canRemoveWorkspace: true, hasFlaggedSessions: true,
                                             sidebarShowsWorkspaceTree: true, sidebarShowsWorkspaceRows: true, hasMarkedWorkspaces: true,
                                             canStepWorkspaces: true,
                                             canStepWindows: true,
                                             canGoBack: true, canGoForward: true,
                                             activeSessionHasSplit: true, hasPendingClose: true,
                                             hasRecentClosed: true, hasActiveSession: true, hasSessions: true,
                                             hasCurrentWorkspace: true, hasRemotes: true, activeSessionHasOverlay: true,
                                             hasRootWorkspace: true)

    /// The commands whose menu item carries no `modalActive` term at all.
    private static let coverProof: Set<PaletteCommand> = [
        .closeSession, .reloadKeymap, .reloadHooks, .reloadConfig,
        .increaseFontSize, .decreaseFontSize, .resetFontSize, .toggleTerminalZoom,
    ]

    @Test func hookCommandsMirrorTheirKeymapCounterparts() {
        #expect(PaletteCommand.editHooks.title(in: Self.live) == "Edit Hooks")
        #expect(PaletteCommand.reloadHooks.title(in: Self.live) == "Reload Hooks")
        #expect(PaletteCommand.editHooks.builtinAction == nil)
        #expect(PaletteCommand.reloadHooks.builtinAction == nil)
        #expect(PaletteCommand.editRemotes.title(in: Self.live) == "Edit Remotes")
        #expect(PaletteCommand.editRemotes.builtinAction == nil)
        for context in [Self.live, PaletteContext()] {
            #expect(PaletteCommand.editHooks.isEnabled(in: context) == PaletteCommand.editKeymap.isEnabled(in: context))
            #expect(PaletteCommand.editRemotes.isEnabled(in: context) == PaletteCommand.editKeymap.isEnabled(in: context))
            #expect(PaletteCommand.reloadHooks.isEnabled(in: context) == PaletteCommand.reloadKeymap.isEnabled(in: context))
        }
    }

    private static let needSession: Set<PaletteCommand> = [
        .renameSession, .duplicateSession, .newCompanion, .duplicateCompanion, .convertCompanion, .clearStatus, .toggleFlag, .toggleSplit, .toggleHorizontalSplit,
        .swapPanes, .toggleScratch, .toggleOverlay, .find,
        .previousSession, .nextSession, .previousAttentionSession, .nextAttentionSession,
        .firstSession, .lastSession,
        .editKeymap, .editHooks, .editGhosttyConfig, .editRemotes,
    ]

    /// needRemoteWindow act on a remote window's detached rows, which no local context has.
    private static let needRemoteWindow: Set<PaletteCommand> = [.detachedSessions]

    @Test func detachedSessionsNeedsARemoteWindowWithSomethingDetached() {
        #expect(PaletteCommand.detachedSessions.isEnabled(in: PaletteContext(remoteWindow: true, remoteHasDetached: true)))
        #expect(!PaletteCommand.detachedSessions.isEnabled(in: PaletteContext(remoteWindow: true)))
        #expect(!PaletteCommand.detachedSessions.isEnabled(in: PaletteContext(remoteHasDetached: true)))
        #expect(!PaletteCommand.detachedSessions.isEnabled(in: PaletteContext(pickerActive: true, remoteWindow: true, remoteHasDetached: true)))
        #expect(PaletteCommand.detachedSessions.builtinAction == .detachedSessions)
    }

    @Test func everyCommandIsLiveWhenNothingIsMissingOrCovering() {
        for command in PaletteCommand.allCases where !Self.needRemoteWindow.contains(command) {
            #expect(command.isEnabled(in: Self.live), "\(command) should be live")
        }
    }

    @Test func sessionPresenceGatesTheSameCommandsTheMenuDoes() {
        let context = PaletteContext(canRemoveWorkspace: true, hasFlaggedSessions: true,
                                     sidebarShowsWorkspaceTree: true, sidebarShowsWorkspaceRows: true, hasMarkedWorkspaces: true,
                                     canStepWorkspaces: true,
                                     canStepWindows: true,
                                     canGoBack: true, canGoForward: true,
                                     activeSessionHasSplit: true, hasPendingClose: true,
                                     hasRecentClosed: true, hasActiveSession: false, hasSessions: true,
                                     hasCurrentWorkspace: true, hasRemotes: true, activeSessionHasOverlay: true,
                                     hasRootWorkspace: true)
        for command in PaletteCommand.allCases {
            #expect(command.isEnabled(in: context) == !(Self.needSession.contains(command) || Self.needRemoteWindow.contains(command)), "\(command)")
        }
    }

    @Test func aPageCompanionDisablesTerminalOnlyCommands() {
        let page = PaletteContext(activeSessionHasSplit: true, hasActiveSession: true, activeSessionIsPage: true)
        #expect(!PaletteCommand.toggleSplit.isEnabled(in: page))
        #expect(!PaletteCommand.find.isEnabled(in: page))
        #expect(!PaletteCommand.toggleScratch.isEnabled(in: page))
        for edit: PaletteCommand in [.editKeymap, .editHooks, .editGhosttyConfig, .editRemotes] {
            #expect(!edit.isEnabled(in: page), "\(edit)")
        }
        #expect(PaletteCommand.renameSession.isEnabled(in: page))
        #expect(PaletteCommand.closeSession.isEnabled(in: page))
    }

    @Test func newCompanionNeedsAnActiveSession() {
        #expect(PaletteCommand.newCompanion.isEnabled(in: PaletteContext(hasActiveSession: true)))
        #expect(!PaletteCommand.newCompanion.isEnabled(in: PaletteContext()))
        #expect(PaletteCommand.newCompanion.builtinAction == .newCompanion)
    }

    @Test func duplicateAsCompanionNeedsATerminal() {
        #expect(PaletteCommand.duplicateCompanion.isEnabled(in: PaletteContext(hasActiveSession: true)))
        #expect(!PaletteCommand.duplicateCompanion.isEnabled(in: PaletteContext(hasActiveSession: true, activeSessionIsPage: true)))
        #expect(PaletteCommand.duplicateCompanion.builtinAction == .duplicateCompanion)
    }

    @Test func convertToCompanionNeedsATopLevelSession() {
        #expect(PaletteCommand.convertCompanion.isEnabled(in: PaletteContext(hasActiveSession: true)))
        #expect(!PaletteCommand.convertCompanion.isEnabled(in: PaletteContext()))
        #expect(!PaletteCommand.convertCompanion.isEnabled(in: PaletteContext(hasActiveSession: true, activeSessionIsCompanion: true)))
        #expect(PaletteCommand.convertCompanion.isEnabled(in: PaletteContext(hasActiveSession: true, activeSessionIsRemote: true)))
        #expect(PaletteCommand.convertCompanion.isEnabled(in: PaletteContext(hasActiveSession: true, activeSessionIsPage: true)))
        #expect(PaletteCommand.convertCompanion.isVisible(in: PaletteContext()), "stays listed, inert")
        #expect(PaletteCommand.convertCompanion.builtinAction == .convertCompanion)
    }

    struct CompanionRowKind: Sendable, CustomTestStringConvertible {
        let name: String
        let context: PaletteContext
        let newCompanion: Bool
        let duplicate: Bool
        let convert: Bool

        var testDescription: String { name }
    }

    static let companionRowKinds: [CompanionRowKind] = [
        CompanionRowKind(name: "top-level terminal", context: PaletteContext(hasActiveSession: true),
                         newCompanion: true, duplicate: true, convert: true),
        CompanionRowKind(name: "terminal companion", context: PaletteContext(hasActiveSession: true, activeSessionIsCompanion: true),
                         newCompanion: true, duplicate: true, convert: false),
        CompanionRowKind(name: "top-level page", context: PaletteContext(hasActiveSession: true, activeSessionIsPage: true),
                         newCompanion: true, duplicate: false, convert: true),
        CompanionRowKind(name: "page companion",
                         context: PaletteContext(hasActiveSession: true, activeSessionIsPage: true, activeSessionIsCompanion: true),
                         newCompanion: true, duplicate: false, convert: false),
        CompanionRowKind(name: "remote terminal", context: PaletteContext(hasActiveSession: true, activeSessionIsRemote: true),
                         newCompanion: true, duplicate: true, convert: true),
        CompanionRowKind(name: "remote page",
                         context: PaletteContext(hasActiveSession: true, activeSessionIsPage: true, activeSessionIsRemote: true),
                         newCompanion: true, duplicate: false, convert: true),
        CompanionRowKind(name: "server window terminal",
                         context: PaletteContext(hasActiveSession: true, activeSessionIsRemote: true, remoteWindow: true, remoteConnected: true),
                         newCompanion: true, duplicate: true, convert: true),
    ]

    @Test(arguments: companionRowKinds)
    func companionCommandsFollowTheActiveRowKind(_ kind: CompanionRowKind) {
        #expect(PaletteCommand.newCompanion.isEnabled(in: kind.context) == kind.newCompanion)
        #expect(PaletteCommand.duplicateCompanion.isEnabled(in: kind.context) == kind.duplicate)
        #expect(PaletteCommand.convertCompanion.isEnabled(in: kind.context) == kind.convert)
    }

    @Test func flaggedEditorNeedsAnySessionNotAnActiveOne() {
        #expect(PaletteCommand.editFlaggedSessions.isEnabled(in: PaletteContext(hasSessions: true)))
        #expect(!PaletteCommand.editFlaggedSessions.isEnabled(in: PaletteContext(hasActiveSession: false)))
        #expect(PaletteCommand.editFlaggedSessions.isVisible(in: PaletteContext()), "stays listed, inert")
        #expect(!PaletteCommand.editFlaggedSessions.isEnabled(in: PaletteContext(hasSessions: true, pickerActive: true)))
    }

    @Test(arguments: [PaletteCommand.previousAttentionSession, .nextAttentionSession])
    func attentionStepsAcrossWindowsNeedNoActiveSession(_ command: PaletteCommand) {
        #expect(!command.isEnabled(in: PaletteContext(hasActiveSession: false)))
        #expect(command.isEnabled(in: PaletteContext(hasActiveSession: false, attentionNavigationAcrossWindows: true)))
        #expect(!command.isEnabled(in: PaletteContext(attentionNavigationAcrossWindows: true, terminalZoomActive: true)))
        #expect(!command.isEnabled(in: PaletteContext(attentionNavigationAcrossWindows: true, dashboardOpen: true)))
        #expect(!command.isEnabled(in: PaletteContext(attentionNavigationAcrossWindows: true, pickerActive: true)))
    }

    @Test func membershipEditorsStayListedInEitherSidebarMode() {
        let tree = PaletteContext(sidebarShowsWorkspaceTree: true, hasSessions: true, hasCurrentWorkspace: true)
        let flagged = PaletteContext(sidebarShowsFlaggedOnly: true, hasSessions: true, hasCurrentWorkspace: true)
        for context in [tree, flagged] {
            #expect(PaletteCommand.editFlaggedSessions.isEnabled(in: context))
            #expect(PaletteCommand.editFocusedWorkspaces.isEnabled(in: context))
        }
        #expect(PaletteCommand.editFlaggedSessions.title == "Edit Flagged Sessions…")
        #expect(PaletteCommand.editFocusedWorkspaces.title == "Edit Focused Workspaces…")
        #expect(PaletteCommand.editFlaggedSessions.builtinAction == .editFlaggedSessions)
        #expect(PaletteCommand.editFocusedWorkspaces.builtinAction == .editFocusedWorkspaces)
    }

    @Test func attachRemoteNeedsAConfiguredRemote() {
        let none = PaletteContext(hasCurrentWorkspace: true)
        #expect(PaletteCommand.attachRemote.isVisible(in: none), "stays listed, inert")
        #expect(!PaletteCommand.attachRemote.isEnabled(in: none))
        #expect(PaletteCommand.attachRemote.isEnabled(in: PaletteContext(hasCurrentWorkspace: true, hasRemotes: true)))
        #expect(!PaletteCommand.attachRemote.isEnabled(
            in: PaletteContext(hasCurrentWorkspace: true, hasRemotes: true, pickerActive: true)))
        #expect(PaletteCommand.attachRemote.builtinAction == .attachRemote)
    }

    @Test func attachRemoteAttentionNeedsAConfiguredRemote() {
        let none = PaletteContext(hasCurrentWorkspace: true)
        #expect(PaletteCommand.attachRemoteAttention.isVisible(in: none), "stays listed, inert")
        #expect(!PaletteCommand.attachRemoteAttention.isEnabled(in: none))
        #expect(PaletteCommand.attachRemoteAttention.isEnabled(in: PaletteContext(hasCurrentWorkspace: true, hasRemotes: true)))
        #expect(!PaletteCommand.attachRemoteAttention.isEnabled(
            in: PaletteContext(hasCurrentWorkspace: true, hasRemotes: true, pickerActive: true)))
        #expect(PaletteCommand.attachRemoteAttention.builtinAction == .attachRemoteAttention)
        #expect(PaletteCommand.attachRemoteAttention.title(in: none) == "Attach Remote Attention…")
    }

    @Test func openRemoteWindowNeedsAConfiguredRemoteButNoWorkspace() {
        #expect(!PaletteCommand.openRemoteWindow.isEnabled(in: PaletteContext(hasCurrentWorkspace: true)))
        #expect(PaletteCommand.openRemoteWindow.isEnabled(in: PaletteContext(hasRemotes: true)))
        #expect(!PaletteCommand.openRemoteWindow.isEnabled(in: PaletteContext(hasRemotes: true, pickerActive: true)))
        #expect(PaletteCommand.openRemoteWindow.builtinAction == .openRemoteWindow)
    }

    @Test func newRemoteSessionNeedsAConfiguredRemoteAndAWorkspaceToLandIn() {
        let none = PaletteContext(hasCurrentWorkspace: true)
        #expect(PaletteCommand.newRemoteSession.isVisible(in: none), "stays listed, inert")
        #expect(!PaletteCommand.newRemoteSession.isEnabled(in: none))
        #expect(!PaletteCommand.newRemoteSession.isEnabled(in: PaletteContext(hasRemotes: true)))
        #expect(PaletteCommand.newRemoteSession.isEnabled(in: PaletteContext(hasCurrentWorkspace: true, hasRemotes: true)))
        #expect(!PaletteCommand.newRemoteSession.isEnabled(
            in: PaletteContext(hasCurrentWorkspace: true, hasRemotes: true, pickerActive: true)))
        #expect(PaletteCommand.newRemoteSession.title == "New Remote Session…")
        #expect(PaletteCommand.newRemoteSession.builtinAction == .newRemoteSession)
    }

    @Test func workspacePresenceGatesTheWorkspaceEntries() {
        let context = PaletteContext(canRemoveWorkspace: true, hasFlaggedSessions: true,
                                     sidebarShowsWorkspaceTree: true, sidebarShowsWorkspaceRows: true, hasMarkedWorkspaces: true,
                                     canStepWorkspaces: true,
                                     canStepWindows: true,
                                     canGoBack: true, canGoForward: true,
                                     activeSessionHasSplit: true, hasPendingClose: true,
                                     hasRecentClosed: true, hasActiveSession: true, hasSessions: true,
                                     hasCurrentWorkspace: false, hasRemotes: true, activeSessionHasOverlay: true,
                                     hasRootWorkspace: true)
        let needWorkspace: Set<PaletteCommand> = [.renameWorkspace, .focusWorkspace, .addWorkspaceToFocus,
                                                  .previousWorkspace, .nextWorkspace, .toggleWorkspaceCollapse,
                                                  .attachRemote, .attachRemoteAttention, .newRemoteSession, .editFocusedWorkspaces]
        for command in PaletteCommand.allCases {
            #expect(command.isEnabled(in: context) == !(needWorkspace.contains(command) || Self.needRemoteWindow.contains(command)), "\(command)")
        }
    }

    @Test func terminalZoomLeavesOnlyTheItemsCarryingNoModalTerm() {
        let context = PaletteContext(canRemoveWorkspace: true, hasFlaggedSessions: true,
                                     sidebarShowsWorkspaceTree: true, sidebarShowsWorkspaceRows: true, hasMarkedWorkspaces: true,
                                     canStepWorkspaces: true,
                                     canStepWindows: true,
                                     canGoBack: true, canGoForward: true,
                                     activeSessionHasSplit: true, hasPendingClose: true,
                                     hasRecentClosed: true, hasActiveSession: true,
                                     hasCurrentWorkspace: true, terminalZoomActive: true)
        for command in PaletteCommand.allCases {
            let expected = Self.coverProof.contains(command) || command == .swapPanes
            #expect(command.isEnabled(in: context) == expected, "\(command)")
        }
    }

    @Test func aPendingPickerLeavesTheSameSet() {
        let context = PaletteContext(canRemoveWorkspace: true, hasFlaggedSessions: true,
                                     sidebarShowsWorkspaceTree: true, sidebarShowsWorkspaceRows: true, hasMarkedWorkspaces: true,
                                     canStepWorkspaces: true,
                                     canStepWindows: true,
                                     canGoBack: true, canGoForward: true,
                                     activeSessionHasSplit: true, hasPendingClose: true,
                                     hasRecentClosed: true, hasActiveSession: true,
                                     hasCurrentWorkspace: true, pickerActive: true)
        for command in PaletteCommand.allCases {
            #expect(command.isEnabled(in: context) == Self.coverProof.contains(command), "\(command)")
        }
    }

    @MainActor @Test func aPendingAskUsesTheSharedModalPredicate() {
        let controller = PickController()
        #expect(controller.openAsk(PendingAsk(id: "ask", title: "Continue?",
                                             buttons: [ControlAskButton(id: "yes", label: "Yes")])))
        let context = PaletteContext(canRemoveWorkspace: true, hasFlaggedSessions: true,
                                     sidebarShowsWorkspaceTree: true, sidebarShowsWorkspaceRows: true, hasMarkedWorkspaces: true,
                                     canStepWorkspaces: true,
                                     canStepWindows: true,
                                     canGoBack: true, canGoForward: true,
                                     activeSessionHasSplit: true, hasPendingClose: true,
                                     hasRecentClosed: true, hasActiveSession: true,
                                     hasCurrentWorkspace: true, pickerActive: controller.modalPending)
        #expect(context.modalActive)
        for command in PaletteCommand.allCases {
            #expect(command.isEnabled(in: context) == Self.coverProof.contains(command), "\(command)")
        }
        controller.cancelAsk()
        #expect(!PaletteContext(pickerActive: controller.modalPending).modalActive)
    }

    // Navigate ▸ Dashboard is the open grid's own escape hatch, so its item alone survives that one cover.
    @Test func theOpenDashboardSparesItsOwnToggle() {
        let context = PaletteContext(canRemoveWorkspace: true, hasFlaggedSessions: true,
                                     sidebarShowsWorkspaceTree: true, sidebarShowsWorkspaceRows: true, hasMarkedWorkspaces: true,
                                     canStepWorkspaces: true,
                                     canStepWindows: true,
                                     canGoBack: true, canGoForward: true,
                                     activeSessionHasSplit: true, hasPendingClose: true,
                                     hasRecentClosed: true, hasActiveSession: true,
                                     hasCurrentWorkspace: true, dashboardOpen: true)
        for command in PaletteCommand.allCases {
            let expected = Self.coverProof.contains(command) || command == .dashboard || command == .swapPanes
            #expect(command.isEnabled(in: context) == expected, "\(command)")
        }
        #expect(!PaletteCommand.dashboard.isEnabled(
            in: PaletteContext(hasActiveSession: true, hasCurrentWorkspace: true,
                               terminalZoomActive: true, dashboardOpen: true)))
    }

    // the palette lists rows the menu disables, so a missing session must not remove them from the catalog.
    @Test func rowsStayVisibleWhereTheMenuItemGoesDisabled() {
        let context = PaletteContext(hasActiveSession: false, hasCurrentWorkspace: false)
        for command in Self.needSession.union([.renameWorkspace, .focusWorkspace]) {
            #expect(command.isVisible(in: context), "\(command) stays listed")
            #expect(!command.isEnabled(in: context), "\(command) stays inert")
        }
    }

    @Test func builtinMappingsCoverRebindableCommands() {
        #expect(PaletteCommand.newSession.builtinAction == .newSession)
        #expect(PaletteCommand.find.builtinAction == .toggleSearch)
        #expect(PaletteCommand.toggleTerminalZoom.builtinAction == .toggleTerminalZoom)
        #expect(PaletteCommand.resetFontSize.builtinAction == .resetFontSize)
        #expect(PaletteCommand.dashboard.builtinAction == .dashboard)
        #expect(PaletteCommand.reopenRecent.builtinAction == .reopenRecent)
        #expect(PaletteCommand.undoClose.builtinAction == .undoClose)
        #expect(PaletteCommand.toggleWorkspaceFilter.builtinAction == .toggleWorkspaceFilter)
        #expect(PaletteCommand.swapPanes.builtinAction == nil)
        #expect(PaletteCommand.clearFlagged.builtinAction == nil)
        #expect(PaletteCommand.addWorkspaceToFocus.builtinAction == nil)
        #expect(PaletteCommand.expandWorkspaces.builtinAction == nil)
    }

    @Test func toggleOverlayNeedsAnOverlayToHideOrShow() {
        let without = PaletteContext(hasActiveSession: true, hasCurrentWorkspace: true)
        #expect(PaletteCommand.toggleOverlay.isVisible(in: without), "stays listed, inert")
        #expect(!PaletteCommand.toggleOverlay.isEnabled(in: without))
        #expect(PaletteCommand.toggleOverlay.isEnabled(
            in: PaletteContext(hasActiveSession: true, hasCurrentWorkspace: true, activeSessionHasOverlay: true)))
        #expect(!PaletteCommand.toggleOverlay.isEnabled(
            in: PaletteContext(hasActiveSession: true, hasCurrentWorkspace: true, pickerActive: true, activeSessionHasOverlay: true)))
        #expect(PaletteCommand.toggleOverlay.builtinAction == .toggleOverlay)
    }

    private func remoteContext(window: Bool, connected: Bool) -> PaletteContext {
        PaletteContext(activeSessionHasSplit: true, hasActiveSession: true, hasSessions: true, hasCurrentWorkspace: true,
                       hasRemotes: true, remoteWindow: window, remoteConnected: connected)
    }

    @Test(arguments: [PaletteCommand.newSession, .newWorkspace, .renameSession, .duplicateSession, .newCompanion, .renameWorkspace,
                      .toggleSplit, .toggleHorizontalSplit, .closeSplit, .swapPanes, .duplicateCompanion, .convertCompanion])
    func aServerActionIsDisabledWhileItsRemoteWindowIsNotConnected(_ command: PaletteCommand) {
        #expect(!command.isEnabled(in: remoteContext(window: true, connected: false)))
        #expect(command.isEnabled(in: remoteContext(window: true, connected: true)))
        #expect(command.isEnabled(in: remoteContext(window: false, connected: false)))
    }

    @Test(arguments: [PaletteCommand.openDirectory, .attachRemote, .attachRemoteAttention, .newRemoteSession])
    func aLocalOnlyActionIsDisabledInARemoteWindow(_ command: PaletteCommand) {
        #expect(!command.isEnabled(in: remoteContext(window: true, connected: true)))
        #expect(command.isEnabled(in: remoteContext(window: false, connected: false)))
    }

    @Test func flagCommandsAreDisabledWhileTheServerKeepingThemCannotBeAsked() {
        let blocked = PaletteContext(hasFlaggedSessions: true, hasActiveSession: true, hasSessions: true, hasCurrentWorkspace: true,
                                     marksBlocked: true)
        let open = PaletteContext(hasFlaggedSessions: true, hasActiveSession: true, hasSessions: true, hasCurrentWorkspace: true)

        #expect(!PaletteCommand.toggleFlag.isEnabled(in: blocked))
        #expect(!PaletteCommand.clearFlagged.isEnabled(in: blocked))
        #expect(PaletteCommand.toggleFlag.isEnabled(in: open))
        #expect(PaletteCommand.clearFlagged.isEnabled(in: open))
    }

    @Test(arguments: [PaletteCommand.closeSession, .deleteWorkspace])
    func closingStaysEnabledInADisconnectedRemoteWindow(_ command: PaletteCommand) {
        let context = PaletteContext(canRemoveWorkspace: true, activeSessionHasSplit: true, hasActiveSession: true, hasSessions: true,
                                 hasCurrentWorkspace: true, remoteWindow: true, remoteConnected: false)
        #expect(command.isEnabled(in: context))
    }
}
