import Foundation

// MARK: - The page rules a store and the phone's page model share

extension HtmlOverlay {
    /// textLogPage is the log page `slot` holds, for a follow request.
    public static func textLogPage(_ slot: Result<HtmlOverlay, HtmlOverlayCommandFailure>) -> Result<HtmlOverlay, TextLogFollowFailure> {
        let page: HtmlOverlay
        switch slot {
        case .success(let found): page = found
        case .failure(let failure): return .failure(.page(failure))
        }
        guard page.logState != nil else {
            return .failure(page.replicaOf == nil || page.source.kind == .text ? .notLog : .page(.replica))
        }
        return .success(page)
    }

    /// textSearchPage is the text page `slot` holds, for a search, wrap or step request; `remote` is a slot the placement
    /// rule hands to the presenting Mac. A markdown page counts only where `markdown` says its renderer searches it.
    public static func textSearchPage(_ slot: Result<HtmlOverlay, HtmlOverlayCommandFailure>, remote: Bool,
                                      markdown: Bool = false) -> Result<HtmlOverlay, TextSearchFailure> {
        if remote { return .failure(.remote) }
        switch slot {
        case .failure(let failure): return .failure(.page(failure))
        case .success(let page):
            if page.source.kind == .markdown { return markdown ? .success(page) : .failure(.unsupported) }
            return page.source.kind == .text ? .success(page) : .failure(.notText)
        }
    }

    /// textFilesPage is the page `slot` holds for a file jump: a diff page, or a markdown page, whose headings are its
    /// files, where `markdown` says its renderer lists them.
    public static func textFilesPage(_ slot: Result<HtmlOverlay, HtmlOverlayCommandFailure>, remote: Bool,
                                     markdown: Bool) -> Result<HtmlOverlay, TextChangesFailure> {
        if remote { return .failure(.remote) }
        if case .success(let page) = slot, page.source.kind == .markdown { return markdown ? .success(page) : .failure(.unsupported) }
        switch textChangesPage(slot, remote: remote) {
        case .failure(.notDiff): return .failure(.notFiles)
        case let other: return other
        }
    }

    /// textChangesPage is the diff page `slot` holds, for a change step, with the refusals of `textSearchPage`.
    public static func textChangesPage(_ slot: Result<HtmlOverlay, HtmlOverlayCommandFailure>,
                                       remote: Bool) -> Result<HtmlOverlay, TextChangesFailure> {
        switch textSearchPage(slot, remote: remote, markdown: false) {
        case .failure(.page(let failure)): return .failure(.page(failure))
        case .failure(.remote): return .failure(.remote)
        case .failure: return .failure(.notDiff)
        case .success(let page):
            switch page.source {
            case .text(let path, _), .replica(let path, .text):
                guard page.textLog == nil, TextPage.isDiff(file: path) else { return .failure(.notDiff) }
                return .success(page)
            default:
                return .failure(.notDiff)
            }
        }
    }

    /// textWrapPage is the text page `slot` holds, for a wrap request, with the refusals of `textSearchPage`.
    public static func textWrapPage(_ slot: Result<HtmlOverlay, HtmlOverlayCommandFailure>,
                                    remote: Bool) -> Result<HtmlOverlay, TextWrapFailure> {
        switch textSearchPage(slot, remote: remote, markdown: false) {
        case .success(let page): return .success(page)
        case .failure(.page(let failure)): return .failure(.page(failure))
        case .failure(.remote): return .failure(.remote)
        case .failure: return .failure(.notText)
        }
    }

    /// isTable marks a static CSV or TSV page opened here, which opens in columns; a replica takes its origin's seed.
    var isTable: Bool {
        guard textLog == nil, case .text(let path, _) = source else { return false }
        return TextPage.isTable(file: path)
    }

    /// textExpandPage is the static JSON Lines, CSV or TSV page `slot` holds, for an expand request, with the refusals of
    /// `textSearchPage`.
    public static func textExpandPage(_ slot: Result<HtmlOverlay, HtmlOverlayCommandFailure>,
                                      remote: Bool) -> Result<HtmlOverlay, TextExpandFailure> {
        let page: HtmlOverlay
        switch textSearchPage(slot, remote: remote, markdown: false) {
        case .success(let found): page = found
        case .failure(.page(let failure)): return .failure(.page(failure))
        case .failure(.remote): return .failure(.remote)
        case .failure: return .failure(.notJSONLines)
        }
        switch page.source {
        case .text(let path, _), .replica(let path, .text):
            guard TextPage.isExpandable(file: path) else { return .failure(.notJSONLines) }
            guard page.textLog == nil else { return .failure(.log) }
            return .success(page)
        default:
            return .failure(.notJSONLines)
        }
    }

    /// requestReload asks the page's web view to load `target` again, keeping the slot, its identity and the web view; a
    /// pinned failure refuses it.
    @discardableResult public mutating func requestReload(_ target: HtmlReloadTarget) -> HtmlOverlayCommandFailure? {
        if loadFailurePinned { return .pinned(loadError ?? "") }
        reloadRevision += 1
        reloadTarget = target
        loadState = .loading
        loadError = nil
        if target == .original { current = nil }
        return nil
    }

    /// pinFailure fails the page in a way a reload cannot fix, such as a forward the host refuses.
    public mutating func pinFailure(_ error: String) {
        loadState = .failed
        loadError = error
        loadFailurePinned = true
    }

    /// recordLoad takes what the web view reported, unless an earlier failure is pinned.
    public mutating func recordLoad(state: HtmlLoadState, error: String?) {
        guard !loadFailurePinned else { return }
        loadState = state
        loadError = error
        if state == .loaded { contentShown = true }
    }

    /// setTextSearch sets a text or markdown page's query, cut to `TextSearch.maxQuery`, an empty one closing the search. A change
    /// bumps `searchRevision`, clears the report and returns the new revision; nil for no change or any other
    /// page.
    public mutating func setTextSearch(_ query: String) -> Int? {
        let query = String(query.prefix(TextSearch.maxQuery))
        guard [.text, .markdown].contains(source.kind), (textSearch?.query ?? "") != query else { return nil }
        searchRevision += 1
        textSearch = query.isEmpty ? nil : TextSearch(query: query)
        return searchRevision
    }

    /// recordTextSearch takes the page's matches and current match for `query` at `revision`, dropped when either is not
    /// the page's, so counts never land under another query.
    public mutating func recordTextSearch(revision: Int, query: String, matches: Int, current: Int) {
        guard searchRevision == revision, var search = textSearch, search.query == query else { return }
        search.matches = matches
        search.current = current
        if search != textSearch { textSearch = search }
    }

    /// setTextLogFollowing returns whether a log page's following changed.
    public mutating func setTextLogFollowing(_ following: Bool) -> Bool {
        guard logState != nil, logState?.following != following else { return false }
        logState?.following = following
        return true
    }

    public mutating func recordTextLog(_ report: TextLogReport) {
        guard logState != nil, logState?.report != report else { return }
        logState?.report = report
    }

    public mutating func recordTextChanges(_ changes: TextChanges?) {
        guard source.kind == .text, textChanges != changes else { return }
        textChanges = changes
    }

    public mutating func recordTextFiles(_ files: TextFiles?) {
        guard [.text, .markdown].contains(source.kind), textFiles != files else { return }
        textFiles = files
    }

    /// setTextWrap returns whether a text page's wrapping changed.
    public mutating func setTextWrap(_ wrapped: Bool) -> Bool {
        guard source.kind == .text, textWrap != wrapped else { return false }
        textWrap = wrapped
        return true
    }

    /// setTextExpand returns whether a text page's record layout changed.
    public mutating func setTextExpand(_ expanded: Bool) -> Bool {
        guard source.kind == .text, textExpand != expanded else { return false }
        textExpand = expanded
        return true
    }
}
