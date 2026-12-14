import agtermCore
import AppKit

extension AppActions {
    /// performRemote sends `operation` to `store`'s server when `store` is a remote window, and answers whether it
    /// did; a local window answers false and the caller changes its store as usual. What the operation acts on is
    /// captured now, so a change arriving before the send cannot retarget it.
    @discardableResult
    func performRemote(_ operation: RemoteOperation, in store: AppStore, select: Bool = false) -> Bool {
        guard let remote = store.remoteActions else { return false }
        switch remote.prepare(operation) {
        case .refused(let response):
            reportRemoteRefusal(response, of: operation, in: store)
        case .ready(let prepared):
            Task { @MainActor [weak self] in
                let response = await remote.send(prepared, selectingCreated: select)
                guard response.ok else { return self?.reportRemoteRefusal(response, of: operation, in: store) ?? () }
                if select { store.noteUserActivity() }
            }
        }
        return true
    }

    /// performRemoteInOrder sends `operations` to the window's server one after another, each after the previous reply,
    /// for a batch whose order matters; the first refusal is reported and stops the rest.
    func performRemoteInOrder(_ operations: [RemoteOperation], in store: AppStore) {
        guard let remote = store.remoteActions else { return }
        var prepared: [PreparedRemoteOperation] = []
        for operation in operations {
            switch remote.prepare(operation) {
            case .refused(let response): return reportRemoteRefusal(response, of: operation, in: store)
            case .ready(let ready): prepared.append(ready)
            }
        }
        Task { @MainActor [weak self] in
            for step in prepared {
                let response = await remote.send(step)
                guard response.ok else { return self?.reportRemoteRefusal(response, of: step.operation, in: store) ?? () }
            }
        }
    }

    /// sendFlag flags or unflags `ids` on the server of a window whose flags are the server's, one operation per row it
    /// would change. Answers false for any other window, whose store the caller sets as usual.
    @discardableResult
    func sendFlag(_ on: Bool, forSessions ids: [UUID], in store: AppStore) -> Bool {
        guard store.marksOnServer else { return false }
        for id in ids where store.session(withID: id)?.flagged == !on { performRemote(.setFlag(id, on: on), in: store) }
        return true
    }

    /// sendWorkspaceFlag sets every session of workspace `id` on the server, as `sendFlag` does for rows.
    @discardableResult
    func sendWorkspaceFlag(_ on: Bool, to id: UUID, in store: AppStore) -> Bool {
        guard store.marksOnServer else { return false }
        performRemote(.setWorkspaceFlag(id, on: on), in: store)
        return true
    }

    /// sendTint gives each of `ids` the tint `next` makes of its current one, on the server of a window whose tints
    /// are the server's, skipping a row it would not change. Answers false for any other window.
    @discardableResult
    func sendTint(forSessions ids: [UUID], in store: AppStore, _ next: (SidebarTint?) -> SidebarTint?) -> Bool {
        guard store.marksOnServer else { return false }
        for session in ids.compactMap(store.session(withID:)) {
            let tint = next(session.tint)
            if tint != session.tint { performRemote(.setTint(session.id, ControlTintUpdate(tint)), in: store) }
        }
        return true
    }

    /// sendWorkspaceTint gives workspace `id` its tint on the server, as `sendTint` does for rows.
    @discardableResult
    func sendWorkspaceTint(_ tint: SidebarTint?, to id: UUID, in store: AppStore) -> Bool {
        guard store.marksOnServer else { return false }
        if store.workspaces.first(where: { $0.id == id })?.tint != tint { performRemote(.setWorkspaceTint(id, ControlTintUpdate(tint)), in: store) }
        return true
    }

    /// setScratchShown shows or hides `session`'s scratch: in a remote window the server's and on an attached row its
    /// origin's, each shown here once the origin says so, otherwise this Mac's.
    func setScratchShown(_ shown: Bool, of session: Session, in store: AppStore) {
        if store.isRemoteWindow {
            performRemote(.setScratch(session.id, shown: shown), in: store)
            return
        }
        let scratch = ControlRequest(cmd: .sessionScratch, target: session.id.uuidString, args: ControlArgs(mode: shown ? "on" : "off"))
        if forwardAttached(scratch, row: session.id, in: store, action: "Scratch") { return }
        if session.scratchActive != shown { store.toggleScratch(session.id) }
    }

    /// newRemoteSession applies the placement and directory settings to a session created on the server.
    func newRemoteSession(inWorkspace workspaceID: UUID, of store: AppStore) {
        let source = store.newSessionDirectorySource(inWorkspace: workspaceID)
        let shell = RemoteShellOptions(cwd: settingsModel?.settings.remoteNewSessionCwd(currentSessionCwd: source?.focusedCwd))
        let afterCurrent = settingsModel?.settings.effectiveNewSessionPlacement == .afterCurrent
        let anchor = store.selectedSessionID.flatMap { id in
            afterCurrent && store.sessionLocation(ofSession: id)?.workspace == workspaceID ? RemoteSessionPlacement.after(id) : nil
        }
        performRemote(.newSession(workspace: workspaceID, anchor: anchor, shell: shell), in: store, select: true)
    }

    /// reportRemoteRefusal shows why the server did not take an action, over the row it named or the selected one.
    private func reportRemoteRefusal(_ response: ControlResponse, of operation: RemoteOperation, in store: AppStore) {
        let detail = response.error ?? "\(operation.label) was not done"
        let row: UUID? = switch operation.target {
        case .session(let id)?: store.session(withID: id) != nil ? id : store.selectedSessionID
        default: store.selectedSessionID
        }
        guard let remoteAttacher, let windowID = library.windowID(for: store) else {
            return NotificationManager.shared.notifyCommandFailure(name: operation.label, detail: detail)
        }
        RemoteAttachHud(attacher: remoteAttacher, session: row?.uuidString, window: windowID.uuidString, action: operation.label).fail(detail)
    }

    /// closeRemote closes rows of a remote window: while connected, an ended group with nothing running has its records
    /// removed on the server with no question; otherwise the user picks Detach (hide here, keep running), Terminate (end
    /// on the server) or Cancel. Answers false for a local window, whose close is the caller's.
    @discardableResult
    func closeRemote(_ ids: [UUID], in store: AppStore, choose: RemoteCloseChooser? = nil) -> Bool {
        guard let remote = store.remoteActions else { return false }
        // a companion closing with its parent goes with the parent's close on the server
        let roots = ids.filter { id in store.session(withID: id)?.parentID.map { !ids.contains($0) } ?? true }
        guard !roots.isEmpty else { return true }
        let scopes = roots.compactMap(remote.mirror.closeScope(session:))
        let connected = store.catalogState == .connected
        if connected, !scopes.contains(where: \.live) {
            terminateRemote(roots, in: store)
            return true
        }
        let name = roots.count == 1 ? "“\(store.session(withID: roots[0])?.displayName ?? "the session")”" : "\(roots.count) sessions"
        let blocked = connected ? nil : "Terminate needs a connection to \(remote.mirror.host)."
        let undoable = remote.recentItems != nil && closeGraceUndoEnabled
        let ask: RemoteCloseChooser = { Self.askDetachOrTerminate($0, host: $1, terminateBlocked: $2, undoable: undoable) }
        switch (choose ?? ask)(name, remote.mirror.host, blocked) {
        case .detach: remote.mirror.detach(sessions: roots)
        case .terminate: terminateRemote(roots, in: store)
        case .cancel: break
        }
        return true
    }

    /// terminateRemote ends `roots` on the server. A server that keeps a Recent Closed list also keeps the close in
    /// its undo grace when Settings asks for one, as one record, so ⌘Z there brings them all back.
    private func terminateRemote(_ roots: [UUID], in store: AppStore) {
        guard let remote = store.remoteActions, remote.recentItems != nil, closeGraceUndoEnabled else {
            for id in roots { performRemote(.closeSession(id), in: store) }
            return
        }
        let operation: RemoteOperation = roots.count == 1 ? .closeSession(roots[0], undoable: true) : .closeSessions(roots, undoable: true)
        performRemote(operation, in: store)
    }

    /// undoRemoteClose undoes the newest close this Mac made in a server window while its grace can still run.
    /// Answers false when there is none, leaving the server's Recent Closed list for Reopen.
    @discardableResult
    func undoRemoteClose(in store: AppStore) -> Bool {
        guard let undoID = store.remoteActions?.takeUndo() else { return false }
        return performRemote(.undoClose(undoID), in: store)
    }

    /// serverRecentItems is the Recent Closed list the frontmost server window shows: its server's, empty while it is
    /// disconnected and before its first catalog says whether it keeps one; nil for a local window or a server that keeps
    /// none, which show this Mac's list.
    var serverRecentItems: [ControlRecentItem]? {
        guard let store, let remote = store.remoteActions else { return nil }
        guard remote.mirror.catalog != nil else { return [] }
        guard let items = remote.recentItems else { return nil }
        return store.catalogState == .connected ? items : []
    }

    /// openServerRecent reopens entry `id` of the frontmost server window's server, the newest when nil.
    func openServerRecent(_ id: String?) {
        guard uiActionsEnabled, let store else { return }
        performRemote(.reopenRecent(id), in: store)
    }

    /// clearServerRecent empties the frontmost server window's server list.
    func clearServerRecent() {
        guard let store, let remote = store.remoteActions else { return }
        Task { @MainActor in
            let reply = await remote.clearRecent()
            guard !reply.ok else { return }
            NotificationManager.shared.notifyCommandFailure(name: "Clear Menu", detail: reply.error ?? "not cleared")
        }
    }

    /// closeRemoteWorkspace is Delete Workspace in a remote window: Detach hides the workspace here, Terminate deletes
    /// it on the server with every session in it.
    @discardableResult
    func closeRemoteWorkspace(_ id: UUID, in store: AppStore, choose: RemoteCloseChooser? = nil) -> Bool {
        guard let remote = store.remoteActions else { return false }
        let name = store.workspaces.first { $0.id == id }.map { "“\($0.name)”" } ?? "the workspace"
        let host = remote.mirror.host
        let blocked: String? = if store.catalogState != .connected {
            "Terminate needs a connection to \(host)."
        } else if !remote.mirror.canTerminateWorkspace {
            "\(host) keeps at least one workspace, so its only one cannot be terminated."
        } else {
            nil
        }
        let ask: RemoteCloseChooser = { Self.askDetachOrTerminate($0, host: $1, terminateBlocked: $2, undoable: false) }
        switch (choose ?? ask)(name, host, blocked) {
        case .detach: remote.mirror.detach(workspace: id)
        case .terminate: performRemote(.deleteWorkspace(id), in: store)
        case .cancel: break
        }
        return true
    }

    /// openDetachedSessions lists the window's detached workspaces and sessions in its picker; a live one is shown
    /// again, an ended one has its record removed under the Ended close rule.
    func openDetachedSessions() {
        guard let windowID = library.activeWindowID, uiActionsEnabled(for: windowID), let store, let remote = store.remoteActions,
              let controller = PickRegistry.shared.controller(for: windowID) else { return }
        let detached = remote.mirror.detachedItems
        guard !detached.isEmpty else { return }
        let items = detached.map { item in
            ControlPickItem(id: item.id.uuidString, label: item.name,
                            subtitle: item.kind == .workspace ? "Workspace" : item.ended ? "Ended" : nil)
        }
        Task { [weak self] in
            let pick = PendingPick(id: UUID().uuidString, items: items, prompt: "Reattach which?")
            guard let picked = await controller.pick(pick), picked.result == .picked else { return }
            // the catalog may have moved while the picker was open, an ended session or a removed record included
            guard let item = store.remoteActions?.mirror.detachedItems.first(where: { $0.id.uuidString == picked.id }) else {
                return NotificationManager.shared.notifyCommandFailure(name: "Detached Sessions", detail: "\(picked.label ?? "it") is no longer detached")
            }
            self?.reattach(item, in: store)
        }
    }

    private func reattach(_ item: RemoteDetachedItem, in store: AppStore) {
        guard let remote = store.remoteActions else { return }
        let refusal: String?
        switch item.kind {
        case .workspace: refusal = remote.mirror.reattach(workspace: item.id)
        case .session where item.ended:
            guard store.catalogState == .connected else {
                return NotificationManager.shared.notifyCommandFailure(name: "Detached Sessions", detail: "\(remote.mirror.host) is not connected")
            }
            refusal = nil
            closeRemote([item.id], in: store)
        case .session: refusal = remote.mirror.reattach(session: item.id)
        }
        if let refusal { NotificationManager.shared.notifyCommandFailure(name: "Detached Sessions", detail: refusal) }
    }

    /// RemoteCloseChoice is the answer to a remote close: hide it here, end it on the server, or leave it.
    enum RemoteCloseChoice {
        case detach, terminate, cancel
    }

    /// RemoteCloseChooser asks about closing `name` on `host`; a non-nil `terminateBlocked` says why Terminate is off.
    typealias RemoteCloseChooser = @MainActor (_ name: String, _ host: String, _ terminateBlocked: String?) -> RemoteCloseChoice

    private static func askDetachOrTerminate(_ name: String, host: String, terminateBlocked: String?, undoable: Bool) -> RemoteCloseChoice {
        guard !ContentView.shouldBypassCloseConfirmation else { return .detach }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Close \(name) on \(host)?"
        alert.informativeText = "Detach hides it on this Mac and leaves it running on \(host); File > Detached Sessions brings it back. "
            + (terminateBlocked ?? (undoable ? "Terminate ends it on \(host) for every Mac showing it; Reopen Closed Item (⌘Z) brings it back for a few seconds."
                : "Terminate ends it on \(host) for every Mac showing it, with no undo."))
        alert.addButton(withTitle: "Detach")
        let terminate = alert.addButton(withTitle: "Terminate")
        terminate.hasDestructiveAction = true
        terminate.isEnabled = terminateBlocked == nil
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: return .detach
        case .alertSecondButtonReturn: return .terminate
        default: return .cancel
        }
    }
}
