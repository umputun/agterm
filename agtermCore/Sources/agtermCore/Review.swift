import Foundation

/// ReviewKind is what a review shows: a text or markdown document, a git patch, a rendered HTML page, or a folder.
public enum ReviewKind: String, Codable, Sendable {
    case document, diff, html, folder
}

/// ReviewFormat is how a review is drawn: a text file, whose path gives its language and layout, rendered markdown, a
/// patch, a rendered HTML page, or the folder at `root` as a tree beside its picked file.
public enum ReviewFormat: Codable, Equatable, Sendable {
    case text(path: String), markdown, diff, html, folder(root: String)
}

/// ReviewSide is the side of a patch a line number counts on.
public enum ReviewSide: String, Codable, Sendable, CaseIterable {
    case old, new
}

/// ReviewLines is an inclusive range of 1-based source lines.
public struct ReviewLines: Codable, Hashable, Sendable {
    public let first: Int
    public let last: Int

    public init(_ first: Int, _ last: Int) {
        self.first = first
        self.last = last
    }

    /// init reads `N` or `N-M`, nil for anything else or an empty range.
    public init?(_ text: String) {
        guard let match = text.wholeMatch(of: /(\d+)(?:-(\d+))?/), let first = Int(match.1) else { return nil }
        guard let last = match.2.map({ Int($0) }) ?? first, first >= 1, first <= last else { return nil }
        self.init(first, last)
    }

    public var label: String { first == last ? String(first) : "\(first)-\(last)" }
}

/// ReviewAnchor is the place a card or note is about. It names source lines and never shown rows, so wrapping,
/// folding and switching to whole files cannot move it. `lines` nil means the whole document, or `path`'s whole file.
public struct ReviewAnchor: Codable, Hashable, Sendable {
    /// path is the file inside a patch or a folder, nil in every other review.
    public let path: String?
    /// side is set exactly for lines of a patch.
    public let side: ReviewSide?
    public let lines: ReviewLines?

    public init(path: String? = nil, side: ReviewSide? = nil, lines: ReviewLines? = nil) {
        self.path = path
        self.side = side
        self.lines = lines
    }
}

/// Review is what was opened, fixed for its whole life; the reviewed bytes are stored beside it.
public struct Review: Codable, Equatable, Sendable {
    /// diffTitle is the title of a diff opened without one.
    public static let diffTitle = "git diff"

    public let id: UUID
    public let title: String
    /// path names the document in the answer, as the caller sees it: a file, a folder, or a diff's git command.
    public let path: String
    public let kind: ReviewKind
    public let cards: [ReviewCard]
    /// tag is the opener's own word for what the review is, which agterm only gives back.
    public let tag: String?

    public init(id: UUID = UUID(), title: String, path: String, kind: ReviewKind, cards: [ReviewCard] = [], tag: String? = nil) {
        self.id = id
        self.title = title
        self.path = path
        self.kind = kind
        self.cards = cards
        self.tag = tag
    }

    public func card(_ id: String) -> ReviewCard? { cards.first { $0.id == id } }

    /// firstCard is the first card of a folder review in the order of its tree.
    public var firstCard: ReviewCard? {
        cards.min { left, right in
            let (left, right) = (left.anchor, right.anchor)
            if left.path != right.path { return FileTree.precedes(left.path ?? "", right.path ?? "") }
            return left.lines?.first ?? -1 < right.lines?.first ?? -1
        }
    }

    public var format: ReviewFormat {
        switch kind {
        case .document: return MarkdownPage.isMarkdown(path) ? .markdown : .text(path: path)
        case .diff: return .diff
        case .html: return .html
        case .folder: return .folder(root: path)
        }
    }

    /// page is the overlay source that shows this review.
    var page: HtmlSource { .review(id, title: title, format: format) }
}

public struct ReviewNote: Codable, Equatable, Sendable {
    public let anchor: ReviewAnchor
    public let text: String

    public init(anchor: ReviewAnchor, text: String) {
        self.anchor = anchor
        self.text = text
    }
}

public struct ReviewReply: Codable, Equatable, Sendable {
    public var picks: [String]
    public var text: String
    /// none says every option of a multiple-choice question was declined.
    public var none: Bool
    /// seeded marks options the card came with checked, which are an answer but nothing the user entered.
    public var seeded: Bool

    public init(picks: [String] = [], text: String = "", none: Bool = false, seeded: Bool = false) {
        self.picks = picks
        self.text = text
        self.none = none
        self.seeded = seeded
    }

    /// takeChoice takes the options of `other` and leaves the text.
    mutating func takeChoice(of other: ReviewReply) { (picks, none, seeded) = (other.picks, other.none, other.seeded) }

    var isAnswer: Bool { none || !picks.isEmpty || !ReviewText.isBlank(text) }
}

/// ReviewEdit is one change to a draft: a blank note or an empty reply removes that item.
public enum ReviewEdit: Codable, Equatable, Sendable {
    case note(ReviewAnchor, String)
    case reply(card: String, ReviewReply)

    /// isBlankNote is true for one that takes a note away.
    var isBlankNote: Bool { if case .note(_, let text) = self { ReviewText.isBlank(text) } else { false } }
}

/// ReviewDraft is what the user made so far. `revision` grows with every change, so a screen editing an older draft is told.
public struct ReviewDraft: Codable, Equatable, Sendable {
    public internal(set) var revision = 0
    public internal(set) var notes: [ReviewNote] = []
    public internal(set) var replies: [String: ReviewReply] = [:]

    /// init starts from the options `review`'s cards came with checked.
    public init(for review: Review) {
        for card in review.cards {
            let picks = card.options.filter(\.checked).map(\.label)
            if !picks.isEmpty { replies[card.id] = ReviewReply(picks: picks, seeded: true) }
        }
    }

    public func note(at anchor: ReviewAnchor) -> String? { notes.first { $0.anchor == anchor }?.text }

    /// paths are the files the cards and notes of a patch or folder `review` are about.
    public func paths(in review: Review) -> Set<String> { Set((review.cards.map(\.anchor) + notes.map(\.anchor)).compactMap(\.path)) }

    public func isAnswered(_ card: ReviewCard) -> Bool { replies[card.id]?.isAnswer == true }

    /// unanswered lists the questions with no answer, in card order.
    public func unanswered(in review: Review) -> [ReviewCard] {
        review.cards.filter { $0.kind == .question && !isAnswered($0) }
    }

    /// isDeferred is whether a note on the card's whole document or file leaves its question open on purpose.
    public func isDeferred(_ card: ReviewCard) -> Bool {
        note(at: ReviewAnchor(path: card.anchor.path)) != nil
    }

    /// blocking lists the questions that hold back a submit.
    public func blocking(in review: Review) -> [ReviewCard] {
        unanswered(in: review).filter { !isDeferred($0) }
    }

    /// holdsInput is whether a cancel or submit asks again first: the user wrote a note or answered a card.
    var holdsInput: Bool {
        !notes.isEmpty || replies.values.contains { $0.isAnswer && !$0.seeded }
    }

    /// apply stores `edit`, which `ReviewContent.check` has accepted; false when it changes nothing.
    mutating func apply(_ edit: ReviewEdit) -> Bool {
        let before = self
        switch edit {
        case .note(let anchor, let text):
            let text = ReviewText.trimmingEnd(text)
            let index = notes.firstIndex { $0.anchor == anchor }
            if ReviewText.isBlank(text) {
                if let index { notes.remove(at: index) }
            } else if let index {
                notes[index] = ReviewNote(anchor: anchor, text: text)
            } else {
                notes.append(ReviewNote(anchor: anchor, text: text))
            }
        case .reply(let card, let reply):
            let old = replies[card] ?? ReviewReply()
            var next = ReviewReply(picks: reply.picks, text: ReviewText.trimmingEnd(reply.text), none: reply.none)
            // an editor closed without a change is not the user answering the card
            next.seeded = reply.seeded || (old.seeded && next.picks == old.picks && next.text == old.text && next.none == old.none)
            replies[card] = next.isAnswer ? next : nil
        }
        guard self != before else { return false }
        revision += 1
        return true
    }
}

/// ReviewText holds the text rules notes, replies and cards share.
enum ReviewText {
    /// maxBytes caps one note, reply or card text in UTF-8 bytes.
    static let maxBytes = 64 << 10

    static func isBlank(_ text: String) -> Bool { text.allSatisfy(\.isWhitespace) }

    static func trimmingEnd(_ text: String) -> String {
        guard let last = text.lastIndex(where: { !$0.isWhitespace }) else { return "" }
        return String(text[...last])
    }
}
