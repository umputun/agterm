import Foundation
import agtermCore

extension ControlServer {
    /// textFileRefusal reads and validates the file on the calling thread, nil when the page can open; a log page reads
    /// only the file's end, so its size is never refused.
    func textFileRefusal(_ path: String, log: TextLog?) -> ControlResponse? {
        let checked = log.map { TextProbe.checkLog(path: path, tail: $0.tail) } ?? TextProbe.check(path: path)
        guard case .failure(let failure) = checked else { return nil }
        return ControlResponse(ok: false, error: "session.overlay.open: \(failure)")
    }

    /// textLogRefusal refuses a log page the placement rule hands to an attached Mac without live text pages, nil
    /// otherwise: that Mac would show it as a static page, so it is refused rather than changed.
    func textLogRefusal(in store: AppStore, sessionID id: UUID, options: ControlSessionOverlayOpenOptions) -> ControlResponse? {
        guard options.textLog != nil, let session = store.session(withID: id),
              let recipient = options.forwardedTo ?? store.pageRecipient(session, pane: options.pane),
              store.presentationHub?.supports(PresentationHub.pageTextKind, owner: recipient) != true else { return nil }
        return ControlResponse(ok: false, error: OverlayHtmlError.logRemote)
    }

    /// acceptFilesRefusal refuses an accepting page the placement rule hands to an attached Mac without `page.accept`, nil
    /// otherwise: that Mac would hand an image pasted or dropped on the page to WebKit, its contents included.
    func acceptFilesRefusal(in store: AppStore, sessionID id: UUID, options: ControlSessionOverlayOpenOptions) -> ControlResponse? {
        guard options.acceptFiles, let session = store.session(withID: id),
              let recipient = options.forwardedTo ?? store.pageRecipient(session, pane: options.pane),
              store.presentationHub?.supports(PresentationHub.pageAcceptKind, owner: recipient) != true else { return nil }
        return ControlResponse(ok: false, error: OverlayHtmlError.acceptRemote)
    }

    /// openTextLink reads and validates the file off the main actor, then rechecks eligibility, since the session
    /// may have changed meanwhile.
    func openTextLink(_ link: LinkPolicy.TextLink, forward: Int? = nil, completion: @escaping @MainActor (Bool) -> Void) {
        let id = link.session
        guard canShowLinkOverlay(session: id, forwarded: forward != nil) else { return completion(false) }
        let path = link.url.path(percentEncoded: false)
        // an attached Mac without live text pages is handed the plain page it can show
        let log = link.opensAsLog && library.store(forSession: id).map { store in
            guard let recipient = forward ?? store.session(withID: id).flatMap({ store.pageRecipient($0, pane: nil) }) else { return true }
            return store.presentationHub?.supports(PresentationHub.pageTextKind, owner: recipient) == true
        } == true
        Task { @MainActor [weak self] in
            let checked = log ? await TextProbe.checkLogDetached(path: path) : await TextProbe.checkDetached(path: path)
            guard let self, case .success = checked, canShowLinkOverlay(session: id, forwarded: forward != nil),
                  forwardIsCurrent(forward), let store = library.store(forSession: id) else { return completion(false) }
            if forward == nil { releaseHiddenClickedPage(session: id, persistent: false) }
            guard store.session(withID: id)?.overlayHidden(nil) != true else { return completion(false) }
            let page = HtmlSource.text(path: path, line: link.line)
            let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: link.sizePercent,
                                                           backgroundColor: nil, page: page, clicked: true,
                                                           textLog: log ? TextLog(tail: TextPage.defaultTail, follow: true) : nil,
                                                           forwardedTo: forward)
            completion(openHtmlOverlay(in: store, sessionID: id, page: page, options: options).ok)
        }
    }

    /// setSessionOverlayFollow applies `mode` to the log page in the addressed slot; `result.text` is `following` or
    /// `paused`.
    func setSessionOverlayFollow(_ target: String?, window: String?, pane: OverlayPane?,
                                 mode: ControlToggleMode) async -> ControlResponse {
        await textPageAction(target, window: window, pane: pane, .follow(mode))
    }

    /// setSessionOverlayWrap applies `mode` to the text page in the addressed slot; `result.text` is `wrapped` or
    /// `unwrapped`.
    func setSessionOverlayWrap(_ target: String?, window: String?, pane: OverlayPane?,
                               mode: ControlToggleMode) async -> ControlResponse {
        await textPageAction(target, window: window, pane: pane, .wrap(mode))
    }

    /// setSessionOverlayExpand returns expanded or collapsed for the addressed JSON Lines, CSV or TSV page.
    func setSessionOverlayExpand(_ target: String?, window: String?, pane: OverlayPane?,
                                 mode: ControlToggleMode) async -> ControlResponse {
        await textPageAction(target, window: window, pane: pane, .expand(mode))
    }

    /// searchSessionOverlay sets or closes the query in the model, which reaches the page whenever it exists; a step
    /// goes to the loaded page once and answers `N of M`.
    func searchSessionOverlay(_ target: String?, window: String?, pane: OverlayPane?,
                              request: TextSearchRequest) async -> ControlResponse {
        await textPageAction(target, window: window, pane: pane, .search(request))
    }

    /// stepSessionOverlayChanges moves the loaded diff page once and answers `N of M`.
    func stepSessionOverlayChanges(_ target: String?, window: String?, pane: OverlayPane?,
                                   forward: Bool) async -> ControlResponse {
        await textPageAction(target, window: window, pane: pane, .changes(forward: forward))
    }

    /// goSessionOverlayFiles moves the loaded diff page to one of its files and answers `N of M: path`.
    func goSessionOverlayFiles(_ target: String?, window: String?, pane: OverlayPane?, to: String) async -> ControlResponse {
        await textPageAction(target, window: window, pane: pane, .files(to))
    }

    /// openSessionOverlayFile moves the folder page in the addressed slot; the page answers once its tree has the path.
    func openSessionOverlayFile(_ target: String?, window: String?, pane: OverlayPane?, path: String) async -> ControlResponse {
        await folderPageAction(target, window: window, pane: pane) { page in
            if let refusal = await page.go(to: path) { return .refused(refusal) }
            return .done(path)
        }
    }

    func setSessionOverlayDiff(_ target: String?, window: String?, pane: OverlayPane?, mode: ControlToggleMode) async -> ControlResponse {
        await folderPageAction(target, window: window, pane: pane) { page in
            switch await page.diff(mode) {
            case .success(let on): .done(on ? "on" : "off")
            case .failure(let failure): .refused(failure.message)
            }
        }
    }

    private enum FolderPageReply { case done(String), refused(String) }

    private func folderPageAction(_ target: String?, window: String?, pane: OverlayPane?,
                                  _ action: (FilesPage) async -> FolderPageReply) async -> ControlResponse {
        let store: AppStore, id: UUID
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let response): return response
        case .success(let resolved): (store, id) = resolved
        }
        switch store.htmlOverlay(id, pane: pane) {
        case .failure(let failure): return ControlResponse(ok: false, error: failure.message)
        case .success(let overlay):
            guard overlay.source.kind == .files else { return ControlResponse(ok: false, error: OverlayHtmlError.notFolder) }
            guard let page = HtmlOverlayRegistry.shared.existing(overlay.id) as? FilesPage else {
                return ControlResponse(ok: false, error: OverlayHtmlError.notRealized)
            }
            switch await action(page) {
            case .refused(let refusal): return ControlResponse(ok: false, error: refusal)
            case .done(let text): return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, text: text))
            }
        }
    }

    /// textPageAction runs `action` on the text page in the addressed slot: on the presenting Mac when it shows the
    /// page there, here otherwise. Both answer with the same local command, so replies and refusals match.
    private func textPageAction(_ target: String?, window: String?, pane: OverlayPane?,
                                _ action: TextPageAction) async -> ControlResponse {
        let store: AppStore, id: UUID
        switch resolver.resolveSessionTarget(target, window: window) {
        case .failure(let response): return response
        case .success(let resolved): (store, id) = resolved
        }
        if let reply = await store.remoteTextAction(id, pane: pane, action).response(session: id) { return reply }
        return await runTextPageAction(action, in: store, sessionID: id, pane: pane)
    }

    /// runTextPageAction runs `action` on the text page this Mac shows in `pane`'s slot of session `id`.
    func runTextPageAction(_ action: TextPageAction, in store: AppStore, sessionID id: UUID,
                           pane: OverlayPane?) async -> ControlResponse {
        let actions = TextPageActions(slot: store.htmlOverlay(id, pane: pane), remote: store.pageBelongsRemote(id, pane: pane),
                                      markdown: true, sessionID: id, sink: store) { HtmlOverlayRegistry.shared.existing($0)?.textSteps }
        return await actions.run(action)
    }
}
