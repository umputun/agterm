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
        guard session.remoteHost == nil else { return OverlayHtmlError.folderRemote }
        let pane: CommandContext.Pane = session.scratchActive ? .scratch : session.focusedPane == .right ? .right : .left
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
        let found = await Task.detached(priority: .userInitiated) { [programs] in
            FileTreeReader.start(from: directory, programs: programs).flatMap { start in
                FileTreeReader.refusal(for: start.root).map { .failure(.init(message: $0)) } ?? .success(start)
            }
        }.value
        switch found {
        case .failure(let failure): return failure.message
        case .success(let start):
            // the session may have changed meanwhile
            guard let session = store.session(withID: id), !session.coverOverlayActive else { return nil }
            let page = HtmlSource.files(root: start.root)
            var options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: LinkOpener.shared.mode().pageSizePercent,
                                                           backgroundColor: nil, page: page)
            options.openedFolder = start.folder
            return openHtmlOverlay(in: store, sessionID: id, page: page, options: options).error
        }
    }
}
