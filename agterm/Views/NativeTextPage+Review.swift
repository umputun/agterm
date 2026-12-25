import AppKit
import agtermCore

// MARK: - review

extension NativeTextPage {
    var isReview: Bool { overlay.source.reviewID != nil }

    /// stepBack closes the innermost thing open on the page: the list, Find while it holds the keyboard, a note's editor,
    /// Find, and at last a review, which asks first when it holds anything. False when only the page itself is left to close.
    func stepBack() -> Bool {
        if textView.body.pageHidden?() != true {
            if bar.listOpen {
                closeFiles(refocus: true)
                return true
            }
            if let review, review.editor != nil, !findHoldsFocus {
                review.cancelEditor()
                return true
            }
            if textView.findShown {
                closeSearch()
                return true
            }
        }
        guard isReview else { return false }
        cancelReview()
        return true
    }

    func cancelReview() {
        if let review { return review.cancel() }
        // with its record gone nothing can answer the review, and only its page is left
        if overlay.source.reviewID.flatMap(ReviewRegistry.shared.entry) == nil { closePage?() }
    }

    // a review that cannot be read still opens, without its text, so the notes on it can be sent or thrown away
    private func loadReview() async -> Bool {
        guard let id = overlay.source.reviewID else { return false }
        if review?.readable == true { return true }
        let holder: any ReviewHolder, record: Review, source: ReviewSource?, wholeFits: Bool
        if let replica = replica?.review {
            try? await replica.load()
            if review?.readable == true { return true }
            guard !closed, let state = replica.state else { return false }
            (holder, record, source, wholeFits) = (replica, state.review, replica.source, state.wholeFits)
        } else {
            guard let entry = ReviewRegistry.shared.entry(id) else { return false }
            source = ReviewRegistry.shared.source(id)
            (holder, record, wholeFits) = (LocalReview(id), entry.review, source?.wholeFits == true)
        }
        review?.close()
        let review = NativeReview(source ?? ReviewSource(review: record, text: "", content: .document("", blocks: false)), in: holder, page: self)
        review.readable = source != nil
        review.holdsWhole = replica?.review == nil
        self.review = review
        if let replica = replica?.review {
            replica.saveScreen = { [weak review] in review?.handOver() }
        } else {
            ReviewRegistry.shared.setScreen(review, of: id)
        }
        textView.cards?.close()
        textView.cards = NativeReviewLayout(view: textView, review: review)
        textView.body.onLine = { [weak review] in review?.clicked($0) }
        textView.body.onSubmit = { [weak review] in review?.submitKey($0) ?? false }
        if record.kind == .diff {
            bar.whole = false
            bar.wholeFits = wholeFits
        }
        return source != nil
    }

    private static let unreadable = "The reviewed text cannot be read"

    /// readReview shows the text the review was opened with, which no reload changes.
    func readReview() {
        load += 1
        busy = true
        let load = load, first = shown == nil
        Task { [weak self] in
            guard let self, load == self.load, !closed else { return }
            sink?.setHtmlPage(id, HtmlPageInfo(page: path, title: nil, canGoBack: false, canGoForward: false))
            sink?.setTextChangesReport(id, changes: nil)
            sink?.setTextFilesReport(id, files: nil)
            let found = await loadReview()
            guard load == self.load, !closed else { return }
            guard found, let review else {
                sink?.setHtmlLoadState(id, state: .failed, error: Self.unreadable)
                return
            }
            raw = review.source.text
            await build(review.source.text, load: load, place: first ? .initial : .keep, read: true)
        }
    }

    /// reviewMarkdown lays the reviewed markdown out with the pictures copied when the review opened.
    func reviewMarkdown() async -> Result<NativeTextDocument, MarkdownDocumentRead.Failure> {
        guard await loadReview(), let source = review?.source, case .document(let lines, _) = source.content else { return .failure(.init(description: Self.unreadable)) }
        let text = source.text, pictures = source.pictures.document
        return .success(await Task.detached(priority: .userInitiated) {
            var document = NativeTextDocument(markdown: NativeMarkdown.parse(text, positions: true),
                                              embedding: NativeReview.embed(pictures), links: false)
            document.places = ReviewPlaces(blocks: document.markdown?.sources ?? [], source: lines)
            return document
        }.value)
    }

    /// toggleWhole switches a diff between its changes and whole files, the line at the top staying there.
    func toggleWhole() {
        guard let review, bar.wholeFits, bar.whole != nil, !busy else { return }
        review.whole.toggle()
        bar.whole = review.whole
        rebuildReview(reading: review.whole && !review.holdsWhole ? true : nil)
    }

    /// widenDiff lays a diff out again when one of `notes` is about lines it leaves out.
    func widenDiff(to notes: [ReviewAnchor]) {
        guard let review, bar.whole == false, !busy, shown != nil,
              notes.contains(where: { !review.around.contains($0) && review.places.lines(of: $0) == nil }) else { return }
        rebuildReview(reading: review.holdsWhole ? nil : false)
    }

    // `whole` is what to read again first of a review kept on another machine, nil when all that is needed is here
    private func rebuildReview(reading whole: Bool?) {
        guard let review, shown != nil else { return }
        let top = textView.topLine, bottom = textView.bottomLine, before = review.places, count = textView.lines.lineCount
        load += 1
        busy = true
        // counted as laid out already, so a failed read is not tried again by every redraw
        review.around = review.anchors
        let load = load, replica = replica?.review
        Task { [weak self] in
            if let whole, let replica {
                let read = (try? await replica.loadText(whole: whole)) != nil
                guard let self, load == self.load, !closed else { return }
                guard read, let source = replica.source else {
                    busy = false
                    if whole { (review.whole, bar.whole) = (false, false) }
                    return review.report("The diff could not be read again")
                }
                review.source = source
                review.holdsWhole = whole
            }
            let layOut = review.layOut(expand: false)
            let document = await Task.detached(priority: .userInitiated, operation: layOut).value
            guard let self, load == self.load, !closed else { return }
            func kept(_ line: Int) -> Int? { before.anchor(at: line).flatMap { document.places?.lines(of: $0)?.lowerBound } }
            var place = NativeTextView.Place.line(0)
            // a line on screen goes back to its height; with none left, the nearest one still shown goes to the top
            if let line = (top...max(top, bottom)).first(where: { kept($0) != nil }), let now = kept(line) {
                place = .line(max(0, now - (line - top)))
            } else if let now = (bottom..<max(bottom, count)).lazy.compactMap(kept).first ?? (0..<top).reversed().lazy.compactMap(kept).first {
                place = .line(now)
            }
            currentMatch = nil
            install(document, load: load, place: place, read: true)
        }
    }

    // MARK: Size

    /// fitReviewPanel sizes the panel to `text` and its cards, 60 to 100 columns wide by the longest line.
    func fitReviewPanel(_ text: NSAttributedString) {
        guard let review, review.source.fit, text.length > 0 else { return }
        let font = markdown ? NSFont.systemFont(ofSize: 15 * theme.scale) : theme.font
        let column = ("0" as NSString).size(withAttributes: [.font: font]).width
        // more than a screen of text fills the panel whatever comes after it
        let head = text.attributedSubstring(from: NSRange(location: 0, length: min(text.length, 20_000)))
        let longest = head.string.split(separator: "\n").map(\.count).max() ?? 0
        let inset = textView.body.textContainerInset, gutter = textView.bounds.width - textView.visibleArea.width
        let width = CGFloat(min(max(longest, 60), 100)) * column
        let storage = NSTextStorage(attributedString: head), layout = NSLayoutManager()
        layout.usesFontLeading = false
        let container = NSTextContainer(size: NSSize(width: textView.wrapped ? width : .greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let height = layout.usedRect(for: container).height + (textView.cards?.height(at: width) ?? 0) + 2 * inset.height
        // a markdown page's side margins grow with the panel, so they count at their least
        let sides = markdown ? 32 * theme.zoom : inset.width
        fitPanel?(OverlayPointSize(width: Int((width + 2 * sides + gutter).rounded(.up)), height: Int(height.rounded(.up))))
    }
}

extension NativeReview {
    /// anchors are the places a diff shows the lines of, besides its changes.
    var anchors: Set<ReviewAnchor> {
        var found = Set(review.cards.map(\.anchor) + draft.notes.map(\.anchor))
        if case .note(let anchor) = editing { found.insert(anchor) }
        return found
    }

    /// layOut is the work of laying the reviewed text or patch out, for a task off the main actor.
    func layOut(expand: Bool) -> @Sendable () -> NativeTextDocument {
        let text = source.text, path = review.path
        guard case .patch(let patch) = source.content else {
            return {
                var document = NativeTextDocument(text: text, path: path, log: false, expand: expand)
                document.places = ReviewPlaces(count: document.lines.lineCount, records: document.records)
                return document
            }
        }
        around = anchors
        let around = around, whole = whole
        return {
            let shown = whole ? patch.text : patch.view(around: Array(around))
            let patch = whole ? patch : ReviewPatch(shown)
            var document = NativeTextDocument(text: shown, path: "review.diff", log: false, expand: false, languages: patch.languages)
            document.places = ReviewPlaces(patch: patch)
            return document
        }
    }

    nonisolated static func embed(_ pictures: [String: Data]) -> MarkdownEmbedding {
        var embedding = MarkdownEmbedding()
        for (reference, data) in pictures.sorted(by: { $0.key < $1.key }) {
            embedding.add(MarkdownPage.Image(reference: reference, path: reference), (try? ImageProbe.probe(data, path: reference).get()).map { ($0, data) })
        }
        return embedding
    }
}
