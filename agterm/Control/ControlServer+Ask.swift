import Foundation
import agtermCore

extension ControlServer {
    func openAsk(_ ask: PendingAsk, target: String?, window: String?,
                 placement: ControlAskPlacement, follow: Bool) -> ControlResponse {
        timed(openAskNow(ask, target: target, window: window, placement: placement, follow: follow), deadline: ask.deadline) { [weak self] in
            _ = self?.cancelAsk(ask.id, window: nil)
        }
    }

    func openAgentAsk(_ ask: PendingAsk, target: String?, window: String?,
                      placement: ControlAskPlacement, token: String?) -> ControlResponse {
        let response = resolver.resolveSession(target, window: window) { store, id in
            guard let session = store.session(withID: id), let windowID = library.windowID(for: store) else {
                return ControlResponse(ok: false, error: "no such session")
            }
            switch session.panePlacement(placement.pane, paneID: placement.paneID, requireVisible: false,
                                         invalidPaneError: "ask pane must be left or right") {
            case .rejected(let response):
                return response
            case let .resolved(identity, pane):
                return store.openAgentAsk(ask, in: session, pane: identity ?? session.paneIdentity, token: token,
                                          window: windowID).response(ask, pane: pane)
            }
        }
        return timed(response, deadline: ask.deadline) { [weak self] in _ = self?.cancelAsk(ask.id, window: nil) }
    }

    /// timed ends an ask or pick that opened at its `--timeout` deadline, through `cancel`, when it is still pending.
    func timed(_ response: ControlResponse, deadline: Date?, cancel: @escaping @MainActor () -> Void) -> ControlResponse {
        guard response.ok, let deadline else { return response }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(deadline.timeIntervalSinceNow, 0) * 1_000_000_000))
            cancel()
        }
        return response
    }

    private func openAskNow(_ ask: PendingAsk, target: String?, window: String?,
                            placement: ControlAskPlacement, follow: Bool) -> ControlResponse {
        if ask.style == .terminal {
            return resolver.resolveSession(target, window: window) { store, id in
                presentTerminalAsk(ask, in: store, sessionID: id, placement: placement, follow: follow)
            }
        }
        if let target {
            return resolver.resolveSession(target, window: window) { store, id in
                presentAsk(ask, in: store, sessionID: id, placement: placement, follow: follow)
            }
        }
        return resolver.resolveOpenPlacementStore(window) { store in
            presentAsk(ask, in: store, sessionID: nil, placement: placement, follow: follow)
        }
    }

    private func presentAsk(_ ask: PendingAsk, in store: AppStore, sessionID: UUID?,
                            placement: ControlAskPlacement, follow: Bool) -> ControlResponse {
        guard let windowID = library.windowID(for: store) else {
            return ControlResponse(ok: false, error: "no open window")
        }
        guard let controller = PickRegistry.shared.controller(for: windowID) else {
            return ControlResponse(ok: false, error: "no ask surface")
        }
        var anchor: AskAnchor?
        if let sessionID {
            if let response = presentAskRemotely(ask, in: store, sessionID: sessionID, placement: placement) {
                return response
            }
            guard let session = store.session(withID: sessionID) else {
                return ControlResponse(ok: false, error: "no such session")
            }
            guard store.selectedSessionID == sessionID,
                  TerminalZoomRegistry.shared.controller(for: windowID)?.target == nil,
                  DashboardControllerRegistry.shared.controller(for: windowID)?.isOpen != true else {
                return ControlResponse(ok: false, error: "session not visible")
            }
            switch session.panePlacement(placement.pane, paneID: placement.paneID,
                                        requireVisible: true, invalidPaneError: "ask pane must be left or right") {
            case let .resolved(identity, pane):
                anchor = AskAnchor(sessionID: sessionID, pane: pane, paneIdentity: identity)
            case .rejected(let response):
                return response
            }
        }
        let pending = ask.anchored(at: anchor)
        guard controller.openAsk(pending) else {
            return ControlResponse(ok: false, error: controller.pendingAsk != nil ? "ask already pending" : "pick already pending")
        }
        AskRegistry.shared.register(id: ask.id, owner: .window(windowID))
        if follow {
            WindowRegistry.shared.raise(windowID)
            takeFrontmost(windowID)
        }
        if library.activeWindowID == windowID {
            actions.palette?.close()
        }
        return ControlResponse(ok: true, result: ControlResult(id: ask.id, pane: anchor?.pane?.rawValue))
    }

    private func presentTerminalAsk(_ ask: PendingAsk, in store: AppStore, sessionID: UUID,
                                    placement: ControlAskPlacement, follow: Bool) -> ControlResponse {
        if let response = presentAskRemotely(ask, in: store, sessionID: sessionID, placement: placement) {
            return response
        }
        guard let session = store.session(withID: sessionID), let windowID = library.windowID(for: store) else {
            return ControlResponse(ok: false, error: "no such session")
        }
        let identity: UUID?
        let pane: OverlayPane?
        switch session.panePlacement(placement.pane, paneID: placement.paneID,
                                    requireVisible: true, invalidPaneError: "ask pane must be left or right") {
        case let .resolved(resolvedIdentity, resolvedPane):
            identity = resolvedIdentity
            pane = resolvedPane
        case .rejected(let response): return response
        }
        guard session.openAsk(ask, paneIdentity: identity) else { return ControlResponse(ok: false, error: "ask already pending") }
        AskRegistry.shared.register(id: ask.id, owner: .session(sessionID, window: windowID))
        if follow {
            WindowRegistry.shared.raise(windowID)
            takeFrontmost(windowID)
        }
        return ControlResponse(ok: true, result: ControlResult(id: ask.id, pane: pane?.rawValue))
    }

    /// Hands a session-associated ask to the viewer its pane routes to, or returns nil for the caller to
    /// handle locally. Visibility here is irrelevant, since nothing is drawn here; the pane only has to exist,
    /// and the viewer refuses one it cannot show. `follow` raises nothing for the same reason.
    private func presentAskRemotely(_ ask: PendingAsk, in store: AppStore, sessionID: UUID,
                                    placement: ControlAskPlacement) -> ControlResponse? {
        guard let hub = store.presentationHub, hub.subscriberCount(session: sessionID) > 0,
              let session = store.session(withID: sessionID), let windowID = library.windowID(for: store) else {
            return nil
        }
        switch session.panePlacement(placement.pane, paneID: placement.paneID,
                                    requireVisible: false, invalidPaneError: "ask pane must be left or right") {
        case let .resolved(identity, pane):
            guard let opened = store.presentAskRemotely(ask, in: session, paneIdentity: identity, window: windowID) else {
                return nil
            }
            guard opened else { return ControlResponse(ok: false, error: "ask already pending") }
            return ControlResponse(ok: true, result: ControlResult(id: ask.id, pane: pane?.rawValue))
        case .rejected(let response):
            return response
        }
    }

    /// Takes back the ask viewer `owner` was presenting for `sessionID`, after that viewer refused it.
    /// A terminal ask is drawn here from now on; a GUI one moves into its window's slot when its target is
    /// shown and the slot is free, and otherwise ends cancelled with `presentation-lost`.
    func takeBackRemoteAsk(forSession sessionID: UUID, owner: Int) {
        guard let store = library.store(forSession: sessionID),
              let ask = store.takeBackRemoteAsk(forSession: sessionID, owner: owner) else { return }
        guard let session = store.session(withID: sessionID), let windowID = library.windowID(for: store),
              let controller = PickRegistry.shared.controller(for: windowID), guiAskFits(session, in: store, windowID: windowID) else {
            store.failHandback(forSession: sessionID)
            return
        }
        let anchor = AskAnchor(sessionID: sessionID, pane: session.askTargetPane, paneIdentity: session.askPaneIdentity)
        let local = ask.anchored(at: anchor)
        guard controller.openAsk(local) else {
            store.failHandback(forSession: sessionID)
            return
        }
        session.releaseAsk()
        AskRegistry.shared.reassign(id: ask.id, to: .window(windowID))
    }

    /// Whether a GUI ask anchored to `session` could be shown now: the rule `presentAsk` applies at open.
    func guiAskFits(_ session: Session, in store: AppStore, windowID: UUID) -> Bool {
        guard guiTargetShown(session.id, in: store, windowID: windowID) else { return false }
        guard session.askPaneIdentity != nil else { return true }
        guard let pane = session.askTargetPane else { return false }
        return session.rendersPane(pane)
    }

    /// Whether `sessionID` is on screen for a GUI ask: selected, with no zoom target and no dashboard over it.
    func guiTargetShown(_ sessionID: UUID, in store: AppStore, windowID: UUID) -> Bool {
        store.selectedSessionID == sessionID
            && TerminalZoomRegistry.shared.controller(for: windowID)?.target == nil
            && DashboardControllerRegistry.shared.controller(for: windowID)?.isOpen != true
    }

    /// Applies what viewer `sender` of a session sent about work it was handed.
    func receivePresenterFrame(_ body: PresentationFrame.Body, forSession sessionID: UUID, from sender: Int) {
        if case .rename(let rename) = body {
            let result = library.store(forSession: sessionID)?.applyPresenterRename(rename, forSession: sessionID)
                ?? PresentationRenameResult(id: rename.id, error: RenameError.closing)
            presentationHub.send(.renameResult(result), toOwner: sender)
            return
        }
        guard let store = library.store(forSession: sessionID) else { return }
        switch body {
        case .askResolve(let answer):
            store.resolveRemoteAsk(answer, forSession: sessionID)
        case .askRejected(let ref) where store.isPresentingRemotely(ref, forSession: sessionID):
            takeBackRemoteAsk(forSession: sessionID, owner: ref.owner)
        case .pickResolve(let answer):
            SessionPickBook.shared.resolveRemote(answer, session: sessionID)
        case .pickRejected(let ref):
            takeBackRemotePick(forSession: sessionID, owner: ref.owner, refused: ref)
        case .overlayRejected(let change):
            store.rejectRemoteOverlay(change.job, forSession: sessionID, from: sender)
        case .overlayClosed(let change):
            store.remoteOverlaySurfaceClosed(change.job, forSession: sessionID, from: sender)
        case .panelTyped(let typed):
            receivePanelTyped(typed, over: sessionID, in: store, from: sender)
        case .pageState, .pageResult, .pageClosed, .pageRejected:
            receiveRemotePageFrame(body, in: store, forSession: sessionID, from: sender)
        case .linkClick(let click):
            receiveForwardedClick(click, forSession: sessionID, from: sender)
        case .folderOpen(let open):
            receiveFolderOpen(open, forSession: sessionID, from: sender)
        case .statusClear(let clear):
            store.applyPresenterClear(clear, forSession: sessionID, reset: GhosttyApp.shared.statusReset)
        case .statusSeen(let seen):
            store.applyPresenterSeen(seen, forSession: sessionID, badgeReset: GhosttyApp.shared.badgeReset)
        default:
            break
        }
    }

    func askResult(_ target: String, window: String?) -> ControlResponse {
        withAskResult(target, window: window) { result in
            ControlResponse(ok: true, result: ControlResult(ask: result))
        }
    }

    func cancelAsk(_ target: String, window: String?) -> ControlResponse {
        if let owner = heldBook.question(target)?.window {
            return inWindow(owner, window, id: target) {
                heldBook.cancel(target)
                return ControlResponse(ok: true)
            }
        }
        return withAskResult(target, window: window) { result in
            guard result.result == .pending else { return ControlResponse(ok: true) }
            switch AskRegistry.shared.owner(for: target) {
            case .window(let windowID):
                let controller = PickRegistry.shared.controller(for: windowID)
                if controller?.pendingAsk?.id == target { controller?.cancelAsk() }
            case .session(let sessionID, let windowID):
                library.store(for: windowID)?.session(withID: sessionID)?.cancelAsk(id: target)
            case nil: return ControlResponse(ok: false, error: "unknown ask: \(target)")
            }
            return ControlResponse(ok: true)
        }
    }

    private func withAskResult(_ id: String, window: String?, _ body: (ControlAskResult) -> ControlResponse) -> ControlResponse {
        if let owner = heldBook.window(of: id) {
            return inWindow(owner, window, id: id) {
                heldBook.result(id).map { body($0.result) } ?? ControlResponse(ok: false, error: "unknown ask: \(id)")
            }
        }
        guard let retained = AskRegistry.shared.result(for: id) else { return ControlResponse(ok: false, error: "unknown ask: \(id)") }
        return inWindow(retained.windowID, window, id: id) { body(retained.result) }
    }

    /// inWindow runs `body` when `window` is absent or names `owner`; any other window does not know the ask.
    private func inWindow(_ owner: WindowInfo.ID, _ window: String?, id: String, _ body: () -> ControlResponse) -> ControlResponse {
        guard let window else { return body() }
        return resolver.resolveWindowID(window) { windowID in
            windowID == owner ? body() : ControlResponse(ok: false, error: "unknown ask: \(id)")
        }
    }
}
