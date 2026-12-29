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
            if let review, review.editing != nil, !findHoldsFocus {
                review.model.cancelEditor()
                return true
            }
            if bar.filesFocused {
                bar.filesFocused = false
                return true
            }
            if textView.findShown {
                closeSearch()
                return true
            }
            if review?.leaveCard() == true { return true }
        }
        guard isReview else { return false }
        cancelReview()
        return true
    }

    func cancelReview() {
        if let review { return review.model.cancel() }
        // with its record gone nothing can answer the review, and only its page is left
        if overlay.source.reviewID.flatMap(ReviewRegistry.shared.entry) == nil { closePage?() }
    }

    // a review that cannot be read still opens, without its text, so the notes on it can be sent or thrown away
    private func loadReview() async -> Bool {
        guard !closed, let id = overlay.source.reviewID else { return false }
        if review?.readable == true { return true }
        guard let shown = await ShownReview.read(id, replica: replica?.review, for: review), !closed else { return false }
        if review?.readable == true { return true }
        review?.close()
        let review = NativeReview(shown.source, in: shown.holder, page: self)
        review.readable = shown.isReadable
        review.holdsWhole = replica?.review == nil
        self.review = review
        if let replica = replica?.review {
            replica.saveScreen = { [weak review] in review?.model.handOver() }
        } else {
            ReviewRegistry.shared.setScreen(review, of: id)
        }
        textView.cards?.close()
        textView.cards = NativeReviewLayout(view: textView, review: review)
        textView.body.onLine = { [weak review] in review?.clicked($0) }
        textView.body.onHover = { [weak review] in review?.hovered($0) }
        textView.body.onSubmit = { [weak review] in review?.submitKey($0) ?? false }
        if shown.source.review.kind == .diff {
            (review.whole, bar.whole, bar.wholeFits) = (shown.wholeFits, shown.wholeFits, shown.wholeFits)
            textView.body.onChange = { [weak review] in review?.clickedChange($0) }
            textView.body.onStrip = { [weak review] in review?.openStrip($0) }
        }
        if !shown.isReadable { review.fill() }
        return shown.isReadable
    }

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
                sink?.setHtmlLoadState(id, state: .failed, error: ReviewPageBridge.unreadable)
                return
            }
            raw = review.source.text
            await build(review.source.text, load: load, place: first ? .initial : .keep, read: true)
        }
    }

    /// reviewMarkdown lays the reviewed markdown out with the pictures copied when the review opened.
    func reviewMarkdown() async -> Result<NativeTextDocument, MarkdownDocumentRead.Failure> {
        guard await loadReview(), let source = review?.source, case .document(let lines, _) = source.content else { return .failure(.init(description: ReviewPageBridge.unreadable)) }
        let text = source.text, pictures = source.pictures.document
        return .success(await Task.detached(priority: .userInitiated) {
            var document = NativeTextDocument(markdown: NativeMarkdown.parse(text, positions: true),
                                              embedding: NativeReview.embed(pictures), links: false)
            document.places = ReviewPlaces(blocks: document.markdown?.sources ?? [], source: lines)
            return document
        }.value)
    }

    /// opened follows the first paint of a diff's text: its files are listed, and one kept on another machine is read again
    /// with its whole files.
    func opened(_ document: NativeTextDocument) {
        guard let diff = document.review, let review else { return }
        let isFirst = sections == nil
        sections = diff.files.map { DiffSection(path: $0.path, line: $0.lines.lowerBound) }
        guard !diff.files.isEmpty else { return }
        if isFirst { openFile(file) } else { showFile() }
        if review.whole, !review.holdsWhole { rebuildReview(reading: true) }
    }

    /// widenDiff lays a diff out again when one of `notes` is about lines it leaves out.
    func widenDiff(to notes: [ReviewAnchor]) {
        guard let review, bar.whole != nil, !busy, shown != nil else { return }
        let folded = notes.contains { note in
            review.file(of: note) == file && review.lines(of: note).map { rows in review.gaps.contains { $0.lines.overlaps(rows) } } == true
        }
        if folded { return redrawDiff() }
        guard notes.contains(where: { $0.lines != nil && !review.around.contains($0) && review.places.lines(of: $0) == nil }) else { return }
        rebuildReview(reading: review.holdsWhole ? nil : false)
    }

    /// rebuildReview lays a diff out again. `whole` is what to read again first of a review kept on another machine, nil when all
    /// that is needed is here.
    func rebuildReview(reading whole: Bool?) {
        guard let review, shown != nil else { return }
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
                    if whole {
                        (review.whole, bar.whole) = (false, false)
                        redrawDiff()
                    }
                    return review.model.report("The diff could not be read again")
                }
                review.source = source
                review.holdsWhole = whole
            }
            let layOut = review.layOut(expand: false)
            let document = await Task.detached(priority: .userInitiated, operation: layOut).value
            guard let self, load == self.load, !closed else { return }
            // a line on screen goes back to its height
            let top = textView.topLine, count = textView.lines.lineCount
            review.kept = (top..<max(top, count)).lazy.compactMap { line in review.anchor(shown: line).map { ($0, line - top) } }.first
            review.opened = IndexSet()
            currentMatch = nil
            install(document, load: load, place: .keep, read: true)
        }
    }

    // MARK: Size

    /// fitReviewPanel sizes the panel to `text` and its cards, 60 to 100 columns wide by the longest line.
    func fitReviewPanel(_ text: NSAttributedString) {
        guard let review, review.source.fit, text.length > 0 || !review.review.cards.isEmpty else { return }
        // a diff shows its open file alone
        let text = diff == nil ? text : textView.body.attributedString()
        let font = markdown ? NSFont.systemFont(ofSize: 15 * theme.scale) : theme.font
        let column = ("0" as NSString).size(withAttributes: [.font: font]).width
        // more than a screen of text fills the panel whatever comes after it
        let head = text.attributedSubstring(from: NSRange(location: 0, length: min(text.length, 20_000)))
        let longest = head.string.split(separator: "\n").map(\.count).max() ?? 0
        let inset = textView.body.textContainerInset
        let width = CGFloat(min(max(longest, 60), 100)) * column
        let storage = NSTextStorage(attributedString: head), layout = NSLayoutManager()
        layout.usesFontLeading = false
        let container = NativeTableContainer(size: NSSize(width: textView.wrapped ? width : .greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                                             isPage: false)
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let height = layout.usedRect(for: container).height + (textView.cards?.height(at: width) ?? 0) + 2 * inset.height
        // the least height still shows a line with its open editor
        // a markdown page's side margins grow with the panel, so they count at their least
        let sides = markdown ? 32 * theme.zoom : inset.width
        let beside = diff == nil ? textView.bounds.width - textView.visibleArea.width : textView.widthBeside(text: width + 2 * sides)
        fitPanel?(OverlayPointSize(width: Int((width + 2 * sides + beside).rounded(.up)), height: Int(max(height, 230 * theme.zoom).rounded(.up))))
    }
}

extension NativeReview {
    /// anchors are the places a diff shows the lines of, besides its changes.
    var anchors: Set<ReviewAnchor> { ReviewPage.anchors(model) }

    /// layOut is the work of laying the reviewed text or patch out, for a task off the main actor.
    func layOut(expand: Bool) -> @Sendable () -> NativeTextDocument {
        let text = source.text, path = review.path
        guard case .patch(let patch) = source.content else {
            return {
                var document = NativeTextDocument(text: text, path: path, log: false, expand: expand)
                // an escape sequence over a line break joins two lines, and every note below it would name another one
                if document.styled.hidesBreaks {
                    let shown = text.replacingOccurrences(of: "\u{1B}", with: "\u{241B}")
                    document = NativeTextDocument(text: shown, path: path, log: false, expand: expand)
                }
                document.places = ReviewPlaces(count: document.lines.lineCount, records: document.records)
                return document
            }
        }
        around = anchors
        let around = around, fits = source.wholeFits
        return { NativeTextDocument(review: ReviewDiff(fits ? patch : ReviewPatch(patch.view(around: Array(around))))) }
    }

    nonisolated static func embed(_ pictures: [String: Data]) -> MarkdownEmbedding {
        var embedding = MarkdownEmbedding()
        for (reference, data) in pictures.sorted(by: { $0.key < $1.key }) {
            embedding.add(MarkdownPage.Image(reference: reference, path: reference), (try? ImageProbe.probe(data, path: reference).get()).map { ($0, data) })
        }
        return embedding
    }
}
