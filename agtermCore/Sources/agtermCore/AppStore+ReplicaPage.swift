import Foundation

// MARK: - Pages an origin handed to this Mac, on the viewer

extension AppStore {
    /// presentReplicaPage shows a page `id`'s origin handed over, in the mapped pane or the session-wide slot,
    /// under a page id of this Mac's own. Nil when shown, otherwise the reason it was not, which the caller
    /// reports to the origin as a refusal.
    public func presentReplicaPage(_ page: PresentationPage, forSession id: UUID) -> String? {
        guard let session = session(withID: id), session.remotePresentation != nil else { return "no such session" }
        guard let origin = UUID(uuidString: page.page) else { return "invalid page id" }
        guard let source = Self.replicaSource(page.source) else { return "invalid url" }
        var pane: OverlayPane?
        if page.pane != nil {
            guard let role = localPane(page.pane, in: session), session.rendersPane(role) else {
                session.refusedReview = session.refusedReview || source.reviewID != nil
                return PaneOverlayError.paneNotVisible
            }
            pane = role
        }
        let overlay = Self.seeded(HtmlOverlay(source: source, navigation: page.navigation, javascript: page.javascript,
                                              acceptFiles: page.acceptFiles == true, fileDrops: page.fileDrops == true, chromeless: page.chromeless,
                                              persistent: page.persistent, browse: page.browse,
                                              esc: page.esc.flatMap(PageEscape.init), ctrlTab: page.ctrlTab == true, replicaOf: origin, textLog: page.textLog, markdownLinks: page.markdownLinks),
                                  page.textSeed, markdown: Self.searchesMarkdown)
        if let failure = openHtmlOverlay(id, pane: pane, overlay: overlay, sizePercent: page.sizePercent, points: page.points,
                                         backgroundColor: page.backgroundColor) {
            session.refusedReview = session.refusedReview || source.reviewID != nil
            return failure.message(pane: pane)
        }
        if page.follow { followSession(id) }
        return nil
    }

    // a page offered again opens with the following, query, wrap and expand it had; a step is never replayed. A markdown
    // page or a review takes its query only where `markdown` says this viewer searches it.
    public static func seeded(_ overlay: HtmlOverlay, _ seed: PresentationTextState?, markdown: Bool = false) -> HtmlOverlay {
        guard let seed else { return overlay }
        let kind = markdown ? overlay.shown.viewer : overlay.shown.kind
        if markdown, kind == .markdown {
            var page = overlay
            page.searchRevision = seed.revision
            page.textSearch = seed.query.flatMap { $0.isEmpty ? nil : TextSearch(query: $0) }
            return page
        }
        guard kind == .text else { return overlay }
        var page = overlay
        if let following = seed.following, page.logState != nil { page.logState?.following = following }
        page.searchRevision = seed.revision
        page.textSearch = seed.query.flatMap { $0.isEmpty ? nil : TextSearch(query: $0) }
        page.textWrap = seed.wrap
        page.textExpand = seed.expand ?? false
        return page
    }

    public static func replicaSource(_ source: PresentationPageSource) -> HtmlSource? {
        switch source {
        case .file(let path, _): return .replica(path: path, content: .html)
        case .url(let text): return HtmlSource.webURL(text).map(HtmlSource.url)
        case .image(let path, let width, let height): return .replica(path: path, content: .image(width: width, height: height))
        case .markdown(let path): return .replica(path: path, content: .markdown)
        case .text(let path, let line): return .replica(path: path, content: .text(line: line))
        case .document(let path): return .replica(path: path, content: .document)
        case .pdf(let path): return .replica(path: path, content: .pdf)
        case .review(let id, let title, let format): return .review(id, title: title, format: format)
        case .folder(let root): return .files(root: root)
        // the presenter's own forward decides the URL, so a forwarded source is rewritten before it gets here
        case .forwarded: return nil
        }
    }

    #if !os(iOS)
    /// addReplicaPageCompanion shows another Mac's page companion as a companion of `parentID`, a row attached from
    /// that Mac; the page stays the other Mac's, so closing the row here ends nothing there.
    public func addReplicaPageCompanion(to parentID: UUID, page: PresentationPage, select: Bool,
                                        remoteSessionID: String? = nil,
                                        recordsHistory: Bool = false) -> Result<Session, ReplicaPageRefusal> {
        guard let parent = session(withID: parentID), parent.parentID == nil, let host = parent.remoteHost,
              let workspace = workspace(forSession: parentID)?.id else { return .failure(.init("the parent row here is gone")) }
        guard let overlay = Self.replicaOverlay(page) else { return .failure(.init("the page cannot be shown here")) }
        guard let row = addSession(toWorkspace: workspace, cwd: FileManager.default.homeDirectoryForCurrentUser.path,
                                   select: select, remoteHost: host, remoteSessionID: remoteSessionID,
                                   parentID: parentID, content: .page, recordsHistory: recordsHistory) else {
            return .failure(.init("the parent row here is gone"))
        }
        return showReplicaPage(overlay, backgroundColor: page.backgroundColor, in: row)
    }

    /// addReplicaPageRoot shows another Mac's top-level page session as a top-level row of `workspaceID`; like a
    /// replica page companion it stays the other Mac's page.
    public func addReplicaPageRoot(toWorkspace workspaceID: UUID, host: String, name: String?, page: PresentationPage,
                                   select: Bool, remoteSessionID: String? = nil,
                                   recordsHistory: Bool = false) -> Result<Session, ReplicaPageRefusal> {
        guard let overlay = Self.replicaOverlay(page) else { return .failure(.init("the page cannot be shown here")) }
        guard let row = addSession(toWorkspace: workspaceID, cwd: FileManager.default.homeDirectoryForCurrentUser.path,
                                   name: name, select: select, remoteHost: host, remoteSessionID: remoteSessionID,
                                   content: .page, recordsHistory: recordsHistory) else {
            return .failure(.init("the workspace here is gone"))
        }
        return showReplicaPage(overlay, backgroundColor: page.backgroundColor, in: row)
    }
    #endif

    /// fillReplicaPage shows another Mac's page in page row `rowID`, restored here and waiting for it, keeping the row's
    /// id and place.
    public func fillReplicaPage(_ rowID: UUID, page: PresentationPage) -> Result<Session, ReplicaPageRefusal> {
        guard let row = session(withID: rowID), row.content == .page, row.remoteHost != nil, !row.overlayActive else {
            return .failure(.init("the row here was closed"))
        }
        guard let overlay = Self.replicaOverlay(page) else { return .failure(.init("the page cannot be shown here")) }
        return showReplicaPage(overlay, backgroundColor: page.backgroundColor, in: row)
    }

    /// showCatalogPage shows server page row `rowID`'s page in that row, nil once it shows. The row stays whatever
    /// happens: the catalog owns it.
    public func showCatalogPage(_ page: PresentationPage, inRow rowID: UUID) -> String? {
        guard let overlay = Self.replicaOverlay(page) else { return "the page cannot be shown here" }
        if let failure = openCatalogPage(overlay, inRow: rowID, backgroundColor: page.backgroundColor) { return failure }
        HtmlPageOutcomes.shared.register(overlay.id)
        return nil
    }

    /// showCatalogPageRefusal shows why page row `rowID` shows no page from its server, as the row's failed page; a
    /// row already showing that reason is left as it is.
    public func showCatalogPageRefusal(_ reason: String, inRow rowID: UUID) {
        let failed = HtmlSource.unreadable(reason: reason)
        guard let row = catalogPageRow(rowID), !(row.overlayActive && row.htmlOverlay?.source == failed) else { return }
        var page = HtmlOverlay(source: failed)
        page.loadState = .failed
        page.loadError = reason
        _ = openCatalogPage(page, inRow: rowID, backgroundColor: nil)
    }

    private func clearCatalogPage(_ rowID: UUID) {
        guard let row = catalogPageRow(rowID), row.overlayActive else { return }
        row.overlayActive = false
        row.overlayHidden = false
        clearProgress(of: row.overlaySurface, reason: .replaced)
        row.teardownOverlaySlot()
        row.overlaySurface = nil
        row.overlayBackgroundColor = nil
        scheduleTreeChanged()
    }

    private func openCatalogPage(_ overlay: HtmlOverlay, inRow rowID: UUID, backgroundColor: String?) -> String? {
        guard catalogPageRow(rowID) != nil else { return "the row here is gone" }
        clearCatalogPage(rowID)
        return openHtmlOverlay(rowID, pane: nil, overlay: overlay, sizePercent: nil, backgroundColor: backgroundColor)?
            .message(pane: nil)
    }

    private func catalogPageRow(_ rowID: UUID) -> Session? {
        guard let row = session(withID: rowID), row.content == .page,
              row.remotePresentation?.binding.catalogOwned == true else { return nil }
        return row
    }

    private static func replicaOverlay(_ page: PresentationPage) -> HtmlOverlay? {
        guard let origin = UUID(uuidString: page.page), let source = replicaSource(page.source) else { return nil }
        return HtmlOverlay(source: source, navigation: page.navigation, javascript: page.javascript,
                           acceptFiles: page.acceptFiles == true, chromeless: page.chromeless, persistent: page.persistent,
                           browse: page.browse, ctrlTab: page.ctrlTab == true, replicaOf: origin, markdownLinks: page.markdownLinks)
    }

    private func showReplicaPage(_ overlay: HtmlOverlay, backgroundColor: String?,
                                 in row: Session) -> Result<Session, ReplicaPageRefusal> {
        if let failure = openHtmlOverlay(row.id, pane: nil, overlay: overlay, sizePercent: nil, backgroundColor: backgroundColor) {
            closeSession(row.id)
            return .failure(.init(failure.message(pane: nil)))
        }
        // its outcome is the other Mac's, copied in when that Mac ends the page; a close here dismisses it
        HtmlPageOutcomes.shared.register(overlay.id)
        return .success(row)
    }

    /// replicaPage finds the page shown here for origin page `origin`, with the slot it sits in.
    public func replicaPage(_ origin: String, forSession id: UUID) -> (pane: OverlayPane?, page: HtmlOverlay)? {
        guard let session = session(withID: id), let origin = UUID(uuidString: origin) else { return nil }
        return session.replicaPages.first { $0.page.replicaOf == origin }
    }

    /// closeReplicaPage takes down the page shown for `origin`, once its origin closed it.
    public func closeReplicaPage(_ origin: String, forSession id: UUID) {
        guard let slot = replicaPage(origin, forSession: id) else { return }
        if let pane = slot.pane {
            closePaneOverlay(id, pane: pane)
        } else {
            closeOverlay(id)
        }
    }

    /// setReplicaPageHidden hides or shows only the slot holding the page for `origin`, never its neighbours.
    public func setReplicaPageHidden(_ origin: String, forSession id: UUID, hidden: Bool) {
        guard let session = session(withID: id), let slot = replicaPage(origin, forSession: id),
              session.overlayHidden(slot.pane) != hidden else { return }
        session.setOverlayHidden(hidden, slot: slot.pane)
        scheduleTreeChanged()
        onReplicaPageChanged?(slot.page.id)
    }

    /// resizeReplicaPage applies the origin's size to a session-wide page; a pane page is always full-pane.
    public func resizeReplicaPage(_ origin: String, forSession id: UUID, sizePercent: Int?,
                                  points: OverlayPointSize = OverlayPointSize(), merge: Bool = false) {
        guard let slot = replicaPage(origin, forSession: id), slot.pane == nil, let session = session(withID: id) else { return }
        resizeOverlay(id, sizePercent: sizePercent, points: merge ? session.overlayPoints.merging(points) : points)
    }

    /// replicaPageState is what the page `localID` shows now, as the origin reads it back, nil once it is gone.
    public func replicaPageState(_ localID: UUID, appliedSeq: Int) -> PresentationPageState? {
        guard let slot = htmlOverlaySlot(localID), let page = htmlOverlay(withID: localID), let origin = page.replicaOf else { return nil }
        return PresentationPageState(page: origin.uuidString, title: page.current?.title, address: page.current?.page,
                                     load: page.loadState, error: page.loadError,
                                     canGoBack: page.current?.canGoBack ?? false,
                                     canGoForward: page.current?.canGoForward ?? false,
                                     hidden: slot.session.overlayHidden(slot.pane),
                                     appliedSeq: appliedSeq, text: Self.textState(page, markdown: Self.searchesMarkdown),
                                     folder: page.folderState?.bounded)
    }

    /// takeFolderChange returns what the user changed on Files page `id` since the last call, for the report that tells it.
    public func takeFolderChange(_ id: UUID) -> FilePlaces.Change? {
        guard let session = htmlOverlaySlot(id)?.session else { return nil }
        var change: FilePlaces.Change?
        _ = session.updateHtmlOverlay(id) { (change, $0.folderChange) = ($0.folderChange, nil) }
        return change
    }

    /// textState is what a page's viewer reports of its text state; a markdown page or a review has one only where
    /// `markdown` says this viewer searches it and lists its places.
    public static func textState(_ page: HtmlOverlay, markdown: Bool = false) -> PresentationTextState? {
        let kind = markdown ? page.shown.viewer : page.shown.kind
        if markdown, kind == .markdown {
            return PresentationTextState(following: nil, log: nil, query: page.textSearch?.query, revision: page.searchRevision,
                                         matches: page.textSearch?.matches, current: page.textSearch?.current, wrap: false,
                                         changes: nil, files: page.textFiles, expand: nil)
        }
        guard kind == .text else { return nil }
        return PresentationTextState(following: page.logState?.following, log: page.logState?.report,
                                     query: page.textSearch?.query, revision: page.searchRevision,
                                     matches: page.textSearch?.matches, current: page.textSearch?.current,
                                     wrap: page.textWrap, changes: page.textChanges, files: page.textFiles,
                                     expand: page.textExpand ? true : nil)
    }

    /// closeReplicaPages takes down every page `session` shows for its origin: with the stream gone nothing
    /// could reach the origin from them.
    func closeReplicaPages(of session: Session) {
        for slot in session.replicaPages {
            // a page companion's own page is the row: its close released it, and closing it again closes the row again
            if slot.pane == nil, session.content == .page { continue }
            if let pane = slot.pane {
                closePaneOverlay(session.id, pane: pane)
            } else {
                closeOverlay(session.id)
            }
        }
    }
}

extension Session {
    /// shownReplicas are the reviews in this session's slots that another machine keeps.
    public var shownReplicas: [HtmlOverlay] { replicaPages.map(\.page).filter { $0.source.reviewID != nil } }

    /// replicaPages are the pages in this session's slots shown for its origin, session-wide first.
    var replicaPages: [(pane: OverlayPane?, page: HtmlOverlay)] {
        let local: OverlayPane? = nil
        let slots = [(local, htmlOverlayActive ? htmlOverlay : nil)] + OverlayPane.allCases.map { ($0, paneOverlay($0)?.html) }
        return slots.compactMap { pane, page in page.flatMap { $0.replicaOf == nil ? nil : (pane, $0) } }
    }
}

/// ReplicaPageRefusal is why another Mac's page could not be shown here.
public struct ReplicaPageRefusal: Error, Equatable, Sendable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}
