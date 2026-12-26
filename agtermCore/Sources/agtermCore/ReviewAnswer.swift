import Foundation

/// ReviewOutcome is how a review ended.
public enum ReviewOutcome: String, Codable, Sendable {
    case submitted, cancelled
}

/// ReviewRoute is where a review's end came from: a viewer the user acted in, or `control` for a command and for a review
/// that ended with its session, pane or window. It is a record of the route, no proof of who acted.
public enum ReviewRoute: String, Codable, Sendable {
    case user, control
}

/// ReviewAnswer is what a review came back with, kept after its text and draft are gone. A cancelled one carries nothing
/// the user wrote.
public struct ReviewAnswer: Codable, Equatable, Sendable {
    public struct Note: Codable, Equatable, Sendable {
        public let path: String?
        public let side: ReviewSide?
        /// lines is `N` or `N-M`, nil for a note on the whole document or file.
        public let lines: String?
        public let text: String

        // a missing `lines` reads as an older format to a script; a note on the whole file says null
        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encodeIfPresent(path, forKey: .path)
            try values.encodeIfPresent(side, forKey: .side)
            try values.encode(lines, forKey: .lines)
            try values.encode(text, forKey: .text)
        }
    }

    public struct Reply: Codable, Equatable, Sendable {
        public let id: String
        public let path: String?
        public let side: ReviewSide?
        public let lines: String?
        public let picks: [String]
        public let text: String
        public let none: Bool?
        /// deferred marks a question the user left open, saying why in a note on the whole document or file.
        public let deferred: Bool?

        public func encode(to encoder: any Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(id, forKey: .id)
            try values.encodeIfPresent(path, forKey: .path)
            try values.encodeIfPresent(side, forKey: .side)
            try values.encode(lines, forKey: .lines)
            try values.encode(picks, forKey: .picks)
            try values.encode(text, forKey: .text)
            try values.encodeIfPresent(none, forKey: .none)
            try values.encodeIfPresent(deferred, forKey: .deferred)
        }
    }

    public let id: UUID
    public let title: String
    public let path: String
    public let tag: String?
    public let outcome: ReviewOutcome
    public let by: ReviewRoute
    public let notes: [Note]
    public let replies: [Reply]
    /// records are the notes as plain text, one `## path:lines (mark)` record each.
    public let records: String
    public let hasCards: Bool
    public let revision: Int
    public let endedAt: Date

    /// deferredText is the reply text of a question left open.
    static let deferredText = "no choice yet, see the file note"

    init(_ review: Review, draft: ReviewDraft, content: ReviewContent, outcome: ReviewOutcome, by: ReviewRoute, at date: Date) {
        let own = outcome == .cancelled ? [] : draft.notes.sorted { content.order($0.anchor, $1.anchor) }
        id = review.id
        title = review.title
        path = review.path
        tag = review.tag
        self.outcome = outcome
        self.by = by
        notes = own.map { Note(path: $0.anchor.path, side: $0.anchor.side, lines: $0.anchor.lines?.label, text: $0.text) }
        replies = outcome == .cancelled ? [] : review.cards.compactMap { card in
            let lines = card.anchor.lines?.label
            if let reply = draft.replies[card.id], reply.isAnswer {
                return Reply(id: card.id, path: card.anchor.path, side: card.anchor.side, lines: lines, picks: reply.picks,
                             text: reply.text, none: reply.none ? true : nil, deferred: nil)
            }
            guard card.kind == .question, draft.isDeferred(card) else { return nil }
            return Reply(id: card.id, path: card.anchor.path, side: card.anchor.side, lines: lines, picks: [],
                         text: Self.deferredText, none: nil, deferred: true)
        }
        records = own.map { Self.record($0, path: $0.anchor.path ?? review.path, marker: content.marker($0.anchor)) }.joined(separator: "\n")
        hasCards = !review.cards.isEmpty
        revision = draft.revision
        endedAt = date
    }

    /// record is one note as revdiff prints it. A line of its text that looks like a record header gets a space, so a
    /// parser never reads it as the next note.
    private static func record(_ note: ReviewNote, path: String, marker: String) -> String {
        let head = note.anchor.lines.map { "## \(path):\($0.label) (\(marker))" } ?? "## \(path) (file-level)"
        let body = note.text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { $0.drop(while: \.isWhitespace).hasPrefix("## ") ? " " + $0 : String($0) }
        return head + "\n" + body.joined(separator: "\n") + "\n"
    }

    private struct Printed: Encodable {
        let id: UUID
        let outcome: ReviewOutcome
        let by: ReviewRoute
        let path: String
        let notes: [Note]
        let replies: [Reply]
    }

    /// json is the answer object `review result` prints.
    public var json: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let printed = Printed(id: id, outcome: outcome, by: by, path: path, notes: notes, replies: replies)
        return (try? encoder.encode(printed)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    /// text is the answer as `review result` prints it: the object when the review had cards, else the plain records.
    public var text: String { hasCards ? json : records }
}
