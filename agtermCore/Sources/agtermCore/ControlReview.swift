import Foundation

/// ControlReviewArgs are the arguments of the `review.*` commands.
public struct ControlReviewArgs: Codable, Sendable, Equatable {
    /// id is the review's id or a unique prefix of it, on every command but `review.open`.
    public var id: String?
    /// open is what `review.open` shows.
    public var open: ReviewOpenRequest?
    /// anchor and text are the note `review.note` writes; blank text removes it.
    public var anchor: ReviewAnchor?
    public var text: String?
    /// answers are what `review.answer` and `review.submit` put on cards.
    public var answers: ReviewAnswers?
    /// content asks `review.show` for the reviewed text too, in a folder that of the file at `path`.
    public var content: Bool?
    public var path: String?

    public init(id: String? = nil, open: ReviewOpenRequest? = nil, anchor: ReviewAnchor? = nil, text: String? = nil,
                answers: ReviewAnswers? = nil, content: Bool? = nil, path: String? = nil) {
        self.id = id
        self.open = open
        self.anchor = anchor
        self.text = text
        self.answers = answers
        self.content = content
        self.path = path
    }
}

/// ReviewAnswers are answers to cards of one review, taken together or not at all.
public struct ReviewAnswers: Codable, Sendable, Equatable {
    /// Answer replaces what a card holds; an empty one takes it back. A name it does not know is an error, since leaving it
    /// out would do the same.
    public struct Answer: Codable, Sendable, Equatable {
        public var picks: [String]?
        public var text: String?
        public var none: Bool?

        public init(picks: [String]? = nil, text: String? = nil, none: Bool? = nil) {
            (self.picks, self.text, self.none) = (picks, text, none)
        }

        private enum CodingKeys: String, CodingKey { case picks, text, none }

        public init(from decoder: any Decoder) throws {
            let given = try decoder.container(keyedBy: ReviewCards.Key.self).allKeys.map(\.stringValue)
            if let name = given.first(where: { CodingKeys(rawValue: $0) == nil }) {
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "an answer has picks, text and none, not \(name)"))
            }
            let values = try decoder.container(keyedBy: CodingKeys.self)
            picks = try values.decodeIfPresent([String].self, forKey: .picks)
            text = try values.decodeIfPresent(String.self, forKey: .text)
            none = try values.decodeIfPresent(Bool.self, forKey: .none)
        }
    }

    /// revision is the draft they were made against, nil to put them on the current one.
    public let revision: Int?
    /// cards are the answers by card id.
    public let cards: [String: Answer]

    public init(revision: Int? = nil, cards: [String: Answer] = [:]) {
        self.revision = revision
        self.cards = cards
    }

    var edits: [ReviewEdit] {
        cards.sorted { $0.key < $1.key }.map { card, answer in
            .reply(card: card, ReviewReply(picks: answer.picks ?? [], text: answer.text ?? "", none: answer.none ?? false))
        }
    }
}

/// ControlReview is a review as `review.*` replies carry it: its draft while it is open, its answer after that.
public struct ControlReview: Codable, Sendable, Equatable {
    /// state is `open`, `submitted` or `cancelled`.
    public let state: String
    public let id: String
    public let title: String
    public let path: String
    public let revision: Int
    public let tag: String?
    /// kind, cards, draft and unsaved are set while the review is open.
    public var kind: ReviewKind?
    public var cards: [ReviewCard]?
    public var draft: ReviewDraft?
    /// unsaved is true when the last change is only in memory.
    public var unsaved: Bool?
    /// shownOver is the session a review shows over while it is away from its own.
    public var shownOver: String?
    /// later is when the user put the review aside, in seconds since 1970.
    public var later: Double?
    /// content is the reviewed text and pictures whether picture files go with it, both only when asked for.
    public var content: String?
    public var pictures: Bool?
    public var answer: ReviewAnswer?

    public init(_ entry: ReviewRegistry.Entry) {
        state = "open"
        id = entry.review.id.uuidString
        title = entry.review.title
        path = entry.review.path
        revision = entry.draft.revision
        tag = entry.review.tag
        kind = entry.review.kind
        cards = entry.review.cards
        draft = entry.draft
        unsaved = entry.unsaved ? true : nil
        shownOver = entry.visit?.session.uuidString
        later = entry.later?.timeIntervalSince1970
    }

    init(_ answer: ReviewAnswer) {
        state = answer.outcome.rawValue
        id = answer.id.uuidString
        title = answer.title
        path = answer.path
        revision = answer.revision
        tag = answer.tag
        self.answer = answer
    }
}

/// ControlReviewNode is one open review on its session's node.
public struct ControlReviewNode: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    /// kind is `document` for a review of a folder, which an `agtermctl` before folders could not read the tree with.
    public let kind: ReviewKind
    /// folder is true for a review of a folder, omitted otherwise.
    public let folder: Bool?
    /// pane is the pane role the review covers, omitted for the whole session.
    public let pane: String?
    /// open counts the questions with no answer, notes the notes written so far.
    public let open: Int
    public let notes: Int
    public let hidden: Bool?
    /// waiting is true while no screen shows the review.
    public let waiting: Bool?
    public let tag: String?
    /// shownOver is the session a review shows over while it is away from this one.
    public let shownOver: String?
    /// later is when the user put the review aside, in seconds since 1970.
    public let later: Double?
}

extension AppStore {
    /// reviewNodes are the open reviews of `session`, oldest first; nil with none.
    func reviewNodes(_ session: Session) -> [ControlReviewNode]? {
        let nodes = session.openReviews.compactMap { review -> ControlReviewNode? in
            guard let entry = ReviewRegistry.shared.entry(review.id) else { return nil }
            let host = entry.visit.map { self.session(withID: $0.session) } ?? session
            return ControlReviewNode(id: review.id.uuidString, title: entry.review.title,
                                     kind: entry.review.kind == .folder ? .document : entry.review.kind, folder: entry.review.kind == .folder ? true : nil,
                                     pane: session.reviewSlot(review.pane)??.rawValue,
                                     open: entry.draft.unanswered(in: entry.review).count, notes: entry.draft.notes.count,
                                     hidden: entry.shownAt.hidden ? true : nil, waiting: host?.showsReview(review.id) == true ? nil : true,
                                     tag: entry.review.tag, shownOver: entry.visit?.session.uuidString,
                                     later: entry.later?.timeIntervalSince1970)
        }
        return nodes.isEmpty ? nil : nodes
    }
}

extension ControlRequest {
    /// remoteReview is the `agtermctl` command that does this `review.*` request about review `id` on another host, with
    /// the operands the user wrote apart from the options.
    public func remoteReview(_ id: UUID) -> (arguments: [String], operands: [String])? {
        let id = id.uuidString
        let review = args?.review
        switch cmd {
        // `review result` prints the answer alone, and this reply is the whole review
        case .reviewShow where review?.content == true: return (["review", "show", "--content"] + (review?.path.map { ["--path=\($0)"] } ?? []), [id])
        case .reviewShow, .reviewResult: return (["review", "show"], [id])
        case .reviewSubmit: return (["review", "submit"] + Self.words(review?.answers), [id])
        case .reviewCancel: return (["review", "cancel"], [id])
        case .reviewLater: return (["review", "later"], [id])
        case .reviewNote:
            guard let anchor = review?.anchor, let text = review?.text else { return nil }
            var words = ["review", "note"]
            if let path = anchor.path { words.append("--path=\(path)") }
            guard let lines = anchor.lines else { return (words + ["--file"], [id, text]) }
            if let side = anchor.side { words.append("--side=\(side.rawValue)") }
            return (words + ["--lines=\(lines.first)-\(lines.last)"], [id, text])
        case .reviewAnswer:
            guard let answers = review?.answers, !answers.cards.isEmpty else { return nil }
            return (["review", "answer"] + Self.words(answers), [id])
        default: return nil
        }
    }

    private static func words(_ answers: ReviewAnswers?) -> [String] {
        var words = answers?.revision.map { ["--revision=\($0)"] } ?? []
        if let cards = answers?.cards, !cards.isEmpty, let json = try? JSONEncoder().encode(cards) {
            words.append("--answers=\(String(decoding: json, as: UTF8.self))")
        }
        return words
    }
}
