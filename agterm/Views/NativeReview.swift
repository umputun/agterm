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
    var stop: Stop? { didSet { pointed = nil } }
    /// pointed is the line under the pointer while the keys are in a card.
    var pointed: ReviewAnchor?
    /// place is what the page shows of a folder review, whose cards and notes are shared by the pages of its files; nil for
    /// a review of its own.
    let place: FolderReviewPlace?
    private var hidesNotes = false
    /// notesHidden leaves the cards and notes out of the text.
    var notesHidden: Bool {
        get { place?.review.notesHidden ?? hidesNotes }
        set { if let place { place.review.notesHidden = newValue } else { hidesNotes = newValue } }
    }
    private var closed = false
    private(set) var places = ReviewPlaces(count: 0) { didSet { found = [:] } }
    // looked up for every card at every key
    private var found: [ReviewAnchor: ClosedRange<Int>?] = [:]
    private var lines = TextLineIndex("")
    /// whole shows a diff's whole files.
    var whole = false
    /// holdsWhole is whether `source` has the whole files of a diff.
    var holdsWhole = true
    /// around is the places whose lines the diff on the page was built to hold.
    var around: Set<ReviewAnchor> = []
    /// diff is a diff on the page, gaps what its open file leaves out, and opened the lines shown again by a click.
    private(set) var diff: ReviewDiff?
    var gaps: [ReviewDiff.Gap] = []
    var opened = IndexSet()
    /// colored are the files whose highlighted text the page keeps.
    var colored: Set<Int> = []
    /// kept is a line to put back where it was, `above` lines below the top, once the text is laid out again.
    var kept: (anchor: ReviewAnchor, above: Int)?
    /// readable is false when the reviewed text is gone from the disk.
    var readable = true
    /// ready is true once a document is on the page.
    private var ready = false
    /// choices are where each card's choices sit in it.
    var choices: [String: [Int: CGRect]] = [:]
    private var texts: [String: (theme: NativeTextTheme, text: NSAttributedString)] = [:]
    private var parsed: [String: NativeMarkdown] = [:]

    var review: Review { source.review }
    var draft: ReviewDraft { model.draft }
    var view: NativeTextView? { page?.textView }
    /// editing is the item with the open editor.
    var editing: NativeReviewItem.Key? { model.editor?.target }

    init(_ source: ReviewSource, in holder: any ReviewHolder, page: NativeTextPage) {
        self.source = source
        model = ReviewModel(source.review, in: holder)
        place = nil
        self.page = page
        model.onChange = { [weak self] in
            self?.fill()
            self?.page?.refillReviewList()
        }
        model.onEditorClosed = { [weak self] in self?.editorClosed($0) }
        model.onEnd = { [weak page] exit, done in page?.closeReview?(exit, done) }
        model.onLeave = { [weak page] in page?.closePage?() }
    }

    /// init draws what `place` names of a folder review, whose model the review of the folder closes.
    init(_ place: FolderReviewPlace, page: NativeTextPage) {
        source = place.review.source
        model = place.review.model
        self.place = place
        self.page = page
        fillBar()
    }

    /// changed follows a change of a folder review's model.
    func changed() {
        // the review itself opened the editor again, on text it took and then refused
        if let editing, editorBox == nil, draws(editing) { showEditor(editing) } else { fill() }
        page?.refillReviewList()
    }

    /// draws is whether `id` is about the file on this page.
    func draws(_ id: NativeReviewItem.Key) -> Bool { place == nil || place?.noted == anchor(of: id).path }

    func close() {
        guard !closed else { return }
        guard place == nil else {
            closed = true
            editorBox = nil
            return
        }
        if !model.close() { ReviewRegistry.shared.noteLoss(review.id) }
        closed = true
        ReviewRegistry.shared.removeScreen(self, of: review.id)
        editorBox = nil
    }

    /// saveAgain retries what the disk refused.
    func saveAgain() {
        // a folder's needs a path, and one of no file changes nothing
        model.saveAgain(ReviewAnchor(path: place == nil ? diff?.files.first?.path : ""))
    }

    // MARK: Editor

    /// write opens an item's text for editing, or gives the keyboard back to the editor already open.
    func write(_ target: NativeReviewItem.Key) {
        if let place, case .note(let anchor) = target, model.editor == nil, !place.review.versions.canWrite(anchor) { return }
        guard model.open(target) else {
            fill()
            return focusEditor()
        }
        showEditor(target)
        place?.review.changed()
    }

    private func showEditor(_ target: NativeReviewItem.Key) {
        page?.bar.filesFocused = false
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

    func editorClosed(_ target: NativeReviewItem.Key) {
        let held = editorBox?.owns(view?.window?.firstResponder) == true
        editorBox = nil
        // a note left empty is gone, and its line is current again
        if case .note(let anchor) = target, stop == .note(anchor), model.saved(target).text.isEmpty {
            stop = firstLine(from: lines(of: anchor).flatMap { shown($0.lowerBound) } ?? view?.topLine ?? 0)
        }
        if held { focusPage() }
        fill()
    }

    /// save is the user's own Save of the open editor. Text the draft refused stays in it.
    @discardableResult
    func save() -> Bool { close(model.save) }

    /// leave closes the open editor, if there is one, with what is typed kept; false when the draft refused it.
    func leave() -> Bool { close(model.leave) }

    private func close(_ editorClosed: () -> Bool) -> Bool {
        let saved = editing
        guard editorClosed() else {
            fill()
            focusEditor()
            return false
        }
        if let saved {
            fill()
            reveal(saved)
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
        if place?.part == .cards { return place?.review.focusFile() ?? () }
        guard let view, let window = view.window, !GhosttySurfaceView.paletteOwnsFocus(in: window) else { return }
        window.makeFirstResponder(view.body)
    }

    // MARK: Ending

    static let submitModifiers: [NSEvent.ModifierFlags] = [.command, .control]

    static func isSubmit(_ event: NSEvent) -> Bool {
        [36, 76].contains(event.keyCode) && submitModifiers.contains(event.modifierFlags.intersection([.command, .shift, .option, .control]))
    }

    /// submitKey is ⌘↵ or ⌃↵ on the page: it saves an open editor, and otherwise submits, asked for twice once there is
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
        // nothing can be written on a folder review's changes, nor on the line its cards alone are above
        places = place.map { $0.part != .text } == true ? ReviewPlaces(count: 0) : document.places ?? ReviewPlaces(count: document.lines.lineCount)
        places.path = place?.path
        lines = document.lines
        ready = true
        if let place {
            if let path = place.noted, let copied = document.copied { place.review.painted(copied, of: path) }
            guard place.part == .text else { return }
        }
        if let diff = document.review {
            self.diff = diff
            view?.largestNumber = places.largestLine
            view?.sides = { [weak self] line in
                guard let self, let page, let view, let diff = self.diff, view.lines.starts.indices.contains(line) else { return nil }
                let line = full(line, page, view)
                guard diff.layout.rows.indices.contains(line) else { return nil }
                let numbers = diff.numbers(of: line)
                return (numbers.old, numbers.new, diff.layout.rows[line].kind)
            }
            return
        }
        view?.largestNumber = page?.markdown == true ? 0 : nil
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
        let heading = diff.flatMap { diff in diff.files.isEmpty ? "no changes" : self.heading(diff.files[page.file]) }
        view.cards?.show(items.filter { $0.spot != .hidden || $0.item.id == editing }, strips: strips, heading: heading, keepingPlace: keepingPlace)
        if diff != nil { page.listDiff() }
        drawStop()
        drawNoted()
        fillBar()
        if place?.part == .cards { place?.review.cardsDrawn() }
        if keepingPlace { page.widenDiff(to: draft.notes.map(\.anchor)) }
    }

    private func heading(_ file: ReviewDiff.File) -> String? {
        if !file.facts.isEmpty { return file.facts.joined(separator: " · ") }
        return file.lines.isEmpty ? "no content changes" : nil
    }

    /// order is the items as they follow each other in the text; spots is where each is.
    private(set) var order: [NativeReviewItem.Key] = []
    private(set) var spots: [NativeReviewItem.Key: NativeReviewLayout.Spot] = [:]

    // the line a card or a note is under is current with it
    func drawStop() {
        let line: Int? = if let pointed { rows(of: pointed)?.lowerBound } else { stopLine }
        guard let line, let view, let anchor = anchor(shown: line) else {
            view?.cursor = nil
            return
        }
        view.cursor = rows(of: anchor)
    }

    private func rows(of anchor: ReviewAnchor) -> ClosedRange<Int>? {
        guard let rows = lines(of: anchor), let first = shown(rows.lowerBound), let last = shown(rows.upperBound) else { return nil }
        return first...last
    }

    // cells side by side are one line of the source, marked beside the first
    // a note's own color wins over a card's on the same line
    private func drawNoted() {
        guard let page, let view else { return }
        var noted: [Int: NSColor] = [:]
        func mark(_ anchor: ReviewAnchor, _ tone: NativeReviewItem.Tone) {
            guard anchor.lines != nil, let rows = lines(of: anchor) else { return }
            if let diff {
                // a run on one side can go over changed lines of the other
                for row in rows where diff.layout.rows[row].kind != (anchor.side == .old ? .added : .removed) { shown(row).map { noted[$0] = page.theme.color(of: tone) } }
                return
            }
            guard let line = shown(places.group(of: rows.upperBound).lowerBound) else { return }
            noted[line] = page.theme.color(of: tone)
        }
        for card in review.cards.reversed() where draft.isAnswered(card) { mark(card.anchor, NativeReviewItem.Tone(card.kind)) }
        for note in draft.notes { mark(note.anchor, .note) }
        view.noted = noted
    }

    private func items(_ page: NativeTextPage) -> [(item: NativeReviewItem, spot: NativeReviewLayout.Spot)] {
        var found: [(item: NativeReviewItem, spot: NativeReviewLayout.Spot)] = []
        func add(_ id: NativeReviewItem.Key, _ anchor: ReviewAnchor, tone: NativeReviewItem.Tone, card: ReviewCard?) {
            let editing = model.editor.flatMap { $0.target == id ? $0.text : nil }
            guard !notesHidden || editing != nil else { return }
            var item = NativeReviewItem(id: id, tone: tone, place: label(of: anchor), theme: page.theme, prose: page.markdown)
            item.card = card
            item.reply = model.shown(id)
            item.editing = editing
            item.isNew = model.editor?.isNew ?? true
            item.isMissing = card.map { model.missing.contains($0.id) } ?? false
            switch (stop, id) {
            case (.card(let current, let choice), .card(let own)) where current == own: (item.isCurrent, item.choice) = (true, choice)
            case (.note(let current), .note(let own)) where current == own: item.isCurrent = true
            default: break
            }
            found.append((item, spot(of: anchor)))
        }
        for card in review.cards {
            add(.card(card.id), card.anchor, tone: NativeReviewItem.Tone(card.kind), card: card)
        }
        for note in draft.notes { add(.note(note.anchor), note.anchor, tone: .note, card: nil) }
        if case .note(let anchor) = editing, draft.note(at: anchor) == nil { add(.note(anchor), anchor, tone: .note, card: nil) }
        return found.map { ($0, position(of: anchor(of: $0.item.id))) }.enumerated()
            .sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
    }

    /// position orders places as they follow each other in the text, a whole file before its first line.
    func position(of anchor: ReviewAnchor) -> Double {
        if let place { return place.review.position(in: anchor.path, line: Double(lines(of: anchor)?.upperBound ?? anchor.lines?.first ?? -1)) }
        if let rows = lines(of: anchor) { return Double(rows.upperBound) }
        guard let diff, let file = diff.file(of: anchor), anchor.path != nil else { return -1 }
        return Double(diff.files[file].lines.lowerBound) - 0.5
    }

    /// file is the file of a diff `anchor` is in. git prints a path that changed its type twice, and a note on the whole of it
    /// goes with the one that is open.
    func file(of anchor: ReviewAnchor) -> Int? {
        guard let diff, let page else { return nil }
        if anchor.lines == nil, diff.files.indices.contains(page.file), diff.files[page.file].path == anchor.path { return page.file }
        return diff.file(of: anchor)
    }

    private func spot(of anchor: ReviewAnchor) -> NativeReviewLayout.Spot {
        if diff != nil, file(of: anchor) != page?.file { return .hidden }
        if let place, place.noted != anchor.path || place.review.versions.hides(place.noted) { return .hidden }
        guard let found = lines(of: anchor) else { return .top }
        let rows = places.group(of: found.upperBound)
        guard let first = shown(rows.lowerBound), let last = shown(rows.upperBound) else { return .hidden }
        return .below(first...last)
    }

    // nil when sitting under its line says it all
    private func label(of anchor: ReviewAnchor) -> String? {
        if let found = lines(of: anchor), places.anchor(at: found.upperBound) == anchor { return nil }
        return anchor.label
    }

    private func fillBar() {
        var status = model.status
        status.notesHidden = notesHidden
        page?.bar.review = status
    }

    // MARK: Lines

    /// lines are the lines of the whole text `anchor` is about.
    func lines(of anchor: ReviewAnchor) -> ClosedRange<Int>? {
        if let known = found[anchor] { return known }
        let lines = places.lines(of: anchor)
        found[anchor] = .some(lines)
        return lines
    }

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

    /// clickedChange is a click on the sign of a changed line, which writes about the whole run.
    func clickedChange(_ line: Int) {
        guard editing == nil else { return focusEditor() }
        guard let page, let view, let anchor = places.changeAnchor(at: full(line, page, view)) else { return }
        write(.note(anchor))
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
        if diff == nil, spots[id] == .hidden, let rows = lines(of: anchor(of: id)) {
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
    func text(of card: ReviewCard, font: NSFont) -> NSAttributedString {
        guard let page else { return NSAttributedString() }
        let theme = page.theme
        if let cached = texts[card.id], cached.theme == theme { return cached.text }
        let laid = markdown(of: card)
        var text = laid.render(theme, face: font)
        // a text markdown draws nothing for is shown as written
        if text.string.allSatisfy(\.isWhitespace) {
            text = NSAttributedString(string: card.text, attributes: [.font: font, .foregroundColor: theme.textColor])
        }
        let linked = NSMutableAttributedString(attributedString: text)
        text.enumerateAttribute(.markdownLink, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if let index = value as? Int, case .web(let url) = laid.link(index) { linked.addAttribute(.reviewLink, value: url, range: range) }
        }
        texts[card.id] = (theme, linked)
        return linked
    }

    /// text is a choice with its tag and its description, which goes on in the same lines.
    func text(of option: ReviewCard.Option, _ item: NativeReviewItem) -> NSAttributedString {
        let theme = item.theme
        let text = inline(option.label, item.font, theme.textColor, theme)
        func add(_ part: String, _ attributes: [NSAttributedString.Key: Any]) { text.append(NSAttributedString(string: part, attributes: attributes)) }
        if option.recommended {
            let small = theme.mono(11)
            add("  ", [.font: small])
            // the frame stands off the word by a space on each side that never breaks from it
            add("\u{2009}\u{2060}recommended\u{2060}\u{2009}", [.font: small, .foregroundColor: theme.mutedColor, .reviewFrame: theme.mutedColor])
        }
        if !option.description.isEmpty {
            add("  ", [.font: item.font])
            text.append(inline(option.description, theme.mono(item.size - 1), theme.mutedColor, theme))
        }
        return text
    }

    func markdown(of card: ReviewCard) -> NativeMarkdown {
        if let laid = parsed[card.id] { return laid }
        // a link to a picture shows it, as an image does
        var text = card.text
        for link in ReviewCard.links(in: text).reversed() where !link.isImage && picture(link.target) != nil {
            text.insert("!", at: link.start)
        }
        let laid = NativeMarkdown(NativeMarkdown.parse(text), embedding: Self.embed(source.pictures.cards), links: .none, keepsBreaks: true)
        parsed[card.id] = laid
        return laid
    }

    private func picture(_ reference: String) -> Data? { source.pictures.cards[reference.removingPercentEncoding ?? reference] }

    private func inline(_ text: String, _ font: NSFont, _ color: NSColor, _ theme: NativeTextTheme) -> NSMutableAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: text, options: options) else {
            return NSMutableAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        }
        let drawn = NSMutableAttributedString()
        for run in parsed.runs {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            let intent = run.inlinePresentationIntent ?? []
            var traits: NSFontDescriptor.SymbolicTraits = []
            if intent.contains(.stronglyEmphasized) { traits.insert(.bold) }
            if intent.contains(.emphasized) { traits.insert(.italic) }
            if !traits.isEmpty { attributes[.font] = NSFont(descriptor: font.fontDescriptor.withSymbolicTraits(traits), size: font.pointSize) ?? font }
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if intent.contains(.code) { (attributes[.foregroundColor], attributes[.backgroundColor]) = (theme.codeColor, theme.tintColor) }
            if let link = run.link, case .web(let url) = MarkdownLink(link.relativeString, links: .none) {
                (attributes[.foregroundColor], attributes[.reviewLink]) = (theme.linkColor, url)
            }
            drawn.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
        }
        return drawn
    }

    func pictures(in option: ReviewCard.Option) -> [NSImage] {
        [option.label, option.description].flatMap(ReviewCard.links).compactMap { picture($0.target).flatMap(NSImage.init(data:)) }
    }

    func open(_ url: URL) { page?.openWeb(url) }

    func selectPane() { page?.selectPane?() }

    func pressed() { page?.taken?() }

    /// takeKeys is a press on a card's or an editor's button. A button takes no keyboard itself, so the page gets it.
    func takeKeys() {
        pressed()
        guard let page, !page.holdsFocus, let window = view?.window, !GhosttySurfaceView.paletteOwnsFocus(in: window) else { return }
        window.makeFirstResponder(page.focusView)
    }

    /// pass hands a key pressed in a card's text to the page.
    func pass(_ event: NSEvent) {
        guard let body = view?.body else { return }
        if submitKey(event) { return }
        // the page's own Esc acts only while the page has the keyboard, and a selection leaves that with the card
        if !HtmlOverlayWebView.cancels(event) { return body.keyDown(with: event) }
        if !event.isARepeat { body.onCancel?() }
    }
}

extension NativeReviewItem.Key {
    var cardID: String? { if case .card(let id) = self { id } else { nil } }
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

    func part() async { close() }
}
