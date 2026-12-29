import Foundation

/// Routes control commands through a host-provided action seam. The dispatcher owns command parsing and
/// response shape; host actions keep target resolution, AppKit state, and terminal-surface side effects.
@MainActor
public struct ControlDispatcher {
    let actions: any ControlActions
    let bus: MessageBus

    public init(actions: any ControlActions, bus: MessageBus = .shared) {
        self.actions = actions
        self.bus = bus
    }

    public func dispatch(_ request: ControlRequest) async -> ControlResponse? {
        // a receipt the host never keeps would read as a durable answer
        if request.args?.opID != nil, !actions.takesOperationReceipts {
            return ControlResponse(ok: false, error: "operation receipts are not taken by this agterm")
        }
        switch request.cmd {
        case .actionRun: return dispatchAction(request)
        case .tree:
            return actions.controlTree(window: request.args?.window)
        case .eventsRead:
            return dispatchEventsRead(request)
        case .sessionCloseChecked:
            return dispatchCheckedClose(request)
        case .sessionNew, .sessionDuplicate, .sessionSelect, .sessionGo, .sessionClose, .sessionTerminate, .sessionRename,
                .sessionReveal, .sessionMove, .sessionFlag, .sessionContext, .sessionInfo, .sessionProgress, .sessionSeen,
                .sessionStatus, .sessionRestore:
            return await dispatchSessionCommand(request)
        case .sessionTint, .workspaceTint:
            return dispatchTint(request)
        case .sessionSnooze:
            return dispatchSessionSnooze(request)
        case .sessionUnsnooze:
            return actions.unsnoozeSession(request.target, window: request.args?.window)
        case .sessionRestart:
            return await dispatchSessionRestart(request)
        case .sessionSplit, .sessionSplitClose, .sessionSplitClosePane, .sessionSwap, .sessionLead, .sessionScratch, .sessionFocus,
                .sessionResize, .surfaceZoom, .surfaceCursor, .sessionType,
                .sessionCopy, .sessionPaste, .sessionPasteText, .sessionSelectAll, .sessionSearch, .sessionOverlayOpen,
                .sessionOverlayClose, .sessionOverlayResize, .sessionOverlayReload, .sessionOverlayNavigate,
                .sessionOverlayResult, .sessionOverlaySubmit, .sessionOverlayCopy, .sessionOverlayText, .sessionOverlayPage,
                .sessionOverlayHide, .sessionOverlayShow, .sessionOverlayToggle, .sessionOverlayFollow,
                .sessionOverlaySearch, .sessionOverlayChanges, .sessionOverlayFiles, .sessionOverlayOpenFile, .sessionOverlayDiff, .sessionOverlayWrap, .sessionOverlayExpand,
                .sessionBackground,
                .sessionText:
            return await dispatchSessionSurfaceCommand(request)
        case .sessionOverlayJobRun, .sessionOverlayPageServe, .sessionOverlayCall:
            return await dispatchSessionOverlayCommand(request)
        case .reviewOpen, .reviewShow, .reviewNote, .reviewAnswer, .reviewSubmit, .reviewCancel, .reviewResult, .reviewMove, .reviewLater:
            return await dispatchReviewCommand(request)
        case .sessionCompanionNew, .sessionCompanionPage, .sessionPage, .sessionCompanionDuplicate, .sessionCompanionConvert,
                .sessionCompanionMove, .sessionCompanionPromote, .sessionCompanionPageAttach, .sessionCollapse, .sessionExpand:
            return await dispatchCompanionCommand(request)
        case .sessionRemoteNew:
            switch RemoteSessionCreate.parse(request) {
            case .failure(let rejection): return ControlResponse(ok: false, error: rejection.message)
            case .success(let create): return await actions.newRemoteSession(create)
            }
        case .workspaceNew, .workspaceSelect, .workspaceGo, .workspaceRename, .workspaceDelete,
                .workspaceMove, .workspaceFocus, .workspaceFilter, .workspaceCollapse, .workspaceExpand,
                .workspaceFlag:
            return dispatchWorkspaceCommand(request)
        case .quick, .fontInc, .fontDec, .fontReset, .keymapReload, .keymapList, .keymapRun, .keymapRunPane,
                .configReload, .notify, .themeSet, .themeList, .sidebar, .sidebarMode, .sidebarFlaggedLayout,
                .sidebarDensity, .sidebarWorkspaceWeight, .sidebarExpand, .sidebarCollapse, .sidebarWidth, .restoreClear,
                .restoreCapture, .version:
            return dispatchAppCommand(request)
        case .restoreMode, .zmxList, .zmxPrune, .zmxKill, .zmxKillPane, .zmxReset, .zmxTree, .zmxAttach, .zmxAttachGroup, .zmxPresent, .zmxScreen:
            return await dispatchZmxCommand(request)
        case .sidebarPanelOpen, .sidebarPanelClose, .sidebarPanelReload, .sidebarPanelCollapse, .sidebarPanelExpand, .sidebarPanelHeight,
                .sidebarPanelAttach:
            return dispatchSidebarPanelCommand(request)
        case .sidebarProjectionSet, .sidebarProjectionShow, .sidebarProjectionDelete:
            return dispatchSidebarProjectionCommand(request)
        case .sessionDetach, .sessionReattach, .workspaceDetach, .workspaceReattach, .windowRemoteDismiss,
             .windowRemoteReconnect:
            return dispatchDetachCommand(request)
        case .sessionReconnect:
            return actions.reconnectSession(request.target, window: request.args?.window)
        case .catalogSubscribe:
            return await actions.catalogSubscribe()
        case .catalogOp:
            guard let opID = request.target?.trimmedOrNil, CatalogReceipt.isValidOpID(opID) else {
                return ControlResponse(ok: false, error: "catalog.op requires an operation id")
            }
            let epoch = request.args?.epoch?.trimmedOrNil
            let rev = request.args?.rev
            guard (epoch == nil) == (rev == nil) else {
                return ControlResponse(ok: false, error: "catalog.op takes epoch and rev together")
            }
            return actions.catalogOperation(opID, sent: epoch.flatMap { epoch in rev.map { CatalogPosition(epoch: epoch, rev: $0) } },
                                            window: request.args?.window)
        case .hooksReload, .hooksList:
            return dispatchHooksCommand(request)
        case .recentList, .recentOpen, .recentClear, .sessionUndo:
            return dispatchRecentCommand(request)
        case .browserClear, .browserLinks:
            return await dispatchBrowserCommand(request)
        case .updateCheck:
            return await dispatchUpdateCheck(request)
        case .remoteList:
            return await dispatchRemoteList(request)
        case .quickType, .quickText:
            return await dispatchQuickCommand(request)
        case .windowNew, .windowList, .windowSelect, .windowGo, .windowClose, .windowRename,
                .windowDelete, .windowResize, .windowMove, .windowZoom, .windowFullscreen, .windowMinimize,
                .windowRemoteOpen:
            return await dispatchWindowCommand(request)
        case .dashboard:
            return dispatchDashboard(request)
        case .debugAppearance:
            // UI-test-only seam handled app-side in `ControlServer` (needs `ContentView.isUITestLaunch`).
            return nil
        case .pickOpen, .pickResult, .pickCancel:
            return dispatchPickCommand(request)
        case .askOpen, .askAgent, .askResult, .askCancel:
            return dispatchAskCommand(request)
        case .questionAnswer, .questionPresence:
            return dispatchQuestionCommand(request)
        case .insert, .insertSubmit:
            return await dispatchInsert(request)
        case .msgSend, .msgRead, .msgAck:
            return dispatchMessageCommand(request)
        case .sessionHudOpen, .sessionHudUpdate, .sessionHudClose:
            return dispatchHudCommand(request)
        }
    }

    private func dispatchEventsRead(_ request: ControlRequest) -> ControlResponse {
        let args = request.args
        let cursor: ControlEventCursor?
        switch (args?.run, args?.after) {
        case (nil, nil):
            cursor = nil
        case (.some, nil), (nil, .some):
            return ControlResponse(ok: false, error: ControlEventRequestError.cursorPair)
        case let (.some(runText), .some(afterText)):
            guard let run = UUID(uuidString: runText) else {
                return ControlResponse(ok: false, error: ControlEventRequestError.invalidRun)
            }
            guard let after = UInt64(afterText) else {
                return ControlResponse(ok: false, error: ControlEventRequestError.invalidCursor)
            }
            cursor = ControlEventCursor(run: run, after: after)
        }

        let limit = args?.limit ?? 100
        guard (1...1_000).contains(limit) else {
            return ControlResponse(ok: false, error: ControlEventRequestError.invalidLimit)
        }

        var parsedKinds = Set<ControlEventKind>()
        for field in args?.kinds ?? [] {
            for component in field.split(separator: ",", omittingEmptySubsequences: false) {
                let rawKind = component.trimmingCharacters(in: .whitespacesAndNewlines)
                guard let kind = ControlEventKind(rawValue: rawKind) else {
                    return ControlResponse(ok: false, error: ControlEventRequestError.invalidKind(rawKind))
                }
                parsedKinds.insert(kind)
            }
        }
        let kinds: Set<ControlEventKind>? = parsedKinds.isEmpty ? nil : parsedKinds
        return actions.readEvents(ControlEventReadOptions(cursor: cursor, kinds: kinds, limit: limit))
    }

    private func dispatchCheckedClose(_ request: ControlRequest) -> ControlResponse {
        guard let target = request.target.flatMap(UUID.init(uuidString:)) else {
            return ControlResponse(ok: false, error: "session.close.checked requires one full target UUID")
        }
        guard let args = request.args, let expected = args.expectCompanions else {
            return ControlResponse(ok: false, error: "session.close.checked requires expectCompanions (use [] for none)")
        }
        guard args.targets == nil, args.undoable != true else {
            return ControlResponse(ok: false, error: "session.close.checked does not support batch or undoable close")
        }
        guard args.opID == nil, args.epoch == nil, args.rev == nil, args.panes == nil, args.scratch == nil else {
            return ControlResponse(ok: false, error: "session.close.checked does not support catalog operation arguments")
        }
        guard let window = args.window.flatMap(UUID.init(uuidString:)) else {
            return ControlResponse(ok: false, error: "session.close.checked requires a full UUID for --window")
        }
        var companionIDs: Set<UUID> = []
        for value in expected {
            guard let id = UUID(uuidString: value) else {
                return ControlResponse(ok: false, error: "session.close.checked requires full UUIDs in expectCompanions")
            }
            companionIDs.insert(id)
        }
        switch actions.closeSessionChecked(target, window: window, expectCompanions: companionIDs) {
        case .success(let result):
            let group = result.closed.count > 1 ? result.closed.count : nil
            return ControlResponse(ok: true, result: ControlResult(id: target.uuidString, affected: group,
                                                                   closed: result.closed.map(\.uuidString), recentID: result.recent?.uuidString))
        case .failure(let refusal):
            let error = switch refusal {
            case .missingSession: ControlResolve.notFoundMessage(noun: "session", target: target.uuidString)
            case .ambiguousSession: "a session or companion UUID is duplicated in the selected window"
            case .windowNotFound(let id): ControlResolve.notFoundMessage(noun: "window", target: id.uuidString)
            case .windowNotOpen: "window not open — window.select it first"
            case .remoteSession: "session.close.checked requires a local session and local companions"
            case .companionsChanged: "session companions changed; read tree before retrying"
            case .parkedCompanions: "session group has companions pending undo"
            case .unsupported: ControlActionsUnsupported.message(request.cmd.rawValue)
            }
            return ControlResponse(ok: false, error: error)
        }
    }

    private func dispatchSessionCommand(_ request: ControlRequest) async -> ControlResponse {
        switch request.cmd {
        case .sessionNew:
            let args = request.args
            if args?.after != nil, args?.before != nil {
                return ControlResponse(ok: false, error: "use either --after or --before, not both")
            }
            // The anchor sid carries its own workspace, so placement can't also name one.
            if args?.after != nil || args?.before != nil, args?.workspace != nil || args?.workspaceName != nil {
                return ControlResponse(ok: false, error: "session.new takes --after/--before or a workspace, not both")
            }
            if args?.workspace != nil, args?.workspaceName != nil {
                return ControlResponse(ok: false, error: "use either --workspace or --workspace-name, not both")
            }
            if args?.createWorkspace == true, args?.workspaceName == nil {
                return ControlResponse(ok: false, error: "--create-workspace requires --workspace-name")
            }
            // --wait holds the surface after the command exits, so it is meaningless without a command.
            if args?.wait == true, args?.command == nil {
                return ControlResponse(ok: false, error: "--wait requires --command")
            }
            let tint: SidebarTint?
            switch Self.creationTint(args) {
            case .success(let value): tint = value
            case .failure(let rejection): return ControlResponse(ok: false, error: rejection.message)
            }
            return actions.createSession(ControlSessionCreateOptions(
                window: args?.window,
                cwd: args?.cwd,
                workspace: args?.workspace,
                workspaceName: args?.workspaceName,
                createWorkspace: args?.createWorkspace,
                command: args?.command,
                wait: args?.wait,
                name: args?.name,
                after: args?.after,
                before: args?.before,
                noSelect: args?.noSelect == true
            ), tint: tint)
        case .sessionDuplicate:
            // no options: the source session names its own workspace AND its cwd, so a duplicate is fully
            // described by the target. The GUI half is the sidebar row's "Duplicate".
            return actions.duplicateSession(request.target, window: request.args?.window)
        case .sessionSelect:
            return actions.selectSession(request.target, window: request.args?.window, reveal: request.args?.noReveal != true)
        case .sessionGo:
            guard let dir = (request.args?.to).flatMap(SessionNavigation.init(wire:)) else {
                return ControlResponse(ok: false, error: "session.go requires --to next|prev|next-visible|prev-visible|first|last|next-attention|prev-attention|back|forward|N")
            }
            return actions.goSession(window: request.args?.window, direction: dir)
        case .sessionClose:
            let window = request.args?.window
            let undoable = request.args?.undoable == true
            if let targets = request.args?.targets {
                guard !targets.isEmpty else {
                    return ControlResponse(ok: false, error: "session.close requires at least one --target")
                }
                return undoable ? actions.closeSessions(targets, window: window, undoable: true)
                    : actions.closeSessions(targets, window: window)
            }
            return undoable ? actions.closeSession(request.target, window: window, undoable: true)
                : actions.closeSession(request.target, window: window)
        case .sessionTerminate:
            if request.args?.targets?.isEmpty == true {
                return ControlResponse(ok: false, error: "session.terminate requires at least one --target")
            }
            let targets = request.args?.targets ?? [request.target ?? "active"]
            return actions.terminateSessions(targets, window: request.args?.window, undoable: request.args?.undoable == true)
        case .sessionRename:
            guard let name = request.args?.name else {
                return ControlResponse(ok: false, error: "session.rename requires a name")
            }
            return await actions.renameSession(request.target, window: request.args?.window, name: name)
        case .sessionReveal:
            return actions.revealSession(request.target, window: request.args?.window)
        case .sessionMove:
            let args = request.args
            if args?.after != nil, args?.before != nil {
                return ControlResponse(ok: false, error: "use either --after or --before, not both")
            }
            // Placement mode: the anchor sid self-identifies the destination workspace, so it's
            // mutually exclusive with --to and with a workspace parameter.
            if let anchor = args?.after ?? args?.before {
                if args?.to != nil {
                    return ControlResponse(ok: false, error: "session.move takes --after/--before or --to, not both")
                }
                if args?.workspace != nil {
                    return ControlResponse(ok: false, error: "session.move takes --after/--before or a workspace, not both")
                }
                let move = ControlSessionMove.place(anchor: anchor, after: args?.after != nil)
                if let targets = args?.targets {
                    return dispatchSessionMove(targets: targets, window: args?.window, move: move)
                }
                return actions.moveSession(request.target, window: args?.window, move: move)
            }
            if args?.to != nil && args?.workspace != nil {
                return ControlResponse(ok: false, error: "session.move takes either --to or a workspace, not both")
            }
            if let to = args?.to {
                guard let direction = ReorderDirection(rawValue: to) else {
                    return ControlResponse(ok: false, error: "session.move --to must be up|down|top|bottom")
                }
                if args?.targets != nil {
                    return ControlResponse(ok: false, error: "session.move --target can be repeated only with a workspace or --after/--before")
                }
                return actions.moveSession(request.target, window: args?.window, move: .reorder(direction))
            }
            guard let workspace = args?.workspace else {
                return ControlResponse(ok: false, error: "session.move requires --to or a workspace")
            }
            let move = ControlSessionMove.workspace(workspace)
            if let targets = args?.targets {
                return dispatchSessionMove(targets: targets, window: args?.window, move: move)
            }
            return actions.moveSession(request.target, window: args?.window, move: move)
        case .sessionFlag:
            return dispatchSessionFlag(request)
        case .sessionContext:
            return dispatchSessionContext(request)
        case .sessionInfo:
            return dispatchSessionInfo(request)
        case .sessionProgress:
            return dispatchSessionProgress(request)
        case .sessionSeen:
            return actions.markSessionSeen(request.target, window: request.args?.window)
        case .sessionStatus:
            guard let status = AgentStatus(rawValue: request.args?.status ?? "") else {
                return ControlResponse(ok: false, error: "invalid status")
            }
            if let color = request.args?.color, !WatermarkConfig.isValidColorHex(color) {
                return ControlResponse(ok: false, error: "invalid color (expected #rrggbb)")
            }
            var shape: StatusShape?
            if let raw = request.args?.shape {
                guard let parsed = StatusShape(rawValue: raw) else {
                    return ControlResponse(ok: false, error: "invalid shape: \(raw) (\(StatusShape.validNamesList))")
                }
                shape = parsed
            }
            let pane: StatusPane?
            switch parsePane(request.args?.pane) {
            case .pane(let parsed): pane = parsed
            case .rejected(let rejection): return rejection
            }
            let update = ControlSessionStatusUpdate(status: status, blink: request.args?.blink,
                                                    autoReset: request.args?.autoReset,
                                                    sound: request.args?.sound, color: request.args?.color,
                                                    shape: shape,
                                                    pane: pane, paneID: request.args?.paneID,
                                                    ifIdle: request.args?.ifIdle ?? false)
            return await actions.setSessionStatus(request.target, window: request.args?.window, update: update)
        case .sessionRestore:
            return dispatchSessionRestore(request)
        default:
            preconditionFailure("unexpected session command: \(request.cmd.rawValue)")
        }
    }

    /// Non-nil when `text` carries a NUL: libghostty's key-text field is NUL-terminated and slices at the
    /// first zero, dropping the run's tail while the Return after it still submits the shortened line (#455).
    func nulRejection(_ text: String) -> ControlResponse? {
        guard text.unicodeScalars.contains(where: { $0.value == 0 }) else { return nil }
        return ControlResponse(ok: false, error: "text must not contain a NUL byte")
    }

    private func dispatchSessionMove(targets: [String], window: String?, move: ControlSessionMove) -> ControlResponse {
        guard let first = targets.first else {
            return ControlResponse(ok: false, error: "session.move requires at least one --target")
        }
        if targets.count == 1 {
            return actions.moveSession(first, window: window, move: move)
        }
        return actions.moveSessions(targets, window: window, move: move)
    }

    private func dispatchWorkspaceCommand(_ request: ControlRequest) -> ControlResponse {
        switch request.cmd {
        case .workspaceNew:
            let args = request.args
            if args?.after != nil, args?.before != nil {
                return ControlResponse(ok: false, error: "use either --after or --before, not both")
            }
            switch Self.creationTint(args) {
            case .failure(let rejection):
                return ControlResponse(ok: false, error: rejection.message)
            case .success(let tint):
                return actions.createWorkspace(ControlWorkspaceCreateOptions(
                    window: args?.window, name: args?.name, collapsed: args?.collapsed ?? false,
                    after: args?.after, before: args?.before, tint: tint))
            }
        case .workspaceSelect:
            return actions.selectWorkspace(request.target, window: request.args?.window)
        case .workspaceGo:
            guard let dir = (request.args?.to).flatMap(WorkspaceNavigation.init(wire:)) else {
                return ControlResponse(ok: false, error: "workspace.go requires --to next|prev")
            }
            return actions.goWorkspace(window: request.args?.window, direction: dir)
        case .workspaceRename:
            guard let name = request.args?.name?.trimmedOrNil else {
                return ControlResponse(ok: false, error: "workspace.rename requires a name")
            }
            return actions.renameWorkspace(request.target, window: request.args?.window, name: name)
        case .workspaceDelete:
            return actions.deleteWorkspace(request.target, window: request.args?.window)
        case .workspaceMove:
            guard let to = request.args?.to else {
                return ControlResponse(ok: false, error: "workspace.move requires --to")
            }
            guard let direction = ReorderDirection(rawValue: to) else {
                return ControlResponse(ok: false, error: "workspace.move --to must be up|down|top|bottom")
            }
            return actions.moveWorkspace(request.target, window: request.args?.window, direction: direction)
        case .workspaceFocus:
            // parsed + rejected BEFORE the host runs, so an unknown mode can never half-apply; the
            // accepted list is derived from `allCases`, so it cannot go stale when a mode is added.
            let raw = request.args?.mode ?? ControlWorkspaceFocusMode.toggle.rawValue
            guard let mode = ControlWorkspaceFocusMode(rawValue: raw) else {
                return ControlResponse(ok: false,
                                       error: "invalid focus mode: \(raw) (\(ControlWorkspaceFocusMode.validNamesList))")
            }
            return actions.focusWorkspace(request.target, window: request.args?.window, mode: mode)
        case .workspaceFilter:
            // window-scoped: no workspace target, only the flag. Same on/off/toggle vocabulary and shared
            // parser as `sidebar`, defaulting to `toggle`.
            guard let mode = ControlToggleMode.parse(request.args?.mode) else {
                return ControlResponse(ok: false,
                                       error: "invalid workspace filter mode: \(request.args?.mode ?? "toggle")")
            }
            return actions.setWorkspaceFilter(window: request.args?.window, mode: mode)
        case .workspaceCollapse:
            return actions.setWorkspaceExpansion(request.target, window: request.args?.window, expanded: false)
        case .workspaceExpand:
            return actions.setWorkspaceExpansion(request.target, window: request.args?.window, expanded: true)
        case .workspaceFlag:
            guard let mode = ControlToggleMode.parse(request.args?.mode) else {
                return ControlResponse(ok: false,
                                       error: "invalid workspace flag mode: \(request.args?.mode ?? "toggle")")
            }
            return actions.setWorkspaceFlag(request.target, window: request.args?.window, mode: mode)
        default:
            preconditionFailure("unexpected workspace command: \(request.cmd.rawValue)")
        }
    }

    private func dispatchSessionSurfaceCommand(_ request: ControlRequest) async -> ControlResponse {
        switch request.cmd {
        case .sessionSplit:
            let axis: SplitAxis?
            if let raw = request.args?.axis {
                guard let parsed = SplitAxis(rawValue: raw) else {
                    return ControlResponse(ok: false, error: "invalid split axis: \(raw) (vertical|horizontal)")
                }
                axis = parsed
            } else {
                axis = nil
            }
            return actions.splitSession(request.target, window: request.args?.window,
                                        mode: request.args?.mode, axis: axis, focus: request.args?.attachPending != true)
        case .sessionSplitClose:
            return actions.closeSessionSplit(request.target, window: request.args?.window)
        case .sessionSplitClosePane:
            guard let paneID = request.args?.paneID?.trimmedOrNil else {
                return ControlResponse(ok: false, error: "session.split.close.pane requires --pane-id")
            }
            return actions.closeSessionPane(request.target, window: request.args?.window, paneID: paneID)
        case .sessionSwap:
            return await actions.swapSessionPanes(request.target, window: request.args?.window)
        case .sessionLead:
            // a pane identity rides in the same selector, so a host that predates it refuses it as an invalid pane
            if let identity = request.args?.pane.flatMap(UUID.init(uuidString:)) {
                return actions.takeSessionLead(request.target, window: request.args?.window, identity: identity)
            }
            switch parseSurfacePane(request.args?.pane) {
            case .pane(let pane): return actions.takeSessionLead(request.target, window: request.args?.window, pane: pane)
            case .rejected(let rejection): return rejection
            }
        case .sessionScratch:
            return actions.scratchSession(request.target, window: request.args?.window, mode: request.args?.mode,
                                          command: request.args?.command, follow: request.args?.follow == true)
        case .sessionFocus:
            return actions.focusSessionPane(request.target, window: request.args?.window, pane: request.args?.pane)
        case .sessionResize:
            switch (request.args?.ratio, request.args?.ratioDelta) {
            case (nil, nil):
                return ControlResponse(ok: false, error: "session.resize requires --split-ratio, --grow-left, or --grow-right")
            case (.some, .some):
                return ControlResponse(ok: false, error: "session.resize: --split-ratio is mutually exclusive with --grow-left/--grow-right")
            case (.some(let ratio), nil):
                return actions.resizeSplit(request.target, window: request.args?.window, resize: .ratio(ratio))
            case (nil, .some(let delta)):
                return actions.resizeSplit(request.target, window: request.args?.window, resize: .delta(delta))
            }
        case .surfaceZoom:
            guard let mode = ControlToggleMode.parse(request.args?.mode, on: "show", off: "hide") else {
                return ControlResponse(ok: false, error: "invalid surface zoom mode: \(request.args?.mode ?? "toggle")")
            }
            return actions.setSurfaceZoom(request.target, window: request.args?.window, mode: mode)
        case .surfaceCursor:
            return actions.readSurfaceCursor(request.target, window: request.args?.window,
                                             paneID: request.args?.paneID)
        case .sessionType:
            guard let text = request.args?.text else {
                return ControlResponse(ok: false, error: "session.type requires text")
            }
            if let rejection = nulRejection(text) { return rejection }
            let pane: StatusPane?
            switch parseSurfacePane(request.args?.pane) {
            case .pane(let parsed): pane = parsed
            case .rejected(let rejection): return rejection
            }
            return await actions.typeSession(request.target, window: request.args?.window,
                                             options: ControlSessionTypeOptions(
                                                text: text,
                                                select: request.args?.select ?? false,
                                                pane: pane,
                                                paneID: request.args?.paneID
                                             ))
        case .sessionCopy:
            return actions.copySessionSelection(request.target, window: request.args?.window)
        case .sessionPaste:
            switch parsePane(request.args?.pane) {
            case .pane(let parsed):
                return await actions.pasteSession(request.target, window: request.args?.window, pane: parsed)
            case .rejected(let rejection): return rejection
            }
        case .sessionPasteText:
            guard let text = request.args?.text, !text.isEmpty else {
                return ControlResponse(ok: false, error: "session.paste.text requires text")
            }
            if let rejection = nulRejection(text) { return rejection }
            switch parsePane(request.args?.pane) {
            case .pane(let parsed):
                return await actions.pasteSessionText(request.target, window: request.args?.window,
                                                      pane: parsed, paneID: request.args?.paneID, text: text)
            case .rejected(let rejection): return rejection
            }
        case .sessionSelectAll:
            return actions.selectAllSession(request.target, window: request.args?.window)
        case .sessionSearch:
            return await actions.searchSession(request.target, window: request.args?.window,
                                               text: request.args?.text, to: request.args?.to)
        case .sessionOverlaySearch:
            return await dispatchSessionOverlaySearch(request)
        case .sessionOverlayChanges:
            return await dispatchSessionOverlayChanges(request)
        case .sessionOverlayFiles:
            return await dispatchSessionOverlayFiles(request)
        case .sessionOverlayPage:
            return await dispatchSessionOverlayPage(request)
        case .sessionOverlayFollow:
            return await dispatchSessionOverlayFollow(request)
        case .sessionOverlayWrap:
            return await dispatchSessionOverlayWrap(request)
        case .sessionOverlayExpand:
            return await dispatchSessionOverlayExpand(request)
        case .sessionOverlayOpen, .sessionOverlayClose, .sessionOverlayResize, .sessionOverlayReload,
             .sessionOverlayNavigate, .sessionOverlayResult, .sessionOverlaySubmit, .sessionOverlayCopy,
             .sessionOverlayText, .sessionOverlayHide, .sessionOverlayShow, .sessionOverlayToggle, .sessionOverlayOpenFile, .sessionOverlayDiff:
            return await dispatchSessionOverlayCommand(request)
        case .sessionBackground:
            return dispatchSessionBackground(request)
        case .sessionText:
            return dispatchSessionText(request)
        default:
            preconditionFailure("unexpected session surface command: \(request.cmd.rawValue)")
        }
    }

    private func dispatchAppCommand(_ request: ControlRequest) -> ControlResponse {
        switch request.cmd {
        case .fontInc:
            return dispatchFont(request, action: "increase_font_size:1")
        case .fontDec:
            return dispatchFont(request, action: "decrease_font_size:1")
        case .fontReset:
            return dispatchFont(request, action: "reset_font_size")
        case .quick:
            return actions.setQuickTerminal(mode: request.args?.mode)
        case .keymapReload:
            return actions.reloadKeymap()
        case .keymapList:
            return actions.listKeymap()
        case .keymapRun, .keymapRunPane:
            // matched exactly: trimming here would make a name that differs only by spaces unreachable
            guard let name = request.args?.name, !name.isEmpty else {
                return ControlResponse(ok: false, error: "\(request.cmd.rawValue) requires a command name")
            }
            var paneID: String?
            if request.cmd == .keymapRunPane {
                guard let token = request.args?.paneID, !token.isEmpty else {
                    return ControlResponse(ok: false, error: "keymap.run.pane requires a pane id")
                }
                paneID = token
            }
            return actions.runCustomCommand(name: name, target: request.target, window: request.args?.window, paneID: paneID)
        case .version:
            return actions.appIdentity()
        case .configReload:
            return actions.reloadGhosttyConfig()
        case .notify:
            guard let body = request.args?.body, !body.isEmpty else {
                return ControlResponse(ok: false, error: "notify requires a body")
            }
            return actions.sendNotification(request.target, window: request.args?.window,
                                            title: request.args?.title, body: body)
        case .themeSet:
            return actions.setTheme(args: request.args)
        case .themeList:
            return actions.listThemes()
        case .sidebar:
            guard let mode = ControlToggleMode.parse(request.args?.mode, on: "show", off: "hide") else {
                return ControlResponse(ok: false, error: "invalid sidebar mode: \(request.args?.mode ?? "toggle")")
            }
            return actions.setSidebarVisibility(mode)
        case .sidebarMode:
            guard let mode = ControlSidebarViewMode.parse(request.args?.mode) else {
                return ControlResponse(ok: false, error: "invalid sidebar mode: \(request.args?.mode ?? "toggle")")
            }
            return actions.setSidebarViewMode(mode, window: request.args?.window)
        case .sidebarFlaggedLayout:
            guard let mode = ControlFlaggedLayoutMode.parse(request.args?.mode) else {
                return ControlResponse(ok: false, error: "invalid flagged layout: \(request.args?.mode ?? "toggle")")
            }
            return actions.setFlaggedViewLayout(mode)
        case .sidebarDensity:
            guard let mode = ControlSidebarDensityMode.parse(request.args?.mode) else {
                return ControlResponse(ok: false, error: "invalid sidebar density: \(request.args?.mode ?? "toggle")")
            }
            return actions.setSidebarDensity(mode)
        case .sidebarWorkspaceWeight:
            guard let weight = request.args?.mode.flatMap(SidebarWorkspaceWeight.init(rawValue:)) else {
                return ControlResponse(ok: false, error: "invalid workspace weight: \(request.args?.mode ?? "none"), want light|regular|medium|semibold|bold")
            }
            return actions.setSidebarWorkspaceWeight(weight)
        case .sidebarExpand:
            return actions.expandSidebar(window: request.args?.window)
        case .sidebarCollapse:
            return actions.collapseSidebar(window: request.args?.window)
        case .sidebarWidth:
            guard let points = request.args?.sidebarWidth, points.isFinite else {
                return ControlResponse(ok: false, error: "sidebar.width requires a width in points")
            }
            return actions.setSidebarWidth(points, window: request.args?.window)
        case .restoreClear:
            return actions.clearRestoreCommands()
        case .restoreCapture:
            return actions.captureRestoreCommands()
        default:
            preconditionFailure("unexpected app command: \(request.cmd.rawValue)")
        }
    }

    /// The quick-terminal input/read commands, `async` because the app side polls briefly for the surface
    /// to mount + realize after `quick show` — the same realize-wait that makes `session.type`/`session.text`
    /// async.
    private func dispatchQuickCommand(_ request: ControlRequest) async -> ControlResponse {
        switch request.cmd {
        case .quickType:
            guard let text = request.args?.text else {
                return ControlResponse(ok: false, error: "quick.type requires text")
            }
            if let rejection = nulRejection(text) { return rejection }
            return await actions.typeQuick(text: text)
        case .quickText:
            let all = request.args?.all ?? false
            let lines = request.args?.lines
            if all, lines != nil {
                return ControlResponse(ok: false, error: "use either --all or --lines, not both")
            }
            if let lines, lines <= 0 {
                return ControlResponse(ok: false, error: "--lines must be greater than 0")
            }
            return await actions.readQuickText(all: all, lines: lines)
        default:
            preconditionFailure("unexpected quick command: \(request.cmd.rawValue)")
        }
    }

    private func dispatchSessionBackground(_ request: ControlRequest) -> ControlResponse {
        // The args bag is normalized into the option struct here so the app-side adapter stays a small
        // fixed-arity signature (swiftlint function_parameter_count) rather than a 10-parameter dispatch.
        if let fit = request.args?.fit, !WatermarkConfig.isValidFit(fit) {
            return ControlResponse(ok: false, error: "invalid fit: \(fit) (contain|cover|stretch|none)")
        }
        if let position = request.args?.position, !WatermarkConfig.isValidPosition(position) {
            return ControlResponse(ok: false, error: "invalid position: \(position)")
        }
        if let opacity = request.args?.opacity, !WatermarkConfig.isValidOpacity(opacity) {
            return ControlResponse(ok: false, error: "invalid opacity: \(opacity) (0.0-1.0)")
        }
        let watermark: BackgroundWatermark?
        switch request.args?.mode {
        case "image":
            guard let path = request.args?.path, !path.isEmpty else {
                return ControlResponse(ok: false, error: "session.background image requires a path")
            }
            guard WatermarkConfig.isValidImagePath(path) else {
                return ControlResponse(ok: false, error: "image path must not contain control characters")
            }
            watermark = BackgroundWatermark(kind: .image, imagePath: path, opacity: request.args?.opacity,
                                            fit: request.args?.fit.flatMap(BackgroundWatermark.Fit.init(rawValue:)),
                                            position: request.args?.position.flatMap(BackgroundWatermark.Position.init(rawValue:)),
                                            repeats: request.args?.repeats)
        case "text":
            guard let text = request.args?.text, !text.isEmpty else {
                return ControlResponse(ok: false, error: "session.background text requires text")
            }
            guard text.count <= WatermarkConfig.maxTextLength else {
                return ControlResponse(ok: false,
                                       error: "session.background text too long (max \(WatermarkConfig.maxTextLength) characters)")
            }
            if let color = request.args?.color, !WatermarkConfig.isValidColorHex(color) {
                return ControlResponse(ok: false, error: "invalid color: \(color) (#rrggbb)")
            }
            watermark = BackgroundWatermark(kind: .text, text: text, colorHex: request.args?.color,
                                            opacity: request.args?.opacity,
                                            fit: request.args?.fit.flatMap(BackgroundWatermark.Fit.init(rawValue:)),
                                            position: request.args?.position.flatMap(BackgroundWatermark.Position.init(rawValue:)))
        case "color":
            // No per-call opacity: a solid color honors the window translucency set in Settings, applied at
            // emit time via `WatermarkConfig.overlayText(windowOpacity:)` (see `GhosttySurfaceView`).
            guard let color = request.args?.color, !color.isEmpty else {
                return ControlResponse(ok: false, error: "session.background color requires a color")
            }
            guard WatermarkConfig.isValidColorHex(color) else {
                return ControlResponse(ok: false, error: "invalid color: \(color) (#rrggbb)")
            }
            watermark = BackgroundWatermark(kind: .color, colorHex: color)
        case "clear", .none:
            watermark = nil
        default:
            return ControlResponse(ok: false,
                                   error: "invalid background mode: \(request.args?.mode ?? "") (image|text|color|clear)")
        }
        switch parsePane(request.args?.pane) {
        case .pane(let pane):
            return actions.setSessionBackground(request.target, window: request.args?.window,
                                                options: ControlSessionBackgroundOptions(watermark: watermark, pane: pane))
        case .rejected(let rejection): return rejection
        }
    }

    /// How much of a buffer a read covers, or the rejection its arm returns as-is. Shared by `session.text`
    /// and `session.overlay.text` so the two cannot drift; an unchecked nonpositive `lines` would fall
    /// through to the full buffer.
    enum BufferExtent {
        case extent(all: Bool, lines: Int?)
        case rejected(ControlResponse)
    }

    func parseBufferExtent(_ args: ControlArgs?) -> BufferExtent {
        let all = args?.all ?? false
        let lines = args?.lines
        if all, lines != nil {
            return .rejected(ControlResponse(ok: false, error: "use either --all or --lines, not both"))
        }
        if let lines, lines <= 0 {
            return .rejected(ControlResponse(ok: false, error: "--lines must be greater than 0"))
        }
        return .extent(all: all, lines: lines)
    }

    /// The three `font.*` arms share one parse, so their pane vocabulary cannot drift apart.
    private func dispatchFont(_ request: ControlRequest, action: String) -> ControlResponse {
        switch parseSurfacePane(request.args?.pane) {
        case .pane(let pane):
            return actions.font(request.target, window: request.args?.window, pane: pane, action: action)
        case .rejected(let rejection): return rejection
        }
    }

    private func dispatchSessionText(_ request: ControlRequest) -> ControlResponse {
        switch parseBufferExtent(request.args) {
        case .rejected(let response): return response
        case .extent(let all, let lines):
            // the extent is checked first, so an `--all --lines` caller still gets that error before a pane one.
            switch parseSurfacePane(request.args?.pane) {
            case .rejected(let rejection): return rejection
            case .pane(let pane):
                return actions.readSessionText(request.target, window: request.args?.window,
                                               options: ControlSessionTextOptions(pane: pane,
                                                                                  paneID: request.args?.paneID,
                                                                                  all: all,
                                                                                  lines: lines))
            }
        }
    }

    private func dispatchWindowCommand(_ request: ControlRequest) async -> ControlResponse {
        switch request.cmd {
        case .windowNew:
            return await actions.windowNew(name: request.args?.name, minimized: request.args?.minimized ?? false)
        case .windowList:
            return actions.windowList()
        case .windowSelect:
            return await actions.windowSelect(request.target)
        case .windowGo:
            guard let dir = (request.args?.to).flatMap(WorkspaceNavigation.init(wire:)) else {
                return ControlResponse(ok: false, error: "window.go requires --to next|prev")
            }
            return actions.windowGo(direction: dir)
        case .windowClose:
            return await actions.windowClose(request.target)
        case .windowRename:
            guard let name = request.args?.name?.trimmedOrNil else {
                return ControlResponse(ok: false, error: "window.rename requires a name")
            }
            return actions.windowRename(request.target, name: name)
        case .windowDelete:
            return actions.windowDelete(request.target)
        case .windowResize:
            guard let width = request.args?.width, let height = request.args?.height,
                  width > 0, height > 0 else {
                return ControlResponse(ok: false, error: "window.resize requires positive width and height")
            }
            return actions.windowResize(request.target, width: width, height: height)
        case .windowMove:
            guard let x = request.args?.x, let y = request.args?.y else {
                return ControlResponse(ok: false, error: "window.move requires x and y")
            }
            return actions.windowMove(request.target, x: x, y: y, display: request.args?.display)
        case .windowZoom:
            return actions.windowZoom(request.target)
        case .windowFullscreen:
            return actions.windowFullscreen(request.target)
        case .windowMinimize:
            guard let mode = ControlToggleMode.parse(request.args?.mode) else {
                return ControlResponse(ok: false, error: "invalid window minimize mode: \(request.args?.mode ?? "toggle")")
            }
            return await actions.windowMinimize(request.target, mode: mode)
        case .windowRemoteOpen:
            guard let host = request.args?.host?.trimmedOrNil else {
                return ControlResponse(ok: false, error: "window.remote.open requires a host")
            }
            guard RemoteSession.isHost(host) else {
                return ControlResponse(ok: false, error: "window.remote.open: not a host ssh can be given")
            }
            return await actions.windowRemoteOpen(host: host, originWindow: request.args?.originWindow?.trimmedOrNil)
        default:
            preconditionFailure("unexpected window command: \(request.cmd.rawValue)")
        }
    }
}

extension ControlDispatcher {
    private func dispatchAction(_ request: ControlRequest) -> ControlResponse {
        guard let name = request.args?.name, let action = Action(rawValue: name) else {
            return ControlResponse(ok: false, error: "unknown action: \(request.args?.name ?? "")")
        }
        guard request.target == nil, request.args == ControlArgs(name: name) else {
            return ControlResponse(ok: false, error: "action.run takes only a name and acts on the current UI")
        }
        return actions.runAction(action)
    }
}
