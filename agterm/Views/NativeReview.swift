import AppKit
import SwiftUI
import agtermCore

/// NativeReview is a review on a native text page: its cards, notes and the one open editor. The draft itself lives in
/// its `ReviewHolder`, here or on another machine; this sends it each change and draws whatever it holds, a change by a
/// command included.
@MainActor
final class NativeReview {
    /// Stop is what the keys act on: a line of the text, a card with the choice in it, or a note.
    enum Stop: Equatable { case line(ReviewAnchor), card(String, choice: Int?), note(ReviewAnchor) }

    struct Editor {
        let target: NativeReviewItem.Key
        let box: AskEditorBox
        /// original is what the item held when the editor opened; written is what the editor last saved over it.
        var original: ReviewReply
        var written: ReviewReply?
        var text: String
        /// wantsFocus is true until the editor's view first joins the window.
        var wantsFocus = true
    }

    /// Alert is a question or a refusal shown on a button for a moment.
    struct Alert: Equatable {
        enum Button { case submit, cancel }
        let button: Button
        let label: String
        /// confirms is true when a second press of the same button goes through.
        let confirms: Bool
    }

    var source: ReviewSource
    private let holder: any ReviewHolder
    weak var page: NativeTextPage?
    private(set) var draft: ReviewDraft
    private(set) var editor: Editor?
    var stop: Stop?
    /// notesHidden leaves the cards and notes out of the text.
    var notesHidden = false
    private var missing: Set<String> = []
    private(set) var alert: Alert?
    private var alertTask: Task<Void, Never>?
    private var saving: Task<Void, Never>?
    private var unsaved = false
    private var problem: String?
    private var closed = false
    /// ending is true while the machine that keeps the review has not answered a submit or a cancel.
    private var ending = false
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

    /// pause is why the review takes no input now, nil while it does.
    private var pause: String? { holder.pause ?? (ending ? "Ending the review" : nil) }
    var review: Review { source.review }
    var view: NativeTextView? { page?.textView }
    var editorBox: AskEditorBox? { editor?.box }
    /// editing is the item with the open editor.
    var editing: NativeReviewItem.Key? { editor?.target }

    init(_ source: ReviewSource, in holder: any ReviewHolder, page: NativeTextPage) {
        self.source = source
        self.holder = holder
        self.page = page
        let current = holder.current
        draft = current?.draft ?? ReviewDraft(for: source.review)
        unsaved = current?.unsaved ?? false
        watch()
    }

    func close() {
        guard !closed else { return }
        store()
        closed = true
        ReviewRegistry.shared.removeScreen(self, of: review.id)
        alertTask?.cancel()
        editor = nil
    }

    // MARK: Draft

    private func watch() {
        guard !closed else { return }
        withObservationTracking { _ = (holder.current, holder.problem, holder.pause) } onChange: { [weak self] in
            Task { @MainActor in
                self?.watch()
                self?.readDraft()
                self?.fill()
                self?.page?.refillReviewList()
            }
        }
    }

    private func readDraft() {
        // an ended review's page is on its way out and keeps what it shows
        guard let current = holder.current else { return }
        (draft, unsaved) = current
        missing = draft.blocking(in: review).isEmpty ? [] : missing.intersection(draft.unanswered(in: review).map(\.id))
    }

    /// send is false when the draft refused the edit; one the disk refused is in the draft and counts as taken.
    @discardableResult
    private func send(_ edit: ReviewEdit) -> Bool {
        problem = nil
        // the strip says so for as long as it lasts
        guard pause == nil else { return false }
        if let failure = holder.apply(edit) {
            if case .notSaved = failure {} else { problem = failure.message }
        }
        readDraft()
        return problem == nil
    }

    /// report shows `problem` in the strip until the next change.
    func report(_ problem: String) {
        self.problem = problem
        fill()
    }

    /// handOver saves and closes the open editor before the review goes to another screen, and says why it could not.
    func handOver() -> String? {
        guard !closed else { return nil }
        return save() ? nil : problem ?? "the open editor could not be saved"
    }

    /// saveAgain retries what the disk refused; the draft keeps it, so any edit writes it all.
    func saveAgain() {
        let file = places.fileAnchor(at: 0) ?? ReviewAnchor()
        send(.note(file, draft.note(at: file) ?? ""))
        fill()
    }

    private func saved(_ target: NativeReviewItem.Key) -> ReviewReply {
        switch target {
        case .card(let id): draft.replies[id] ?? ReviewReply()
        case .note(let anchor): ReviewReply(text: draft.note(at: anchor) ?? "")
        }
    }

    @discardableResult
    private func put(_ reply: ReviewReply, at target: NativeReviewItem.Key) -> Bool {
        switch target {
        case .card(let id): send(.reply(card: id, reply))
        case .note(let anchor): send(.note(anchor, reply.text))
        }
    }

    // MARK: Editor

    /// write opens an item's text for editing. A card's opens in place of any other editor, whose text is saved; a note
    /// waits for the open one, which takes the keyboard back.
    func write(_ target: NativeReviewItem.Key) {
        guard pause == nil else { return }
        if let editor {
            if editor.target == target { return focusEditor() }
            if case .note = target { return focusEditor() }
            guard save() else { return }
        }
        disarm()
        let held = saved(target)
        let box = AskEditorBox(askID: "review")
        box.onAttach = { [weak self, weak box] in
            guard let self, let box, editor?.box === box, editor?.wantsFocus == true else { return }
            editor?.wantsFocus = false
            focusEditor()
            reveal(target)
        }
        editor = Editor(target: target, box: box, original: held, text: held.text)
        switch target {
        case .card(let id): stop = .card(id, choice: nil)
        case .note(let anchor): stop = .note(anchor)
        }
        fill()
        reveal(target)
    }

    /// focusEditor gives the open editor the keyboard.
    func focusEditor() {
        guard let target = editor?.box.focusTarget as? NSTextView, let window = target.window,
              !GhosttySurfaceView.paletteOwnsFocus(in: window) else { return }
        page?.fieldFocused()
        guard window.firstResponder !== target else { return }
        window.makeFirstResponder(target)
        target.setSelectedRange(NSRange(location: (target.string as NSString).length, length: 0))
    }

    func typed(_ text: String) {
        guard editor != nil, editor?.text != text else { return }
        editor?.text = text
        page?.textView.body.onUserInput?()
        disarm()
        if saving == nil {
            saving = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                self?.store()
                self?.fill()
            }
        }
        fill()
        if let target = editing { reveal(target) }
    }

    // saves what is typed so far, leaving the editor open; false when the draft refused it
    @discardableResult
    private func store() -> Bool {
        saving?.cancel()
        saving = nil
        guard !closed, let editor else { return true }
        var reply = saved(editor.target)
        guard editor.text != (editor.written ?? editor.original).text else { return true }
        reply.text = editor.text
        if case .card(let id) = editor.target, review.card(id)?.multi == false, !editor.text.allSatisfy(\.isWhitespace) { reply.picks = [] }
        guard put(reply, at: editor.target) else { return false }
        self.editor?.written = saved(editor.target)
        return true
    }

    private func closeEditor() {
        saving?.cancel()
        saving = nil
        let held = editor?.box.owns(view?.window?.firstResponder) == true
        editor = nil
        // a note left empty is gone, and its line is current again
        if case .note(let anchor) = stop, saved(.note(anchor)).text.isEmpty {
            stop = anchor.lines == nil ? firstLine(from: view?.topLine ?? 0) : .line(anchor)
        }
        if held { focusPage() }
        fill()
    }

    /// save keeps what is typed and closes the editor, if one is open. Text the draft refused stays in the open editor,
    /// and the answer is false.
    @discardableResult
    func save() -> Bool {
        guard editor != nil else { return true }
        guard store() else {
            fill()
            focusEditor()
            return false
        }
        closeEditor()
        return true
    }

    /// cancelEditor puts back what the item held, unless a command changed it since the editor's own last save.
    func cancelEditor() {
        guard let editor else { return }
        if let written = editor.written, saved(editor.target) == written { put(editor.original, at: editor.target) }
        closeEditor()
    }

    func deleteText() {
        guard let editor else { return }
        var reply = saved(editor.target)
        reply.text = ""
        put(reply, at: editor.target)
        closeEditor()
    }

    func editorKey(_ key: AskKey) {
        switch key {
        case .activate: save()
        case .cancel: cancelEditor()
        default: break
        }
    }

    // MARK: Choices

    /// choiceCount is a card's options, then a multiple choice's "none of these" and its select-all button.
    static func choiceCount(_ card: ReviewCard) -> Int { card.options.isEmpty ? 0 : card.options.count + (card.multi ? 2 : 0) }

    /// choose is a click or Space on choice `index` of `card`.
    func choose(_ index: Int, of card: ReviewCard) {
        guard index < Self.choiceCount(card), pause == nil else { return }
        disarm()
        let target = NativeReviewItem.Key.card(card.id)
        let replaces = editing == target && !card.multi
        if replaces {
            closeEditor()
        } else if editing != target {
            guard save() else { return }
        }
        var reply = saved(target)
        let labels = card.options.map(\.label)
        if !card.multi {
            // a pick made while typing replaces that text, even with the same pick still saved under it
            reply.picks = !replaces && reply.picks == [labels[index]] ? [] : [labels[index]]
            reply.text = ""
        } else if index < labels.count {
            reply.picks = reply.picks.contains(labels[index]) ? reply.picks.filter { $0 != labels[index] } : reply.picks + [labels[index]]
            reply.none = false
        } else if index == labels.count {
            reply.none.toggle()
            reply.picks = []
        } else {
            reply.picks = reply.picks.count == labels.count ? [] : labels
            reply.none = false
        }
        put(reply, at: target)
        if editor != nil {
            let now = saved(target)
            editor?.original.picks = now.picks
            editor?.original.none = now.none
            if editor?.written != nil { editor?.written = now }
        } else {
            focusPage()
        }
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
        if editor != nil { save() } else { submit(asks: true) }
        return true
    }

    /// submit sends the answer, or shows which questions still hold it back.
    func submit(asks: Bool = false) {
        guard save() else { return }
        let blocking = Set(draft.blocking(in: review).map(\.id))
        if !blocking.isEmpty {
            missing = blocking
            show(Alert(button: .submit, label: "\(blocking.count) unanswered", confirms: false))
            notesHidden = false
            fill()
            if let first = order.first(where: { blocking.contains($0.cardID ?? "") })?.cardID, let card = review.card(first) { open(card) }
            return
        }
        if asks, draft.holdsInput, !(alert?.button == .submit && alert?.confirms == true) {
            return show(Alert(button: .submit, label: "Press ⌘↵ again", confirms: true))
        }
        end(.submitted)
    }

    /// cancel ends the review with no answer, asked for twice once there is anything to lose.
    func cancel() {
        // the machine that keeps it does not answer, so a second press closes the page here and leaves the review open there
        if ending { return page?.closePage?() ?? () }
        let typing = editor.map { !$0.text.allSatisfy(\.isWhitespace) && saved($0.target).text.isEmpty } ?? false
        let notes = draft.notes.count + (typing ? 1 : 0)
        let answers = draft.replies.values.count { !$0.seeded }
        if notes + answers > 0, !(alert?.button == .cancel && alert?.confirms == true) {
            let what = notes == 0 ? "\(answers) answer\(answers == 1 ? "" : "s")" : answers == 0 ? "\(notes) note\(notes == 1 ? "" : "s")"
                : "\(notes + answers) notes and answers"
            return show(Alert(button: .cancel, label: "Discard \(what)?", confirms: true))
        }
        end(.cancelled)
    }

    private func end(_ outcome: ReviewOutcome) {
        guard !ending, let endReview = page?.endReview else { return }
        disarm()
        ending = true
        endReview(outcome) { [weak self] failure in
            guard let failure else { return }
            self?.ending = false
            self?.report(failure.message)
        }
    }

    private func show(_ alert: Alert) {
        self.alert = alert
        alertTask?.cancel()
        alertTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.disarm()
        }
        fillBar()
    }

    func disarm() {
        alertTask?.cancel()
        guard alert != nil else { return }
        alert = nil
        fillBar()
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
        guard !closed, ready, let page, let view else { return }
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
            let editing = editor?.target == id ? editor?.text : nil
            guard !notesHidden || editing != nil else { return }
            var reply = saved(id)
            let saved = !reply.text.isEmpty
            if let editing, let card, !card.multi, !editing.allSatisfy(\.isWhitespace) { reply.picks = [] }
            var item = NativeReviewItem(id: id, tone: tone, place: label(of: anchor, isNote: card == nil), theme: page.theme, prose: page.markdown)
            item.card = card
            item.reply = reply
            item.editing = editing
            item.saved = saved
            item.isMissing = card.map { missing.contains($0.id) } ?? false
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
        if case .note(let anchor) = editor?.target, draft.note(at: anchor) == nil { add(.note(anchor), anchor, tone: .note, card: nil) }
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
        guard let lines = anchor.lines else { return isNote ? "whole file" : nil }
        if let found = places.lines(of: anchor), places.anchor(at: found.upperBound) == anchor { return nil }
        let side = anchor.side == .old ? "old " : ""
        return "\(side)\(lines.first == lines.last ? "line" : "lines") \(lines.label)"
    }

    private func fillBar() {
        page?.bar.review = NativeReviewStatus(ready: true, notes: draft.notes.count, cards: review.cards.count,
                                              open: draft.blocking(in: review).count,
                                              notesHidden: notesHidden, alert: alert,
                                              problem: pause ?? problem ?? holder.problem, unsaved: unsaved)
    }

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
        guard editor == nil else { return focusEditor() }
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
        guard store() else {
            fill()
            return done(.refused(problem ?? "the review took no change"))
        }
        done(ReviewRegistry.shared.saveAgain(review.id) ? .saved : .unsaved)
    }

    func resume() {}
}
