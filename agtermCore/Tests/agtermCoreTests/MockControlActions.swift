import Foundation
import Testing
@testable import agtermCore

/// The shared `ControlActions` test double for the dispatcher suites — it records every routed call as a
/// `Call` value and hands back a per-command canned `ControlResponse`, so a dispatcher test asserts on
/// WHAT was routed (and with which arguments) without any app host.
@MainActor
final class MockControlActions: ControlActions {
    enum Call: Equatable {
        case tree(window: String?)
        case catalogOperation(opID: String, sent: CatalogPosition?, window: String?)
        case eventsRead(ControlEventReadOptions)
        case sessionNew(ControlSessionCreateOptions)
        case sessionDuplicate(target: String?, window: String?)
        case sessionSelect(target: String?, window: String?)
        case sessionGo(window: String?, SessionNavigation)
        case sessionClose(target: String?, window: String?)
        case sessionCloseBatch(targets: [String], window: String?)
        case sessionTerminate(targets: [String], window: String?, undoable: Bool)
        case sessionRename(target: String?, window: String?, String)
        case sessionReveal(target: String?, window: String?)
        case workspaceNew(window: String?, String?, collapsed: Bool)
        case workspaceSelect(target: String?, window: String?)
        case workspaceGo(window: String?, WorkspaceNavigation)
        case workspaceRename(target: String?, window: String?, String)
        case workspaceDelete(target: String?, window: String?)
        case sessionMove(target: String?, window: String?, ControlSessionMove)
        case sessionMoveBatch(targets: [String], window: String?, ControlSessionMove)
        case workspaceMove(target: String?, window: String?, ReorderDirection)
        case workspaceFocus(target: String?, window: String?, ControlWorkspaceFocusMode)
        case workspaceFilter(window: String?, ControlToggleMode)
        case workspaceExpansion(target: String?, window: String?, expanded: Bool)
        case sessionExpansion(target: String?, window: String?, expanded: Bool)
        case companionNew(target: String?, options: CompanionOptions, window: String?)
        case companionPage(target: String?, window: String?, options: ControlSessionOverlayOpenOptions)
        case pageSession(target: String?, window: String?, options: ControlSessionOverlayOpenOptions)
        case companionDuplicate(target: String?, window: String?, select: Bool)
        case companionConvert(target: String?, window: String?)
        case companionMove(target: String?, parent: String, index: Int?, window: String?)
        case companionPromote(target: String?, placement: ControlCompanionPromotion, window: String?)
        case companionPageAttach(target: String?, window: String?, acceptsFiles: Bool)
        case workspaceFlag(target: String?, window: String?, ControlToggleMode)
        case sessionFlag(target: String?, window: String?, String?)
        case flaggedMove(target: String?, window: String?, anchor: String, FlaggedOrderPlacement)
        case sessionContext(target: String?, window: String?, context: String?)
        case sessionInfo(target: String?, window: String?, info: SessionInfo?)
        case sessionProgress(target: String?, window: String?, ControlProgressWrite)
        case sessionTint(target: String?, window: String?, ControlTintUpdate)
        case workspaceTint(target: String?, window: String?, ControlTintUpdate)
        case markSessionSeen(target: String?, window: String?)
        case sessionStatus(target: String?, window: String?, ControlSessionStatusUpdate)
        case sessionRestore(target: String?, window: String?, ControlSessionRestoreUpdate)
        case sessionRestart(target: String?, window: String?, ControlSessionRestartOptions)
        case sessionSplit(target: String?, window: String?, String?, SplitAxis?)
        case sessionSplitClose(target: String?, window: String?)
        case sessionSwap(target: String?, window: String?)
        case sessionLead(target: String?, window: String?, pane: StatusPane?)
        case sessionLeadIdentity(target: String?, window: String?, identity: UUID)
        case sessionScratch(target: String?, window: String?, String?, command: String?, follow: Bool)
        case sessionFocus(target: String?, window: String?, String?)
        case sessionResize(target: String?, window: String?, ControlSplitResize)
        case surfaceZoom(target: String?, window: String?, ControlToggleMode)
        case surfaceCursor(target: String?, window: String?, paneID: String? = nil)
        case dashboard(targets: [String], window: String?, close: Bool, fontMode: DashboardFontMode, mru: Bool)
        case font(target: String?, window: String?, pane: StatusPane?, String)
        case actionRun(Action)
        case keymapReload
        case keymapList
        case keymapRun(name: String, target: String?, window: String?)
        case hooksReload
        case hooksList
        case recentList
        case recentClear
        case recentOpen(target: String?, window: String?)
        case browserClear
        case browserLinks(LinkOpenMode?)
        case version
        case updateCheck
        case configReload
        case notify(target: String?, window: String?, title: String?, body: String)
        case themeSet(String?)
        case themeList
        case restoreModeRead
        case restoreModeSet(RestoreMode)
        case zmxList
        case zmxScreen(name: String, fullBuffer: Bool, lines: Int?)
        case zmxPrune
        case zmxKill(target: String, window: String?, pane: ZmxPaneRole)
        case zmxKillPane(target: String, window: String?, pane: ZmxPaneRole, paneID: String)
        case zmxReset
        case zmxTree(host: String?)
        case zmxAttach(host: String, session: String)
        case zmxPresent(session: String)
        case claimOverlayJob(String)
        case sidebarVisibility(ControlToggleMode)
        case sidebarViewMode(ControlSidebarViewMode)
        case flaggedViewLayout(ControlFlaggedLayoutMode)
        case sidebarDensity(ControlSidebarDensityMode)
        case expand(window: String?)
        case collapse(window: String?)
        case sidebarWidth(points: Double, window: String?)
        case quick(String?)
        case quickType(text: String)
        case quickText(all: Bool, lines: Int?)
        case sessionType(target: String?, window: String?, ControlSessionTypeOptions)
        case sessionCopy(target: String?, window: String?)
        case sessionPaste(target: String?, window: String?, pane: StatusPane?)
        case sessionPasteText(target: String?, window: String?, pane: StatusPane?, paneID: String?, text: String)
        case sessionSelectAll(target: String?, window: String?)
        case sessionSearch(target: String?, window: String?, text: String?, to: String?)
        case overlayOpen(target: String?, window: String?, ControlSessionOverlayOpenOptions)
        case overlayClose(target: String?, window: String?, pane: OverlayPane?)
        case overlayVisibility(target: String?, window: String?, pane: OverlayPane?, mode: OverlayVisibilityMode)
        case overlayFollow(target: String?, window: String?, pane: OverlayPane?, mode: ControlToggleMode)
        case overlayWrap(target: String?, window: String?, pane: OverlayPane?, mode: ControlToggleMode)
        case overlayExpand(target: String?, window: String?, pane: OverlayPane?, mode: ControlToggleMode)
        case overlaySearch(target: String?, window: String?, pane: OverlayPane?, request: TextSearchRequest)
        case overlayChanges(target: String?, window: String?, pane: OverlayPane?, forward: Bool)
        case overlayFiles(target: String?, window: String?, pane: OverlayPane?, to: String)
        case overlayReload(target: String?, window: String?, pane: OverlayPane?, current: Bool)
        case overlayNavigate(target: String?, window: String?, pane: OverlayPane?, HtmlNavigation)
        case overlayResize(target: String?, window: String?, sizePercent: Int?)
        case overlayPointResize(target: String?, window: String?, sizePercent: Int?, points: OverlayPointSize)
        case overlayResult(target: String?, window: String?, pane: OverlayPane?)
        case overlaySubmit(target: String?, window: String?, pane: OverlayPane?, value: String)
        case pageResult(UUID)
        case overlayCopy(target: String?, window: String?, pane: OverlayPane?)
        case overlayText(target: String?, window: String?, ControlSessionOverlayTextOptions)
        case hudOpen(target: String?, window: String?, HudSpec, ControlHudPlacement)
        case hudUpdate(target: String?, window: String?, HudSpec, ControlHudPlacement)
        case hudClose(target: String?, window: String?)
        case sessionBackground(target: String?, window: String?, ControlSessionBackgroundOptions)
        case sessionText(target: String?, window: String?, ControlSessionTextOptions)
        case windowNew(String?, minimized: Bool)
        case windowList
        case windowSelect(target: String?)
        case windowGo(WorkspaceNavigation)
        case windowClose(target: String?)
        case windowRename(target: String?, String)
        case windowDelete(target: String?)
        case windowResize(target: String?, width: Int, height: Int)
        case windowMove(target: String?, x: Int, y: Int, display: Int?)
        case windowZoom(target: String?)
        case windowFullscreen(target: String?)
        case windowMinimize(target: String?, mode: ControlToggleMode)
        case windowRemoteOpen(host: String, originWindow: String?)
        case pickOpen(PendingPick, window: String?, follow: Bool)
        case pickResult(target: String, window: String?)
        case pickCancel(target: String, window: String?)
        case askOpen(PendingAsk, target: String?, window: String?, placement: ControlAskPlacement, follow: Bool)
        case askAgent(PendingAsk, target: String?, window: String?, placement: ControlAskPlacement, token: String?)
        case askResult(target: String, window: String?)
        case askCancel(target: String, window: String?)
        case restoreClear
        case restoreCapture
    }

    var calls: [Call] = []
    var pageCalls: [PageCall] = []
    var nextPageCall = PageCallOutcome.value(.null)
    var heldQuestions: HeldQuestions?
    var nextTreeResponse = ControlResponse(ok: false, error: "tree not stubbed")
    var nextEventsReadResponse = ControlResponse(ok: false, error: "events.read not stubbed")
    var nextSessionNewResponse = ControlResponse(ok: true)
    var nextSessionDuplicateResponse = ControlResponse(ok: true)
    var nextWorkspaceFilterResponse = ControlResponse(ok: true)
    /// The store the `workspace.filter` / `workspace.focus` arms drive when set (nil = record-only), so a
    /// test can run the real command path against a live `AppStore` instead of asserting on routing alone.
    /// Only the id-spelling half of target resolution is supplied — `active`/prefix sugar and the `window`
    /// selector need the app-side `ControlTargetResolver` — so a test driving this store must address
    /// workspaces by full id and stay single-window, and must never re-implement a mode's semantics.
    var focusStore: AppStore?

    /// Target strings that reached a `focusStore`-backed arm but could not be resolved, so a "the store
    /// did not change" assertion cannot pass vacuously on a typo'd or sugar-spelled target.
    var unresolvedFocusTargets: [String] = []
    var nextSidebarVisibilityResponse = ControlResponse(ok: true)
    var nextSidebarViewModeResponse = ControlResponse(ok: true)
    var nextFlaggedViewLayoutResponse = ControlResponse(ok: true)
    var nextSidebarDensityResponse = ControlResponse(ok: true)
    var nextExpandResponse = ControlResponse(ok: true)
    var nextCollapseResponse = ControlResponse(ok: true)
    var nextSidebarWidthResponse = ControlResponse(ok: true)
    var nextFontResponse = ControlResponse(ok: true)
    var nextNotifyResponse = ControlResponse(ok: true)
    var nextKeymapListResponse = ControlResponse(ok: true)
    var nextHooksReloadResponse = ControlResponse(ok: true)
    var nextBrowserClearResponse = ControlResponse(ok: true)
    var nextBrowserLinksResponse = ControlResponse(ok: true)
    var nextHooksListResponse = ControlResponse(ok: true)
    var nextRecentResponse = ControlResponse(ok: true)
    var nextVersionResponse = ControlResponse(ok: true)
    var nextUpdateCheckResponse = ControlResponse(ok: true)
    var nextKeymapResponse = ControlResponse(ok: true)
    var nextConfigResponse = ControlResponse(ok: true)
    var nextThemeSetResponse = ControlResponse(ok: true)
    var nextThemeListResponse = ControlResponse(ok: true)
    var nextRestoreModeResponse = ControlResponse(ok: true)
    var nextZmxListResponse = ControlResponse(ok: true)
    var nextZmxPruneResponse = ControlResponse(ok: true)
    var nextZmxKillResponse = ControlResponse(ok: true)
    var nextZmxResetResponse = ControlResponse(ok: true)
    var nextRemoteTreeResponse = ControlResponse(ok: true)
    var nextRemoteAttachResponse = ControlResponse(ok: true)
    var nextQuickResponse = ControlResponse(ok: true)
    var nextQuickTypeResponse = ControlResponse(ok: true)
    var nextQuickTextResponse = ControlResponse(ok: true)
    var nextSessionTypeResponse = ControlResponse(ok: true)
    var nextSessionCopyResponse = ControlResponse(ok: true)
    var nextSessionPasteResponse = ControlResponse(ok: true)
    var nextSessionSelectAllResponse = ControlResponse(ok: true)
    var nextSessionSearchResponse = ControlResponse(ok: true)
    var nextOverlayOpenResponse = ControlResponse(ok: true)
    var nextOverlayCloseResponse = ControlResponse(ok: true)
    var nextOverlayResizeResponse = ControlResponse(ok: true)
    var nextOverlayResultResponse = ControlResponse(ok: true)
    var nextOverlayCopyResponse = ControlResponse(ok: true)
    var nextOverlayTextResponse = ControlResponse(ok: true)
    var nextHudOpenResponse = ControlResponse(ok: true)
    var nextHudUpdateResponse = ControlResponse(ok: true)
    var nextHudCloseResponse = ControlResponse(ok: true)
    var nextSessionBackgroundResponse = ControlResponse(ok: true)
    var nextSessionTextResponse = ControlResponse(ok: true)
    var nextSurfaceZoomResponse = ControlResponse(ok: true)
    var nextSurfaceCursorResponse = ControlResponse(ok: true, result: ControlResult(cursor: ControlCursor(column: 0)))
    var nextDashboardResponse = ControlResponse(ok: true)
    var nextWindowNewResponse = ControlResponse(ok: true)
    var nextWindowListResponse = ControlResponse(ok: true)
    var nextWindowSelectResponse = ControlResponse(ok: true)
    var nextWindowGoResponse = ControlResponse(ok: true)
    var nextWindowCloseResponse = ControlResponse(ok: true)
    var nextWindowRenameResponse = ControlResponse(ok: true)
    var nextWindowDeleteResponse = ControlResponse(ok: true)
    var nextWindowResizeResponse = ControlResponse(ok: true)
    var nextWindowMoveResponse = ControlResponse(ok: true)
    var nextWindowZoomResponse = ControlResponse(ok: true)
    var nextWindowFullscreenResponse = ControlResponse(ok: true)
    var nextWindowMinimizeResponse = ControlResponse(ok: true)
    var nextWindowRemoteOpenResponse = ControlResponse(ok: true)
    var nextPickOpenResponse = ControlResponse(ok: true)
    var nextPickResultResponse = ControlResponse(ok: true)
    var nextPickCancelResponse = ControlResponse(ok: true)
    var nextAskOpenResponse = ControlResponse(ok: true)
    var nextAskResultResponse = ControlResponse(ok: true)
    var nextAskCancelResponse = ControlResponse(ok: true)
    var nextRestoreClearResponse = ControlResponse(ok: true)
    var nextRestoreCaptureResponse = ControlResponse(ok: true)
    var nextSessionRestoreResponse = ControlResponse(ok: true)
    var nextSessionSwapResponse = ControlResponse(ok: true)
    var nextSessionRestartResponse = ControlResponse(ok: true)

    func callPage(_ call: PageCall) async -> PageCallOutcome {
        pageCalls.append(call)
        return nextPageCall
    }

    func controlTree(window: String?) -> ControlResponse {
        calls.append(.tree(window: window))
        return nextTreeResponse
    }

    func catalogOperation(_ opID: String, sent: CatalogPosition?, window: String?) -> ControlResponse {
        calls.append(.catalogOperation(opID: opID, sent: sent, window: window))
        return ControlResponse(ok: true)
    }

    func readEvents(_ options: ControlEventReadOptions) -> ControlResponse {
        calls.append(.eventsRead(options))
        return nextEventsReadResponse
    }

    func createSession(_ options: ControlSessionCreateOptions) -> ControlResponse {
        calls.append(.sessionNew(options))
        return nextSessionNewResponse
    }

    func duplicateSession(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.sessionDuplicate(target: target, window: window))
        return nextSessionDuplicateResponse
    }

    func selectSession(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.sessionSelect(target: target, window: window))
        return ControlResponse(ok: true)
    }

    func goSession(window: String?, direction: SessionNavigation) -> ControlResponse {
        calls.append(.sessionGo(window: window, direction))
        return ControlResponse(ok: true)
    }

    func closeSession(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.sessionClose(target: target, window: window))
        return ControlResponse(ok: true)
    }

    func closeSessions(_ targets: [String], window: String?) -> ControlResponse {
        calls.append(.sessionCloseBatch(targets: targets, window: window))
        return ControlResponse(ok: true)
    }

    func terminateSessions(_ targets: [String], window: String?, undoable: Bool) -> ControlResponse {
        calls.append(.sessionTerminate(targets: targets, window: window, undoable: undoable))
        return ControlResponse(ok: true)
    }

    func renameSession(_ target: String?, window: String?, name: String) -> ControlResponse {
        calls.append(.sessionRename(target: target, window: window, name))
        return ControlResponse(ok: true)
    }

    func revealSession(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.sessionReveal(target: target, window: window))
        return ControlResponse(ok: true)
    }

    func createWorkspace(window: String?, name: String?, collapsed: Bool) -> ControlResponse {
        calls.append(.workspaceNew(window: window, name, collapsed: collapsed))
        return ControlResponse(ok: true)
    }

    func selectWorkspace(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.workspaceSelect(target: target, window: window))
        return ControlResponse(ok: true)
    }

    func goWorkspace(window: String?, direction: WorkspaceNavigation) -> ControlResponse {
        calls.append(.workspaceGo(window: window, direction))
        return ControlResponse(ok: true)
    }

    func renameWorkspace(_ target: String?, window: String?, name: String) -> ControlResponse {
        calls.append(.workspaceRename(target: target, window: window, name))
        return ControlResponse(ok: true)
    }

    func deleteWorkspace(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.workspaceDelete(target: target, window: window))
        return ControlResponse(ok: true)
    }

    func moveSession(_ target: String?, window: String?, move: ControlSessionMove) -> ControlResponse {
        calls.append(.sessionMove(target: target, window: window, move))
        return ControlResponse(ok: true)
    }

    func moveSessions(_ targets: [String], window: String?, move: ControlSessionMove) -> ControlResponse {
        calls.append(.sessionMoveBatch(targets: targets, window: window, move))
        return ControlResponse(ok: true)
    }

    func moveWorkspace(_ target: String?, window: String?, direction: ReorderDirection) -> ControlResponse {
        calls.append(.workspaceMove(target: target, window: window, direction))
        return ControlResponse(ok: true)
    }

    func focusWorkspace(_ target: String?, window: String?, mode: ControlWorkspaceFocusMode) -> ControlResponse {
        calls.append(.workspaceFocus(target: target, window: window, mode))
        // hands the parsed mode to the SAME `applyFocusMode` the real arm calls, never its own version.
        if let store = focusStore {
            if let id = UUID(uuidString: target ?? "") {
                store.applyFocusMode(mode, to: id)
            } else {
                unresolvedFocusTargets.append(target ?? "active")
            }
        }
        return ControlResponse(ok: true)
    }

    func setWorkspaceFilter(window: String?, mode: ControlToggleMode) -> ControlResponse {
        calls.append(.workspaceFilter(window: window, mode))
        if let store = focusStore { store.applyWorkspaceFilter(mode) }
        return nextWorkspaceFilterResponse
    }

    func attachCompanionPage(_ target: String?, window: String?) -> ControlResponse {
        attachCompanionPage(target, window: window, acceptsFiles: false)
    }

    func attachCompanionPage(_ target: String?, window: String?, acceptsFiles: Bool) -> ControlResponse {
        calls.append(.companionPageAttach(target: target, window: window, acceptsFiles: acceptsFiles))
        return ControlResponse(ok: true)
    }

    func duplicateAsCompanion(_ target: String?, window: String?, select: Bool) -> ControlResponse {
        calls.append(.companionDuplicate(target: target, window: window, select: select))
        return ControlResponse(ok: true)
    }

    func convertToCompanion(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.companionConvert(target: target, window: window))
        return ControlResponse(ok: true)
    }

    func moveCompanion(_ target: String?, parent: String, index: Int?, window: String?) -> ControlResponse {
        calls.append(.companionMove(target: target, parent: parent, index: index, window: window))
        return ControlResponse(ok: true)
    }

    func promoteCompanion(_ target: String?, placement: ControlCompanionPromotion, window: String?) -> ControlResponse {
        calls.append(.companionPromote(target: target, placement: placement, window: window))
        return ControlResponse(ok: true)
    }

    func createPageCompanion(_ target: String?, window: String?, options: ControlSessionOverlayOpenOptions) -> ControlResponse {
        calls.append(.companionPage(target: target, window: window, options: options))
        return ControlResponse(ok: true)
    }

    func createPageSession(_ target: String?, window: String?, options: ControlSessionOverlayOpenOptions) -> ControlResponse {
        calls.append(.pageSession(target: target, window: window, options: options))
        return ControlResponse(ok: true)
    }

    func createCompanion(_ target: String?, options: CompanionOptions, window: String?) -> ControlResponse {
        calls.append(.companionNew(target: target, options: options, window: window))
        return ControlResponse(ok: true)
    }

    func setSessionExpansion(_ target: String?, window: String?, expanded: Bool) -> ControlResponse {
        calls.append(.sessionExpansion(target: target, window: window, expanded: expanded))
        return ControlResponse(ok: true)
    }

    func setWorkspaceExpansion(_ target: String?, window: String?, expanded: Bool) -> ControlResponse {
        calls.append(.workspaceExpansion(target: target, window: window, expanded: expanded))
        return ControlResponse(ok: true)
    }

    func setWorkspaceFlag(_ target: String?, window: String?, mode: ControlToggleMode) -> ControlResponse {
        calls.append(.workspaceFlag(target: target, window: window, mode))
        return ControlResponse(ok: true, result: ControlResult(id: target))
    }

    func setSessionFlag(_ target: String?, window: String?, mode: String?) -> ControlResponse {
        calls.append(.sessionFlag(target: target, window: window, mode))
        return ControlResponse(ok: true)
    }

    func moveFlaggedSession(_ target: String?, window: String?, anchor: String,
                            placement: FlaggedOrderPlacement) -> ControlResponse {
        calls.append(.flaggedMove(target: target, window: window, anchor: anchor, placement))
        return ControlResponse(ok: true)
    }

    func setSessionTint(_ target: String?, window: String?, update: ControlTintUpdate) -> ControlResponse {
        calls.append(.sessionTint(target: target, window: window, update))
        return ControlResponse(ok: true)
    }

    func setWorkspaceTint(_ target: String?, window: String?, update: ControlTintUpdate) -> ControlResponse {
        calls.append(.workspaceTint(target: target, window: window, update))
        return ControlResponse(ok: true)
    }

    func setSessionContext(_ target: String?, window: String?, context: String?) -> ControlResponse {
        calls.append(.sessionContext(target: target, window: window, context: context))
        return ControlResponse(ok: true)
    }

    func setSessionInfo(_ target: String?, window: String?, info: SessionInfo?) -> ControlResponse {
        calls.append(.sessionInfo(target: target, window: window, info: info))
        return ControlResponse(ok: true)
    }

    func setSessionProgress(_ target: String?, window: String?, write: ControlProgressWrite) -> ControlResponse {
        calls.append(.sessionProgress(target: target, window: window, write))
        return ControlResponse(ok: true)
    }

    func markSessionSeen(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.markSessionSeen(target: target, window: window))
        return ControlResponse(ok: true)
    }

    func setSessionStatus(_ target: String?, window: String?,
                          update: ControlSessionStatusUpdate) -> ControlResponse {
        calls.append(.sessionStatus(target: target, window: window, update))
        return ControlResponse(ok: true)
    }

    func setSessionRestore(_ target: String?, window: String?,
                           update: ControlSessionRestoreUpdate) -> ControlResponse {
        calls.append(.sessionRestore(target: target, window: window, update))
        return nextSessionRestoreResponse
    }

    func restartSessionPane(_ target: String?, window: String?,
                            options: ControlSessionRestartOptions) async -> ControlResponse {
        calls.append(.sessionRestart(target: target, window: window, options))
        return nextSessionRestartResponse
    }

    func splitSession(_ target: String?, window: String?, mode: String?) -> ControlResponse {
        splitSession(target, window: window, mode: mode, axis: nil)
    }

    func splitSession(_ target: String?, window: String?, mode: String?, axis: SplitAxis?) -> ControlResponse {
        calls.append(.sessionSplit(target: target, window: window, mode, axis))
        return ControlResponse(ok: true)
    }

    func closeSessionSplit(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.sessionSplitClose(target: target, window: window))
        return ControlResponse(ok: true)
    }

    func swapSessionPanes(_ target: String?, window: String?) async -> ControlResponse {
        calls.append(.sessionSwap(target: target, window: window))
        return nextSessionSwapResponse
    }

    func takeSessionLead(_ target: String?, window: String?, pane: StatusPane?) -> ControlResponse {
        calls.append(.sessionLead(target: target, window: window, pane: pane))
        return ControlResponse(ok: true, result: ControlResult(id: "session-id"))
    }

    func takeSessionLead(_ target: String?, window: String?, identity: UUID) -> ControlResponse {
        calls.append(.sessionLeadIdentity(target: target, window: window, identity: identity))
        return ControlResponse(ok: true, result: ControlResult(id: "session-id"))
    }

    func scratchSession(_ target: String?, window: String?, mode: String?,
                        command: String?) -> ControlResponse {
        scratchSession(target, window: window, mode: mode, command: command, follow: false)
    }

    func scratchSession(_ target: String?, window: String?, mode: String?, command: String?,
                        follow: Bool) -> ControlResponse {
        calls.append(.sessionScratch(target: target, window: window, mode, command: command, follow: follow))
        return ControlResponse(ok: true)
    }

    func focusSessionPane(_ target: String?, window: String?, pane: String?) -> ControlResponse {
        calls.append(.sessionFocus(target: target, window: window, pane))
        return ControlResponse(ok: true)
    }

    func resizeSplit(_ target: String?, window: String?, resize: ControlSplitResize) -> ControlResponse {
        calls.append(.sessionResize(target: target, window: window, resize))
        return ControlResponse(ok: true)
    }

    func setSurfaceZoom(_ target: String?, window: String?, mode: ControlToggleMode) -> ControlResponse {
        calls.append(.surfaceZoom(target: target, window: window, mode))
        return nextSurfaceZoomResponse
    }

    func readSurfaceCursor(_ target: String?, window: String?) -> ControlResponse {
        readSurfaceCursor(target, window: window, paneID: nil)
    }

    func readSurfaceCursor(_ target: String?, window: String?, paneID: String?) -> ControlResponse {
        calls.append(.surfaceCursor(target: target, window: window, paneID: paneID))
        return nextSurfaceCursorResponse
    }

    func setDashboard(targets: [String], window: String?, close: Bool,
                      fontMode: DashboardFontMode, mru: Bool) -> ControlResponse {
        calls.append(.dashboard(targets: targets, window: window, close: close, fontMode: fontMode, mru: mru))
        return nextDashboardResponse
    }

    func font(_ target: String?, window: String?, pane: StatusPane?, action: String) -> ControlResponse {
        calls.append(.font(target: target, window: window, pane: pane, action))
        return nextFontResponse
    }

    func runAction(_ action: Action) -> ControlResponse {
        calls.append(.actionRun(action))
        return ControlResponse(ok: true)
    }

    func reloadKeymap() -> ControlResponse {
        calls.append(.keymapReload)
        return nextKeymapResponse
    }

    func listKeymap() -> ControlResponse {
        calls.append(.keymapList)
        return nextKeymapListResponse
    }

    func runCustomCommand(name: String, target: String?, window: String?) -> ControlResponse {
        calls.append(.keymapRun(name: name, target: target, window: window))
        return ControlResponse(ok: true, result: ControlResult(id: "sess"))
    }

    func reloadHooks() -> ControlResponse {
        calls.append(.hooksReload)
        return nextHooksReloadResponse
    }

    func listHooks() -> ControlResponse {
        calls.append(.hooksList)
        return nextHooksListResponse
    }

    func listRecentClosed() -> ControlResponse {
        calls.append(.recentList)
        return nextRecentResponse
    }

    func clearRecentClosed() -> ControlResponse {
        calls.append(.recentClear)
        return nextRecentResponse
    }

    func openRecentClosed(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.recentOpen(target: target, window: window))
        return nextRecentResponse
    }

    func clearBrowser() async -> ControlResponse {
        calls.append(.browserClear)
        return nextBrowserClearResponse
    }

    func linkOpenMode(_ mode: LinkOpenMode?) -> ControlResponse {
        calls.append(.browserLinks(mode))
        return nextBrowserLinksResponse
    }

    func appIdentity() -> ControlResponse {
        calls.append(.version)
        return nextVersionResponse
    }

    func checkForUpdates() async -> ControlResponse {
        calls.append(.updateCheck)
        return nextUpdateCheckResponse
    }

    func reloadGhosttyConfig() -> ControlResponse {
        calls.append(.configReload)
        return nextConfigResponse
    }

    func sendNotification(_ target: String?, window: String?,
                          title: String?, body: String) -> ControlResponse {
        calls.append(.notify(target: target, window: window, title: title, body: body))
        return nextNotifyResponse
    }

    func setTheme(args: ControlArgs?) -> ControlResponse {
        calls.append(.themeSet(args?.name))
        return nextThemeSetResponse
    }

    func listThemes() -> ControlResponse {
        calls.append(.themeList)
        return nextThemeListResponse
    }

    func readRestoreMode() -> ControlResponse {
        calls.append(.restoreModeRead)
        return nextRestoreModeResponse
    }

    func setRestoreMode(_ mode: RestoreMode) -> ControlResponse {
        calls.append(.restoreModeSet(mode))
        return nextRestoreModeResponse
    }

    func listZmxDaemons() -> ControlResponse {
        calls.append(.zmxList)
        return nextZmxListResponse
    }

    func readZmxScreen(name: String, fullBuffer: Bool, lines: Int?) -> ControlResponse {
        calls.append(.zmxScreen(name: name, fullBuffer: fullBuffer, lines: lines))
        return ControlResponse(ok: true, result: ControlResult(text: "screen"))
    }

    func pruneZmxDaemons() -> ControlResponse {
        calls.append(.zmxPrune)
        return nextZmxPruneResponse
    }

    func killZmxDaemon(target: String, window: String?, pane: ZmxPaneRole) -> ControlResponse {
        calls.append(.zmxKill(target: target, window: window, pane: pane))
        return nextZmxKillResponse
    }

    func killZmxPane(target: String, window: String?, pane: ZmxPaneRole, paneID: String) -> ControlResponse {
        calls.append(.zmxKillPane(target: target, window: window, pane: pane, paneID: paneID))
        return nextZmxKillResponse
    }

    func resetLiveSessions() -> ControlResponse {
        calls.append(.zmxReset)
        return nextZmxResetResponse
    }

    func remoteTree(host: String?) async -> ControlResponse {
        calls.append(.zmxTree(host: host))
        return nextRemoteTreeResponse
    }

    func openPresentation(session: String) -> ControlResponse {
        calls.append(.zmxPresent(session: session))
        return ControlResponse(ok: true, result: ControlResult(id: session))
    }

    func claimOverlayJob(_ job: String) -> ControlResponse {
        calls.append(.claimOverlayJob(job))
        return ControlResponse(ok: true, result: ControlResult(id: job))
    }

    func attachRemoteSession(host: String, session: String) async -> ControlResponse {
        calls.append(.zmxAttach(host: host, session: session))
        return nextRemoteAttachResponse
    }

    func setSidebarVisibility(_ mode: ControlToggleMode) -> ControlResponse {
        calls.append(.sidebarVisibility(mode))
        return nextSidebarVisibilityResponse
    }

    func setSidebarViewMode(_ mode: ControlSidebarViewMode) -> ControlResponse {
        calls.append(.sidebarViewMode(mode))
        return nextSidebarViewModeResponse
    }

    func setFlaggedViewLayout(_ mode: ControlFlaggedLayoutMode) -> ControlResponse {
        calls.append(.flaggedViewLayout(mode))
        return nextFlaggedViewLayoutResponse
    }

    func setSidebarDensity(_ mode: ControlSidebarDensityMode) -> ControlResponse {
        calls.append(.sidebarDensity(mode))
        return nextSidebarDensityResponse
    }

    func expandSidebar(window: String?) -> ControlResponse {
        calls.append(.expand(window: window))
        return nextExpandResponse
    }

    func collapseSidebar(window: String?) -> ControlResponse {
        calls.append(.collapse(window: window))
        return nextCollapseResponse
    }

    func setSidebarWidth(_ points: Double, window: String?) -> ControlResponse {
        calls.append(.sidebarWidth(points: points, window: window))
        return nextSidebarWidthResponse
    }

    func setQuickTerminal(mode: String?) -> ControlResponse {
        calls.append(.quick(mode))
        return nextQuickResponse
    }

    func typeQuick(text: String) async -> ControlResponse {
        calls.append(.quickType(text: text))
        return nextQuickTypeResponse
    }

    func readQuickText(all: Bool, lines: Int?) async -> ControlResponse {
        calls.append(.quickText(all: all, lines: lines))
        return nextQuickTextResponse
    }

    func typeSession(_ target: String?, window: String?,
                     options: ControlSessionTypeOptions) async -> ControlResponse {
        calls.append(.sessionType(target: target, window: window, options))
        return nextSessionTypeResponse
    }

    func copySessionSelection(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.sessionCopy(target: target, window: window))
        return nextSessionCopyResponse
    }

    func pasteSession(_ target: String?, window: String?, pane: StatusPane?) -> ControlResponse {
        calls.append(.sessionPaste(target: target, window: window, pane: pane))
        return nextSessionPasteResponse
    }

    func pasteSessionText(_ target: String?, window: String?, pane: StatusPane?, paneID: String?,
                          text: String) -> ControlResponse {
        calls.append(.sessionPasteText(target: target, window: window, pane: pane, paneID: paneID, text: text))
        return nextSessionPasteResponse
    }

    func selectAllSession(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.sessionSelectAll(target: target, window: window))
        return nextSessionSelectAllResponse
    }

    func searchSession(_ target: String?, window: String?,
                       text: String?, to: String?) async -> ControlResponse {
        calls.append(.sessionSearch(target: target, window: window, text: text, to: to))
        return nextSessionSearchResponse
    }

    func openSessionOverlay(_ target: String?, window: String?,
                            options: ControlSessionOverlayOpenOptions) -> ControlResponse {
        calls.append(.overlayOpen(target: target, window: window, options))
        return nextOverlayOpenResponse
    }

    func reloadSessionOverlay(_ target: String?, window: String?, pane: OverlayPane?, current: Bool) -> ControlResponse {
        calls.append(.overlayReload(target: target, window: window, pane: pane, current: current))
        return ControlResponse(ok: true)
    }

    func navigateSessionOverlay(_ target: String?, window: String?, pane: OverlayPane?,
                                navigation: HtmlNavigation) -> ControlResponse {
        calls.append(.overlayNavigate(target: target, window: window, pane: pane, navigation))
        return ControlResponse(ok: true)
    }

    func closeSessionOverlay(_ target: String?, window: String?, pane: OverlayPane?) -> ControlResponse {
        calls.append(.overlayClose(target: target, window: window, pane: pane))
        return nextOverlayCloseResponse
    }

    func setSessionOverlayVisibility(_ target: String?, window: String?, pane: OverlayPane?,
                                     mode: OverlayVisibilityMode) -> ControlResponse {
        calls.append(.overlayVisibility(target: target, window: window, pane: pane, mode: mode))
        return ControlResponse(ok: true, result: ControlResult(id: target, text: "hidden"))
    }

    func setSessionOverlayFollow(_ target: String?, window: String?, pane: OverlayPane?,
                                 mode: ControlToggleMode) -> ControlResponse {
        calls.append(.overlayFollow(target: target, window: window, pane: pane, mode: mode))
        return ControlResponse(ok: true, result: ControlResult(id: target, text: "following"))
    }

    func setSessionOverlayWrap(_ target: String?, window: String?, pane: OverlayPane?,
                               mode: ControlToggleMode) -> ControlResponse {
        calls.append(.overlayWrap(target: target, window: window, pane: pane, mode: mode))
        return ControlResponse(ok: true, result: ControlResult(id: target, text: "wrapped"))
    }

    func setSessionOverlayExpand(_ target: String?, window: String?, pane: OverlayPane?,
                                 mode: ControlToggleMode) -> ControlResponse {
        calls.append(.overlayExpand(target: target, window: window, pane: pane, mode: mode))
        return ControlResponse(ok: true, result: ControlResult(id: target, text: "expanded"))
    }

    func searchSessionOverlay(_ target: String?, window: String?, pane: OverlayPane?,
                              request: TextSearchRequest) async -> ControlResponse {
        calls.append(.overlaySearch(target: target, window: window, pane: pane, request: request))
        return ControlResponse(ok: true, result: ControlResult(id: target, text: "1 of 2"))
    }

    func stepSessionOverlayChanges(_ target: String?, window: String?, pane: OverlayPane?,
                                   forward: Bool) async -> ControlResponse {
        calls.append(.overlayChanges(target: target, window: window, pane: pane, forward: forward))
        return ControlResponse(ok: true, result: ControlResult(id: target, text: "3 of 7"))
    }

    func goSessionOverlayFiles(_ target: String?, window: String?, pane: OverlayPane?, to: String) async -> ControlResponse {
        calls.append(.overlayFiles(target: target, window: window, pane: pane, to: to))
        return ControlResponse(ok: true, result: ControlResult(id: target, text: "2 of 4: b.go"))
    }

    func resizeSessionOverlay(_ target: String?, window: String?, sizePercent: Int?) -> ControlResponse {
        calls.append(.overlayResize(target: target, window: window, sizePercent: sizePercent))
        return nextOverlayResizeResponse
    }

    func resizeSessionOverlay(_ target: String?, window: String?, sizePercent: Int?,
                              points: OverlayPointSize) -> ControlResponse {
        calls.append(.overlayPointResize(target: target, window: window, sizePercent: sizePercent, points: points))
        return nextOverlayResizeResponse
    }

    func sessionOverlayResult(_ target: String?, window: String?, pane: OverlayPane?) -> ControlResponse {
        calls.append(.overlayResult(target: target, window: window, pane: pane))
        return nextOverlayResultResponse
    }

    func submitSessionOverlay(_ target: String?, window: String?, pane: OverlayPane?, value: String) -> ControlResponse {
        calls.append(.overlaySubmit(target: target, window: window, pane: pane, value: value))
        return ControlResponse(ok: true)
    }

    func htmlPageResult(_ pageID: UUID) -> ControlResponse {
        calls.append(.pageResult(pageID))
        return ControlResponse(ok: true)
    }

    func copySessionOverlaySelection(_ target: String?, window: String?, pane: OverlayPane?) -> ControlResponse {
        calls.append(.overlayCopy(target: target, window: window, pane: pane))
        return nextOverlayCopyResponse
    }

    func readSessionOverlayText(_ target: String?, window: String?,
                                options: ControlSessionOverlayTextOptions) -> ControlResponse {
        calls.append(.overlayText(target: target, window: window, options))
        return nextOverlayTextResponse
    }

    func openHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse {
        openHud(target, window: window, spec: spec, placement: ControlHudPlacement())
    }

    func openHud(_ target: String?, window: String?, spec: HudSpec,
                 placement: ControlHudPlacement) -> ControlResponse {
        calls.append(.hudOpen(target: target, window: window, spec, placement))
        return nextHudOpenResponse
    }

    func updateHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse {
        updateHud(target, window: window, spec: spec, placement: ControlHudPlacement())
    }

    func updateHud(_ target: String?, window: String?, spec: HudSpec,
                   placement: ControlHudPlacement) -> ControlResponse {
        calls.append(.hudUpdate(target: target, window: window, spec, placement))
        return nextHudUpdateResponse
    }

    func closeHud(_ target: String?, window: String?) -> ControlResponse {
        calls.append(.hudClose(target: target, window: window))
        return nextHudCloseResponse
    }

    func setSessionBackground(_ target: String?, window: String?,
                              options: ControlSessionBackgroundOptions) -> ControlResponse {
        calls.append(.sessionBackground(target: target, window: window, options))
        return nextSessionBackgroundResponse
    }

    func readSessionText(_ target: String?, window: String?, options: ControlSessionTextOptions) -> ControlResponse {
        calls.append(.sessionText(target: target, window: window, options))
        return nextSessionTextResponse
    }

    func windowNew(name: String?, minimized: Bool) async -> ControlResponse {
        calls.append(.windowNew(name, minimized: minimized))
        return nextWindowNewResponse
    }

    func windowList() -> ControlResponse {
        calls.append(.windowList)
        return nextWindowListResponse
    }

    func windowSelect(_ target: String?) async -> ControlResponse {
        calls.append(.windowSelect(target: target))
        return nextWindowSelectResponse
    }

    func windowGo(direction: WorkspaceNavigation) -> ControlResponse {
        calls.append(.windowGo(direction))
        return nextWindowGoResponse
    }

    func windowClose(_ target: String?) async -> ControlResponse {
        calls.append(.windowClose(target: target))
        return nextWindowCloseResponse
    }

    func windowRename(_ target: String?, name: String) -> ControlResponse {
        calls.append(.windowRename(target: target, name))
        return nextWindowRenameResponse
    }

    func windowDelete(_ target: String?) -> ControlResponse {
        calls.append(.windowDelete(target: target))
        return nextWindowDeleteResponse
    }

    func windowResize(_ target: String?, width: Int, height: Int) -> ControlResponse {
        calls.append(.windowResize(target: target, width: width, height: height))
        return nextWindowResizeResponse
    }

    func windowMove(_ target: String?, x: Int, y: Int, display: Int?) -> ControlResponse {
        calls.append(.windowMove(target: target, x: x, y: y, display: display))
        return nextWindowMoveResponse
    }

    func windowZoom(_ target: String?) -> ControlResponse {
        calls.append(.windowZoom(target: target))
        return nextWindowZoomResponse
    }

    func windowFullscreen(_ target: String?) -> ControlResponse {
        calls.append(.windowFullscreen(target: target))
        return nextWindowFullscreenResponse
    }

    func windowMinimize(_ target: String?, mode: ControlToggleMode) async -> ControlResponse {
        calls.append(.windowMinimize(target: target, mode: mode))
        return nextWindowMinimizeResponse
    }

    func windowRemoteOpen(host: String) async -> ControlResponse {
        await windowRemoteOpen(host: host, originWindow: nil)
    }

    func windowRemoteOpen(host: String, originWindow: String?) async -> ControlResponse {
        calls.append(.windowRemoteOpen(host: host, originWindow: originWindow))
        return nextWindowRemoteOpenResponse
    }

    func openPick(_ pick: PendingPick, window: String?, follow: Bool) -> ControlResponse {
        calls.append(.pickOpen(pick, window: window, follow: follow))
        return nextPickOpenResponse
    }

    func pickResult(_ target: String, window: String?) -> ControlResponse {
        calls.append(.pickResult(target: target, window: window))
        return nextPickResultResponse
    }

    func cancelPick(_ target: String, window: String?) -> ControlResponse {
        calls.append(.pickCancel(target: target, window: window))
        return nextPickCancelResponse
    }

    func openAsk(_ ask: PendingAsk, target: String?, window: String?,
                 placement: ControlAskPlacement, follow: Bool) -> ControlResponse {
        calls.append(.askOpen(ask, target: target, window: window, placement: placement, follow: follow))
        return nextAskOpenResponse
    }

    func openAgentAsk(_ ask: PendingAsk, target: String?, window: String?, placement: ControlAskPlacement,
                      token: String?) -> ControlResponse {
        calls.append(.askAgent(ask, target: target, window: window, placement: placement, token: token))
        return nextAskOpenResponse
    }

    func askResult(_ target: String, window: String?) -> ControlResponse {
        calls.append(.askResult(target: target, window: window))
        return nextAskResultResponse
    }

    func cancelAsk(_ target: String, window: String?) -> ControlResponse {
        calls.append(.askCancel(target: target, window: window))
        return nextAskCancelResponse
    }

    func clearRestoreCommands() -> ControlResponse {
        calls.append(.restoreClear)
        return nextRestoreClearResponse
    }

    func captureRestoreCommands() -> ControlResponse {
        calls.append(.restoreCapture)
        return nextRestoreCaptureResponse
    }

    struct Queued: Equatable {
        let id: String
        let from: String?
        let recipients: [MessageRecipient]
    }

    struct Scope: Equatable {
        let workspace: String?
        let window: String?
    }

    var messagePanes: [MessageAddress: MessageRecipient] = [:]
    var broadcastPanes: [MessageRecipient] = []
    var queuedMessages: [Queued] = []
    var broadcastScopes: [Scope] = []
    /// messagesUnsupported answers what the `ControlActions` default answers, for a host without the bus.
    var messagesUnsupported = false

    var messageFailures: [MessageAddress: MessagePaneError] = [:]

    func resolveMessagePane(_ address: MessageAddress) -> Result<MessageRecipient, MessagePaneError> {
        if messagesUnsupported { return .failure(.unsupported) }
        if let failure = messageFailures[address] { return .failure(failure) }
        guard let recipient = messagePanes[address] else {
            let pane = switch address.pane {
            case .id(let id): id.uuidString
            case .role(let role): role.rawValue
            }
            return .failure(MessagePaneError("pane not found: \(address.session):\(pane)"))
        }
        return .success(recipient)
    }

    func messagePanes(workspace: String?, window: String?) -> Result<[MessageRecipient], MessagePaneError> {
        broadcastScopes.append(Scope(workspace: workspace, window: window))
        return .success(broadcastPanes)
    }

    func messageQueued(_ messageID: UUID, from: String?, to recipients: [MessageRecipient]) {
        queuedMessages.append(Queued(id: messageID.uuidString, from: from, recipients: recipients))
    }
}
