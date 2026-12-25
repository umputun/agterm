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
    /// card is the card `review.answer` answers with `reply`; an empty reply clears its answer.
    public var card: String?
    public var reply: ReviewReply?

    public init(id: String? = nil, open: ReviewOpenRequest? = nil, anchor: ReviewAnchor? = nil, text: String? = nil,
                card: String? = nil, reply: ReviewReply? = nil) {
        self.id = id
        self.open = open
        self.anchor = anchor
        self.text = text
        self.card = card
        self.reply = reply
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
    /// kind, cards, draft and unsaved are set while the review is open.
    public var kind: ReviewKind?
    public var cards: [ReviewCard]?
    public var draft: ReviewDraft?
    /// unsaved is true when the last change is only in memory.
    public var unsaved: Bool?
    public var answer: ReviewAnswer?

    public init(_ entry: ReviewRegistry.Entry) {
        state = "open"
        id = entry.review.id.uuidString
        title = entry.review.title
        path = entry.review.path
        revision = entry.draft.revision
        kind = entry.review.kind
        cards = entry.review.cards
        draft = entry.draft
        unsaved = entry.unsaved ? true : nil
    }

    init(_ answer: ReviewAnswer) {
        state = answer.outcome.rawValue
        id = answer.id.uuidString
        title = answer.title
        path = answer.path
        revision = answer.revision
        self.answer = answer
    }
}

/// ControlReviewNode is one open review on its session's node.
public struct ControlReviewNode: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let kind: ReviewKind
    /// pane is the pane role the review covers, omitted for the whole session.
    public let pane: String?
    /// open counts the questions with no answer, notes the notes written so far.
    public let open: Int
    public let notes: Int
    public let hidden: Bool?
    /// waiting is true while no screen shows the review.
    public let waiting: Bool?
}

extension AppStore {
    /// reviewNodes are the open reviews of `session`, oldest first; nil with none.
    func reviewNodes(_ session: Session) -> [ControlReviewNode]? {
        let nodes = session.openReviews.compactMap { review -> ControlReviewNode? in
            guard let entry = ReviewRegistry.shared.entry(review.id) else { return nil }
            return ControlReviewNode(id: review.id.uuidString, title: entry.review.title, kind: entry.review.kind,
                                     pane: session.reviewSlot(review.pane)??.rawValue,
                                     open: entry.draft.unanswered(in: entry.review).count, notes: entry.draft.notes.count,
                                     hidden: entry.place.hidden ? true : nil, waiting: session.showsReview(review.id) ? nil : true)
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
        case .reviewShow, .reviewResult: return (["review", "show"], [id])
        case .reviewSubmit: return (["review", "submit"], [id])
        case .reviewCancel: return (["review", "cancel"], [id])
        case .reviewNote:
            guard let anchor = review?.anchor, let text = review?.text else { return nil }
            var words = ["review", "note"]
            if let path = anchor.path { words.append("--path=\(path)") }
            guard let lines = anchor.lines else { return (words + ["--file"], [id, text]) }
            if let side = anchor.side { words.append("--side=\(side.rawValue)") }
            return (words + ["--lines=\(lines.first)-\(lines.last)"], [id, text])
        case .reviewAnswer:
            guard let card = review?.card, let reply = review?.reply else { return nil }
            var words = ["review", "answer"] + reply.picks.map { "--pick=\($0)" }
            if reply.none { words.append("--none") }
            if !reply.text.isEmpty { words.append("--text=\(reply.text)") }
            return (words.count == 2 ? words + ["--clear"] : words, [id, card])
        default: return nil
        }
    }
}
