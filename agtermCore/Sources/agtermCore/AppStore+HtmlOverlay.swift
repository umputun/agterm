import Foundation

/// HtmlOverlayOpenFailure is why `AppStore.openHtmlOverlay` refused.
public enum HtmlOverlayOpenFailure: Equatable, Sendable {
    case unknownSession, alreadyOpen, paneNotVisible, presenter
}

/// HtmlOverlayCommandFailure is why a command addressing a page (`reload`, `navigate`) refused.
public enum HtmlOverlayCommandFailure: Error, Equatable, Sendable {
    case unknownSession, noOverlay, notHtml
    /// replica: the page is shown here for another Mac, whose ledger alone takes its answer.
    case replica
    /// review: the page is a review, which only `review submit` answers.
    case review
    /// pinned: the page failed in a way a reload cannot fix; carries that failure.
    case pinned(String)
}

extension HtmlOverlayOpenFailure {
    /// message is the control error for this refusal; `pane` picks the pane-overlay wording.
    public func message(pane: OverlayPane?) -> String {
        switch self {
        case .unknownSession: return "no such session"
        case .alreadyOpen: return pane == nil ? "overlay already open" : PaneOverlayError.alreadyOpen
        case .paneNotVisible: return PaneOverlayError.paneNotVisible
        case .presenter: return OverlayHtmlError.presenter
        }
    }
}

extension HtmlOverlayCommandFailure {
    /// message is the control error for this refusal.
    public var message: String {
        switch self {
        case .unknownSession: return "no such session"
        case .noOverlay: return OverlayHtmlError.noOverlay
        case .notHtml: return OverlayHtmlError.notHtml
        case .replica: return OverlayHtmlError.replicaSubmit
        case .review: return "the overlay is a review: use review submit"
        case .pinned(let failure): return failure
        }
    }
}

/// TextLogFollowFailure is why `AppStore.setTextLogFollowing` refused.
public enum TextLogFollowFailure: Error, Equatable, Sendable {
    case page(HtmlOverlayCommandFailure)
    case notLog

    /// message is the control error for this refusal.
    public var message: String {
        switch self {
        case .page(let failure): return failure.message
        case .notLog: return "no log page"
        }
    }
}

/// TextSearchRequest is one `session.overlay.search` request: set a query, step to the next or previous match, or
/// close the search.
public enum TextSearchRequest: Equatable, Sendable {
    case query(String)
    case next
    case previous
    case close
}

/// TextSearchFailure is why a page search request was refused.
public enum TextSearchFailure: Error, Equatable, Sendable {
    case page(HtmlOverlayCommandFailure)
    case notText
    /// unsupported refuses a markdown page on a viewer whose markdown renderer has no search.
    case unsupported
    case remote
    case notLoaded
    case noQuery

    /// message is the control error for this refusal.
    public var message: String {
        switch self {
        case .page(let failure): return failure.message
        case .notText: return "no text page"
        case .unsupported: return "this viewer does not search markdown pages"
        case .remote: return "remote page: search it on the Mac that shows it"
        case .notLoaded: return "page not loaded"
        case .noQuery: return "no search query: set one first"
        }
    }
}

/// TextChangesFailure is why a `session.overlay.changes` step or a `session.overlay.files` jump was refused.
public enum TextChangesFailure: Error, Equatable, Sendable {
    case page(HtmlOverlayCommandFailure)
    case notDiff
    case remote
    case notLoaded
    case noChanges
    case noFile(String)
    /// notFiles refuses a file jump on a page with no list of parts: neither a diff nor a markdown page.
    case notFiles
    /// unsupported refuses a markdown page on a viewer whose markdown renderer lists no headings.
    case unsupported
    case noHeading(String)
    /// unsaved refuses a move that would close a note whose text could not be saved.
    case unsaved

    /// message is the control error for this refusal.
    public var message: String {
        switch self {
        case .page(let failure): return failure.message
        case .unsaved: return "the open note could not be saved"
        case .notDiff: return "no diff page"
        case .remote: return "remote page: step it on the Mac that shows it"
        case .notLoaded: return "page not loaded"
        case .noChanges: return "no changes"
        case .noFile(let target): return "no file \(target)"
        case .notFiles: return "no diff or markdown page"
        case .unsupported: return "this viewer lists no markdown headings"
        case .noHeading(let target): return "no heading \(target)"
        }
    }
}

/// TextWrapFailure is why a `session.overlay.wrap` request was refused.
public enum TextWrapFailure: Error, Equatable, Sendable {
    case page(HtmlOverlayCommandFailure)
    case notText
    case remote

    /// message is the control error for this refusal.
    public var message: String {
        switch self {
        case .page(let failure): return failure.message
        case .notText: return "no text page"
        case .remote: return "remote page: wrap it on the Mac that shows it"
        }
    }
}

/// TextExpandFailure is why a `session.overlay.expand` request was refused.
public enum TextExpandFailure: Error, Equatable, Sendable {
    case page(HtmlOverlayCommandFailure)
    case notJSONLines
    case log
    case remote

    /// message is the control error for this refusal.
    public var message: String {
        switch self {
        case .page(let failure): return failure.message
        case .notJSONLines: return "no JSON Lines, CSV or TSV page"
        case .log: return "log page: expand works on a static page"
        case .remote: return "remote page: expand it on the Mac that shows it"
        }
    }
}

/// HtmlPagePlacement is where a page sits: as a page row's own content, over a session, or over one pane.
enum HtmlPagePlacement: Equatable, Sendable {
    case base, sessionCover, pane(OverlayPane)

    /// pane is the slot a `--pane` command addresses, nil for a page over the whole session or row.
    var pane: OverlayPane? {
        guard case .pane(let pane) = self else { return nil }
        return pane
    }
}

/// HtmlPagePlace is a page's placement in the tree, as it was when looked up.
@MainActor
public struct HtmlPagePlace {
    public let session: Session
    let placement: HtmlPagePlacement
    let workspaceID: UUID

    /// pane is the terminal the page covers alone, nil for a session-wide page and a page row's own.
    public var pane: OverlayPane? { placement.pane }

    /// page is the page the place holds now.
    public var page: HtmlOverlay? { placement.pane.map { session.paneOverlay($0)?.html } ?? session.htmlOverlay }
}

extension AppStore {
    /// openHtmlOverlay opens a page in the session-wide slot (`pane` nil) or one pane's slot, with the slot
    /// rules of `openOverlay`/`openPaneOverlay`; a page row still without one takes it as its own.
    /// Refused when the placement rule hands the slot to the presenting Mac, which `openRemotePage` serves. Persisted
    /// only as a page row's own page (`PageSnapshot`).
    public func openHtmlOverlay(_ sessionID: UUID, pane: OverlayPane?, overlay: HtmlOverlay, sizePercent: Int?,
                                points: OverlayPointSize = OverlayPointSize(),
                                backgroundColor: String? = nil) -> HtmlOverlayOpenFailure? {
        guard let session = session(withID: sessionID) else { return .unknownSession }
        if pageBelongsRemote(session, pane: pane) { return .presenter }
        if let failure = placeHtmlOverlay(overlay, in: session, pane: pane, sizePercent: sizePercent, points: points,
                                          backgroundColor: backgroundColor) { return failure }
        if overlay.replicaOf == nil { HtmlPageOutcomes.shared.register(overlay.id) }
        return nil
    }

    /// placeHtmlOverlay mounts `overlay` in `session`'s slot `pane` addresses under the slot rules of `openHtmlOverlay`,
    /// leaving its outcome as it is. `hiddenScratch` also takes a hidden scratch's slot, for a page that was there already.
    func placeHtmlOverlay(_ overlay: HtmlOverlay, in session: Session, pane: OverlayPane?, sizePercent: Int?,
                          points: OverlayPointSize = OverlayPointSize(), backgroundColor: String? = nil,
                          hiddenScratch: Bool = false) -> HtmlOverlayOpenFailure? {
        if let pane {
            guard session.paneOverlay(pane) == nil else { return .alreadyOpen }
            guard session.rendersPane(pane) || (hiddenScratch && pane == .scratch) else { return .paneNotVisible }
            session.setPaneOverlayExitCode(nil, pane: pane)
            session.remoteOverlays.clearFailure(pane)
            var slot = PaneOverlay(html: overlay, backgroundColor: backgroundColor)
            slot.holdsSessionCover = session.coverOverlayActive
            session.setPaneOverlay(slot, pane: pane)
            scheduleTreeChanged()
            return nil
        }
        if session.content == .page { return placeBasePage(overlay, in: session, backgroundColor: backgroundColor) }
        if session.hudActive { closeOverlay(session.id) }
        guard !session.overlayActive else { return .alreadyOpen }
        session.overlaySlotGeneration += 1
        session.overlayExitCode = nil
        session.remoteOverlays.clearFailure(nil)
        session.overlaySizePercent = sizePercent.map { min(100, max(1, $0)) }
        session.overlayPoints = sizePercent == nil ? OverlayPointSize() : points
        session.overlayBackgroundColor = backgroundColor
        session.htmlOverlay = overlay
        session.overlayActive = true
        scheduleTreeChanged()
        return nil
    }

    // the row's page fills it, so it takes no size
    private func placeBasePage(_ overlay: HtmlOverlay, in row: Session, backgroundColor: String?) -> HtmlOverlayOpenFailure? {
        guard row.htmlOverlay == nil else { return .alreadyOpen }
        row.overlaySlotGeneration += 1
        row.overlayBackgroundColor = backgroundColor
        row.htmlOverlay = overlay
        scheduleTreeChanged()
        return nil
    }

    /// submitHtmlOverlay answers the page in the slot `pane` addresses with `value`, then closes it. The answer is
    /// recorded before the close, whose release would otherwise record the page dismissed.
    public func submitHtmlOverlay(_ sessionID: UUID, pane: OverlayPane?, value: String) -> HtmlOverlayCommandFailure? {
        if let page = session(withID: sessionID)?.remoteOverlays.slot(pane)?.page {
            if page.overlay.source.reviewID != nil { return .review }
            HtmlPageOutcomes.shared.submit(page.overlay.id, value: value)
            closeRemoteOverlay(sessionID, pane: pane)
            return nil
        }
        let page: HtmlOverlay
        switch htmlOverlay(sessionID, pane: pane) {
        case .success(let found): page = found
        case .failure(let failure): return failure
        }
        if page.source.reviewID != nil { return .review }
        if page.replicaOf != nil { return .replica }
        HtmlPageOutcomes.shared.submit(page.id, value: value)
        if let pane { closePaneOverlay(sessionID, pane: pane) } else { closeOverlay(sessionID) }
        return nil
    }

    /// htmlOverlayCommandFailure is why the slot `pane` addresses cannot take a page command, nil when it
    /// holds a page.
    public func htmlOverlayCommandFailure(_ sessionID: UUID, pane: OverlayPane?) -> HtmlOverlayCommandFailure? {
        switch htmlOverlay(sessionID, pane: pane) {
        case .success: return nil
        case .failure(let failure): return failure
        }
    }

    /// reloadHtmlOverlay asks the app to reload the page, keeping the slot, its identity and the web view.
    public func reloadHtmlOverlay(_ sessionID: UUID, pane: OverlayPane?,
                                  target: HtmlReloadTarget = .original) -> HtmlOverlayCommandFailure? {
        let page: HtmlOverlay
        switch htmlOverlay(sessionID, pane: pane) {
        case .success(let found): page = found
        case .failure(let failure): return failure
        }
        if page.loadFailurePinned { return .pinned(page.loadError ?? "") }
        updateHtmlOverlay(page.id) { $0.requestReload(target) }
        return nil
    }

    /// setHtmlLoadState records what the web view reported for page `id` wherever its slot now is, including
    /// a session hidden by an undoable close. No-op once the page has left its slot.
    public func setHtmlLoadState(_ id: UUID, state: HtmlLoadState, error: String?) {
        updateHtmlOverlay(id) { $0.recordLoad(state: state, error: error) }
    }

    /// failHtmlOverlay fails page `id` for good: later load reports and reloads leave `error` in place.
    public func failHtmlOverlay(_ id: UUID, error: String) {
        updateHtmlOverlay(id) { $0.pinFailure(error) }
    }

    /// setHtmlPage records what the web view now shows, as `setHtmlLoadState` does.
    public func setHtmlPage(_ id: UUID, _ info: HtmlPageInfo?) {
        updateHtmlOverlay(id) { $0.current = info }
    }

    /// setTextLogFollowing applies `mode` to the log page in the slot `pane` addresses and returns whether it now
    /// follows. A change emits `tree.changed`.
    public func setTextLogFollowing(_ sessionID: UUID, pane: OverlayPane?,
                                    mode: ControlToggleMode) -> Result<Bool, TextLogFollowFailure> {
        let page: HtmlOverlay
        switch HtmlOverlay.textLogPage(htmlOverlay(sessionID, pane: pane)) {
        case .success(let found): page = found
        case .failure(let failure): return .failure(failure)
        }
        let following = mode.desiredValue(current: page.logState?.following ?? false)
        setTextLogFollowing(page.id, following: following)
        return .success(following)
    }

    /// setTextLogFollowing records whether log page `id` follows its file, as the page reported it after a scroll,
    /// wherever its slot now is. A change emits `tree.changed`; a page that is not a log page is left alone.
    public func setTextLogFollowing(_ id: UUID, following: Bool) {
        var changed = false
        updateHtmlOverlay(id) { changed = $0.setTextLogFollowing(following) }
        if changed { scheduleTreeChanged() }
    }

    /// setTextLogReport records what the app last read for log page `id`. Written only on a change and never
    /// emitted, so a follower's ticks wake no hook.
    public func setTextLogReport(_ id: UUID, _ report: TextLogReport) {
        updateHtmlOverlay(id) { $0.recordTextLog(report) }
    }

    /// textSearchPage finds the text or markdown page in the slot `pane` addresses, for a search request: a local one, or one this Mac
    /// shows for another Mac. A slot the placement rule hands to the presenting Mac is refused.
    public func textSearchPage(_ sessionID: UUID, pane: OverlayPane?) -> Result<HtmlOverlay, TextSearchFailure> {
        HtmlOverlay.textSearchPage(htmlOverlay(sessionID, pane: pane), remote: pageBelongsRemote(sessionID, pane: pane), markdown: Self.searchesMarkdown)
    }

    /// setTextSearch sets text or markdown page `id`'s query, cut to `TextSearch.maxQuery`, an empty one closing the search, from
    /// control or the page's own field. A change bumps `searchRevision`, clears the report, emits `tree.changed` and
    /// returns the new revision; nil for no change or any other page.
    @discardableResult public func setTextSearch(_ id: UUID, query: String) -> Int? {
        var revision: Int?
        updateHtmlOverlay(id) { revision = $0.setTextSearch(query) }
        if revision != nil { scheduleTreeChanged() }
        return revision
    }

    /// setTextSearchReport records the page's matches and current match for `query` at `revision`, dropped when either
    /// is not the model's, so counts never land under another query. Never emitted, like `setTextLogReport`.
    public func setTextSearchReport(_ id: UUID, revision: Int, query: String, matches: Int, current: Int) {
        updateHtmlOverlay(id) { $0.recordTextSearch(revision: revision, query: query, matches: matches, current: current) }
    }

    /// textChangesPage finds the local diff page in the slot `pane` addresses, for a change step, with the slot
    /// refusals of `textSearchPage`.
    public func textChangesPage(_ sessionID: UUID, pane: OverlayPane?) -> Result<HtmlOverlay, TextChangesFailure> {
        HtmlOverlay.textChangesPage(htmlOverlay(sessionID, pane: pane), remote: pageBelongsRemote(sessionID, pane: pane))
    }

    /// textFilesPage finds the local diff or markdown page in the slot `pane` addresses, for a file jump, with the slot
    /// refusals of `textSearchPage`.
    public func textFilesPage(_ sessionID: UUID, pane: OverlayPane?) -> Result<HtmlOverlay, TextChangesFailure> {
        HtmlOverlay.textFilesPage(htmlOverlay(sessionID, pane: pane), remote: pageBelongsRemote(sessionID, pane: pane),
                                  markdown: Self.searchesMarkdown)
    }

    /// setTextChangesReport records a diff page's count and current change, nil clearing it while a fresh read is
    /// under way. Never emitted, like `setTextSearchReport`.
    public func setTextChangesReport(_ id: UUID, changes: TextChanges?) {
        updateHtmlOverlay(id) { $0.recordTextChanges(changes) }
    }

    /// setTextFilesReport records a diff page's file count and the file in view, or a markdown page's headings, nil
    /// clearing it while a fresh read is under way. Never emitted, since scrolling moves it.
    public func setTextFilesReport(_ id: UUID, files: TextFiles?) {
        updateHtmlOverlay(id) { $0.recordTextFiles(files) }
    }

    /// pickFile shows `file`, or its `changes`, on Files page `id` and returns the page as it stands then, nil when it is gone.
    public func pickFile(_ id: UUID, _ file: HtmlSource?, changes: Bool = false) -> HtmlOverlay? {
        updateHtmlOverlay(id) { $0.pick(file, changes: changes) }
        scheduleTreeChanged()
        return htmlOverlay(withID: id)
    }

    /// setFolderState records what Files page `id` shows.
    public func setFolderState(_ id: UUID, _ state: FolderState) {
        guard let page = htmlOverlay(withID: id), page.folderState != state else { return }
        updateHtmlOverlay(id) { $0.folderState = state }
        scheduleTreeChanged()
    }

    /// folderChanged keeps what the user changed on Files page `id`, shown for another machine, for that one to remember.
    public func folderChanged(_ id: UUID, _ change: FilePlaces.Change) {
        updateHtmlOverlay(id) { $0.folderChange = $0.folderChange?.then(change) ?? change }
    }

    /// seedText gives the file just picked on Files page `id` the text state it had on the screen the page came from.
    public func seedText(_ id: UUID, _ text: PresentationTextState) -> HtmlOverlay? {
        updateHtmlOverlay(id) { $0 = Self.seeded($0, text, markdown: true) }
        return htmlOverlay(withID: id)
    }

    /// setTextWrap applies `mode` to the text page in the slot `pane` addresses, with the slot refusals of
    /// `textSearchPage`, and returns whether it now wraps.
    public func setTextWrap(_ sessionID: UUID, pane: OverlayPane?, mode: ControlToggleMode) -> Result<Bool, TextWrapFailure> {
        let page: HtmlOverlay
        switch HtmlOverlay.textWrapPage(htmlOverlay(sessionID, pane: pane), remote: pageBelongsRemote(sessionID, pane: pane)) {
        case .success(let found): page = found
        case .failure(let failure): return .failure(failure)
        }
        let wrapped = mode.desiredValue(current: page.textWrap)
        setTextWrap(page.id, wrapped: wrapped)
        return .success(wrapped)
    }

    /// setTextWrap records whether text page `id` wraps long lines, from control or the page's own toggle. A change
    /// emits `tree.changed`; any other page is left alone.
    public func setTextWrap(_ id: UUID, wrapped: Bool) {
        var changed = false
        updateHtmlOverlay(id) { changed = $0.setTextWrap(wrapped) }
        if changed { scheduleTreeChanged() }
    }

    /// setTextExpand applies `mode` to the JSON Lines, CSV or TSV page in the slot `pane` addresses, with the slot refusals of
    /// `textSearchPage`, and returns whether it now lays its records out.
    public func setTextExpand(_ sessionID: UUID, pane: OverlayPane?, mode: ControlToggleMode) -> Result<Bool, TextExpandFailure> {
        let page: HtmlOverlay
        switch HtmlOverlay.textExpandPage(htmlOverlay(sessionID, pane: pane), remote: pageBelongsRemote(sessionID, pane: pane)) {
        case .success(let found): page = found
        case .failure(let failure): return .failure(failure)
        }
        let expanded = mode.desiredValue(current: page.textExpand)
        setTextExpand(page.id, expanded: expanded)
        return .success(expanded)
    }

    /// setTextExpand records whether text page `id` lays its records out, from control or the page's own toggle. A
    /// change emits `tree.changed`; any other page is left alone.
    public func setTextExpand(_ id: UUID, expanded: Bool) {
        var changed = false
        updateHtmlOverlay(id) { changed = $0.setTextExpand(expanded) }
        if changed { scheduleTreeChanged() }
    }

    public typealias HtmlOverlaySlot = (session: Session, pane: OverlayPane?, workspaceID: UUID)

    /// htmlPagePlace finds page `id` in a visible session, nil once the page left it. The sidebar panel's page has no
    /// place here. Look it up again after a wait: a swap, a close or an undo moves it.
    public func htmlPagePlace(_ id: UUID) -> HtmlPagePlace? {
        for workspace in workspaces {
            for session in workspace.sessions {
                if session.htmlOverlayActive, session.htmlOverlay?.id == id {
                    return HtmlPagePlace(session: session, placement: session.content == .page ? .base : .sessionCover,
                                         workspaceID: workspace.id)
                }
                if let pane = OverlayPane.allCases.first(where: { session.paneOverlay($0)?.html?.id == id }) {
                    return HtmlPagePlace(session: session, placement: .pane(pane), workspaceID: workspace.id)
                }
            }
        }
        return nil
    }

    /// htmlOverlaySlot is `htmlPagePlace` as the slot a `--pane` command addresses, nil standing for the whole session.
    public func htmlOverlaySlot(_ id: UUID) -> HtmlOverlaySlot? {
        htmlPagePlace(id).map { ($0.session, $0.placement.pane, $0.workspaceID) }
    }

    /// htmlOverlay(withID:) is page `id` as its slot holds it now, nil once the page left it.
    public func htmlOverlay(withID id: UUID) -> HtmlOverlay? {
        if let panel = sidebarPanel?.overlay, panel.id == id { return panel }
        return htmlPagePlace(id)?.page
    }

    /// htmlOverlay(in:) reads a resolved slot without searching all sessions again.
    public static func htmlOverlay(in slot: HtmlOverlaySlot) -> HtmlOverlay? {
        slot.pane.map { slot.session.paneOverlay($0)?.html } ?? slot.session.htmlOverlay
    }

    /// closeHtmlOverlay closes page `id` wherever its slot now is: the toolbar's close button, whose view
    /// cannot trust the pane it was built for after a swap. A page row closes with its page,
    /// through `closeRow` when given, which answers whether it handled the close.
    @discardableResult public func closeHtmlOverlay(_ id: UUID, closeRow: (@MainActor (UUID) -> Bool)? = nil) -> Bool {
        guard let place = htmlPagePlace(id) else { return false }
        return closePage(at: place, closeRow: closeRow)
    }

    private func closePage(at place: HtmlPagePlace, closeRow: (@MainActor (UUID) -> Bool)? = nil) -> Bool {
        switch place.placement {
        case .base:
            if let closeRow { return closeRow(place.session.id) }
            closeSession(place.session.id)
            return true
        case .sessionCover: return closeOverlay(place.session.id)
        case .pane(let pane): return closePaneOverlay(place.session.id, pane: pane)
        }
    }

    /// closeViewerOnEscape closes page `id` for an Esc it left unhandled, only while it is the viewer on top of a
    /// terminal session. A web page keeps Esc for its own forms, and a page companion is its session, which Esc never ends.
    @discardableResult public func closeViewerOnEscape(_ id: UUID) -> Bool {
        guard let (place, page) = pageTakingEscape(id), page.source.kind.isViewer else { return false }
        return closePage(at: place)
    }

    /// escapeHtmlOverlay runs page `id`'s `escapeAction` for an Esc it left unhandled, only while it is the page on top
    /// of a terminal session; hiding has the scope of the strip's hide button.
    @discardableResult public func escapeHtmlOverlay(_ id: UUID) -> Bool {
        guard let (place, page) = pageTakingEscape(id) else { return false }
        switch page.escapeAction {
        case .close: return closePage(at: place)
        case .hide: return hidePage(at: place)
        case nil: return false
        }
    }

    private func pageTakingEscape(_ id: UUID) -> (place: HtmlPagePlace, page: HtmlOverlay)? {
        guard let place = htmlPagePlace(id), place.placement != .base,
              let page = place.session.topmostHtmlOverlay, page.id == id else { return nil }
        return (place, page)
    }

    /// takesCtrlTab reports whether page `id` gets Ctrl-Tab before the session switcher. A script can focus its page out
    /// of sight, so it must also be on top in the selected session.
    public func takesCtrlTab(_ id: UUID) -> Bool { pageInSight(id)?.ctrlTab == true }

    /// takesKeysFirst is `takesCtrlTab` for the primary shortcuts.
    public func takesKeysFirst(_ id: UUID) -> Bool { pageInSight(id)?.pageKeysFirst == true }

    private func pageInSight(_ id: UUID) -> HtmlOverlay? {
        guard let session = htmlOverlaySlot(id)?.session, session.id == selectedSessionID,
              let page = session.reloadablePage, page.id == id, page.contentShown, page.loadState != .failed else { return nil }
        return page
    }

    /// htmlOverlayNodes lists the pages in `session`'s slots, session-wide first: a local page as its web view last
    /// reported it, a page shown on the presenting Mac as that Mac last reported it, with no zoom of this
    /// Mac's and no methods, which only a local page can have.
    func htmlOverlayNodes(_ session: Session, zoom: Double?, viewerZoom: Double?,
                          methods: (UUID) -> [String]? = { _ in nil }) -> [ControlHtmlOverlayNode]? {
        let remote = Dictionary(remotePageNodes(session).map { ($0.pane, $0.page) }, uniquingKeysWith: { first, _ in first })
        let nodes = ([nil] + OverlayPane.allCases).compactMap { (pane: OverlayPane?) -> ControlHtmlOverlayNode? in
            let local = pane.map { session.paneOverlay($0)?.html } ?? (session.htmlOverlayActive ? session.htmlOverlay : nil)
            if let local {
                // a failed reload can leave the previous document's registrations alive in WebKit.
                return htmlOverlayNode(local, pane: pane, zoom: local.shown.kind.isText ? viewerZoom : zoom,
                                       hidden: session.overlayOutOfSight(pane), methods: local.loadState == .loaded ? methods(local.id) : nil)
            }
            guard let page = remote[pane] else { return nil }
            return htmlOverlayNode(page.overlay, pane: pane, zoom: nil, hidden: page.hidden, remote: true)
        }
        return nodes.isEmpty ? nil : nodes
    }

    private static func markdownView(_ page: HtmlOverlay) -> ControlMarkdownViewNode? {
        guard page.presenterSearches else { return nil }
        let search = page.textSearch.map { ControlTextSearchNode(query: $0.query, matches: $0.matches, current: $0.current) }
        let files = page.textFiles.map { ControlTextFilesNode(count: $0.count, current: $0.current, path: $0.path) }
        return search == nil && files == nil ? nil : ControlMarkdownViewNode(search: search, files: files)
    }

    private static func textNode(_ page: HtmlOverlay, line: Int?) -> ControlTextOverlayNode {
        let log = page.logState, file = page.shown.textFile
        return ControlTextOverlayNode(file: file ?? page.identity, language: file.flatMap(TextPage.language(forFile:)), line: line,
                                      tail: page.textLog?.tail, following: log?.following, lines: log?.report.lines,
                                      clipped: log?.report.clipped, waiting: log?.report.waiting,
                                      unreadable: log?.report.unreadable,
                                      search: page.textSearch.map {
                                          ControlTextSearchNode(query: $0.query, matches: $0.matches, current: $0.current)
                                      },
                                      changes: page.textChanges.map { ControlTextChangesNode(count: $0.count, current: $0.current) },
                                      files: page.textFiles.map { ControlTextFilesNode(count: $0.count, current: $0.current, path: $0.path) },
                                      wrap: page.textWrap ? true : nil, expand: page.textExpand ? true : nil)
    }

    private func htmlOverlayNode(_ page: HtmlOverlay, pane: OverlayPane?, zoom: Double?, hidden: Bool,
                                 remote: Bool = false, methods: [String]? = nil) -> ControlHtmlOverlayNode {
        var file: String?, cwd: String?, url: String?, image: String?, markdown: String?, document: String?, pdf: String?
        var text: ControlTextOverlayNode?
        var markdownView: ControlMarkdownViewNode?
        switch page.source {
        case .file(let path, let grantRoot): (file, cwd) = (path, grantRoot)
        case .url(let address): url = address.absoluteString
        case .replica(let path, .html): file = path
        case .image(let path), .replica(let path, .image): image = path
        case .markdown(let path), .replica(let path, .markdown):
            markdown = path
            markdownView = Self.markdownView(page)
        case .review(_, _, .markdown): markdownView = Self.markdownView(page)
        case .review(_, _, .text), .review(_, _, .diff): text = page.presenterSearches ? Self.textNode(page, line: nil) : nil
        case .document(let path), .replica(let path, .document): document = path
        case .pdf(let path), .replica(let path, .pdf): pdf = path
        case .files where page.shown.textFile != nil, .review(_, _, .folder) where page.shown.textFile != nil: text = Self.textNode(page, line: nil)
        case .files, .review(_, _, .folder): markdownView = page.shown.viewer == .markdown ? Self.markdownView(page) : nil
        case .unreadable, .review(_, _, .html): break
        case .text(_, let line), .replica(_, .text(let line)): text = Self.textNode(page, line: line)
        }
        return ControlHtmlOverlayNode(pane: pane?.rawValue, file: file, cwd: cwd, url: url, image: image, markdown: markdown, document: document, pdf: pdf, text: text,
                                      markdownView: markdownView, state: page.loadState.rawValue,
                                      error: page.loadError, page: page.current?.page, title: page.current?.title,
                                      canGoBack: page.current?.canGoBack, canGoForward: page.current?.canGoForward,
                                      navigation: page.navigation ? true : nil, javascript: page.javascript, acceptFiles: page.acceptFiles,
                                      fileDrops: page.fileDrops, chromeless: page.chromeless, zoom: zoom, id: page.id.uuidString,
                                      persistent: page.persistent, browse: page.browse, esc: page.esc?.rawValue, ctrlTab: page.ctrlTab ? true : nil,
                                      pageKeysFirst: page.pageKeysFirst ? true : nil, hidden: hidden ? true : nil,
                                      remote: remote ? true : nil, replica: page.replicaOf == nil ? nil : true,
                                      clicked: page.clicked ? true : nil, review: page.source.reviewID?.uuidString, methods: methods,
                                      fileTree: page.folderState?.node ?? page.filesRoot.map { ControlFileTreeNode(root: $0) })
    }

    /// htmlOverlay is the page in the slot `pane` addresses, or why that slot holds none.
    public func htmlOverlay(_ sessionID: UUID, pane: OverlayPane?) -> Result<HtmlOverlay, HtmlOverlayCommandFailure> {
        guard let session = session(withID: sessionID) else { return .failure(.unknownSession) }
        let occupied = pane.map { session.paneOverlay($0) != nil } ?? (session.overlayActive && !session.hudActive)
        guard occupied else { return .failure(.noOverlay) }
        let page = pane.map { session.paneOverlay($0)?.html } ?? session.htmlOverlay
        return page.map { .success($0) } ?? .failure(.notHtml)
    }

    private func updateHtmlOverlay(_ id: UUID, _ change: (inout HtmlOverlay) -> Void) {
        if var panel = sidebarPanel, panel.overlay.id == id {
            change(&panel.overlay)
            sidebarPanel = panel
            return
        }
        let sessions = workspaces.flatMap(\.sessions) + pendingCloseMembers().map(\.session)
        var replica = false
        for session in sessions where session.updateHtmlOverlay(id, { change(&$0); replica = $0.replicaOf != nil }) {
            if replica { onReplicaPageChanged?(id) }
            return
        }
    }
}
