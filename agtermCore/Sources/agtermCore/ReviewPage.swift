import Foundation

/// ReviewPageMessage is one thing the user did on the bundled page of a review.
public struct ReviewPageMessage: Decodable, Sendable {
    public enum Action: String, Decodable, Sendable {
        case ready, write, typed, save, cancelEdit, delete, choose, submit, cancel, later, again, key, whole, open, shown, go, selected
    }

    public let action: Action
    /// key names an item the page was given; lines, or a row of a patch, name a place without one.
    var key: String?
    var lines: [Int]?
    var row: Int?
    /// change asks for the whole run of changed lines around `row`.
    var change: Bool?
    /// file is the whole file with that number, 0 in anything but a diff.
    var file: Int?
    var editor: Int?
    var text: String?
    /// leave numbers a save the page waits for before it shows another place.
    var leave: Int?
    var card: String?
    var index: Int?
    var asks: Bool?
    var url: String?
    /// hidden is whether the page leaves the cards and notes out; parts is how many headings or files it can list; listing is
    /// whether a list is open.
    var hidden: Bool?
    var parts: Int?
    var listing: Bool?
    /// height is what the bar and the cards of a page without a text need.
    var height: Double?
    /// writes asks for the text of the item the page goes to.
    var writes: Bool?

    enum CodingKeys: String, CodingKey {
        case action = "do", key, lines, row, change, file, editor, text, leave, card, index, asks, url, hidden, parts, listing, height, writes
    }

    /// init reads what the page posted, nil when it is nothing the page sends.
    public init?(_ body: Any) {
        guard JSONSerialization.isValidJSONObject(body), let data = try? JSONSerialization.data(withJSONObject: body),
              let message = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = message
    }
}

/// ReviewPageFile is the file of a folder review its page shows.
public struct ReviewPageFile: Equatable, Sendable {
    /// path is nil where no card or note is drawn: with no file picked, and over a file's changes.
    public let path: String?
    /// hasText is false for a file shown by another viewer, under the cards on it.
    public let hasText: Bool

    public init(path: String? = nil, hasText: Bool = false) {
        self.path = path
        self.hasText = hasText
    }
}

/// ReviewPageDocument is a reviewed text made ready for the bundled page, and the places its rows stand for.
public struct ReviewPageDocument: Sendable {
    private struct Load: Encodable {
        struct Option: Encodable {
            let label: String
            let description: String
            let recommended: Bool
        }

        struct Card: Encodable {
            let text: String
            let multi: Bool
            let options: [Option]
        }

        struct File: Encodable {
            let path: String
            let status: String
            let facts: [String]
            let language: String?
            /// row is the file's first line in the text; numbers are the old and the new number of each of its lines, 0 for none.
            let row: Int
            let numbers: [Int]
            /// gaps are the line above each run of lines left out, -1 at the top, and how many they are.
            let gaps: [Int]
            /// words are the line, the start and the end of each changed part of a line.
            let words: [Int]
        }

        let format: String
        /// path is the file of a folder the text is of.
        let path: String?
        let text: String
        /// strip is whether the app draws the review's buttons above the page.
        let strip: Bool
        let cards: [String: Card]
        let pictures: [String: String]
        var images: [String: String] = [:]
        var language: String?
        var files: [File] = []
        /// anchors are the start line, the start tag's end, the end tag's line or 0, and the next index of each element.
        var anchors: [Int] = []
        var nonce = ""
    }

    /// json is what the page lays out.
    public let json: String
    /// diff is a patch as the page shows it, and places its lines, nil for any other text, whose lines the page numbers itself.
    let diff: ReviewDiff?
    let places: ReviewPlaces?
    /// anchors are the places the patch was read around.
    let anchors: Set<ReviewAnchor>
    /// file is the shown file of a folder, nil in every other review.
    public let file: ReviewPageFile?

    /// init lays `source` out; a patch is shown as it is, which is a view of it on a screen that does not keep it. `file` is
    /// the one of a folder `source` has the text of.
    public init(_ source: ReviewSource, strip: Bool, anchors: Set<ReviewAnchor> = [], file: ReviewPageFile? = nil) {
        let file = source.review.kind == .folder ? file ?? ReviewPageFile() : nil, path = file?.path ?? source.review.path
        let cards = source.review.cards.map { card in
            (card.id, Load.Card(text: card.text, multi: card.multi, options: card.options.map {
                Load.Option(label: $0.label, description: $0.description, recommended: $0.recommended)
            }))
        }
        var text = TextPage.normalizingBreaks(source.text)
        if text.hasSuffix("\n") { text.removeLast() }
        let nonce = UUID().uuidString
        let page = source.review.kind == .html ? ReviewHtml(source.text, nonce: nonce) : nil
        let isMarkdown = [.document, .folder].contains(source.review.kind) && MarkdownPage.isMarkdown(path)
        let format = switch source.review.kind {
        case .diff: "diff"
        case .html: "html"
        case .folder where file?.hasText != true: "cards"
        case .document, .folder: isMarkdown ? "markdown" : "text"
        }
        let diff: ReviewDiff? = if case .patch(let patch) = source.content { ReviewDiff(patch) } else { nil }
        var load = Load(format: format, path: file?.path, text: diff?.text ?? page?.text ?? text, strip: strip, cards: Dictionary(uniqueKeysWithValues: cards),
                        pictures: Self.embed(source.pictures.cards), images: Self.embed(source.pictures.document))
        self.anchors = anchors
        self.file = file
        self.diff = diff
        places = diff.map(ReviewPlaces.init(diff:))
        if let diff {
            load.files = Self.files(of: diff)
        } else if let page {
            load.nonce = nonce
            load.anchors = page.anchors.flatMap { [$0.first, $0.tagEnd, $0.last ?? 0, $0.next] }
        } else if !isMarkdown, text.utf8.count <= TextPage.maxHighlightBytes {
            load.language = TextPage.grammar(forFile: path)
        }
        json = (try? JSONEncoder().encode(load)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    private static func files(of diff: ReviewDiff) -> [Load.File] {
        let index = TextLineIndex(diff.text as NSString)
        return diff.files.enumerated().map { number, file in
            Load.File(path: file.path, status: file.status.rawValue, facts: file.facts,
                      language: file.lines.first.flatMap { diff.layout.rows[$0].language }, row: file.lines.lowerBound,
                      numbers: diff.patch.files[number].lines.flatMap { [$0.old, $0.new] },
                      gaps: diff.gaps(in: number, whole: true).flatMap { [$0.after ?? -1, $0.count] },
                      words: diff.words(in: number, starts: index.starts).flatMap { word in
                          let line = index.line(at: word.lowerBound), start = index.starts[line]
                          return [line, word.lowerBound - start, word.upperBound - start]
                      })
        }
    }

    private static func embed(_ pictures: [String: Data]) -> [String: String] {
        var found: [String: String] = [:]
        for (reference, data) in pictures {
            // read again here, since a picture can come from another machine
            guard let type = ImagePage.mimeType(sniffing: data), let pixels = ImageHeader.pixels(data),
                  ImagePage.allowsPixels(width: pixels.width, height: pixels.height) else { continue }
            found[reference] = "data:\(type);base64,\(data.base64EncodedString())"
        }
        return found
    }

    /// shell is the empty page the scripts fill. Nothing in it or in the frame it makes may load, run or be sent anywhere.
    public static func shell(style: String) -> String {
        """
        <!doctype html><html><head><meta charset="utf-8">\
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:; \
        font-src data:; media-src data:; base-uri 'none'; form-action 'none'">\
        <meta name="viewport" content="width=device-width, initial-scale=1"><style>\(style)</style></head>\
        <body><div id="sheet"></div></body></html>
        """
    }
}

/// ReviewPage is a review shown by the bundled page, which draws what `state` holds and sends what the user does.
@MainActor
public final class ReviewPage {
    /// Step is what is left to the app after a message.
    public enum Step: Equatable {
        case none
        /// unanswered are the items of the questions that held a submit back.
        case unanswered([String])
        case whole
        case open(URL)
        /// selected is text the user just selected with the mouse.
        case selected(String)
        /// go is an item on another file of the folder, `writes` to open its text there.
        case go(ReviewModel.Target, writes: Bool)
    }

    private struct State: Encodable {
        struct Editing: Encodable {
            let id: Int
            let text: String
            let isNew: Bool
        }

        struct Item: Encodable {
            let key: String
            let kind: String
            let card: String?
            /// place names what the item is about; the page leaves it out where the spot says it all.
            let place: String?
            /// short is the place in the list of notes.
            let short: String
            let path: String?
            let lines: [Int]?
            /// file is the file of a patch the item is about, and row the line it is under, nil for the whole file or a line
            /// the page leaves out.
            let file: Int?
            let row: Int?
            let exact: Bool
            let text: String
            let picks: [Int]
            let none: Bool
            let open: Bool
            let missing: Bool
            let hint: String
            let editing: Editing?
            /// elsewhere is an item on a file that is not shown, which only the lists have.
            let elsewhere: Bool
        }

        struct Bar: Encodable {
            let notes: Int
            let cards: Int
            let unanswered: Int
            let open: Int
            let alert: String?
            let problem: String?
            let unsaved: Bool
            let saving: Bool
            let submit: String
            let cancel: String
            let away: Bool
            let whole: Bool
            let wholeFits: Bool
            /// fileNote is whether there is a file on screen to write a note on.
            let fileNote: Bool
        }

        let items: [Item]
        let bar: Bar
        let pause: String?
        let flushes: Int
        let leave: Int?
    }

    public let model: ReviewModel
    public private(set) var document: ReviewPageDocument
    /// whole is whether a patch shows whole files; wholeFits is whether it can.
    public var whole = false
    public let wholeFits: Bool
    private var notesHidden = false
    private var hasParts = false
    /// isListing is true while the page has a list open, whose filter takes the typing.
    public private(set) var isListing = false
    /// height is what the bar and the cards need on a page without a text, 0 until it is laid out.
    public private(set) var height: Double = 0
    /// canWrite is asked before a note is opened, nil where nothing refuses one.
    public var canWrite: (@MainActor (ReviewAnchor) -> Bool)?
    /// hides is asked whether the notes on a file wait for its text, nil where none do.
    public var hides: (@MainActor (String?) -> Bool)?
    private var leave: Int?
    private var targets: [String: ReviewModel.Target] = [:]

    public init(_ model: ReviewModel, document: ReviewPageDocument, wholeFits: Bool = false) {
        self.model = model
        self.document = document
        self.wholeFits = wholeFits
    }

    /// show takes the same review laid out again.
    public func show(_ document: ReviewPageDocument) { self.document = document }

    /// anchors are the places a patch shows the lines of, besides its changes.
    public var anchors: Set<ReviewAnchor> { Self.anchors(model) }

    public static func anchors(_ model: ReviewModel) -> Set<ReviewAnchor> {
        var found = Set(model.review.cards.map(\.anchor) + model.draft.notes.map(\.anchor))
        if case .note(let anchor) = model.editor?.target { found.insert(anchor) }
        return found
    }

    /// isNarrow is whether a note is about lines the patch on the page leaves out.
    public var isNarrow: Bool {
        guard let places = document.places, !whole else { return false }
        return anchors.contains { $0.lines != nil && !document.anchors.contains($0) && places.lines(of: $0) == nil }
    }

    /// status is what the app's own strip shows over the page.
    public var status: ReviewStatus {
        var status = model.status
        (status.notesHidden, status.hasParts) = (notesHidden, hasParts)
        return status
    }

    // MARK: From the page

    /// take does what `message` asks. A message about an editor that is no longer the open one is late and changes nothing.
    public func take(_ message: ReviewPageMessage) -> Step {
        switch message.action {
        case .ready: break
        case .write: target(of: message).map(open)
        case .typed: hear(message)
        case .save:
            let typed = hear(message)
            if let number = message.leave {
                leave = number
                if typed { model.leave() }
            } else if typed {
                model.save()
            }
        case .cancelEdit: if isOpen(message.editor) { model.cancelEditor() }
        case .delete: if isOpen(message.editor) { model.deleteText() }
        case .choose:
            if let index = message.index, index >= 0, let card = message.card.flatMap(model.review.card) { _ = model.choose(index, of: card) }
        case .submit: return submit(asks: message.asks ?? false)
        case .cancel: model.cancel()
        case .later: model.later()
        // a folder's needs a path, and one of no file changes nothing
        case .again: model.saveAgain(document.file == nil ? anchor(ofFile: 0) ?? ReviewAnchor() : ReviewAnchor(path: ""))
        case .key: model.disarm()
        case .shown:
            (notesHidden, hasParts, isListing) = (message.hidden ?? false, message.parts ?? 0 > 1, message.listing ?? false)
            height = message.height ?? 0
        case .go: if let target = message.key.flatMap({ targets[$0] }) { return .go(target, writes: message.writes == true) }
        case .whole: return wholeFits ? .whole : .none
        case .selected: if let text = message.text { return .selected(text) }
        case .open:
            if let url = message.url.flatMap(URL.init(string:)), ["http", "https"].contains(url.scheme?.lowercased()), url.host != nil { return .open(url) }
        }
        return .none
    }

    private func open(_ target: ReviewModel.Target) {
        if case .note(let anchor) = target, model.editor == nil, canWrite?(anchor) == false { return }
        _ = model.open(target)
    }

    /// submit sends the answer, or says which questions hold it back.
    public func submit(asks: Bool = false) -> Step {
        guard model.submit(asks: asks) == .unanswered else { return .none }
        return .unanswered(model.review.cards.filter { model.missing.contains($0.id) }.map { Self.key(.card($0.id)) })
    }

    /// hear takes the text of editor `id` as the page has it now.
    @discardableResult
    public func hear(editor id: Int?, text: String?) -> Bool {
        guard isOpen(id), let text else { return false }
        model.typed(text)
        return true
    }

    @discardableResult
    private func hear(_ message: ReviewPageMessage) -> Bool { hear(editor: message.editor, text: message.text) }

    private func isOpen(_ editor: Int?) -> Bool { editor != nil && model.editor?.id == editor }

    private func anchor(ofFile file: Int) -> ReviewAnchor? {
        if let shown = document.file { return shown.path.map { ReviewAnchor(path: $0) } }
        guard let diff = document.diff else { return ReviewAnchor() }
        return diff.files.indices.contains(file) ? ReviewAnchor(path: diff.files[file].path) : nil
    }

    private func target(of message: ReviewPageMessage) -> ReviewModel.Target? {
        if let key = message.key { return targets[key] }
        if let file = message.file { return anchor(ofFile: file).map { .note($0) } }
        if let lines = message.lines, lines.count == 2 { return .note(ReviewAnchor(path: document.file?.path, lines: ReviewLines(lines[0], lines[1]))) }
        guard let row = message.row, let places = document.places else { return nil }
        return (message.change == true ? places.changeAnchor(at: row) : places.anchor(at: row)).map { .note($0) }
    }

    // MARK: To the page

    /// key names an item on the page.
    public static func key(_ target: ReviewModel.Target) -> String {
        switch target {
        case .card(let id): "card \(id)"
        case .note(let anchor): "note \(anchor.side?.rawValue ?? "") \(anchor.lines?.label ?? "") \(anchor.path ?? "")"
        }
    }

    /// state is all the page draws besides the document, as JSON; `flushes` is the last hand-over of text that is done.
    public func state(flushes: Int) -> String {
        targets = [:]
        var items = model.review.cards.map { item(.card($0.id), at: $0.anchor, card: $0) }
        items += model.draft.notes.map { item(.note($0.anchor), at: $0.anchor) }
        if case .note(let anchor) = model.editor?.target, model.draft.note(at: anchor) == nil { items.append(item(.note(anchor), at: anchor)) }
        let status = model.status
        let bar = State.Bar(notes: status.notes, cards: status.cards, unanswered: status.unanswered, open: status.open, alert: status.alert.map { $0.button == .cancel ? "cancel" : "submit" },
                            problem: status.problem, unsaved: status.unsaved, saving: model.isSaving, submit: status.submitLabel, cancel: status.cancelLabel, away: status.away,
                            whole: whole, wholeFits: wholeFits, fileNote: anchor(ofFile: 0) != nil)
        // a folder's files follow each other as they do in its tree
        let paths = document.file == nil ? [] : Set(items.compactMap(\.path)).sorted(by: FileTree.precedes)
        let ranks = Dictionary(uniqueKeysWithValues: paths.enumerated().map { ($1, $0) })
        func place(_ item: State.Item, _ offset: Int) -> [Int] { [item.path.flatMap { ranks[$0] } ?? 0] + position(item, offset) }
        let sorted = items.enumerated().sorted { place($0.element, $0.offset).lexicographicallyPrecedes(place($1.element, $1.offset)) }
        let state = State(items: sorted.map(\.element), bar: bar, pause: model.pause, flushes: flushes, leave: leave)
        return (try? JSONEncoder().encode(state)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    // where an item follows: the row it is under in a patch, the last of its lines in a text, its element in rendered HTML
    private func position(_ item: State.Item, _ offset: Int) -> [Int] {
        if let file = item.file { return [file, item.row ?? -1, offset] }
        guard let lines = item.lines else { return [-1, -1, offset] }
        return model.review.kind == .html ? [lines[0], lines[1], offset] : [lines[1], 0, offset]
    }

    private func item(_ target: ReviewModel.Target, at anchor: ReviewAnchor, card: ReviewCard? = nil) -> State.Item {
        let key = Self.key(target)
        targets[key] = target
        let reply = model.shown(target), row = document.places?.lines(of: anchor)?.upperBound
        let exact = row.map { document.places?.anchor(at: $0) == anchor } ?? false
        let kind = switch card?.kind {
        case .question: "question"
        case .remark: "remark"
        case .change: "change"
        case nil: "note"
        }
        let place = anchor.label
        let editing = model.editor.flatMap { $0.target == target ? State.Editing(id: $0.id, text: $0.text, isNew: $0.isNew) : nil }
        let hint = card.map { $0.kind == .question ? "your answer" : "reply" }
            ?? (anchor.lines == nil ? "note for the whole \(model.review.kind == .html ? "page" : "file")"
                : model.review.kind == .html ? "note for this element" : "note for \(exact ? "this line" : place ?? "")")
        let short = anchor.lines.map { (anchor.side == .old ? "old " : "") + $0.label } ?? "file"
        // the place alone does not say which file of a patch it is in
        let missing = row == nil && anchor.lines != nil && document.diff != nil ? [anchor.path, place].compactMap(\.self).joined(separator: ", ") : place
        return State.Item(key: key, kind: kind, card: card?.id, place: missing, short: short, path: anchor.path, lines: anchor.lines.map { [$0.first, $0.last] },
                          file: document.diff.map { $0.file(of: anchor) ?? 0 }, row: row, exact: exact, text: reply.text,
                          picks: card.map { card in card.options.indices.filter { reply.picks.contains(card.options[$0].label) } } ?? [],
                          none: reply.none, open: card.map { !model.draft.isAnswered($0) } ?? false,
                          missing: card.map { model.missing.contains($0.id) } ?? false, hint: hint, editing: editing,
                          elsewhere: document.file.map { $0.path != anchor.path || hides?($0.path) == true } ?? false)
    }
}
