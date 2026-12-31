import Foundation

// Default `ControlActions` implementations, kept out of `ControlDispatcher.swift` so that file stays
// inside the 1000-line limit. They keep outside conformers building when the shared protocol grows:
// Mac-only commands refuse by name rather than answering an empty success, and compatibility overloads
// delegate to the older form.
public extension ControlActions {
    func resolveMessagePane(_: MessageAddress) -> Result<MessageRecipient, MessagePaneError> {
        .failure(.unsupported)
    }

    func messagePanes(workspace _: String?, window _: String?) -> Result<[MessageRecipient], MessagePaneError> {
        .failure(.unsupported)
    }

    func openReview(_: String?, window _: String?, options _: ControlReviewOpenOptions) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("review.open"))
    }

    func endReview(_: UUID, outcome _: ReviewOutcome, with _: ReviewAnswers?) async -> ReviewFailure? {
        .refused(ControlActionsUnsupported.message("review"))
    }

    func moveReview(_: UUID, to _: String) async -> ReviewFailure? { .refused(ControlActionsUnsupported.message("review.move")) }

    func putReviewAside(_: UUID) async -> ReviewFailure? { .refused(ControlActionsUnsupported.message("review.later")) }

    var remoteReviews: Set<UUID> { [] }

    func runRemoteReview(_ request: ControlRequest, id _: UUID) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message(request.cmd.rawValue))
    }

    func messageQueued(_: UUID, from _: String?, to _: [MessageRecipient]) {}

    func pasteSessionText(_: String?, window _: String?, pane _: StatusPane?, paneID _: String?,
                          text _: String) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.paste.text"))
    }

    func attachCompanionPage(_: String?, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.companion.page.attach"))
    }

    func selectSession(_ target: String?, window: String?, reveal _: Bool) -> ControlResponse {
        selectSession(target, window: window)
    }

    // keeps an existing conformer's two-argument implementation answering
    func attachCompanionPage(_ target: String?, window: String?, acceptsFiles _: Bool) -> ControlResponse {
        attachCompanionPage(target, window: window)
    }

    func duplicateAsCompanion(_: String?, window _: String?, select _: Bool) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.companion.duplicate"))
    }

    func convertToCompanion(_: String?, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.companion.convert"))
    }

    func moveCompanion(_: String?, parent _: String, index _: Int?, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.companion.move"))
    }

    func promoteCompanion(_: String?, placement _: ControlCompanionPromotion, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.companion.promote"))
    }

    func createPageCompanion(_: String?, window _: String?, options _: ControlSessionOverlayOpenOptions) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.companion.page"))
    }

    func createPageSession(_: String?, window _: String?, options _: ControlSessionOverlayOpenOptions) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.page"))
    }

    func createCompanion(_: String?, options _: CompanionOptions, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.companion.new"))
    }

    func newRemoteSession(_: RemoteSessionCreate) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.remote.new"))
    }

    func setSessionExpansion(_: String?, window _: String?, expanded: Bool) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message(expanded ? "session.expand" : "session.collapse"))
    }

    func reloadSessionOverlay(_: String?, window _: String?, pane _: OverlayPane?, current _: Bool) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.reload"))
    }

    func navigateSessionOverlay(_: String?, window _: String?, pane _: OverlayPane?,
                                navigation _: HtmlNavigation) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.navigate"))
    }

    func submitSessionOverlay(_: String?, window _: String?, pane _: OverlayPane?, value _: String) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.submit"))
    }

    func setSessionOverlayVisibility(_: String?, window _: String?, pane _: OverlayPane?,
                                     mode: OverlayVisibilityMode) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.\(mode.rawValue)"))
    }

    func readSessionOverlayPage(_: String?, window _: String?, pane _: OverlayPane?,
                                visibleText _: Bool) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.page"))
    }

    func callPage(_: PageCall) async -> PageCallOutcome {
        .failure(.noService, ControlActionsUnsupported.message("session.overlay.call"))
    }

    func setSessionOverlayFollow(_: String?, window _: String?, pane _: OverlayPane?,
                                 mode _: ControlToggleMode) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.follow"))
    }

    func setSessionOverlayWrap(_: String?, window _: String?, pane _: OverlayPane?,
                               mode _: ControlToggleMode) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.wrap"))
    }

    func setSessionOverlayExpand(_: String?, window _: String?, pane _: OverlayPane?,
                                 mode _: ControlToggleMode) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.expand"))
    }

    func searchSessionOverlay(_: String?, window _: String?, pane _: OverlayPane?,
                              request _: TextSearchRequest) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.search"))
    }

    func stepSessionOverlayChanges(_: String?, window _: String?, pane _: OverlayPane?,
                                   forward _: Bool) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.changes"))
    }

    func openSessionPanel(_: String?, window _: String?, options _: ControlSessionPanelOpenOptions) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.open --session"))
    }

    func goSessionOverlayFiles(_: String?, window _: String?, pane _: OverlayPane?, to _: String) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.files"))
    }

    func openSessionOverlayFile(_: String?, window _: String?, pane _: OverlayPane?, path _: String) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.open.file"))
    }

    func setSessionOverlayDiff(_: String?, window _: String?, pane _: OverlayPane?, mode _: ControlToggleMode) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.diff"))
    }

    // outcomes live in agtermCore, so every host answers the read the same way and owes no conformance
    func htmlPageResult(_ pageID: UUID) -> ControlResponse {
        HtmlPageOutcomes.shared.response(for: pageID)
    }

    func openAsk(_: PendingAsk, target _: String?, window _: String?,
                 placement _: ControlAskPlacement, follow _: Bool) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("ask.open"))
    }

    func openAgentAsk(_: PendingAsk, target _: String?, window _: String?,
                      placement _: ControlAskPlacement, token _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("ask.agent"))
    }

    func askResult(_: String, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("ask.result"))
    }

    func insertText(window _: String, target _: InsertTarget, text _: String) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("insert"))
    }

    func cancelAsk(_: String, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("ask.cancel"))
    }

    func setFlaggedViewLayout(_: ControlFlaggedLayoutMode) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.flagged-layout"))
    }

    func setSidebarDensity(_: ControlSidebarDensityMode) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.density"))
    }

    func setSidebarWorkspaceWeight(_: SidebarWorkspaceWeight) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.workspace-weight"))
    }

    func moveFlaggedSession(_: String?, window _: String?, anchor _: String,
                            placement _: FlaggedOrderPlacement) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.flag move"))
    }

    func setWorkspaceFlag(_: String?, window _: String?, mode _: ControlToggleMode) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("workspace.flag"))
    }

    func reloadHooks() -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("hooks.reload"))
    }

    func listHooks() -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("hooks.list"))
    }

    func clearBrowser() async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("browser.clear"))
    }

    func checkForUpdates() async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("update.check"))
    }

    func listRemotes() async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("remote.list"))
    }

    func linkOpenMode(_: LinkOpenMode?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("browser.links"))
    }

    func runAction(_: Action) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message(Command.actionRun.rawValue))
    }

    func runCustomCommand(name _: String, target _: String?, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("keymap.run"))
    }

    /// `agterm-linux` may implement only the unpinned method; a pinned run it cannot place is refused.
    func runCustomCommand(name: String, target: String?, window: String?, paneID: String?) -> ControlResponse {
        guard paneID == nil else { return ControlResponse(ok: false, error: ControlActionsUnsupported.message("keymap.run.pane")) }
        return runCustomCommand(name: name, target: target, window: window)
    }

    func readRestoreMode() -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("restore.mode"))
    }

    func setRestoreMode(_: RestoreMode) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("restore.mode"))
    }

    func listZmxDaemons() -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.list"))
    }

    func pruneZmxDaemons() -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.prune"))
    }

    func readZmxScreen(name _: String, fullBuffer _: Bool, lines _: Int?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.screen"))
    }

    func closeSessionPane(_ target: String?, window: String?, paneID _: String) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.split.close.pane"))
    }

    func killZmxPane(target _: String, window _: String?, pane _: ZmxPaneRole, paneID _: String) -> ControlResponse {
        ControlResponse(ok: false, error: "zmx.kill.pane is not supported by this control host")
    }

    func killZmxDaemon(target _: String, window _: String?, pane _: ZmxPaneRole) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.kill"))
    }

    func resetLiveSessions() -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.reset"))
    }

    func openPresentation(session _: String) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.present"))
    }

    // only a headless server owns a catalog; a remote window must never bind to a live Mac's windows
    func catalogSubscribe() -> ControlResponse {
        ControlResponse(ok: false, error: "catalog.subscribe is not served by this agterm")
    }

    func detachSessions(_: [String], window _: String?) -> ControlResponse { Self.remoteWindowOnly("session.detach") }
    func reattachSession(_: String, window _: String?) -> ControlResponse { Self.remoteWindowOnly("session.reattach") }
    func detachWorkspace(_: String?, window _: String?) -> ControlResponse { Self.remoteWindowOnly("workspace.detach") }
    func reattachWorkspace(_: String, window _: String?) -> ControlResponse { Self.remoteWindowOnly("workspace.reattach") }
    func dismissRemoteUnknown(window _: String?) -> ControlResponse { Self.remoteWindowOnly("window.remote.dismiss") }
    func reconnectRemoteWindow(window _: String?) -> ControlResponse { Self.remoteWindowOnly("window.remote.reconnect") }

    func reconnectSession(_: String?, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.reconnect"))
    }

    static func remoteWindowOnly(_ command: String) -> ControlResponse {
        ControlResponse(ok: false, error: "\(command) acts only on a remote window")
    }

    var heldQuestions: HeldQuestions? { nil }

    func catalogOperation(_: String, sent _: CatalogPosition?, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: "catalog.op is not served by this agterm")
    }

    var takesOperationReceipts: Bool { false }

    func windowRemoteOpen(host _: String) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("window.remote.open"))
    }

    func windowRemoteOpen(host: String, originWindow: String?) async -> ControlResponse {
        guard originWindow == nil else { return ControlResponse(ok: false, error: ControlActionsUnsupported.message("--origin-window")) }
        return await windowRemoteOpen(host: host)
    }

    func claimOverlayJob(_ job: String, token: String?) -> ControlResponse {
        token == nil ? claimOverlayJob(job) : ControlResponse(ok: false, error: "job not claimable")
    }

    func claimOverlayJob(_: String) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.job.run"))
    }

    func claimPageServe(_: String) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.overlay.page.serve"))
    }

    func remoteTree(host _: String?) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.tree"))
    }

    func attachRemoteSession(host: String, session: String, window: String?) async -> ControlResponse {
        guard window?.trimmedOrNil == nil else {
            return ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.attach --window"))
        }
        return await attachRemoteSession(host: host, session: session)
    }

    func openPick(_: PendingPick, session _: String, window _: String?, follow _: Bool) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("pick.open --session"))
    }

    func readSurfaceCursor(_ target: String?, window: String?, paneID: String?) -> ControlResponse {
        guard paneID?.isEmpty != false else {
            return ControlResponse(ok: false, error: ControlActionsUnsupported.message("surface.cursor --pane-id"))
        }
        return readSurfaceCursor(target, window: window)
    }

    func attachRemoteSession(host _: String, session _: String) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.attach"))
    }

    func attachRemoteGroup(host _: String, session _: String, window _: String?) async -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.attach.group"))
    }

    func attachRemoteSession(host: String, session: String, window: String?, workspace: ControlAttachWorkspace?) async -> ControlResponse {
        guard workspace == nil else {
            return ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.attach --workspace"))
        }
        return await attachRemoteSession(host: host, session: session, window: window)
    }

    func attachRemoteGroup(host: String, session: String, window: String?, workspace: ControlAttachWorkspace?) async -> ControlResponse {
        guard workspace == nil else {
            return ControlResponse(ok: false, error: ControlActionsUnsupported.message("zmx.attach.group --workspace"))
        }
        return await attachRemoteGroup(host: host, session: session, window: window)
    }

    func splitSession(_ target: String?, window: String?, mode: String?, axis _: SplitAxis?) -> ControlResponse {
        splitSession(target, window: window, mode: mode)
    }

    func splitSession(_ target: String?, window: String?, mode: String?, axis: SplitAxis?, focus _: Bool) -> ControlResponse {
        splitSession(target, window: window, mode: mode, axis: axis)
    }

    func scratchSession(_ target: String?, window: String?, mode: String?, command: String?,
                        follow _: Bool) -> ControlResponse {
        scratchSession(target, window: window, mode: mode, command: command)
    }

    func swapSessionPanes(_: String?, window _: String?) async -> ControlResponse {
        ControlResponse(ok: false, error: "session.swap is not supported by this host")
    }

    func restartSessionPane(_: String?, window _: String?,
                            options _: ControlSessionRestartOptions) async -> ControlResponse {
        ControlResponse(ok: false, error: "session.restart is not supported by this host")
    }

    func takeSessionLead(_: String?, window _: String?, pane _: StatusPane?) -> ControlResponse {
        ControlResponse(ok: false, error: "session.lead is not supported by this host")
    }

    func takeSessionLead(_: String?, window _: String?, identity _: UUID) -> ControlResponse {
        ControlResponse(ok: false, error: "session.lead by pane identity is not supported by this host")
    }

    /// Not `ControlActionsUnsupported.message`, which says "on this platform": the divider exists wherever
    /// there is a sidebar, so a host refusing this has not implemented the command rather than lacking the
    /// thing it moves.
    func setSidebarWidth(_: Double, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: "sidebar.width is not supported by this control host")
    }

    /// setSidebarViewMode forwards a nil window to the frontmost-window form and refuses a named one.
    func setSidebarViewMode(_ mode: ControlSidebarViewMode, window: String?) -> ControlResponse {
        guard window == nil else { return ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.mode --window")) }
        return setSidebarViewMode(mode)
    }

    func setSidebarProjection(_: String, sessions _: [String], window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.projection.set"))
    }

    func showSidebarProjection(_: String, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.projection.show"))
    }

    func deleteSidebarProjection(_: String, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.projection.delete"))
    }

    func openSidebarPanel(_: ControlSidebarPanelOpenOptions, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.panel.open"))
    }

    func closeSidebarPanel(window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.panel.close"))
    }

    func reloadSidebarPanel(window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.panel.reload"))
    }

    func setSidebarPanelCollapsed(_ collapsed: Bool, window _: String?) -> ControlResponse {
        let command = collapsed ? "sidebar.panel.collapse" : "sidebar.panel.expand"
        return ControlResponse(ok: false, error: ControlActionsUnsupported.message(command))
    }

    func setSidebarPanelHeight(_: Int, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.panel.height"))
    }

    func closeSidebarPanel(window: String?, page: String?) -> ControlResponse {
        guard page == nil else {
            return ControlResponse(ok: false, error: "sidebar.panel.close --page is not supported by this control host")
        }
        return closeSidebarPanel(window: window)
    }

    func reloadSidebarPanel(window: String?, page: String?) -> ControlResponse {
        guard page == nil else {
            return ControlResponse(ok: false, error: "sidebar.panel.reload --page is not supported by this control host")
        }
        return reloadSidebarPanel(window: window)
    }

    func attachSidebarPanel(window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("sidebar.panel.attach"))
    }

    func closeSession(_ target: String?, window: String?, undoable: Bool) -> ControlResponse {
        guard !undoable else {
            return ControlResponse(ok: false, error: "session.close --undoable is not supported by this control host")
        }
        return closeSession(target, window: window)
    }

    func closeSessions(_ targets: [String], window: String?, undoable: Bool) -> ControlResponse {
        guard !undoable else {
            return ControlResponse(ok: false, error: "session.close --undoable is not supported by this control host")
        }
        return closeSessions(targets, window: window)
    }

    func closeSessionChecked(_: UUID, window _: UUID, expectCompanions _: Set<UUID>) -> Result<CheckedSessionClose, CheckedSessionClose.Refusal> {
        .failure(.unsupported)
    }

    func terminateSessions(_: [String], window _: String?, undoable _: Bool) -> ControlResponse {
        ControlResponse(ok: false, error: "session.terminate is not supported by this control host")
    }

    func undoClose(_: String) -> ControlResponse {
        ControlResponse(ok: false, error: "session.undo is not supported by this control host")
    }

    func resizeSessionOverlay(_ target: String?, window: String?, sizePercent: Int?,
                              points: OverlayPointSize) -> ControlResponse {
        guard points.isEmpty else {
            return ControlResponse(ok: false, error: "session.overlay.resize: --width/--height are not supported by this control host")
        }
        return resizeSessionOverlay(target, window: window, sizePercent: sizePercent)
    }

    func snoozeSession(_: String?, window _: String?, until _: Date?, wake _: SnoozeWakeMode?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.snooze"))
    }

    func unsnoozeSession(_: String?, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.unsnooze"))
    }

    func setSessionContext(_: String?, window _: String?, context _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.context"))
    }

    func setSessionInfo(_: String?, window _: String?, info _: SessionInfo?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.info"))
    }

    func setSessionProgress(_: String?, window _: String?, write _: ControlProgressWrite) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.progress"))
    }

    func setSessionTint(_: String?, window _: String?, update _: ControlTintUpdate) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.tint"))
    }

    func setWorkspaceTint(_: String?, window _: String?, update _: ControlTintUpdate) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("workspace.tint"))
    }

    /// A host that predates tints creates an untinted session through its own form and refuses a tint,
    /// so the request never answers ok over a tint it dropped.
    func createSession(_ options: ControlSessionCreateOptions, tint: SidebarTint?) -> ControlResponse {
        guard tint == nil else {
            return ControlResponse(ok: false, error: ControlActionsUnsupported.message("session.new --tint"))
        }
        return createSession(options)
    }

    /// The workspace twin of the session default above.
    func createWorkspace(window: String?, name: String?, collapsed: Bool, tint: SidebarTint?) -> ControlResponse {
        guard tint == nil else {
            return ControlResponse(ok: false, error: ControlActionsUnsupported.message("workspace.new --tint"))
        }
        return createWorkspace(window: window, name: name, collapsed: collapsed)
    }

    func createWorkspace(_ options: ControlWorkspaceCreateOptions) -> ControlResponse {
        guard options.after == nil, options.before == nil else {
            return ControlResponse(ok: false, error: ControlActionsUnsupported.message("workspace.new --after/--before"))
        }
        return createWorkspace(window: options.window, name: options.name, collapsed: options.collapsed, tint: options.tint)
    }

    func windowGo(direction _: WorkspaceNavigation) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("window.go"))
    }

    /// `agterm-linux` may implement the original session-wide HUD methods. New dispatchers preserve that
    /// behavior when the host has not adopted pane placement yet.
    func openHud(_ target: String?, window: String?, spec: HudSpec,
                 placement _: ControlHudPlacement) -> ControlResponse {
        openHud(target, window: window, spec: spec)
    }

    func updateHud(_ target: String?, window: String?, spec: HudSpec,
                   placement _: ControlHudPlacement) -> ControlResponse {
        updateHud(target, window: window, spec: spec)
    }

    func listRecentClosed() -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("recent.list"))
    }

    func clearRecentClosed() -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("recent.clear"))
    }

    func listRecentClosed(window: String?) -> ControlResponse {
        guard window == nil else { return ControlResponse(ok: false, error: "recent.list takes no --window on this control host") }
        return listRecentClosed()
    }

    func clearRecentClosed(window: String?) -> ControlResponse {
        guard window == nil else { return ControlResponse(ok: false, error: "recent.clear takes no --window on this control host") }
        return clearRecentClosed()
    }

    func openRecentClosed(_: String?, window _: String?) -> ControlResponse {
        ControlResponse(ok: false, error: ControlActionsUnsupported.message("recent.open"))
    }

    func openRecentClosed(_ target: String?, window: String?, attachPending _: Bool) -> ControlResponse {
        openRecentClosed(target, window: window)
    }
}
