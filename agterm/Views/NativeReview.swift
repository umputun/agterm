import AppKit
import SwiftUI
import agtermCore

/// NativeReview is a review on a native text page: it draws what its `ReviewModel` holds, a change by a command included,
/// and brings it the clicks and keys.
@MainActor
final class NativeReview {
    /// Stop is what the keys act on: a line of the text, a card with the choice in it, or a note.
    enum Stop: Equatable { case line(ReviewAnchor), card(String, choice: Int?), note(ReviewAnchor) }

    var source: ReviewSource
    let model: ReviewModel
    weak var page: NativeTextPage?
    private(set) var editorBox: AskEditorBox?
    var stop: Stop?
    /// notesHidden leaves the cards and notes out of the text.
    var notesHidden = false
    private var closed = false
    private(set) var places = ReviewPlaces(count: 0)
    private var lines = TextLineIndex("")
    /// whole shows a diff's whole files.
    var whole = false
    /// holdsWhole is whether `source` has the whole files of a diff.
    var holdsWhole = true
    /// around is the places whose lines the diff on the page was built to hold.
    var around: Set<ReviewAnchor> = []
    /// readable is false when the reviewed text is gone from the disk.
    var readable = true
    /// ready is true once a document is on the page.
    private var ready = false
    /// choices are where each card's choices sit in it.
    var choices: [String: [Int: CGRect]] = [:]
    private var texts: [String: (theme: NativeTextTheme, prose: Bool, text: NSAttributedString)] = [:]
    private var parsed: [String: NativeMarkdown] = [:]

    var review: Review { source.review }
    var draft: ReviewDraft { model.draft }
    var view: NativeTextView? { page?.textView }
    /// editing is the item with the open editor.
    var editing: NativeReviewItem.Key? { model.editor?.target }

    init(_ source: ReviewSource, in holder: any ReviewHolder, page: NativeTextPage) {
        self.source = source
        model = ReviewModel(source.review, in: holder)
        self.page = page
        model.onChange = { [weak self] in
            self?.fill()
            self?.page?.refillReviewList()
        }
        model.onEditorClosed = { [weak self] in self?.editorClosed($0) }
        model.onEnd = { [weak page] outcome, done in page?.endReview?(outcome, done) }
        model.onLeave = { [weak page] in page?.closePage?() }
    }

    func close() {
        guard !closed else { return }
        model.close()
        closed = true
        ReviewRegistry.shared.removeScreen(self, of: review.id)
        editorBox = nil
    }

    /// saveAgain retries what the disk refused.
    func saveAgain() { model.saveAgain(places.fileAnchor(at: 0) ?? ReviewAnchor()) }

    // MARK: Editor

    /// write opens an item's text for editing, or gives the keyboard back to the editor already open.
    func write(_ target: NativeReviewItem.Key) {
        guard model.open(target) else {
            fill()
            return focusEditor()
        }
        let box = AskEditorBox(askID: "review")
        var wantsFocus = true
        box.onAttach = { [weak self, weak box] in
            guard let self, let box, editorBox === box, wantsFocus else { return }
            wantsFocus = false
            focusEditor()
            reveal(target)
        }
        editorBox = box
        switch target {
        case .card(let id): stop = .card(id, choice: nil)
        case .note(let anchor): stop = .note(anchor)
        }
        fill()
        reveal(target)
    }

    /// focusEditor gives the open editor the keyboard.
    func focusEditor() {
        guard let target = editorBox?.focusTarget as? NSTextView, let window = target.window,
              !GhosttySurfaceView.paletteOwnsFocus(in: window) else { return }
        page?.fieldFocused()
        guard window.firstResponder !== target else { return }
        window.makeFirstResponder(target)
        target.setSelectedRange(NSRange(location: (target.string as NSString).length, length: 0))
    }

    func typed(_ text: String) {
        guard let editor = model.editor, editor.text != text else { return }
        model.typed(text)
        page?.textView.body.onUserInput?()
        fill()
        reveal(editor.target)
    }

    private func editorClosed(_ target: NativeReviewItem.Key) {
        let held = editorBox?.owns(view?.window?.firstResponder) == true
        editorBox = nil
        // a note left empty is gone, and its line is current again
        if case .note(let anchor) = target, stop == .note(anchor), model.saved(target).text.isEmpty {
            stop = anchor.lines == nil ? firstLine(from: view?.topLine ?? 0) : .line(anchor)
        }
        if held { focusPage() }
        fill()
    }

    /// save keeps what is typed and closes the editor, if one is open. Text the draft refused stays in the open editor.
    @discardableResult
    func save() -> Bool {
        guard model.save() else {
            fill()
            focusEditor()
            return false
        }
        return true
    }

    func editorKey(_ key: AskKey) {
        switch key {
        case .activate: save()
        case .cancel: model.cancelEditor()
        default: break
        }
    }

    // MARK: Choices

    /// choose is a click or Space on choice `index` of `card`.
    func choose(_ index: Int, of card: ReviewCard) {
        guard model.choose(index, of: card) else {
            fill()
            return focusEditor()
        }
        if editing == nil { focusPage() }
        stop = .card(card.id, choice: index)
        fill()
    }

    func focusPage() {
        guard let view, let window = view.window, !GhosttySurfaceView.paletteOwnsFocus(in: window) else { return }
        window.makeFirstResponder(view.body)
    }

    // MARK: Ending

    static func isSubmit(_ event: NSEvent) -> Bool {
        [36, 76].contains(event.keyCode) && event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command
    }

    /// submitKey is ⌘↵ on the page: it saves an open editor, and otherwise submits, asked for twice once there is
    /// anything to send.
    func submitKey(_ event: NSEvent) -> Bool {
        guard Self.isSubmit(event) else { return false }
        if event.isARepeat { return true }
        if editing != nil { save() } else { submit(asks: true) }
        return true
    }

    /// submit sends the answer, or shows which questions still hold it back.
    func submit(asks: Bool = false) {
        switch model.submit(asks: asks) {
        case .unsaved:
            fill()
            focusEditor()
        case .unanswered:
            notesHidden = false
            fill()
            if let first = order.first(where: { model.missing.contains($0.cardID ?? "") })?.cardID, let card = review.card(first) { open(card) }
        case .asked, .sent: break
        }
    }

    // MARK: Drawing

    /// take follows the document about to be shown, whose lines the places are counted in.
    func take(_ document: NativeTextDocument) {
        places = document.places ?? ReviewPlaces(count: document.lines.lineCount)
        lines = document.lines
        ready = true
        view?.numbers = document.isDiff ? ({ [places] in places.anchor(at: $0)?.lines?.first }, places.largestLine) : nil
    }

    /// fill draws the draft as it stands. `keepingPlace` is false while the page sets a new text, which it places itself.
    func fill(keepingPlace: Bool = true) {
        guard !closed else { return }
        // with its text gone the notes on it still count
        if !readable { fillBar() }
        guard ready, let page, let view else { return }
        if stop == nil { stop = firstLine(from: 0) }
        let items = items(page)
        order = items.map(\.item.id)
        spots = Dictionary(uniqueKeysWithValues: items.map { ($0.item.id, $0.spot) })
        view.cards?.show(items, keepingPlace: keepingPlace)
        drawStop()
        fillBar()
        if keepingPlace { page.widenDiff(to: draft.notes.map(\.anchor)) }
    }

    /// order is the items as they follow each other in the text; spots is where each is.
    private(set) var order: [NativeReviewItem.Key] = []
    private(set) var spots: [NativeReviewItem.Key: NativeReviewLayout.Spot] = [:]

    func drawStop() {
        guard case .line(let anchor) = stop, let rows = places.lines(of: anchor), let first = shown(rows.lowerBound),
              let last = shown(rows.upperBound) else {
            view?.cursor = nil
            return
        }
        view?.cursor = first...last
    }

    private func items(_ page: NativeTextPage) -> [(item: NativeReviewItem, spot: NativeReviewLayout.Spot)] {
        var found: [(item: NativeReviewItem, spot: NativeReviewLayout.Spot)] = []
        func add(_ id: NativeReviewItem.Key, _ anchor: ReviewAnchor, tone: NativeReviewItem.Tone, card: ReviewCard?) {
            let editing = model.editor.flatMap { $0.target == id ? $0.text : nil }
            guard !notesHidden || editing != nil else { return }
            var item = NativeReviewItem(id: id, tone: tone, place: label(of: anchor, isNote: card == nil), theme: page.theme, prose: page.markdown)
            item.card = card
            item.reply = model.shown(id)
            item.editing = editing
            item.saved = !item.reply.text.isEmpty
            item.isMissing = card.map { model.missing.contains($0.id) } ?? false
            switch (stop, id) {
            case (.card(let current, let choice), .card(let own)) where current == own: (item.isCurrent, item.choice) = (true, choice)
            case (.note(let current), .note(let own)) where current == own: item.isCurrent = true
            default: break
            }
            found.append((item, spot(of: anchor)))
        }
        for card in review.cards {
            let tone: NativeReviewItem.Tone = switch card.kind {
            case .question: .question
            case .remark: .remark
            case .change: .change
            }
            add(.card(card.id), card.anchor, tone: tone, card: card)
        }
        for note in draft.notes { add(.note(note.anchor), note.anchor, tone: .note, card: nil) }
        if case .note(let anchor) = editing, draft.note(at: anchor) == nil { add(.note(anchor), anchor, tone: .note, card: nil) }
        return found.enumerated().sorted { ($0.element.spot.position, $0.offset) < ($1.element.spot.position, $1.offset) }.map(\.element)
    }

    private func spot(of anchor: ReviewAnchor) -> NativeReviewLayout.Spot {
        guard let found = places.lines(of: anchor) else { return .top }
        let rows = places.group(of: found.upperBound)
        guard let first = shown(rows.lowerBound), let last = shown(rows.upperBound) else { return .hidden }
        return .below(first...last)
    }

    // nil when sitting under its line says it all
    private func label(of anchor: ReviewAnchor, isNote: Bool) -> String? {
        if let found = places.lines(of: anchor), places.anchor(at: found.upperBound) == anchor { return nil }
        return anchor.label(isNote: isNote)
    }

    private func fillBar() { page?.bar.review = model.status }

    // MARK: Lines

    /// shown is where whole-text line `line` is on screen, nil in a closed section.
    func shown(_ line: Int) -> Int? {
        guard let page, let view, lines.starts.indices.contains(line) else { return nil }
        guard !page.folds.hidden.isEmpty else { return line }
        return page.folds.shown(lines.starts[line]).map(view.line)
    }

    /// anchor is what a note on line `line` of the screen is about, nil when it is no part of the source.
    func anchor(shown line: Int) -> ReviewAnchor? {
        guard let page, let view, view.lines.starts.indices.contains(line) else { return nil }
        return places.anchor(at: full(line, page, view))
    }

    func full(_ line: Int, _ page: NativeTextPage, _ view: NativeTextView) -> Int {
        page.folds.hidden.isEmpty ? line : lines.line(at: page.folds.full(view.lines.starts[line]))
    }

    /// firstLine is the first line from `line` down a note can go on.
    func firstLine(from line: Int) -> Stop? {
        guard let view else { return nil }
        for line in max(0, line)..<max(0, line, view.lines.lineCount) {
            if let anchor = anchor(shown: line) { return .line(anchor) }
        }
        return nil
    }

    /// clicked is a click on line `line` of the text.
    func clicked(_ line: Int) {
        guard editing == nil else { return focusEditor() }
        guard let anchor = anchor(shown: line) else { return }
        write(.note(anchor))
    }

    /// reveal scrolls an item into view, opening the closed section around it.
    func reveal(_ id: NativeReviewItem.Key) {
        guard let page, let view, let cards = view.cards else { return }
        if spots[id] == .hidden, let rows = places.lines(of: anchor(of: id)) {
            let start = lines.starts[rows.upperBound]
            page.open(over: start..<(start + 1))
        }
        guard var frame = cards.frame(of: id) else { return }
        if !view.visibleArea.contains(frame), case .below(let rows) = spots[id] {
            view.settle(rows.upperBound)
            frame = cards.frame(of: id) ?? frame
        }
        // in a card taller than the view the editor or the choice is what has to show
        if !view.fits(frame) {
            if editing == id, let field = editorBox?.view {
                let top = field.convert(field.bounds, to: view.body).minY
                frame = NSRect(x: frame.minX, y: top, width: frame.width, height: frame.maxY - top)
            } else if case .card(let card, let choice?) = stop, id == .card(card), let rect = choices[card]?[choice] {
                frame = rect.offsetBy(dx: frame.minX, dy: frame.minY)
            }
        }
        view.reveal(frame)
        cards.place()
    }

    func anchor(of id: NativeReviewItem.Key) -> ReviewAnchor {
        switch id {
        case .note(let anchor): anchor
        case .card(let card): review.card(card)?.anchor ?? ReviewAnchor()
        }
    }

    // MARK: Card texts

    /// text is a card's markdown drawn in the page's theme.
    func text(of card: ReviewCard) -> NSAttributedString {
        guard let page else { return NSAttributedString() }
        let theme = page.theme, prose = page.markdown
        if let cached = texts[card.id], cached.theme == theme, cached.prose == prose { return cached.text }
        let face = prose ? NSFont.systemFont(ofSize: 14 * theme.scale) : theme.font
        var text = markdown(of: card).render(theme, face: face)
        // a text markdown draws nothing for is shown as written
        if text.string.allSatisfy(\.isWhitespace) {
            text = NSAttributedString(string: card.text, attributes: [.font: face, .foregroundColor: theme.textColor])
        }
        texts[card.id] = (theme, prose, text)
        return text
    }

    private func markdown(of card: ReviewCard) -> NativeMarkdown {
        if let laid = parsed[card.id] { return laid }
        // a link to a picture shows it, as an image does
        let text = card.text.replacing(/(^|[^!])(\[[^\]]*\]\(<?([^)>\s]+)>?(?:\s+"[^"]*")?\))/) { match in
            picture(String(match.3)) == nil ? String(match.0) : "\(match.1)!\(match.2)"
        }
        let laid = NativeMarkdown(NativeMarkdown.parse(text), embedding: Self.embed(source.pictures.cards), links: false, keepsBreaks: true)
        parsed[card.id] = laid
        return laid
    }

    private func picture(_ reference: String) -> Data? { source.pictures.cards[reference.removingPercentEncoding ?? reference] }

    /// inline is a choice's label or description with its inline markdown.
    func inline(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }

    func pictures(in option: ReviewCard.Option) -> [NSImage] {
        (option.label + " " + option.description).matches(of: /\]\(<?([^)>\s]+)/).compactMap { picture(String($0.1)).flatMap(NSImage.init(data:)) }
    }

    func follow(_ index: Int, in card: ReviewCard) {
        if case .web(let url) = markdown(of: card).link(index) { page?.openWeb(url) }
    }

    func open(_ url: URL) {
        if case .web(let url) = MarkdownLink(url.relativeString, links: false) { page?.openWeb(url) }
    }

    /// pass hands a key pressed in a card's text to the page.
    func pass(_ event: NSEvent) {
        guard let body = view?.body else { return }
        if !submitKey(event) { body.keyDown(with: event) }
    }
}

private extension NativeReviewItem.Key {
    var cardID: String? { if case .card(let id) = self { id } else { nil } }
}

private extension NativeReviewLayout.Spot {
    var position: Int {
        switch self {
        case .top: -1
        case .below(let rows): rows.upperBound
        case .hidden: .max
        }
    }
}

extension NativeReview: ReviewScreen {
    var name: String { "this Mac" }

    func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) {
        guard model.store() else {
            fill()
            return done(.refused(model.problem ?? "the review took no change"))
        }
        done(ReviewRegistry.shared.saveAgain(review.id) ? .saved : .unsaved)
    }

    func resume() {}

    func part() async {
        if !closed, model.handOver() != nil { ReviewRegistry.shared.noteLoss(review.id) }
        close()
    }
}
