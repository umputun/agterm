import Foundation
import WebKit
import agtermCore

/// TextPageBridge is the app side of a text page, static or log, local or shown for another Mac: it builds the
/// document, takes the page's reports through one message handler, and hands the page the model's search. A log page's
/// reading stays in `LogFollower`, which the bridge owns.
@MainActor
final class TextPageBridge: TextPageSteps, LogRenderer {
    static let handlerName = "agtermTextPage"

    private(set) var follower: LogFollower?
    var onScreen = true { didSet { follower?.onScreen = onScreen } }

    private let path: String
    private let line: Int?
    /// showsChanges is true when the page's text is the patch of its file.
    private let showsChanges: Bool
    private let readText: @MainActor () async -> Result<String, HtmlReplicaLink.ReadFailure>
    private let pageID: UUID
    private weak var sink: (any HtmlPageSink)?
    private weak var webView: WKWebView?
    private let world: WKContentWorld
    private let onFail: (String) -> Void
    private var search = TextPage.SearchState(query: "", revision: 0, current: 0)
    // the revisions the page's own field produced, so their pushes reach it as echoes and never overwrite its typing
    private var typedRevisions: Set<Int> = []
    // a static page's text, kept so a theme change redraws without reading the file again
    private var text: String?
    // bumped by every document build and by stop, so a slow build cannot replace a newer one
    private var documentLoad = 0
    // what a log page was last given, which the next update's shift is measured against
    private var given: (snapshot: LogTail.Snapshot?, stamp: BoundedFile.FileStamp?)
    // set from a document build until its renderer reports ready; the ready report delivers the latest search
    private var documentPending = false
    // a diff page's current change, handed to a rebuild from the same text so a theme change keeps it
    private var change = 0
    // the wrap the page shows: last handed, built with, or reported by its own toggle
    private var wrap = false
    // the model's expand, and the one the newest document was built with; they differ until a rebuild lays it out
    private var expand = false
    private var builtExpand = false
    // the search field's focus and selection the newest document reopens with
    private var restoreSearch: (start: Int, end: Int)?

    /// init builds the bridge of a text page reading through `reads` and registers its page handler; nil for any
    /// other page.
    init?(for overlay: HtmlOverlay, reads: TextPageReads, webView: WKWebView, sink: (any HtmlPageSink)?, world: WKContentWorld,
          onFail: @escaping (String) -> Void) {
        let file: String, at: Int?
        switch overlay.source {
        case .text(let path, let line), .replica(let path, .text(let line)): (file, at) = (path, line)
        default: return nil
        }
        path = file
        showsChanges = overlay.showsChanges
        line = at
        readText = reads.text
        pageID = overlay.id
        self.sink = sink
        self.webView = webView
        self.world = world
        self.onFail = onFail
        search = Self.searchState(of: overlay)
        wrap = overlay.textWrap
        expand = overlay.textExpand
        let handler = PageHandler()
        handler.bridge = self
        webView.configuration.userContentController.add(handler, contentWorld: world, name: Self.handlerName)
        follower = overlay.textLog.map {
            LogFollower(path: file, log: $0, following: overlay.logState?.following ?? $0.follow, pageID: overlay.id,
                        sink: sink, renderer: self, read: reads.log)
        }
        follower?.updateLoop()
    }

    /// loadDocument builds the page from a fresh read, or from what it showed when `fresh` is false: an explicit
    /// reload reads the file again, a theme change or an expand redraws. The search rides the document, so a rebuild
    /// keeps the query, the current match and the field's caret without moving.
    func loadDocument(fresh: Bool) {
        documentLoad += 1
        documentPending = true
        let load = documentLoad, path = path, readText = readText
        if let follower {
            return follower.loadDocument(fresh: fresh) { [weak self] in
                let search = await self?.navigation()?.search
                guard let self, load == documentLoad else { return }
                restoreSearch = search
            }
        }
        Task { [weak self] in
            // a shown page reopens where it was, so a theme change or a reload never moves the view
            let place = self?.text == nil ? nil : await self?.navigation()
            if fresh || self?.text == nil {
                // the file may now hold other changes; the old page can still step during the read, so the change
                // the new one opens on resets only after it
                if let self {
                    sink?.setTextChangesReport(pageID, changes: nil)
                    sink?.setTextFilesReport(pageID, files: nil)
                }
                let read = await readText()
                guard let self, load == documentLoad else { return }
                switch read {
                case .failure(let failure): return onFail(failure.message)
                case .success(let text): self.text = text
                }
                change = 0
            }
            guard let self, load == documentLoad, let text else { return }
            // a pick or step on other text means nothing to the new one
            let kept = fresh ? nil : place
            // the pixel offset belongs to the old layout, so a relayout reopens at the file line under the bar
            let top = expand != builtExpand ? place?.line : nil
            builtExpand = expand
            restoreSearch = place?.search
            let html = TextPage.html(text: text, language: TextPage.language(forFile: path), line: line,
                                     style: MarkdownAssets.shared.textStyle, anchor: place?.top, search: search, change: change,
                                     entered: kept?.entered ?? false, file: kept?.file, wrap: wrap, expand: expand, top: top,
                                     changes: showsChanges)
            webView?.loadHTMLString(html, baseURL: nil)
        }
    }

    func loadLog() {
        guard let follower else { return }
        given = (follower.snapshot, follower.stamp)
        let html = TextPage.html(text: follower.snapshot?.text ?? "", language: TextPage.language(forFile: path), line: nil,
                                 style: MarkdownAssets.shared.textStyle,
                                 log: TextLogState(following: follower.following, report: follower.report),
                                 anchor: follower.following ? nil : follower.anchor, search: search, wrap: wrap)
        webView?.loadHTMLString(html, baseURL: nil)
    }

    // highlighting is dropped past `TextPage.maxHighlightBytes`, as the first document drops it
    func updateLog() {
        guard let follower else { return }
        let text = follower.snapshot?.text ?? "", report = follower.report
        let language = text.utf8.count <= TextPage.maxHighlightBytes ? TextPage.grammar(forFile: path) : nil
        let shift = LogFollower.shift(from: given.snapshot, stamp: given.stamp, to: follower.snapshot, stamp: follower.stamp)
        given = (follower.snapshot, follower.stamp)
        let arguments: [String: Any] = ["text": text, "clipped": report.clipped, "waiting": report.waiting,
                                        "unreadable": report.unreadable, "language": language ?? NSNull(),
                                        "shift": ["dropped": shift.dropped, "cut": shift.cut, "replaced": shift.replaced]]
        webView?.callAsyncJavaScript("agtermTextUpdate(text, clipped, waiting, unreadable, language, shift)", arguments: arguments,
                                     in: nil, in: world)
    }

    func setLogFollowing(_ following: Bool) {
        webView?.callAsyncJavaScript("agtermTextSetFollowing(following)", arguments: ["following": following], in: nil, in: world)
    }

    /// navigation reads the page's scroll top with whether a picked change is still the step's origin there, the
    /// file a pick or step keeps shown (from 1, 0 for none), the file line under the bar, and the search field's
    /// selection while it has focus.
    private func navigation() async -> Place? {
        let value = try? await webView?.evaluateJavaScript("agtermTextNavigation()", in: nil, contentWorld: world)
        guard let body = value as? [String: Any], let top = (body["top"] as? NSNumber)?.doubleValue else { return nil }
        var search: (Int, Int)?
        if body["focused"] as? Bool == true, let start = (body["start"] as? NSNumber)?.intValue,
           let end = (body["end"] as? NSNumber)?.intValue { search = (start, end) }
        return Place(top: top, entered: body["entered"] as? Bool ?? false, file: (body["file"] as? NSNumber)?.intValue ?? 0,
                     line: (body["line"] as? NSNumber)?.intValue ?? 0, search: search)
    }

    private struct Place {
        let top: Double
        let entered: Bool
        let file: Int
        let line: Int
        let search: (start: Int, end: Int)?
    }

    /// apply takes the model's latest value: following for a log page, the wrap, the expand, and a search whose
    /// revision moved.
    func apply(_ overlay: HtmlOverlay) {
        follower?.setFollowing(overlay.logState?.following ?? false)
        if overlay.textWrap != wrap {
            wrap = overlay.textWrap
            if !documentPending { pushWrap() }
        }
        if overlay.textExpand != expand {
            expand = overlay.textExpand
            if !documentPending { loadDocument(fresh: false) }
        }
        let next = Self.searchState(of: overlay)
        let moved = next.revision != search.revision
        search = next
        if moved, !documentPending { pushSearch() }
    }

    /// step moves to the next or previous match of the model's query, applying that query first when the page holds
    /// an older revision, and answers the page's count and the match it reached. The model takes the result before
    /// the answer, a move pausing a following log as the page does, so state read right after never lags the page.
    func step(forward: Bool, query: String, revision: Int) async -> Result<(matches: Int, current: Int), TextSearchFailure> {
        guard !documentPending, let webView else { return .failure(.notLoaded) }
        let arguments: [String: Any] = ["forward": forward, "query": query, "revision": revision]
        let value = try? await webView.callAsyncJavaScript("return agtermTextSearchStep(forward, query, revision)",
                                                           arguments: arguments, in: nil, contentWorld: world)
        guard let body = value as? [String: Any], let matches = (body["matches"] as? NSNumber)?.intValue,
              let current = (body["current"] as? NSNumber)?.intValue else { return .failure(.notLoaded) }
        sink?.setTextSearchReport(pageID, revision: revision, query: query, matches: matches, current: current)
        if matches > 0, follower?.following == true { sink?.setTextLogFollowing(pageID, following: false) }
        return .success((matches, current))
    }

    /// stepChange moves a diff page to its next or previous change and answers the page's count and the change it
    /// reached, which the model takes before the answer.
    func stepChange(forward: Bool) async -> Result<TextChanges, TextChangesFailure> {
        guard !documentPending, let webView else { return .failure(.notLoaded) }
        let value = try? await webView.callAsyncJavaScript("return agtermTextChangeStep(forward)", arguments: ["forward": forward],
                                                           in: nil, contentWorld: world)
        guard let body = value as? [String: Any], let changes = Self.changes(body) else { return .failure(.notLoaded) }
        guard changes.count > 0 else { return .failure(.noChanges) }
        changesReport(body)
        return .success(changes)
    }

    /// goFile shows a diff page's file, `target` being its number from 1 or its path as the page lists it, and answers
    /// the file it reached, which the model takes before the answer.
    func goFile(_ target: String) async -> Result<TextFiles, TextChangesFailure> {
        guard !documentPending, let webView else { return .failure(.notLoaded) }
        let value = try? await webView.callAsyncJavaScript("return agtermTextFileGo(target)", arguments: ["target": target],
                                                           in: nil, contentWorld: world)
        guard let body = value as? [String: Any] else { return .failure(.notLoaded) }
        guard let files = Self.files(body) else { return .failure(.noFile(target)) }
        sink?.setTextFilesReport(pageID, files: files)
        return .success(files)
    }

    // the web page's Find is part of its own bar and stays on screen
    func hideSearch() {}

    /// stop ends the follower and drops every build in flight.
    func stop() {
        documentLoad += 1
        follower?.stop()
    }

    private func rendererReady() {
        guard documentPending else { return }
        documentPending = false
        follower?.rendererReady()
        pushSearch()
        pushWrap()
        if let restoreSearch {
            webView?.callAsyncJavaScript("agtermTextRestoreSearch(start, end)", arguments: ["start": restoreSearch.start, "end": restoreSearch.end],
                                         in: nil, in: world)
        }
        // an expand that changed while this document was built still needs its own
        if follower == nil, expand != builtExpand { loadDocument(fresh: false) }
    }

    private func report(_ body: [String: Any]) {
        guard let revision = (body["revision"] as? NSNumber)?.intValue, let query = body["query"] as? String,
              let matches = (body["matches"] as? NSNumber)?.intValue, let current = (body["current"] as? NSNumber)?.intValue
        else { return }
        sink?.setTextSearchReport(pageID, revision: revision, query: query, matches: matches, current: current)
    }

    private func changesReport(_ body: [String: Any]) {
        guard let changes = Self.changes(body) else { return }
        change = changes.current
        sink?.setTextChangesReport(pageID, changes: changes)
    }

    private static func changes(_ body: [String: Any]) -> TextChanges? {
        guard let count = (body["count"] as? NSNumber)?.intValue, let current = (body["current"] as? NSNumber)?.intValue
        else { return nil }
        return TextChanges(count: count, current: current)
    }

    // the page being replaced can still report its scroll; a page with no files never reports to clear it
    private func filesReport(_ body: [String: Any]) {
        guard !documentPending, let files = Self.files(body) else { return }
        sink?.setTextFilesReport(pageID, files: files)
    }

    private static func files(_ body: [String: Any]) -> TextFiles? {
        guard let count = (body["count"] as? NSNumber)?.intValue, count > 0,
              let current = (body["current"] as? NSNumber)?.intValue, let path = body["path"] as? String else { return nil }
        return TextFiles(count: count, current: current, path: path)
    }

    private func typed(_ query: String) {
        guard let revision = sink?.setTextSearch(pageID, query: query) else { return }
        typedRevisions.insert(revision)
    }

    private func pushSearch() {
        let typed = typedRevisions.contains(search.revision)
        typedRevisions = typedRevisions.filter { $0 > search.revision }
        webView?.callAsyncJavaScript("agtermTextSearchSet(query, revision, typed)",
                                     arguments: ["query": search.query, "revision": search.revision, "typed": typed],
                                     in: nil, in: world)
    }

    // the page already shows its own toggle, so apply compares a later model value against it and a control call
    // crossing the toggle still reaches the page
    private func wrapped(_ value: Bool) {
        wrap = value
        sink?.setTextWrap(pageID, wrapped: value)
    }

    // the page shows the model's expand only after a rebuild, which apply starts when the model changes
    private func expanded(_ value: Bool) {
        sink?.setTextExpand(pageID, expanded: value)
    }

    private func pushWrap() {
        webView?.callAsyncJavaScript("agtermTextSetWrap(wrap)", arguments: ["wrap": wrap], in: nil, in: world)
    }

    private static func searchState(of overlay: HtmlOverlay) -> TextPage.SearchState {
        TextPage.SearchState(query: overlay.textSearch?.query ?? "", revision: overlay.searchRevision,
                             current: overlay.textSearch?.current ?? 0)
    }

    // accepts only the page's own reports from its main frame
    private final class PageHandler: NSObject, WKScriptMessageHandler {
        weak var bridge: TextPageBridge?

        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any], let bridge else { return }
            if body["ready"] as? Bool == true {
                bridge.rendererReady()
                return
            }
            if let query = body["search"] as? String {
                bridge.typed(query)
                return
            }
            if let report = body["report"] as? [String: Any] {
                bridge.report(report)
                return
            }
            if let changes = body["changes"] as? [String: Any] {
                bridge.changesReport(changes)
                return
            }
            if let files = body["files"] as? [String: Any] {
                bridge.filesReport(files)
                return
            }
            if let wrap = body["wrap"] as? Bool {
                bridge.wrapped(wrap)
                return
            }
            if let expand = body["expand"] as? Bool {
                bridge.expanded(expand)
                return
            }
            guard let following = body["following"] as? Bool else { return }
            bridge.follower?.scrolled(following: following, top: (body["top"] as? NSNumber)?.doubleValue)
        }
    }
}
