import Foundation
import agtermCore

/// FilesOpening shows the folder a session works in; `ControlServer` implements it.
@MainActor
protocol FilesOpening: AnyObject {
    /// openFiles answers with the reason when it opened nothing.
    func openFiles(over id: UUID, in store: AppStore) async -> String?
}

extension AppActions {
    /// openFiles shows the checkout the focused pane works in, or its folder outside git, over the active session.
    func openFiles() {
        guard uiActionsEnabled, let store, let session = store.activeSession, let filesOpener else { return }
        let id = session.id
        guard !session.coverOverlayActive else { return answerHiddenOverlayRefusal(id) }
        Task { [weak self, weak store] in
            guard let store, let refusal = await filesOpener.openFiles(over: id, in: store) else { return }
            self?.showActionRefusal(refusal, action: "Files", over: id, in: store)
        }
    }
}

extension ControlServer: FilesOpening {
    func openFiles(over id: UUID, in store: AppStore) async -> String? {
        guard let session = store.session(withID: id) else { return nil }
        let pane: CommandContext.Pane = session.scratchActive ? .scratch : session.focusedPane == .right ? .right : .left
        let size = LinkOpener.shared.mode().pageSizePercent
        // a scratch of a remote session runs here unless its host said otherwise
        if session.remoteHost != nil, pane != .scratch || session.originScratch != nil {
            askForFolder(of: pane, in: session, sizePercent: size, store: store)
            return nil
        }
        switch await folderStart(of: pane, in: session) {
        case .failure(let failure): return failure.message
        case .success(let start):
            // the session may have changed meanwhile
            guard let session = store.session(withID: id), !session.coverOverlayActive else { return nil }
            let options = ControlSessionOverlayOpenOptions.folder(start, sizePercent: size)
            return openHtmlOverlay(in: store, sessionID: id, page: .files(root: start.root), options: options).error
        }
    }

    private func folderStart(of pane: CommandContext.Pane, in session: Session) async -> Result<FileTreeReader.Start, FileTreeReader.Failure> {
        let surface = switch pane {
        case .scratch: session.scratchSurface
        case .right: session.splitSurface
        case .left: session.surface
        }
        let directory = session.cwd(for: pane)
        var programs: [String] = []
        if let view = surface as? GhosttySurfaceView, view.isRealized {
            if view.backedByZmx, let zmxClient { zmxForegroundResolver?.acceptLeaderSnapshot(zmxClient.sessionLeaderPIDs()) }
            programs = ForegroundProcess.directories(for: view, zmxResolver: zmxForegroundResolver)
        }
        return await Task.detached(priority: .userInitiated) { [programs] in FileTreeReader.start(from: directory, programs: programs) }.value
    }

    // the host opens the page here, as it does for a clicked path
    private func askForFolder(of pane: CommandContext.Pane, in session: Session, sizePercent: Int?, store: AppStore) {
        let client = remoteClients[session.id]
        let identity = pane == .scratch ? session.originScratch : pane == .right ? session.splitPaneIdentity : session.terminalIdentity
        switch store.folderOpenRequest(session.id, pane: identity, sizePercent: sizePercent,
                                       originOpensFolders: client?.originSupports(PresentationHub.pageFolderKind) == true,
                                       hidden: remoteLinkPageHidden(session.id), originTakesLeads: client?.claimsLead == true) {
        case .failure(let reason): refuseRemoteLinkClick(reason, session: session.id)
        case .success(let open): client?.answer(.folderOpen(open))
        }
    }

    /// receiveFolderOpen shows viewer `sender` the folder the pane it named works in, never on this Mac.
    func receiveFolderOpen(_ open: PresentationFolderOpen, forSession id: UUID, from sender: Int) {
        guard let store = library.store(forSession: id), let session = store.session(withID: id),
              let target = store.forwardedClickPane(id, pane: open.pane) else { return refuseForwardedClick(.paneNotAttached, to: sender, click: nil) }
        Task { @MainActor [weak self] in
            let start = await self?.folderStart(of: target.pane, in: session)
            guard let self, forwardIsCurrent(sender) else { return }
            if case .failure(let failure) = start { return refuseForwardedClick(.folder(failure.message), to: sender, click: nil) }
            guard case .success(let start) = start, store.session(withID: id)?.overlayHidden(nil) == false,
                  openHtmlOverlay(in: store, sessionID: id, page: .files(root: start.root),
                                  options: .folder(start, sizePercent: open.sizePercent, forwardedTo: sender)).ok
            else { return refuseForwardedClick(.folderNotOpened, to: sender, click: nil) }
        }
    }
}
