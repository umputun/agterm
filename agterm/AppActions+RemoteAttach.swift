import Foundation
import agtermCore

/// RemoteOrigin is what a host serves remote windows from, as its `version` and `window list` tell.
enum RemoteOrigin {
    case mac([ControlWindowNode])
    /// server is agterm-server, or an agterm that serves no window; its window opens and reports why.
    case server
    case unanswered
    case failed(String)
}

/// AttachSelection is what attaching a created row does to the selection: nothing, select it, or select it as a
/// Back/Forward visit, which only a GUI action records.
enum AttachSelection {
    case unselected, selected, visit

    init(select: Bool) { self = select ? .selected : .unselected }

    var selects: Bool { self != .unselected }
    var records: Bool { self == .visit }
}

/// RemoteAttaching is the part of the control server File ▸ Attach Remote drives. `AppActions` holds it
/// weakly: the server already owns the actions.
@MainActor
protocol RemoteAttaching: AnyObject {
    func remoteTree(host: String?) async -> ControlResponse
    func remoteOrigin(host: String) async -> RemoteOrigin
    func attachRemoteSession(host: String, session: String, window: String?, recordsHistory: Bool) async -> ControlResponse
    func attachRemoteGroup(host: String, session: String, window: String?, recordsHistory: Bool) async -> ControlResponse
    func hudMetrics(for session: Session) -> PaneMetrics
    func openHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse
    func updateHud(_ target: String?, window: String?, spec: HudSpec) -> ControlResponse
    func closeHud(_ target: String?, window: String?) -> ControlResponse
    /// hudGeneration identifies the HUD now showing over `session`, nil when it shows none.
    func hudGeneration(session: String) -> Int?
    func createRemoteCompanion(_ request: RemoteCompanionRequest, of rowID: UUID, in store: AppStore, selection: AttachSelection,
                               progress: (String) -> Void) async -> ControlResponse
    func remoteSessionOrigin(host: String) async -> RemoteSessionOrigin
    func createRemoteSession(_ request: RemoteSessionCreate, origin: RemoteSessionCreate.Origin,
                             destination: RemoteSessionDestination, recordsHistory: Bool,
                             progress: (RemoteSessionProgress) -> Void) async -> ControlResponse
    /// attachedRoute is how `request` runs on its row's origin when the row is attached from another host; nil otherwise.
    func attachedRoute(_ request: ControlRequest) -> RemoteRoute?
    func runRemoteRoute(_ route: RemoteRoute, recordsHistory: Bool) async -> ControlResponse
    func reopenAttached(_ id: UUID, window: String?, recordsHistory: Bool) async -> ControlResponse
    func undoOriginClose(_ undo: AttachedUndo, window: String, recordsHistory: Bool) async -> ControlResponse
    /// renameSession renames `id` in `store`, through its origin when it is attached from another host; nil when done,
    /// else why it was refused.
    func renameSession(_ id: UUID, to name: String, in store: AppStore) async -> String?
    /// streamWaiting says row `id`'s stream to its origin has no link, so a retry would launch it now; never while its
    /// window's logins are paused, which only the window's retry lifts.
    func streamWaiting(_ id: UUID) -> Bool
    /// reconnectStream launches row `id`'s stream now when it has no link; true while it runs, false when it has none.
    func reconnectStream(_ id: UUID) -> Bool
    func reconnectRemoteWindow(window: String?) -> ControlResponse
}

extension ControlServer: RemoteAttaching {
    func hudMetrics(for session: Session) -> PaneMetrics {
        hudMeasurement(for: session, fontSize: session.fontSize ?? GhosttyApp.shared.baseFontSize).metrics
    }

    func hudGeneration(session: String) -> Int? {
        library.allOpenSessions().first { $0.id.uuidString == session && $0.hudActive }?.overlaySlotGeneration
    }

    func renameSession(_ id: UUID, to name: String, in store: AppStore) async -> String? {
        await store.renameSession(id, to: name, origin: remoteClients[id])
    }

    func streamWaiting(_ id: UUID) -> Bool { remoteClients[id]?.waiting == true && catalogPool(forSession: id)?.paused != true }

    func reconnectStream(_ id: UUID) -> Bool { remoteClients[id]?.reconnect() == true }
}

extension AppActions {
    /// renameSession renames `id` from the sidebar. A remote row's rename may wait on its origin, so it runs in a task and
    /// shows a refusal over the row, or as a notification once another session is selected; every other row renames at once.
    func renameSession(_ id: UUID, to name: String, in store: AppStore) {
        guard let remoteAttacher, store.session(withID: id)?.remotePresentation != nil else {
            return store.renameSession(id, to: name)
        }
        Task { @MainActor [weak self] in
            guard let reason = await remoteAttacher.renameSession(id, to: name, in: store) else { return }
            guard store.selectedSessionID == id else {
                return NotificationManager.shared.notifyCommandFailure(name: "Rename Session", detail: reason)
            }
            self?.showActionRefusal(reason, action: "Rename Session", over: id, in: store)
        }
    }

    func canRetryConnection(_ id: UUID) -> Bool { remoteAttacher?.streamWaiting(id) == true }

    func retryConnection(_ id: UUID) { _ = remoteAttacher?.reconnectStream(id) }

    func retryRemoteWindow(_ id: UUID) { _ = remoteAttacher?.reconnectRemoteWindow(window: id.uuidString) }

    /// forwardAttached sends a GUI action on a row attached from another host to its origin, showing the ssh wait and a
    /// failure in a HUD over the row; false when `id` is not such a row, which then runs here as before.
    func forwardAttached(_ request: ControlRequest, row id: UUID, in store: AppStore, action: String) -> Bool {
        guard let forward = attachedForwarding(request, row: id, in: store, action: action) else { return false }
        Task { _ = await forward() }
        return true
    }

    /// attachedForwarding resolves `forwardAttached`'s route now and runs it when called, answering whether the whole
    /// route succeeded; nil when the action runs on this Mac.
    func attachedForwarding(_ request: ControlRequest, row id: UUID, in store: AppStore, action: String) -> (() async -> Bool)? {
        guard let remoteAttacher, let row = store.session(withID: id), let origin = AttachedOrigin(row),
              let route = remoteAttacher.attachedRoute(request) else { return nil }
        guard let windowID = library.windowID(for: store) else { return { false } }
        return {
            let hud = RemoteAttachHud(attacher: remoteAttacher, session: id.uuidString, window: windowID.uuidString, action: action)
            if case .refused(let refusal) = route {
                hud.fail(refusal.error ?? "\(action) is not available here")
                return false
            }
            hud.progress("asking \(origin.host)…")
            let reply = await remoteAttacher.runRemoteRoute(route, recordsHistory: true)
            guard reply.ok else {
                hud.fail(reply.error ?? "\(action) did not reach \(origin.host)")
                return false
            }
            hud.close()
            store.noteUserActivity()
            return true
        }
    }

    static let remoteAttachErrorSeconds: Double = 5
    /// remoteAttachProgressSeconds makes a progress panel timed, so a soft-closed session drops it.
    static let remoteAttachProgressSeconds: Double = 30

    /// configuredRemotes is what `remotes.conf` lists other than this Mac; an unreadable file reads as none.
    var configuredRemotes: [RemoteEntry] { settingsModel?.remotes.others ?? [] }

    /// attachRemote asks which configured machine to attach from, in the window's picker; a single entry
    /// needs no question.
    func attachRemote(scope: RemoteAttachScope = .all) {
        guard let windowID = library.activeWindowID else { return }
        pickRemote(prompt: "Attach from which host?", in: windowID) { [weak self] in self?.attachRemote($0, in: windowID, scope: scope) }
    }

    /// openRemoteWindow asks which configured machine to show, then opens its window or raises the one already
    /// showing it; a Mac with several open windows is asked which.
    func openRemoteWindow() {
        guard let windowID = library.activeWindowID else { return }
        pickRemote(prompt: "Open a window for which host?", in: windowID) { [weak self] host in
            self?.openRemoteWindow(host, in: windowID)
        }
    }

    func openRemoteWindow(_ host: String, in windowID: WindowInfo.ID) {
        guard let remoteAttacher, let openWindow else { return }
        let hud = RemoteAttachHud(attacher: remoteAttacher, session: library.store(for: windowID)?.selectedSessionID?.uuidString,
                                  window: windowID.uuidString, action: "Open Remote Window")
        Task {
            hud.progress("asking \(host) for its windows…")
            let origin = await remoteAttacher.remoteOrigin(host: host)
            let windows: [ControlWindowNode]
            switch origin {
            case .failed(let reason):
                hud.fail(reason)
                return
            case .server, .unanswered:
                hud.close()
                openWindow(library.newRemoteWindow(host: host).id)
                return
            case .mac(let listed):
                windows = RemoteOriginWindow.offered(listed)
            }
            guard let first = windows.first else {
                hud.fail("\(host) has no open window")
                return
            }
            hud.close()
            guard let chosen = windows.count == 1
                    ? first : await pickOriginWindow(windows, prompt: "Open which window of \(host)?", in: windowID, hud: hud),
                  let id = UUID(uuidString: chosen.id) else { return }
            openWindow(library.newRemoteWindow(host: host, originWindow: id, originName: chosen.name).id)
        }
    }

    /// editRemotes opens `remotes.conf` in the editor overlay, as `editHooks` does, writing the starter first when the
    /// file is missing. No reload follows the editor: `RemotesWatcher` picks the save up.
    func editRemotes() {
        guard uiActionsEnabled else { return }
        guard let store, let id = store.selectedSessionID, let settingsModel else { return }
        settingsModel.ensureStarterRemotes()
        if !store.openOverlay(id, command: ConfigPaths.editorCommand(forPath: settingsModel.remotesURL.path), sizePercent: 95) {
            answerHiddenOverlayRefusal(id)
        }
    }

    /// newRemoteSession asks which configured host to create a session on and attaches it into the workspace that was
    /// current when the action ran, whatever is selected by the time the picks and ssh waits end.
    func newRemoteSession() {
        guard let windowID = library.activeWindowID, let store = library.store(for: windowID),
              let workspace = store.workspaces.first(where: { $0.id == store.currentWorkspaceID }) else { return }
        let destination = RemoteSessionDestination(store: store, workspace: workspace)
        pickRemote(prompt: "New session on which host?", in: windowID) { [weak self] host in
            self?.newRemoteSession(on: host, into: destination, in: windowID)
        }
    }

    func newRemoteSession(on host: String, into destination: RemoteSessionDestination, in windowID: WindowInfo.ID) {
        guard uiActionsEnabled(for: windowID), let remoteAttacher else { return }
        let session = destination.store.activeSession
        let hud = RemoteAttachHud(attacher: remoteAttacher, session: session?.id.uuidString,
                                  window: windowID.uuidString, action: "New Remote Session")
        if let session {
            hud.reserveProgressSize(for: RemoteSessionProgress.allCases.map { $0.message(host: host) },
                                     pane: remoteAttacher.hudMetrics(for: session))
        }
        Task {
            hud.progress(RemoteSessionProgress.probing.message(host: host))
            let origin: RemoteSessionCreate.Origin
            switch await remoteAttacher.remoteSessionOrigin(host: host) {
            case .failed(let reason):
                hud.fail(reason)
                return
            case .server:
                origin = .server
            case .mac(let listed):
                let windows = RemoteOriginWindow.offered(listed)
                guard let first = windows.first else {
                    hud.fail("\(host) has no open window")
                    return
                }
                hud.close()
                guard let chosen = windows.count == 1
                        ? first : await pickOriginWindow(windows, prompt: "New session in which window of \(host)?", in: windowID, hud: hud)
                else { return }
                origin = .mac(window: chosen.id)
            }
            let reply = await remoteAttacher.createRemoteSession(RemoteSessionCreate(host: host), origin: origin,
                                                                 destination: destination, recordsHistory: true) {
                hud.progress($0.message(host: host))
            }
            if reply.ok {
                hud.close()
                return
            }
            hud.fail(reply.error ?? "no session was created on \(host)")
        }
    }

    private func pickOriginWindow(_ windows: [ControlWindowNode], prompt: String, in windowID: WindowInfo.ID,
                                  hud: RemoteAttachHud) async -> ControlWindowNode? {
        // the window may have closed during the ssh wait, and a controller no window renders would never resolve the pick
        guard let controller = PickRegistry.shared.controller(for: windowID) else { return nil }
        let items = windows.map { ControlPickItem(id: $0.id, label: $0.name) }
        let pick = PendingPick(id: UUID().uuidString, items: items, prompt: prompt)
        guard let picked = await remotePick(pick, in: controller, hud: hud) else { return nil }
        return windows.first { $0.id == picked.id }
    }

    /// pickRemote asks for one `remotes.conf` entry in `windowID`'s picker, skipping the question for one entry.
    /// It waits for a self check still running, since the menu keeps the previous list until it lands.
    private func pickRemote(prompt: String, in windowID: WindowInfo.ID, then use: @escaping (String) -> Void) {
        guard uiActionsEnabled(for: windowID), let watcher = settingsModel?.remotes else { return }
        Task {
            await watcher.settled()
            let remotes = watcher.others
            guard uiActionsEnabled(for: windowID), let first = remotes.first,
                  let controller = PickRegistry.shared.controller(for: windowID) else { return }
            guard remotes.count > 1 else { return use(first.destination) }
            let items = remotes.map {
                ControlPickItem(id: $0.destination, label: $0.label, subtitle: $0.label == $0.destination ? nil : $0.destination)
            }
            let pick = PendingPick(id: UUID().uuidString, items: items, prompt: prompt)
            guard let picked = await controller.pick(pick), picked.result == .picked, let destination = picked.id else { return }
            use(destination)
        }
    }

    /// remotePick returns the user's choice in `pick` after an ssh wait, nil when it was dismissed or refused. A pick
    /// or an ask that took the window's picker slot during the wait refuses it, and the refusal goes to a banner: a
    /// panel would land on the starting session, which may be hidden by now or covered by that modal.
    private func remotePick(_ pick: PendingPick, in controller: PickController, hud: RemoteAttachHud) async -> ControlPickResult? {
        guard let picked = await controller.pick(pick) else {
            hud.notify("another picker or dialog is open in this window")
            return nil
        }
        return picked.result == .picked ? picked : nil
    }

    /// attachRemote lets the user pick one of `destination`'s sessions in `scope` and attaches it in `windowID`,
    /// even when another window is frontmost by then.
    func attachRemote(_ destination: String, in windowID: WindowInfo.ID, scope: RemoteAttachScope = .all) {
        guard uiActionsEnabled(for: windowID), let remoteAttacher else { return }
        let hud = RemoteAttachHud(attacher: remoteAttacher,
                                  session: library.store(for: windowID)?.selectedSessionID?.uuidString,
                                  window: windowID.uuidString, action: scope.action)
        Task {
            hud.progress("listing sessions on \(destination)…")
            let listing = await remoteAttacher.remoteTree(host: destination)
            // a page companion attaches only under its parent's row, which the picker has no place for
            guard listing.ok, let attachable = listing.result?.remote?.sessions.filter({ $0.content == nil || $0.parent == nil }) else {
                hud.fail("\(destination): \(listing.error ?? "no answer")")
                return
            }
            let sessions = scope.candidates(from: attachable)
            guard !sessions.isEmpty, sessions.count <= ControlPickItem.maxItems else {
                hud.fail(sessions.isEmpty ? scope.emptyMessage(host: destination) : "\(destination) offers too many sessions")
                return
            }
            hud.close()
            // the window may have closed during the ssh wait, and a controller no window renders would
            // never resolve the pick
            guard let controller = PickRegistry.shared.controller(for: windowID) else { return }
            // a companion's parent may be outside the scope and still names it
            let names = Dictionary(attachable.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let items = sessions.map { Self.remotePickItem($0, parentName: $0.parent.flatMap { names[$0] }) }
            let pick = PendingPick(id: UUID().uuidString, items: items, prompt: scope.sessionPrompt(host: destination))
            guard let picked = await remotePick(pick, in: controller, hud: hud), let session = picked.id else { return }
            hud.progress("attaching \(picked.label ?? session)…")
            // a top-level pick always asks for the group: the attach reads the origin again, so membership comes
            // from that fresh read rather than the listing the picker showed
            let topLevel = sessions.first { $0.id == session }?.parent == nil
            let attached = topLevel
                ? await remoteAttacher.attachRemoteGroup(host: destination, session: session, window: windowID.uuidString,
                                                         recordsHistory: true)
                : await remoteAttacher.attachRemoteSession(host: destination, session: session, window: windowID.uuidString,
                                                           recordsHistory: true)
            if attached.ok {
                hud.close()
                return
            }
            // a partial group attach selected its new parent row, so the report goes there
            if let parent = attached.result?.id { hud.move(to: parent) }
            hud.fail(attached.error ?? "attach failed")
        }
    }

    /// remotePickItem labels a companion `parent › name` as `AppStore.listLabel` does, or by its bare name when its
    /// parent is not in the listing.
    static func remotePickItem(_ session: ControlRemoteSession, parentName: String?) -> ControlPickItem {
        let programs = session.panes.compactMap { $0.foreground?.first.map { ($0 as NSString).lastPathComponent } }
        let parts = [session.placeLabel, session.context ?? "", session.cwd,
                     programs.joined(separator: " | ")]
        return ControlPickItem(id: session.id, label: parentName.map { "\($0) › \(session.name)" } ?? session.name,
                               subtitle: parts.filter { !$0.isEmpty }.joined(separator: "  ·  "),
                               status: session.status, statusColor: session.statusColor,
                               statusShape: session.statusShape)
    }
}

/// RemoteAttachHud owns an attach's progress and error panels, with notification fallback. It opens a panel only into
/// a slot that is empty, holds its own panel, or holds an error panel an earlier one left; a running operation's
/// progress and a HUD a script or agent posted stay, and a failure then goes to the notification.
@MainActor
final class RemoteAttachHud {
    private let attacher: any RemoteAttaching
    private var session: String?
    private let window: String
    private let action: String
    private let progressSeconds: Double
    /// owned is the HUD this attach opened; one another caller posted meanwhile is not its to close.
    private var owned: Int?
    /// failed is the error panel a RemoteAttachHud last opened over each session, which a later one may replace.
    private static var failed: [String: Int] = [:]

    init(attacher: any RemoteAttaching, session: String?, window: String, action: String = "Attach Remote",
         progressSeconds: Double = AppActions.remoteAttachProgressSeconds) {
        self.attacher = attacher
        self.session = session
        self.window = window
        self.action = action
        self.progressSeconds = progressSeconds
    }

    private var progressWidth: Int?
    private var progressRows = 0

    /// Reserve the widest and tallest progress messages for this operation. Errors still size to their own content.
    func reserveProgressSize(for messages: [String], pane: PaneMetrics) {
        guard pane.paneWidth > 0 else { return }
        progressWidth = messages.map { HudLayout.panelSize(for: progressSpec($0), pane: pane).widthPercent }.max()
        progressRows = messages.map {
            HudLayout.progressRows(for: progressSpec($0, width: progressWidth), pane: pane)
        }.max() ?? 0
    }

    private func progressSpec(_ text: String, width: Int? = nil) -> HudSpec {
        HudSpec(message: message(text), spinner: .bar, sizePercent: width, hideAfter: progressSeconds,
                alignLeading: width != nil, reservedRows: width == nil ? 0 : progressRows)
    }

    func progress(_ text: String) {
        open(progressSpec(text, width: progressWidth), error: false)
    }

    func close() {
        guard let session, let owned, attacher.hudGeneration(session: session) == owned else { return }
        _ = attacher.closeHud(session, window: window)
        self.owned = nil
    }

    /// move closes the panel this attach owns and points later ones at `session`.
    func move(to session: String) {
        close()
        self.session = session
        owned = nil
    }

    func fail(_ text: String) {
        if !failPanel(text) { notify(text) }
    }

    /// failPanel shows a failure in a panel alone; false when another panel holds the slot.
    func failPanel(_ text: String) -> Bool {
        open(HudSpec(message: message(text), hideAfter: AppActions.remoteAttachErrorSeconds), error: true)
    }

    /// notify reports a failure as a banner alone, closing this attach's own panel.
    func notify(_ text: String) {
        close()
        NotificationManager.shared.notifyCommandFailure(name: action, detail: text)
    }

    @discardableResult
    private func open(_ spec: HudSpec, error: Bool) -> Bool {
        guard let session else { return false }
        let showing = attacher.hudGeneration(session: session)
        if let showing, showing == owned {
            // Reuse the panel across progress steps and the final error.
            guard attacher.updateHud(session, window: window, spec: spec).ok else { return false }
        } else {
            // A previous error may be replaced, but a different caller's live progress owns its slot.
            if let showing, showing != Self.failed[session] { return false }
            guard attacher.openHud(session, window: window, spec: spec).ok else { return false }
            owned = attacher.hudGeneration(session: session)
        }
        Self.failed[session] = error ? owned : nil
        return true
    }

    /// a direct `openHud` skips the dispatcher's validation, so remote text is cleaned and capped here.
    private func message(_ text: String) -> String {
        CommandFailure.message(name: action, reason: text)
    }
}
