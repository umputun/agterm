import AppKit
import agtermCore

/// The keys of a review and what they move through: the lines a note can go on, and each card with its choices.
extension NativeReview {
    /// key takes a review's keys. With an editor open they give it the keyboard back.
    func key(_ key: String) -> Bool {
        guard let action = action(for: key) else { return false }
        if editor != nil { focusEditor() } else { action() }
        return true
    }

    private func action(for key: String) -> (() -> Void)? {
        switch key {
        case "j": { [self] in step(forward: true) }
        case "k": { [self] in step(forward: false) }
        case "a": { [self] in if let anchor = lineAnchor { write(.note(anchor)) } }
        case "A": { [self] in if let anchor = fileAnchor { write(.note(anchor)) } }
        case "c" where review.kind == .diff: { [self] in if let anchor = changeAnchor { write(.note(anchor)) } }
        case " ": pickAction
        case "\r": openAction
        case "u" where !review.cards.isEmpty: { [self] in nextOpen() }
        case "}": { [self] in stepNote(forward: true) }
        case "{": { [self] in stepNote(forward: false) }
        case "m": { [self] in page?.toggleList(.notes) }
        case "i" where !review.cards.isEmpty: { [self] in page?.toggleList(.questions) }
        case "s": { [self] in toggleNotes() }
        case "v" where review.kind == .diff: { [self] in page?.toggleWhole() }
        default: nil
        }
    }

    private var currentCard: (card: ReviewCard, choice: Int?)? {
        guard case .card(let id, let choice) = stop, isInView(.card(id)), let card = review.card(id) else { return nil }
        return (card, choice)
    }

    private var pickAction: (() -> Void)? {
        guard let (card, choice) = currentCard, let choice else { return nil }
        return { [self] in choose(choice, of: card) }
    }

    private var openAction: (() -> Void)? {
        if let card = currentCard?.card { return { [self] in write(.card(card.id)) } }
        guard case .note(let anchor) = stop, isInView(.note(anchor)) else { return nil }
        return { [self] in write(.note(anchor)) }
    }

    func toggleNotes() {
        notesHidden.toggle()
        // a stop on a card would leave the keys on something out of sight
        if notesHidden, let line = stopLine { stop = firstLine(from: line) }
        fill()
    }

    // MARK: Where the keys act

    private func isInView(_ id: NativeReviewItem.Key) -> Bool {
        guard let view, let frame = view.cards?.frame(of: id) else { return false }
        return frame.intersects(view.visibleArea)
    }

    // the shown line the stop is on or under, 0 for the cards above the text
    private var stopLine: Int? {
        switch stop {
        case .line(let anchor): places.lines(of: anchor).flatMap { shown($0.lowerBound) }
        case .card(let id, _): line(under: .card(id))
        case .note(let anchor): line(under: .note(anchor))
        case nil: nil
        }
    }

    private func line(under id: NativeReviewItem.Key) -> Int? {
        switch spots[id] {
        case .below(let rows): rows.upperBound
        case .top: 0
        case .hidden, nil: nil
        }
    }

    private var stopIsInView: Bool {
        guard let view else { return false }
        switch stop {
        case .line:
            guard let rows = view.cursor else { return false }
            return view.rowBottom(rows.upperBound) > view.visibleArea.minY && view.rowTop(rows.lowerBound) < view.visibleArea.maxY
        case .card(let id, _): return isInView(.card(id))
        case .note(let anchor): return isInView(.note(anchor))
        case nil: return false
        }
    }

    // a stop scrolled out of sight gives way to the first line on screen
    private func settleStop() {
        guard !stopIsInView, let view else { return }
        stop = firstLine(from: view.topLine)
    }

    // what `a` writes about: the current line, or the one the current card or note is under
    private var lineAnchor: ReviewAnchor? {
        settleStop()
        if case .line(let anchor) = stop { return anchor }
        return stopLine.flatMap { firstLine(from: $0) }.flatMap { if case .line(let anchor) = $0 { anchor } else { nil } }
    }

    private var fullLine: Int? {
        settleStop()
        guard let page, let view, let line = stopLine else { return nil }
        return full(line, page, view)
    }

    private var fileAnchor: ReviewAnchor? { review.kind == .diff ? fullLine.flatMap(places.fileAnchor) : ReviewAnchor() }

    private var changeAnchor: ReviewAnchor? { fullLine.flatMap(places.changeAnchor) }

    // MARK: Steps

    // a note of the user's own is no stop: `{` and `}` go through those
    private func cards(at line: Int) -> [ReviewCard] {
        order.compactMap { id in
            guard case .card(let card) = id else { return nil }
            let at: Int? = switch spots[id] {
            case .top: -1
            case .below(let rows): rows.upperBound
            case .hidden, nil: nil
            }
            return at == line ? review.card(card) : nil
        }
    }

    private static func enter(_ card: ReviewCard, last: Bool) -> Stop {
        let count = choiceCount(card)
        return .card(card.id, choice: count == 0 ? nil : last ? count - 1 : 0)
    }

    private func step(forward: Bool) {
        guard stopIsInView else {
            settleStop()
            return show()
        }
        guard let next = forward ? next() : previous() else { return }
        stop = next
        show()
    }

    private func next() -> Stop? {
        var line: Int
        switch stop {
        case .line(let anchor):
            guard let last = places.lines(of: anchor).flatMap({ shown($0.upperBound) }) else { return nil }
            if let card = cards(at: last).first { return Self.enter(card, last: false) }
            line = last
        case .card(let id, let choice):
            guard let card = review.card(id) else { return nil }
            if let choice, choice + 1 < Self.choiceCount(card) { return .card(id, choice: choice + 1) }
            line = spots[.card(id)] == .top ? -1 : stopLine ?? 0
            let here = cards(at: line)
            if let at = here.firstIndex(where: { $0.id == id }), at + 1 < here.count { return Self.enter(here[at + 1], last: false) }
        case .note(let anchor):
            line = spots[.note(anchor)] == .top ? -1 : stopLine ?? 0
        case nil: return nil
        }
        line += 1
        while let view, line < view.lines.lineCount {
            if let anchor = anchor(shown: line) { return .line(anchor) }
            if let card = cards(at: line).first { return Self.enter(card, last: false) }
            line += 1
        }
        return nil
    }

    private func previous() -> Stop? {
        var line: Int
        switch stop {
        case .line(let anchor):
            guard let first = places.lines(of: anchor).flatMap({ shown($0.lowerBound) }) else { return nil }
            line = first - 1
        case .card(let id, let choice):
            guard let card = review.card(id) else { return nil }
            if let choice, choice > 0 { return .card(id, choice: choice - 1) }
            line = spots[.card(id)] == .top ? -1 : stopLine ?? 0
            let here = cards(at: line)
            if let at = here.firstIndex(where: { $0.id == card.id }), at > 0 { return Self.enter(here[at - 1], last: true) }
            if line >= 0, let anchor = anchor(shown: line) { return .line(anchor) }
            line -= 1
        case .note(let anchor):
            line = spots[.note(anchor)] == .top ? -1 : stopLine ?? 0
        case nil: return nil
        }
        while line >= -1 {
            if let card = cards(at: line).last { return Self.enter(card, last: true) }
            if line >= 0, let anchor = anchor(shown: line) { return .line(anchor) }
            line -= 1
        }
        return nil
    }

    // draws the stop and scrolls to it
    private func show() {
        fill()
        switch stop {
        case .line:
            guard let view, let rows = view.cursor else { return }
            view.settle(rows.lowerBound)
            let top = view.rowTop(rows.lowerBound)
            view.reveal(NSRect(x: 0, y: top, width: 1, height: view.rowBottom(rows.upperBound) - top))
        case .card(let id, _): reveal(.card(id))
        case .note(let anchor): reveal(.note(anchor))
        case nil: break
        }
    }

    // MARK: Jumps

    /// follow makes the line at `line` or the first one below it current after the page jumped there.
    func follow(_ line: Int) {
        guard editor == nil else { return }
        stop = firstLine(from: line)
        fill()
    }

    /// open goes to `card` and opens its answer when it has no choices to pick from.
    func open(_ card: ReviewCard) {
        go(to: .card(card.id))
        if card.options.isEmpty, card.kind == .question { write(.card(card.id)) }
    }

    /// go shows `id`, hidden or not, and makes it current.
    func go(to id: NativeReviewItem.Key) {
        notesHidden = false
        switch id {
        case .card(let card): stop = review.card(card).map { Self.enter($0, last: false) }
        case .note(let anchor): stop = .note(anchor)
        }
        show()
    }

    // on from the current card while it is in view, from the top of the view otherwise
    private func nextOpen() {
        let open = Set(draft.unanswered(in: review).map { NativeReviewItem.Key.card($0.id) })
        guard !open.isEmpty else { return }
        if notesHidden {
            notesHidden = false
            fill()
        }
        guard let view else { return }
        var from = 0
        if case .card(let id, _) = stop, isInView(.card(id)), let at = order.firstIndex(of: .card(id)) {
            from = at + 1
        } else {
            from = order.firstIndex { view.cards?.frame(of: $0).map { $0.maxY > view.visibleArea.minY } ?? false } ?? 0
        }
        if let next = (order[from...] + order[..<from]).first(where: open.contains) { go(to: next) }
    }

    /// notes are the user's notes as they follow each other in the text, the one on the whole document first.
    var notes: [ReviewNote] {
        let hidden = Dictionary(uniqueKeysWithValues: draft.notes.map { ($0.anchor, places.lines(of: $0.anchor)?.upperBound ?? -1) })
        return draft.notes.enumerated().sorted { (hidden[$0.element.anchor] ?? 0, $0.offset) < (hidden[$1.element.anchor] ?? 0, $1.offset) }.map(\.element)
    }

    private func stepNote(forward: Bool) {
        let notes = notes
        guard !notes.isEmpty else { return }
        let current = notes.firstIndex { .note($0.anchor) == stop }
        let next: Int
        if let current {
            next = (current + (forward ? 1 : notes.count - 1)) % notes.count
        } else {
            let line = stopLine.flatMap { line in page.flatMap { page in view.map { full(line, page, $0) } } } ?? 0
            let after = notes.firstIndex { (places.lines(of: $0.anchor)?.upperBound ?? -1) >= line }
            next = forward ? after ?? 0 : ((after ?? notes.count) + notes.count - 1) % notes.count
        }
        go(to: .note(notes[next].anchor))
    }

    // MARK: Lists

    var noteRows: [NativeTextBarModel.Row] {
        notes.enumerated().map { index, note in
            let place = note.anchor.lines.map { (note.anchor.side == .old ? "old " : "") + $0.label } ?? "file"
            let text = note.text.replacing("\n", with: " ")
            return NativeTextBarModel.Row(index: index, label: place, text: [note.anchor.path, text].compactMap(\.self).joined(separator: "  "),
                                          item: .note(note.anchor))
        }
    }

    // open questions first, since the list is how the user finds what is left
    private var listedCards: [ReviewCard] {
        func rank(_ card: ReviewCard) -> Int {
            switch card.kind {
            case .question: draft.isAnswered(card) ? 1 : 0
            case .remark: 2
            case .change: 3
            }
        }
        return review.cards.enumerated().sorted {
            (rank($0.element), places.lines(of: $0.element.anchor)?.upperBound ?? -1, $0.offset)
                < (rank($1.element), places.lines(of: $1.element.anchor)?.upperBound ?? -1, $1.offset)
        }.map(\.element)
    }

    var cardRows: [NativeTextBarModel.Row] {
        listedCards.enumerated().map { index, card in
            let label = switch card.kind {
            case .question: draft.isAnswered(card) ? "answered" : "open"
            case .remark: "remark"
            case .change: "change"
            }
            return NativeTextBarModel.Row(index: index, label: label, text: firstLine(of: card), item: .card(card.id))
        }
    }

    private func firstLine(of card: ReviewCard) -> String {
        text(of: card).string.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? card.text
    }

    /// current is the row of `list` the stop is on.
    func currentRow(of list: NativeTextBarModel.List) -> Int? {
        switch (list, stop) {
        case (.notes, .note(let anchor)): notes.firstIndex { $0.anchor == anchor }
        case (.questions, .card(let id, _)): listedCards.firstIndex { $0.id == id }
        default: nil
        }
    }

    func pick(_ item: NativeReviewItem.Key) {
        guard save() else { return }
        if case .note(let anchor) = item, draft.note(at: anchor) == nil { return }
        go(to: item)
    }
}
