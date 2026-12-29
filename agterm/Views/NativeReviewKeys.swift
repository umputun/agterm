import AppKit
import agtermCore

/// The keys of a review and what they move through: the lines a note can go on, and each card with its choices.
extension NativeReview {
    /// key takes a review's keys. With an editor open they give it the keyboard back.
    func key(_ event: NSEvent) -> Bool {
        guard let action = listKey(event) ?? action(for: event) else { return false }
        if editing != nil { focusEditor() } else { action() }
        return true
    }

    /// hasLines is false on a folder review's page without the file's text, where a card alone takes the keys that go
    /// through lines.
    private var hasLines: Bool { place == nil || place?.part == .text }

    private func action(for event: NSEvent) -> (() -> Void)? {
        let shift = event.modifierFlags.contains(.shift)
        if !hasLines, stop == nil || !stopIsInView, event.specialKey != nil || ["j", "k", " "].contains(event.characters) { return nil }
        switch event.specialKey {
        // with Shift the arrows select text
        case .downArrow?: return shift ? nil : { [self] in step(forward: true) }
        case .upArrow?: return shift ? nil : { [self] in step(forward: false) }
        case .carriageReturn?, .enter?: return openAction
        case .tab? where diff != nil, .backTab? where diff != nil: return { [self] in moveToFiles() }
        case .tab?: return { [self] in stepCard(forward: true) }
        case .backTab?: return { [self] in stepCard(forward: false) }
        case .pageDown?: return { [self] in turn(down: true) }
        case .pageUp?: return { [self] in turn(down: false) }
        case .home?: return { [self] in goToEdge(end: false) }
        case .end?: return { [self] in goToEdge(end: true) }
        case .some: return nil
        case nil: break
        }
        switch event.characters {
        case "j": return { [self] in step(forward: true) }
        case "k": return { [self] in step(forward: false) }
        case "a": return { [self] in if let anchor = lineAnchor { write(.note(anchor)) } }
        case "A": return { [self] in writeFileNote() }
        case "c" where review.kind == .diff: return { [self] in if let anchor = changeAnchor { write(.note(anchor)) } }
        case "J" where diff != nil: return { [self] in page.map { $0.file + 1 < $0.bar.files.count ? $0.openFile($0.file + 1) : () } }
        case "K" where diff != nil: return { [self] in page.map { $0.file > 0 ? $0.openFile($0.file - 1) : () } }
        case "h" where diff != nil && view?.panelShown == true: return { [self] in page?.bar.keysShown.toggle() }
        case " ": return pickAction ?? { [self] in turn(down: !shift) }
        case "u" where !review.cards.isEmpty: return { [self] in nextOpen() }
        // with a search shown they step through its matches
        case "n" where page?.query.isEmpty == true, "}": return { [self] in stepNote(forward: true) }
        case "p", "{": return { [self] in stepNote(forward: false) }
        case "m": return { [self] in page?.toggleList(.notes) }
        case "i" where !review.cards.isEmpty: return { [self] in page?.toggleList(.questions) }
        case "t": return { [self] in page?.toggleList(.parts) }
        case "s": return { [self] in toggleNotes() }
        case "v" where review.kind == .diff: return { [self] in page?.toggleWhole() }
        case "q": return { [self] in submit(asks: true) }
        case "L" where page?.bar.review?.away == true: return { [self] in model.later() }
        case "Q": return { [self] in model.cancel() }
        default: return nil
        }
    }

    func writeFileNote() {
        if let anchor = fileAnchor { write(.note(anchor)) }
    }

    /// leaveCard makes the line a card is under current again; false when the keys are on a line already.
    func leaveCard() -> Bool {
        guard case .card(let id, _) = stop, isInView(.card(id)), let line = stopLine else { return false }
        let next = lineStop(near: line)
        guard next != nil || !hasLines else { return false }
        stop = next
        if !hasLines { place?.review.focusFile() }
        fill()
        return true
    }

    private func lineStop(near line: Int) -> Stop? {
        if let anchor = anchor(shown: line) { return .line(anchor) }
        return firstLine(from: line)
    }

    /// hovered makes the line under the pointer current, unless the keys are in a card: then it only takes the plus.
    func hovered(_ line: Int) {
        guard editing == nil, let anchor = anchor(shown: line) else { return }
        if case .line(let current) = stop {
            guard current != anchor else { return }
            stop = .line(anchor)
        } else {
            guard pointed != anchor else { return }
            pointed = anchor
        }
        drawStop()
    }

    private var currentCard: (card: ReviewCard, choice: Int?)? {
        guard case .card(let id, let choice) = stop, isInView(.card(id)), let card = review.card(id) else { return nil }
        return (card, choice)
    }

    private var pickAction: (() -> Void)? {
        guard let (card, choice) = currentCard, let choice, isInView(choice, of: card.id) else { return nil }
        return { [self] in choose(choice, of: card) }
    }

    private var openAction: (() -> Void)? {
        if let card = currentCard?.card { return { [self] in write(.card(card.id)) } }
        if case .note(let anchor) = stop, isInView(.note(anchor)) { return { [self] in write(.note(anchor)) } }
        return { [self] in if let anchor = lineAnchor { write(.note(anchor)) } }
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

    // a card can show with the choice the keys are on scrolled away or covered
    private func isInView(_ choice: Int, of card: String) -> Bool {
        guard let view, let frame = view.cards?.frame(of: .card(card)), let rect = choices[card]?[choice] else { return false }
        return view.shows(CGPoint(x: frame.minX + rect.midX, y: frame.minY + rect.midY))
    }

    // the shown line the stop is on or under, 0 for the cards above the text
    var stopLine: Int? {
        switch stop {
        case .line(let anchor): lines(of: anchor).flatMap { shown($0.lowerBound) }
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

    private var cursorIsInView: Bool {
        guard let view, let rows = view.cursor else { return false }
        return view.rowBottom(rows.upperBound) > view.visibleArea.minY && view.rowTop(rows.lowerBound) < view.visibleArea.maxY
    }

    var stopIsInView: Bool {
        switch stop {
        case .line: return cursorIsInView
        case .card(let id, _): return isInView(.card(id))
        case .note(let anchor): return isInView(.note(anchor))
        case nil: return false
        }
    }

    // a stop scrolled out of sight gives way to the first line on screen
    func settleStop() {
        guard !stopIsInView, let view else { return }
        stop = firstLine(from: view.topLine)
    }

    // what `a` writes about: the current line, or the one the current card or note is under
    private var lineAnchor: ReviewAnchor? {
        if let shownPointed { return shownPointed }
        settleStop()
        if case .line(let anchor) = stop { return anchor }
        return stopLine.flatMap { firstLine(from: $0) }.flatMap { if case .line(let anchor) = $0 { anchor } else { nil } }
    }

    private var shownPointed: ReviewAnchor? { pointed != nil && cursorIsInView ? pointed : nil }

    private var fullLine: Int? {
        if let shownPointed { return lines(of: shownPointed)?.lowerBound }
        settleStop()
        return currentLine
    }

    var fileAnchor: ReviewAnchor? {
        if let place { return place.noted.map { ReviewAnchor(path: $0) } }
        guard let diff, let page else { return review.kind == .diff ? nil : ReviewAnchor() }
        return diff.files.indices.contains(page.file) ? ReviewAnchor(path: diff.files[page.file].path) : nil
    }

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
        let count = card.choiceCount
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
            guard let last = lines(of: anchor).flatMap({ shown($0.upperBound) }) else { return nil }
            if let card = cards(at: last).first { return Self.enter(card, last: false) }
            line = last
        case .card(let id, let choice):
            guard let card = review.card(id) else { return nil }
            if let choice, choice + 1 < card.choiceCount { return .card(id, choice: choice + 1) }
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
            guard let first = lines(of: anchor).flatMap({ shown($0.lowerBound) }) else { return nil }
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

    // the current line follows the page, and goes to its end once there is nothing left to turn
    private func turn(down: Bool) {
        guard let view else { return }
        let before = view.visibleArea.minY
        if !view.turnPage(down: down) {
            let height = view.visibleArea.height
            view.scroll(toY: before + (down ? 1 : -1) * max(view.theme.lineHeight, height - 2 * view.theme.lineHeight))
        }
        guard view.visibleArea.minY != before else { return goToEdge(end: down) }
        let line = view.topLine
        stop = firstLine(from: view.rowTop(line) < view.visibleArea.minY ? line + 1 : line) ?? stop
        fill()
    }

    private func goToEdge(end: Bool) {
        guard let view else { return }
        if end { view.scrollToEnd() } else { view.scrollToTop() }
        let last = (0..<view.lines.lineCount).reversed().lazy.compactMap(anchor(shown:)).first
        stop = (end ? last.map(Stop.line) : firstLine(from: 0)) ?? stop
        fill()
    }

    // around the end, as `u` goes
    private func stepCard(forward: Bool) {
        let cards = order.compactMap { id -> ReviewCard? in if case .card(let card) = id { review.card(card) } else { nil } }
        guard !cards.isEmpty else { return }
        let next: Int
        if case .card(let id, _) = stop, let at = cards.firstIndex(where: { $0.id == id }) {
            next = (at + (forward ? 1 : cards.count - 1)) % cards.count
        } else {
            let line = stopLine ?? 0, below = cards.firstIndex { (self.line(under: .card($0.id)) ?? .max) >= line && spots[.card($0.id)] != .top }
            next = forward ? below ?? 0 : ((below ?? cards.count) + cards.count - 1) % cards.count
        }
        go(to: .card(cards[next].id))
    }

    // MARK: Jumps

    /// follow makes the line at `line` or the first one below it current after the page jumped there.
    func follow(_ line: Int) {
        guard editing == nil else { return }
        stop = firstLine(from: line)
        fill()
    }

    /// open goes to `card` and opens its answer when it has no choices to pick from.
    func open(_ card: ReviewCard) {
        go(to: .card(card.id), writes: card.options.isEmpty && card.kind == .question)
    }

    /// go shows `id`, hidden or not, and makes it current; `writes` opens its text. On a folder's page it takes the keys from
    /// the tree, unless `takesKeys` is false.
    func go(to id: NativeReviewItem.Key, writes: Bool = false, takesKeys: Bool = true) {
        if !draws(id) { return place?.review.jump(to: id, writes: writes) ?? () }
        if let page, let file = file(of: anchor(of: id)), file != page.file {
            page.openFile(file, atChange: false)
            guard page.file == file else { return }
        }
        notesHidden = false
        switch id {
        case .card(let card): stop = review.card(card).map { Self.enter($0, last: false) }
        case .note(let anchor): stop = .note(anchor)
        }
        show()
        if writes { write(id) } else if takesKeys { place?.review.focusFile() }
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
            let line = Double(page.map { full(view.topLine, $0, view) } ?? 0), top = place?.review.position(in: place?.path, line: line) ?? line
            from = order.firstIndex { view.cards?.frame(of: $0).map { $0.maxY > view.visibleArea.minY } ?? (position(of: anchor(of: $0)) > top) } ?? 0
        }
        if let next = (order[from...] + order[..<from]).first(where: open.contains) { go(to: next) }
    }

    /// notes are the user's notes as they follow each other in the text, the one on the whole document first.
    var notes: [ReviewNote] {
        let at = Dictionary(uniqueKeysWithValues: draft.notes.map { ($0.anchor, position(of: $0.anchor)) })
        return draft.notes.enumerated().sorted { (at[$0.element.anchor] ?? 0, $0.offset) < (at[$1.element.anchor] ?? 0, $1.offset) }.map(\.element)
    }

    private func stepNote(forward: Bool) {
        let notes = notes
        guard !notes.isEmpty else { return }
        let current = notes.firstIndex { .note($0.anchor) == stop }
        let next: Int
        if let current {
            next = (current + (forward ? 1 : notes.count - 1)) % notes.count
        } else {
            let line = place?.review.position(in: place?.path, line: Double(currentLine ?? 0)) ?? Double(currentLine ?? 0)
            let after = notes.firstIndex { position(of: $0.anchor) >= line }
            next = forward ? after ?? 0 : ((after ?? notes.count) + notes.count - 1) % notes.count
        }
        go(to: .note(notes[next].anchor))
    }

    // MARK: Lists

    var noteRows: [NativeTextBarModel.Row] {
        notes.enumerated().map { index, note in
            let text = note.text.replacing("\n", with: " ")
            return NativeTextBarModel.Row(index: index, label: Self.place(note.anchor), text: [note.anchor.path, text].compactMap(\.self).joined(separator: "  "),
                                          item: .note(note.anchor), edge: page?.theme.color(of: .note))
        }
    }

    private static func place(_ anchor: ReviewAnchor) -> String {
        anchor.lines.map { (anchor.side == .old ? "old " : "") + $0.label } ?? "file"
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
            (rank($0.element), position(of: $0.element.anchor), $0.offset) < (rank($1.element), position(of: $1.element.anchor), $1.offset)
        }.map(\.element)
    }

    var cardRows: [NativeTextBarModel.Row] {
        listedCards.enumerated().map { index, card in
            NativeTextBarModel.Row(index: index, label: Self.place(card.anchor),
                                   text: [card.anchor.path, firstLine(of: card)].compactMap(\.self).joined(separator: "  "), item: .card(card.id),
                                   edge: page?.theme.color(of: NativeReviewItem.Tone(card.kind)), isDone: draft.isAnswered(card))
        }
    }

    private func firstLine(of card: ReviewCard) -> String {
        markdown(of: card).plain.split(whereSeparator: \.isNewline).first { !$0.allSatisfy(\.isWhitespace) }.map(String.init) ?? card.text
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
        guard leave() else { return }
        if case .note(let anchor) = item, draft.note(at: anchor) == nil { return }
        go(to: item, writes: item.cardID != nil)
    }
}
