import AppKit
import SwiftUI
import agtermCore

/// NativeTextPage shows a source file, a patch, a log tail or a markdown file without WebKit, on this Mac or read from the
/// Mac that opened it. It is read and built off the main actor; a load a later reload or a close overtook is dropped.
@MainActor
final class NativeTextPage: OverlayPage {
    let id: UUID
    let backgroundColor: String?
    let usesSavedStore = false
    private(set) var overlay: HtmlOverlay
    private(set) weak var sink: (any HtmlPageSink)?
    var reads: TextPageReads?
    let replica: HtmlReplicaLink?
    /// changes are a picked file's, shown in place of what it holds; nil on any other page.
    var changes: ReviewDiff?
    private let prompt: BrowserPrompt
    private var onScreen = true
    private var history = MarkdownHistory()
    /// visit is the markdown visit a read is for, entered in history only by the paint of its own load
    private var visit: (load: Int, entry: MarkdownHistory.Entry, commit: MarkdownHistory.Commit)?
    private var visitTask: Task<Void, Never>?
    private let revision: HtmlReplicaRevision
    let textView: NativeTextView
    let bar = NativeTextBarModel()
    let findHost: NativeFindHost
    private(set) var theme: NativeTextTheme
    /// raw is the text the last read returned, kept so Expand lays it out again without a read.
    var raw: String?
    private(set) var selectPane: (() -> Void)?
    /// taken runs when the user puts the keyboard in the page: a press on its text or a control that takes it, or its Find.
    private(set) var taken: (() -> Void)?
    /// follower reads a log page's file, nil on any other page.
    var follower: LogFollower?
    var document: NativeTextDocument?
    /// documentLoad is the load that built `document`, which a theme repaint during a newer read keeps
    var documentLoad = 0
    /// shown is the document the view holds and the load that built it: what Find and the change steps act on, since
    /// `document` runs ahead of the view while a build paints
    var shown: (document: NativeTextDocument, load: Int)?
    /// load counts reads and rebuilds, so one a later one or a close overtook is dropped.
    var load = 0
    /// paint counts renders, so only the newest document in the current theme reaches the view.
    private var paint = 0
    private(set) var painting = false
    /// rebuilding is true while a log's newer text is laid out whole; keptFrom is where the text it keeps starts in the
    /// shown one, nil when it replaces all of it.
    var rebuilding = false
    var keptFrom: Int?
    /// pending is the build waiting for its first paint; a read's reports the page loaded there.
    var pending: (load: Int, read: Bool)?
    /// busy refuses control steps from a read or rebuild until its document is shown, and after a failed read.
    var busy = true
    /// place is where the next paint opens the text; a paint with none keeps the view where it is.
    private var place: NativeTextView.Place?
    // sections: the shown document's open ones, its whole text as painted, and those a visit opens, nil as its file marks them
    var folds = MarkdownFolds()
    var painted: NSAttributedString?
    private var tables: [MarkdownTable] = []
    private var opening: Set<Int>?
    /// folding holds tracking off while the text and its folds change together.
    var folding = false
    private var builtExpand = false
    private var appliedRevision: Int
    private(set) var closed = false
    // search: the query the field shows, the newest model revision taken, and the matches in the shown text
    private(set) var query: String
    var searchRevision: Int
    /// found holds offsets in the document's full text, as headings, links and history do; `folds` maps them to the view.
    var found = TextMatches(query: "", in: "")
    private var foundIn = -1
    /// resumesField is true while a field takes the keyboard back with its text half typed.
    var resumesField = false
    /// onFile takes a click on a link to a neighbouring file, on a page that is not alone in its overlay.
    var onFile: ((_ path: String, _ fragment: String?) -> Void)?
    var currentMatch: Int?
    // changes: the current one, and the view top a file pick left, where that change stays a step's origin
    var change: Int?
    private var entered: CGFloat?
    // files: nil while the index builds; a pick or step pins the file shown while the view stays where it left it
    var sections: [DiffSection]?
    private var indexing: Task<Void, Never>?
    var file = 0
    var pin: CGFloat?
    private var followRow: Int?

    /// review is the review the page shows, nil on any other page and until its first read.
    var review: NativeReview?
    /// closeReview lets go of the review and closes its page, or says why it did not.
    var closeReview: ((ReviewExit, @escaping @MainActor (ReviewFailure?) -> Void) -> Void)?
    /// closePage takes the page off its session.
    var closePage: (() -> Void)?
    /// fitPanel sizes the page's panel to its content.
    var fitPanel: ((OverlayPointSize) -> Void)?

    /// shows is true for the pages this page draws: a text or markdown file here or on the Mac that opened it, a review
    /// of one, or the one picked on a Files page.
    static func shows(_ overlay: HtmlOverlay) -> Bool {
        [.text, .markdown].contains(overlay.shown.viewer)
    }

    init(overlay: HtmlOverlay, sink: (any HtmlPageSink)?, backgroundColor: String?, theme: HtmlOverlayTheme, zoom: Double,
         replica: HtmlReplicaLink?, browser: any HtmlBrowser, place: FolderReviewPlace? = nil) {
        id = overlay.id
        self.overlay = overlay
        self.sink = sink
        self.backgroundColor = backgroundColor
        self.theme = NativeTextTheme(theme, zoom: zoom)
        appliedRevision = overlay.reloadRevision
        query = overlay.textSearch?.query ?? ""
        searchRevision = overlay.searchRevision
        currentMatch = overlay.textSearch.flatMap { $0.current > 0 ? $0.current - 1 : nil }
        let revision = HtmlReplicaRevision()
        revision.value = overlay.reloadRevision
        self.revision = revision
        self.replica = replica
        prompt = BrowserPrompt(browser: browser)
        reads = switch overlay.source {
        case .replica(let path, _): replica.map { .replica(path, link: $0, revision: revision) }
        case .review: nil
        default: .local(Self.path(of: overlay.source))
        }
        let markdown = overlay.source.viewer == .markdown
        let hasGutter = place.map { $0.part != .cards && (!markdown || $0.part == .text) } ?? (!markdown || overlay.source.reviewID != nil)
        textView = NativeTextView(theme: self.theme, gutter: overlay.textLog == nil && hasGutter, isMarkdown: markdown)
        textView.takesNotes = overlay.source.reviewID != nil
        textView.readable = markdown
        textView.setWrap(markdown || overlay.textWrap)
        findHost = NativeFindHost(rootView: NativeTextFind(model: bar))
        bar.page = self
        bar.ready = overlay.loadState != .failed && !overlay.awaitsFirstContent
        bar.wrapped = overlay.textWrap
        bar.wraps = !markdown
        bar.columns = TextPage.isTable(file: textFile)
        bar.review = overlay.source.reviewID == nil ? nil : ReviewStatus()
        bar.parts = markdown ? "Headings" : "Files"
        bar.query = query
        paintBar()
        let listHost = NSHostingView(rootView: NativeTextFileList(model: bar))
        listHost.sizingOptions = []
        textView.install(find: findHost, list: listHost)
        textView.findShown = !query.isEmpty
        textView.onScroll = { [weak self] in self?.trackFile() }
        textView.body.onSection = { [weak self] section in
            // a fold can take the card with the open editor out of sight
            if self?.review?.leave() != false { self?.toggleSection(section) }
        }
        textView.body.onKey = { [weak self] in self?.key($0) ?? false }
        textView.body.onLink = { [weak self] in self?.clicked($0) }
        textView.onDetach = { [weak self] in self?.prompt.end() }
        if let place { join(place, revision) }
        read()
        startFollower()
    }

    var view: NSView { textView }
    var focusView: NSView { review?.editorBox?.focusTarget ?? textView.body }
    var textSteps: (any TextPageSteps)? { self }
    var reviewed: (any ReviewedPage)? { isReview ? NativeReviewedPage(page: self) : nil }

    private static func path(of source: HtmlSource) -> String {
        switch source {
        case .text(let path, _), .replica(let path, _), .markdown(let path): path
        case .review(let id, let title, _): ReviewRegistry.shared.entry(id)?.review.path ?? title
        default: ""
        }
    }

    var path: String { isReview ? review?.review.path ?? Self.path(of: overlay.source) : Self.path(of: overlay.source) }
    /// markdown is a markdown page, which always wraps.
    var markdown: Bool { overlay.source.viewer == .markdown }

    // a laid-out file opens on its source line's whole record; a line past the end opens as if none was asked for
    func target(in document: NativeTextDocument) -> ClosedRange<Int>? {
        guard overlay.textLog == nil else { return nil }
        let line: Int? = switch overlay.source {
        case .text(_, let line), .replica(_, .text(let line)): line
        default: nil
        }
        guard let line, line >= 1 else { return nil }
        if let records = document.records {
            guard line < records.count else { return nil }
            return records[line - 1]...max(records[line - 1], records[line] - 1)
        }
        guard line <= document.lines.lineCount else { return nil }
        return (line - 1)...(line - 1)
    }

    /// file is the path the text's language and layout come from, empty for a page that has none.
    private var textFile: String { overlay.source.textFile ?? "" }

    var expandable: Bool { overlay.textLog == nil && !overlay.showsChanges && TextPage.isExpandable(file: textFile) }

    /// wire gives the body what only the Mac's store provides: split focus, activity and Esc.
    func wire(to store: AppStore) {
        let id = id
        textView.setAccessibilityIdentifier("htmlOverlay.page")
        selectPane = { [weak store] in
            guard let slot = store?.htmlOverlaySlot(id), let pane = slot.pane else { return }
            slot.session.splitFocused = pane == .right
        }
        textView.body.onFocus = selectPane
        taken = { [weak store] in store?.pageTaken(id) }
        textView.body.onClick = { [weak self] in
            self?.closeFiles(refocus: false)
            self?.bar.filesFocused = false
            self?.taken?()
        }
        textView.body.onUserInput = { [weak store] in store?.noteUserActivity() }
        // a cancel steps back one layer: the file list closes first, then Find, then the page; a hidden page closes at once
        textView.body.onCancel = { [weak self, weak store] in
            guard let self, !GhosttySurfaceView.paletteOwnsFocus(in: textView.window) else { return }
            if !stepBack() { store?.escapeHtmlOverlay(id) }
        }
        if let review = overlay.source.reviewID {
            let held = replica?.review
            closeReview = { [weak store] exit, done in
                guard let held else { return done(store?.closeReview(review, exit)) }
                Task { done(await held.exit(exit)) }
            }
            closePage = { [weak store] in store?.closeHtmlOverlay(id) }
            fitPanel = { [weak store] in store?.fitReview(review, points: $0) }
        }
        textView.onResize = { [weak self] in
            guard let self else { return }
            closeFiles(refocus: textView.listHoldsFocus)
            if !textView.panelShown { bar.filesFocused = false }
        }
        textView.body.pageHidden = { [weak store] in store?.htmlOverlay(withID: id).map { $0.loadState == .failed || $0.awaitsFirstContent } == true }
    }

    // called inside a view update, so the search and the rebuild it starts write the model from a task
    func apply(_ overlay: HtmlOverlay) {
        self.overlay = overlay
        bar.ready = overlay.loadState != .failed && !overlay.awaitsFirstContent
        if !markdown, overlay.textWrap != textView.wrapped {
            textView.setWrap(overlay.textWrap)
            bar.wrapped = overlay.textWrap
        }
        if overlay.searchRevision > searchRevision {
            let query = overlay.textSearch?.query ?? "", revision = overlay.searchRevision
            Task { [weak self] in self?.takeQuery(query, revision: revision) }
        }
        takeFollowing()
        if expandable, overlay.textExpand != builtExpand, !busy { Task { [weak self] in self?.rebuild() } }
        guard overlay.reloadRevision != appliedRevision else { return }
        appliedRevision = overlay.reloadRevision
        revision.value = overlay.reloadRevision
        read()
    }

    private func read() {
        if markdown { return readMarkdown() }
        if isReview { return readReview() }
        guard let reads else { return }
        load += 1
        busy = true
        let load = load, path = path
        let reload = shown != nil
        Task { [weak self] in
            guard let self, load == self.load else { return }
            sink?.setHtmlPage(id, HtmlPageInfo(page: path, title: nil, canGoBack: false, canGoForward: false))
            if reload { sink?.setHtmlLoadState(id, state: .loading, error: nil) }
            // the file may now hold other changes, so the old ones' reports go before the read
            if let follower { return follower.loadDocument(fresh: true) }
            sink?.setTextChangesReport(id, changes: nil)
            sink?.setTextFilesReport(id, files: nil)
            let text: Result<String, HtmlReplicaLink.ReadFailure> = if let changes { .success(changes.text) } else { await reads.text() }
            guard load == self.load else { return }
            switch text {
            case .failure(let failure):
                pending = nil
                sink?.setHtmlLoadState(id, state: .failed, error: failure.message)
            case .success(let text):
                raw = text
                await build(text, load: load, place: reload ? .keep : .initial, read: true)
            }
        }
    }

    // a reload reads the shown document again in place; on a link page Reload Original reads the first one, as a new
    // entry unless it is the one shown
    private func readMarkdown() {
        let origin = MarkdownHistory.Entry(path: overlay.markdownLinks?.path ?? path)
        guard shown != nil, let current = history.current else { return go(origin, .push) }
        guard overlay.reloadTarget == .original, overlay.markdownLinks != nil else { return go(current, .replace, keep: true) }
        go(origin, origin.path == current.path ? .replace : .push)
    }

    // a place in the shown document is scrolled to; anything else is read through the grant
    private func travel(to entry: MarkdownHistory.Entry, _ commit: MarkdownHistory.Commit) {
        guard let document = shown?.document, entry.path == history.current?.path, entry.fragment != nil || entry.top != nil else {
            return go(entry, commit)
        }
        let superseded = drop()
        busy = false
        if let open = entry.open { setOpen(open) }
        if let at = target(of: entry, in: document) { scroll(toFull: at) }
        history.commit(entry, commit)
        reportMarkdownPage()
        if superseded { sink?.setHtmlLoadState(id, state: .loaded, error: nil) }
    }

    // drops a visit and a paint still in flight, so the view, its links and history stay together, and says whether a
    // visit was running
    func drop() -> Bool {
        let superseded = visit != nil
        visitTask?.cancel()
        visitTask = nil
        visit = nil
        if documentLoad != shown?.load {
            paint += 1
            document = shown?.document
            documentLoad = shown?.load ?? 0
            place = nil
        }
        rememberPlace()
        load += 1
        pending = nil
        return superseded
    }

    private func rememberPlace() {
        if shown != nil { history.remember(top: folds.full(textView.topCharacter), open: folds.open) }
    }

    private func go(_ entry: MarkdownHistory.Entry, _ commit: MarkdownHistory.Commit, keep: Bool = false) {
        _ = drop()
        busy = true
        visit = (load, entry, commit)
        let first = shown == nil
        if !first { sink?.setHtmlLoadState(id, state: .loading, error: nil) }
        let load = load, grant = overlay.markdownLinks, folder = overlay.folder, replica = replica, revision = revision
        let remote = if case .replica = overlay.source { true } else { false }, annotated = isReview || review != nil
        // the first report waits a turn: the page is built while SwiftUI evaluates the strip that shows it
        visitTask = Task { [weak self] in
            if first, let self, load == self.load {
                sink?.setHtmlPage(id, HtmlPageInfo(page: entry.path, title: nil, canGoBack: false, canGoForward: false))
            }
            let read = if let self, annotated { await reviewMarkdown() } else { remote && replica == nil ? .failure(MarkdownDocumentRead.Failure(description: OverlayHtmlError.remoteFile))
                : await MarkdownDocumentRead.document(entry.path, grant: grant, folder: folder, replica: replica, revision: revision) }
            guard let self, load == self.load, !closed else { return }
            switch read {
            case .failure(let failure): visitFailed(failure.description)
            case .success(let document):
                raw = document.plain
                let at = keep ? nil : target(of: entry, in: document)
                opening = entry.open
                install(document, load: load, place: keep ? .keep : at.map { .character($0) } ?? .initial, read: true)
            }
        }
    }

    // where a visit opens: the place a history entry was left at, else its heading, the top for a bare `#`
    private func target(of entry: MarkdownHistory.Entry, in document: NativeTextDocument) -> Int? {
        if let top = entry.top { return top }
        guard let fragment = entry.fragment else { return nil }
        return fragment.isEmpty ? 0 : document.markdown?.anchor(fragment)
    }

    // a failed first load, and any of a file in a folder, fails the page; else the document, its history and the state stay
    private func visitFailed(_ message: String) {
        visit = nil
        pending = nil
        guard shown != nil, overlay.folder == nil else {
            sink?.setHtmlLoadState(id, state: .failed, error: message)
            return
        }
        reportMarkdownPage()
        showFile()
        busy = false
        sink?.setHtmlLoadState(id, state: .loaded, error: nil)
    }

    private func reportMarkdownPage() {
        guard let current = history.current else { return }
        sink?.setHtmlPage(id, HtmlPageInfo(page: current.path, title: nil, canGoBack: history.canGoBack,
                                            canGoForward: history.canGoForward))
    }

    private func clicked(_ index: Int) {
        guard let link = shown?.document.markdown?.link(index) else { return }
        follow(link)
    }

    /// follow does what a click on `link` does: asks before a web address goes to the browser, scrolls to a heading,
    /// or on a link page opens a neighbouring file through its grant.
    func follow(_ link: MarkdownLink) {
        guard let current = history.current, let document = shown?.document else { return }
        switch link {
        case .web(let url):
            openWeb(url)
        case .fragment(let slug):
            let entry = MarkdownHistory.Entry(path: current.path, fragment: slug)
            guard overlay.markdownLinks == nil else { return travel(to: entry, .push) }
            if let at = target(of: entry, in: document) { scroll(toFull: at) }
        case .document(let relative, let fragment):
            let file = MarkdownLink.resolved(relative, from: current.path)
            if let onFile { return onFile(file, fragment) }
            if overlay.markdownLinks != nil { travel(to: MarkdownHistory.Entry(path: file, fragment: fragment), .push) }
        }
    }

    func build(_ text: String, load: Int, place: NativeTextView.Place, read: Bool) async {
        let expand = expandable && overlay.textExpand
        let document = await Task.detached(priority: .userInitiated, operation: layOut(text, expand: expand)).value
        guard load == self.load, !closed else { return }
        builtExpand = expand
        install(document, load: load, place: place, read: read)
    }

    // the work of laying `text` out, for a task off the main actor
    private func layOut(_ text: String, expand: Bool) -> @Sendable () -> NativeTextDocument {
        if changes == nil, let review { return review.layOut(expand: expand) }
        let path = path, changes = changes
        return { changes.map { NativeTextDocument(changes: $0) } ?? NativeTextDocument(text: text, path: path, log: false, expand: expand) }
    }

    func install(_ document: NativeTextDocument, load: Int, place: NativeTextView.Place, read: Bool) {
        self.document = document
        documentLoad = load
        self.place = place
        pending = (load, read)
        render()
    }

    // an expand toggle lays the kept text out again, keeping the source record under the bar
    private func rebuild() {
        guard let raw, let document, !busy, expandable, overlay.textExpand != builtExpand else { return }
        let top = textView.topLine
        let record = document.records.map { records in records.last { $0 <= top }.flatMap(records.firstIndex(of:)) ?? 0 } ?? top
        load += 1
        busy = true
        let load = load
        Task { [weak self] in
            guard let self else { return }
            let expand = overlay.textExpand
            let laid = await Task.detached(priority: .userInitiated, operation: layOut(raw, expand: expand)).value
            guard load == self.load, !closed else { return }
            builtExpand = expand
            install(laid, load: load, place: .line(laid.records.map { $0[min(record, $0.count - 1)] } ?? record), read: false)
        }
    }

    // renders the newest document in the current theme off the main actor: a newer build or a theme or zoom change
    // starts another and drops this one
    func render() {
        guard let document else { return textView.applyTheme(theme) }
        paint += 1
        painting = true
        let paint = paint, theme = theme, load = documentLoad
        Task { [weak self] in
            let rendered = await Task.detached(priority: .userInitiated) { document.render(theme) }.value
            guard let self, paint == self.paint, !closed else { return }
            painting = false
            guard review?.place?.refuses(document) != true else { return keepShown() }
            let place = self.place ?? .keep
            self.place = nil
            let arriving = visit.flatMap { $0.load == load ? $0 : nil }
            // the outgoing page stays usable while a visit loads, so its place is taken as it leaves
            if arriving != nil { rememberPlace() }
            textView.applyTheme(theme)
            // a fresh read's navigation goes before its text replaces the old: showing scrolls, and tracking then
            // must not measure the outgoing headings or files against the incoming text
            let fresh = pending.map { $0.load == load && $0.read } ?? false
            if fresh, document.review == nil { resetNavigation() }
            // a reload of the shown file keeps the open sections, a visit opens its own
            let open = arriving?.commit == .replace ? folds.open : opening
            if shown?.load != load, document.review == nil { folds = MarkdownFolds(sections: document.markdown?.sections ?? [], open: open) }
            // a match's number means nothing in another file or in a log's replaced text
            let visiting = arriving.map { $0.commit != .replace } ?? (rebuilding && documentLoad != shown?.load && keptFrom == nil)
            if visiting, shown != nil { currentMatch = nil }
            // the same document in another size or theme keeps its tables scrolled
            let tables = markdown ? MarkdownTable.all(in: rendered.text).map(\.table) : []
            if shown?.load == load { for (new, old) in zip(tables, self.tables) { new.keepOffset(of: old) } }
            self.tables = tables
            show(document, rendered: rendered.text, place: place)
            shown = (document, load)
            if let arriving {
                history.commit(arriving.entry, arriving.commit)
                self.visit = nil
                reportMarkdownPage()
            }
            if fresh { installHeadings(document) }
            if overlay.textLog != nil, case .initial = place { textView.scrollToEnd() }
            restoreNavigation(document, load: load, visiting: visiting)
            guard let pending, pending.load == self.load else { return updateLog() }
            self.pending = nil
            busy = false
            rebuilding = false
            if pending.read {
                sink?.setHtmlLoadState(id, state: .loaded, error: nil)
                startIndexing(document)
                follower?.rendererReady()
            } else {
                updateLog()
            }
            if expandable, overlay.textExpand != builtExpand { rebuild() }
            if pending.read { fitReviewPanel(rendered.text) }
            if document.review != nil { opened(document) }
            // a note that came while the text was being built can lie outside what it shows
            review?.fill()
        }
    }

    // a paint drops the view's matches and change, so each one draws them again; text the matches were not found in
    // is searched again, keeping the current match where it is still valid and never scrolling for it
    private func restoreNavigation(_ document: NativeTextDocument, load: Int, visiting: Bool) {
        if foundIn != load {
            foundIn = load
            let start = keptFrom.flatMap { from in rebuilding ? currentMatch.map { found.matches[$0].lowerBound - from } : nil }
            found = matches(in: document)
            if let start { currentMatch = found.index(startingAt: start) }
            let kept = currentMatch.map { $0 < found.matches.count } ?? false
            if !kept { currentMatch = pick() }
            // a reviewed diff would go to another file for it, and close the open editor
            if visiting || !kept, document.review == nil, let currentMatch { open(over: found.matches[currentMatch]) }
            if !query.isEmpty { reportSearch() }
        }
        paintMatches()
        // a reviewed diff's current line shows where a step went
        if document.review == nil { textView.setChange(change.flatMap { blocks.indices.contains($0) ? blocks[$0] : nil }) }
        bar.expanded = expandable ? builtExpand : nil
        paintBar()
        if document.isDiff, pending?.read == true { reportChanges() }
    }

    private func resetNavigation() {
        change = nil
        entered = nil
        sections = nil
        indexing?.cancel()
        indexing = nil
        file = 0
        pin = nil
        followRow = nil
        bar.file = nil
        closeFiles(refocus: textView.listHoldsFocus)
    }

    func applyTheme(_ theme: HtmlOverlayTheme) {
        let next = NativeTextTheme(theme, zoom: self.theme.zoom)
        // an unrelated setting sends this too, and a repaint drops the selection
        guard next != self.theme else { return }
        self.theme = next
        paintBar()
        render()
    }

    func setZoom(_ zoom: Double) {
        guard zoom != theme.zoom else { return }
        theme.zoom = zoom
        render()
    }

    func paintBar() {
        bar.foreground = Color(nsColor: theme.textColor)
        bar.background = Color(nsColor: theme.backgroundColor)
        bar.rule = Color(nsColor: theme.ruleColor)
        bar.accent = Color(nsColor: theme.accentColor)
        bar.warning = Color(nsColor: theme.color(of: .note))
        bar.counter = query.isEmpty ? "" : found.matches.isEmpty ? "no matches"
            : "\((currentMatch ?? 0) + 1) of \(found.matches.count)"
        bar.changes = blocks.isEmpty ? nil : change.map { "change \($0 + 1) of \(blocks.count)" }
            ?? "\(blocks.count) \(blocks.count == 1 ? "change" : "changes")"
    }

    func setOnScreen(_ onScreen: Bool) {
        self.onScreen = onScreen
        follower?.onScreen = onScreen
        if !onScreen { prompt.end() }
    }

    func setDropsEnabled(_ enabled: Bool) {
        textView.setDropsEnabled(enabled)
    }

    /// focusSearch shows Find and puts the keys in it, closing the file list first; a failed page, or one still
    /// waiting for its first content, has no text to search, so the key does nothing there.
    func focusSearch() {
        guard bar.ready else { return }
        if bar.listOpen { closeFiles(refocus: false) }
        textView.findShown = true
        resumesField = false
        bar.focusRequest += 1
    }

    /// toggleSearch is ⌘F, which opens and closes Find as it does the terminal's search. Over the file list it
    /// closes the list and returns to the query.
    func toggleSearch() {
        guard bar.ready else { return }
        if textView.findShown, !bar.listOpen { closeSearch() } else { focusSearch() }
    }

    /// holdsField is true when `editor` is the field editor of this page's Find or file filter, or a review's open editor.
    func holdsField(_ editor: NSTextView) -> Bool {
        editor.isFieldEditor ? (editor.delegate as? NSView).map(owns) == true : isNoteEditor(editor)
    }

    /// isNoteEditor is true for the editor of a review's note or reply.
    func isNoteEditor(_ editor: NSTextView) -> Bool { review?.editorBox?.owns(editor) == true }

    private func owns(_ view: NSView) -> Bool {
        view.isDescendant(of: textView)
    }

    /// fieldShows is true when the field `editor` edits, Find or the file filter, holds `text` as the model sees it.
    func fieldShows(_ text: String, in editor: NSTextView) -> Bool {
        if isNoteEditor(editor) { return review?.model.editor?.text == text }
        return textView.listHoldsFocus && textView.window?.firstResponder === editor ? bar.listOpen && bar.filter == text : bar.query == text
    }

    /// fieldFocused selects the page's pane when Find or the file filter takes the keyboard, as a click on the text does.
    func fieldFocused() {
        selectPane?()
        guard resumesField else { return }
        resumesField = false
        // a field selects its text as it takes the keyboard, and the next letter would replace what was typed
        DispatchQueue.main.async { [weak self] in
            guard let self, let editor = textView.window?.firstResponder as? NSTextView, editor.isFieldEditor, holdsField(editor) else { return }
            editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
        }
    }

    func navigate(_ navigation: HtmlNavigation) -> String? {
        switch navigation {
        case .back:
            if markdown, history.canGoBack { step(history.index - 1) } else { OverlayHtmlError.noHistory(.back) }
        case .forward:
            if markdown, history.canGoForward { step(history.index + 1) } else { OverlayHtmlError.noHistory(.forward) }
        case .browser:
            if case .replica = overlay.source {
                OverlayHtmlError.remoteFile
            } else {
                markdown ? OverlayHtmlError.markdownInOverlay : OverlayHtmlError.textInOverlay
            }
        case .finder:
            if case .replica = overlay.source { OverlayHtmlError.remoteFile } else { OverlayHtmlError.finderRequiresFile }
        }
    }

    private func step(_ index: Int) -> String? {
        travel(to: history.entries[index], .move(index))
        return nil
    }

    func copyLink() {
        HtmlOverlayRegistry.shared.sharing.copy(URL(fileURLWithPath: path).absoluteString)
    }

    func retryClose(in _: any HtmlPageSink) {}

    func close() {
        guard !closed else { return }
        closed = true
        review?.close()
        textView.cards?.close()
        prompt.end()
        visitTask?.cancel()
        load += 1
        paint += 1
        follower?.stop()
        indexing?.cancel()
        textView.onScroll = nil
        textView.onUserScroll = nil
        textView.body.onKey = nil
        textView.body.onFocus = nil
        textView.body.onUserInput = nil
        textView.body.onCancel = nil
        textView.body.onSubmit = nil
        textView.body.onLine = nil
    }

    /// openWeb asks before a web address goes to the browser.
    func openWeb(_ url: URL) {
        if onScreen { prompt.ask(url, over: textView) }
    }

    func toggleWrap() {
        guard !markdown else { return }
        let wrapped = !textView.wrapped
        textView.setWrap(wrapped)
        bar.wrapped = wrapped
        sink?.setTextWrap(id, wrapped: wrapped)
    }

    // the page shows the model's expand once a rebuild lays it out, which apply starts
    func toggleExpand() {
        sink?.setTextExpand(id, expanded: !overlay.textExpand)
    }
}

// MARK: - search

extension NativeTextPage {
    /// typed takes the field's text, cut to `TextSearch.maxQuery` UTF-16 units as the web field cuts it; the model's
    /// echo of the revision it returns is ignored, so newer typing is never overwritten.
    func typed(_ value: String) {
        let capped = Self.capped(value)
        bar.query = capped
        guard capped != query else { return }
        query = capped
        if let revision = sink?.setTextSearch(id, query: capped) { searchRevision = revision }
        run()
    }

    static func capped(_ value: String) -> String {
        let text = value as NSString
        guard text.length > TextSearch.maxQuery else { return value }
        return text.substring(to: text.rangeOfComposedCharacterSequence(at: TextSearch.maxQuery).location)
    }

    // a query set by a control command replaces the field; one the field's own typing or a step already moved past is
    // dropped, so it never overwrites newer typing
    private func takeQuery(_ value: String, revision: Int) {
        guard revision > searchRevision else { return }
        searchRevision = revision
        if value.isEmpty { hideSearch() } else { textView.findShown = true }
        guard value != query else { return reportSearch() }
        query = value
        bar.query = value
        run()
    }

    /// closeSearch empties and hides Find, as Esc or ⌘F does, the keys going back to the text when Find held them.
    func closeSearch() {
        typed("")
        hideSearch()
    }

    var findHoldsFocus: Bool { (textView.window?.firstResponder as? NSView)?.isDescendant(of: findHost) == true }

    /// hideSearch hides Find, the keys going back to the text when Find held them.
    func hideSearch() {
        let held = findHoldsFocus
        textView.findShown = false
        if held { textView.window?.makeFirstResponder(focusView) }
    }

    private func run() {
        guard let shown else { return paintBar() }
        found = matches(in: shown.document)
        foundIn = shown.load
        currentMatch = pick()
        paintMatches()
        paintBar()
        if !following { revealMatch() }
        reportSearch()
    }

    // a fresh query starts at the first match at or below the view's top, or at the last one on a following page
    func pick() -> Int? {
        let count = found.matches.count
        guard count > 0 else { return nil }
        if following { return count - 1 }
        let first = found.firstMatch(atOrAfter: folds.full(textView.firstUncovered))
        return first < count ? first : 0
    }

    /// jump moves to the next or previous match, pausing a following log first.
    func jump(forward: Bool) {
        let count = found.matches.count
        guard count > 0 else { return }
        if following { setFollowing(false) }
        let next = currentMatch.map { ($0 + (forward ? 1 : count - 1)) % count } ?? 0
        currentMatch = next
        paintMatches()
        paintBar()
        revealMatch()
        reportSearch()
    }

    func reportSearch() {
        sink?.setTextSearchReport(id, revision: searchRevision, query: query, matches: found.matches.count,
                                  current: currentMatch.map { $0 + 1 } ?? 0)
    }
}

// MARK: - control steps

extension NativeTextPage: TextPageSteps {
    func step(forward: Bool, query: String, revision: Int) async -> Result<(matches: Int, current: Int), TextSearchFailure> {
        guard !busy, document != nil else { return .failure(.notLoaded) }
        takeQuery(query, revision: revision)
        jump(forward: forward)
        return .success((found.matches.count, currentMatch.map { $0 + 1 } ?? 0))
    }

    func stepChange(forward: Bool) async -> Result<TextChanges, TextChangesFailure> {
        guard !busy, document != nil else { return .failure(.notLoaded) }
        guard !blocks.isEmpty else { return .failure(.noChanges) }
        guard review?.leave() != false else { return .failure(.unsaved) }
        moveChange(forward: forward)
        return .success(TextChanges(count: blocks.count, current: (change ?? 0) + 1))
    }

    func goFile(_ target: String) async -> Result<TextFiles, TextChangesFailure> {
        guard !busy, document != nil else { return .failure(.notLoaded) }
        let load = load
        if sections == nil { await indexing?.value }
        guard load == self.load, !busy, !closed else { return .failure(.notLoaded) }
        // a number is a file's place in the list only when it is all ASCII digits, as text.js reads it
        let number = target.allSatisfy { $0.isASCII && $0.isNumber } ? Int(target) : nil
        let index = number.map { $0 - 1 } ?? sections?.firstIndex { $0.path == target }
        guard let sections, let index, sections.indices.contains(index) else {
            return .failure(markdown ? .noHeading(target) : .noFile(target))
        }
        guard review?.leave() != false else { return .failure(.unsaved) }
        closeFiles(refocus: textView.listHoldsFocus)
        go(to: index)
        return .success(TextFiles(count: sections.count, current: index + 1, path: sections[index].path))
    }
}

// MARK: - changes

extension NativeTextPage {
    var blocks: [ClosedRange<Int>] { shown?.document.diff?.changes ?? [] }

    /// moveChange moves to the next or previous change: on from the current one while it is in view or the view stays
    /// where a file pick left it, from the view's top otherwise, so a step never jumps back above what is shown.
    func moveChange(forward: Bool) {
        if diff != nil { return stepDiffChange(forward: forward) }
        let count = blocks.count
        guard count > 0 else { return }
        let area = textView.visibleArea
        let origin = change.map { visible(blocks[$0], in: area) || entered == area.minY } ?? false
        entered = nil
        if origin, let change {
            self.change = (change + (forward ? 1 : count - 1)) % count
        } else {
            let below = textView.firstIndex(of: count, below: area.minY.nextDown, near: textView.edgeLine, line: { blocks[$0].lowerBound },
                                            top: { textView.rowTop(blocks[$0].lowerBound) }) ?? count
            change = (forward ? below : below + count - 1) % count
        }
        guard let change else { return }
        let rows = blocks[change]
        textView.setChange(rows)
        let start = textView.rowTop(rows.lowerBound)
        if start < area.minY || start + theme.lineHeight > area.maxY {
            textView.settle(rows.lowerBound)
            textView.scroll(toY: textView.rowTop(rows.lowerBound) - area.height / 3)
        }
        paintBar()
        reportChanges()
        followFile(row: rows.lowerBound)
        review?.follow(rows.lowerBound)
    }

    private func visible(_ rows: ClosedRange<Int>, in area: NSRect) -> Bool {
        // a card between the lines of a change is no part of it
        textView.pieces(rows).contains { $0.upperBound > area.minY && $0.lowerBound < area.maxY }
    }

    func reportChanges() {
        guard reportsCurrent else { return }
        sink?.setTextChangesReport(id, changes: TextChanges(count: blocks.count, current: (change ?? -1) + 1))
    }
}

// MARK: - files

extension NativeTextPage {
    /// listsParts is true for a page with a list to jump through: a patch's files or a markdown page's headings.
    var listsParts: Bool { document?.isDiff == true && document?.changes == nil || markdown }

    // a markdown page's headings are its files, known once its document is laid out; a page with none clears the report
    private func installHeadings(_ document: NativeTextDocument) {
        guard let headings = document.markdown?.headings else { return }
        sections = headings.map { DiffSection(path: $0.text, line: document.lines.line(at: $0.location)) }
        guard !headings.isEmpty else { return sink?.setTextFilesReport(id, files: nil) ?? () }
        trackFile()
    }

    /// moveHeading steps to the next or previous heading: on from the one a pick or step left while the view stays
    /// there, so headings that all fit the last screen still step, from the view's top otherwise.
    func moveHeading(forward: Bool) {
        guard let sections, !sections.isEmpty else { return }
        let count = sections.count
        let top = textView.visibleArea.minY
        let next: Int
        if let pin, pin == top {
            next = (file + (forward ? 1 : count - 1)) % count
        } else if forward {
            next = firstHeader(below: top + 1) ?? 0
        } else {
            next = ((firstHeader(below: (top - 1).nextDown) ?? count) + count - 1) % count
        }
        go(to: next)
    }

    // a patch's files are indexed after the first paint, so a long patch shows before its file list exists
    private func startIndexing(_ document: NativeTextDocument) {
        guard document.isDiff, document.review == nil, document.changes == nil, sections == nil else { return }
        bar.file = (path: "indexing files…", place: "")
        let load = load
        indexing = Task { [weak self] in
            let sections = await Task.detached(priority: .utility) { TextPage.diffSections(in: document.plain) }.value
            guard let self, load == self.load, !closed, !Task.isCancelled else { return }
            self.sections = sections
            guard !sections.isEmpty else {
                bar.file = nil
                return closeFiles(refocus: textView.listHoldsFocus)
            }
            if let followRow {
                self.followRow = nil
                followFile(row: followRow)
            } else {
                showFile()
                trackFile()
            }
            if bar.listOpen { fillFiles() }
        }
    }

    // a markdown heading sits where a fragment link scrolls it: its text, not the spacing above it, below the top inset
    private func headerTop(_ index: Int) -> CGFloat {
        guard let sections else { return 0 }
        guard let start = headingStart(index) else { return textView.rowTop(sections[index].line) }
        return textView.rect(of: NSRange(location: folds.cover(start), length: 1)).minY - textView.body.margin
    }

    private func headerLine(_ index: Int) -> Int {
        headingStart(index).map { textView.line(at: folds.cover($0)) } ?? sections?[index].line ?? 0
    }

    private func firstHeader(below y: CGFloat) -> Int? {
        textView.firstIndex(of: sections?.count ?? 0, below: y, near: markdown ? textView.topLine : textView.edgeLine,
                            line: headerLine, top: headerTop)
    }

    // the file shown follows the view, unless a pick or step pinned it and the view has not moved since
    func trackFile() {
        guard !folding, diff == nil, let sections, !sections.isEmpty else { return }
        let area = textView.visibleArea
        if let pin, pin == area.minY { return }
        pin = nil
        var low = max(0, (firstHeader(below: area.minY + 1) ?? sections.count) - 1)
        // a heading in a closed section sits at that section's line, and is never the one in view
        while low > 0, inClosedSection(low) { low -= 1 }
        if inClosedSection(low) { low = sections.indices.first { !inClosedSection($0) } ?? low }
        let named = bar.file?.place.isEmpty == false
        guard bar.file == nil || low != file || named == inClosedSection(low) else { return }
        file = low
        showFile()
    }

    // the reports a read cleared stay clear while the outgoing document is still on screen; a markdown page reports
    // the document it shows, which a visit replaces only at its paint
    private var reportsCurrent: Bool { markdown ? shown != nil : shown?.load == load }

    // with every heading in a closed section none is in view, and the button only opens the list
    func showFile() {
        guard let sections, sections.indices.contains(file) else { return }
        if inClosedSection(file) {
            bar.file = (path: "Headings", place: "")
            sink?.setTextFilesReport(id, files: nil)
            return
        }
        bar.file = (path: sections[file].path, place: "\(file + 1)/\(sections.count)")
        guard reportsCurrent else { return }
        sink?.setTextFilesReport(id, files: TextFiles(count: sections.count, current: file + 1, path: sections[file].path))
    }

    private func pinFile(_ index: Int) {
        pin = textView.visibleArea.minY
        guard index != file || bar.file?.place.isEmpty != false else { return }
        file = index
        showFile()
    }

    // a step shows the file holding the change it reached; one taken while the index builds is pinned when it is done
    private func followFile(row: Int) {
        guard let sections else {
            followRow = row
            return
        }
        guard !sections.isEmpty else { return }
        pinFile(sections.lastIndex { $0.line <= row } ?? 0)
    }

    // a pick puts the file's header at the top and makes its first change current, the origin of the next step
    func go(to index: Int) {
        if diff != nil { return openFile(index) }
        guard let sections else { return }
        if let start = headingStart(index) { open(over: start..<(start + 1)) }
        let start = headerLine(index)
        let end = index + 1 < sections.count ? sections[index + 1].line : Int.max
        textView.settle(start)
        textView.scroll(toY: headerTop(index), x: 0)
        pinFile(index)
        change = blocks.firstIndex { $0.lowerBound >= start && $0.lowerBound < end }
        entered = textView.visibleArea.minY
        textView.setChange(change.map { blocks[$0] })
        paintBar()
        if !blocks.isEmpty || document?.isDiff == true { reportChanges() }
        review?.follow(start)
    }
}
