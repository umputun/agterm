import Foundation

/// ReviewCard is one of the agent's questions, remarks or change notes, pinned to a place in the reviewed text.
public struct ReviewCard: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case question, remark, change
    }

    /// Option is one choice of a question, named in the answer by its label.
    public struct Option: Codable, Equatable, Sendable {
        public let label: String
        public let description: String
        public let recommended: Bool
        /// checked starts a multiple-choice option selected.
        public let checked: Bool

        public init(label: String, description: String = "", recommended: Bool = false, checked: Bool = false) {
            self.label = label
            self.description = description
            self.recommended = recommended
            self.checked = checked
        }
    }

    /// id is `A1`, `A2` and on, in the order of the cards file.
    public let id: String
    public let kind: Kind
    public let text: String
    public let anchor: ReviewAnchor
    public let options: [Option]
    public let multi: Bool

    public init(id: String, kind: Kind, text: String, anchor: ReviewAnchor = ReviewAnchor(), options: [Option] = [], multi: Bool = false) {
        self.id = id
        self.kind = kind
        self.text = text
        self.anchor = anchor
        self.options = options
        self.multi = multi
    }

    /// normalized is `reply` as this card takes it: known picks once each in option order, one at most without `multi`,
    /// a typed answer in place of a single pick, and `none` only alone on a multiple choice. nil refuses the reply. It
    /// stays seeded only as exactly the options that came checked.
    public func normalized(_ reply: ReviewReply) -> ReviewReply? {
        guard reply.text.utf8.count <= ReviewText.maxBytes else { return nil }
        let chosen = Set(reply.picks)
        let picks = options.map(\.label).filter(chosen.contains)
        guard picks.count == chosen.count, multi || picks.count <= 1 else { return nil }
        guard !reply.none || (multi && picks.isEmpty) else { return nil }
        guard multi || picks.isEmpty || ReviewText.isBlank(reply.text) else { return nil }
        let seeded = reply.seeded && reply.text.isEmpty && picks == options.filter(\.checked).map(\.label)
        return ReviewReply(picks: picks, text: reply.text, none: reply.none, seeded: seeded)
    }
}

/// ReviewCardsError says what is wrong with a cards file, naming the card.
struct ReviewCardsError: Error, Equatable, Sendable {
    let message: String
}

/// ReviewCards reads the cards file: a JSON array of the agent's cards.
enum ReviewCards {
    /// maxBytes caps the cards file.
    static let maxBytes = 256 << 10

    /// parse reads the cards and checks every key, option and place against the reviewed `content`.
    static func parse(_ data: Data, content: ReviewContent) throws -> [ReviewCard] {
        let cards = try read(data)
        try check(cards, in: content)
        return cards
    }

    static func check(_ cards: [ReviewCard], in content: ReviewContent) throws {
        for card in cards {
            if let problem = content.problem(with: card.anchor) { throw ReviewCardsError(message: "\(card.id): \(problem)") }
        }
    }

    /// read reads the cards with every key and option checked, and no place.
    static func read(_ data: Data) throws -> [ReviewCard] {
        guard data.count <= maxBytes else { throw ReviewCardsError(message: "cards file is over \(maxBytes >> 10) KB") }
        let raw: [Raw]
        do {
            raw = try JSONDecoder().decode(File.self, from: data).cards
        } catch let error as ReviewCardsError {
            throw error
        } catch {
            throw ReviewCardsError(message: "cards must be a non-empty JSON array")
        }
        return raw.map(\.card)
    }

    private struct File: Decodable {
        var cards: [Raw] = []

        init(from decoder: any Decoder) throws {
            var items = try decoder.unkeyedContainer()
            while !items.isAtEnd {
                let id = "A\(cards.count + 1)"
                do {
                    cards.append(Raw(card: try Raw.read(Item(items.superDecoder(), id: id))))
                } catch is DecodingError {
                    throw ReviewCardsError(message: "\(id): must be an object")
                }
            }
            if cards.isEmpty { throw ReviewCardsError(message: "cards must be a non-empty JSON array") }
        }
    }

    /// Key is any name in an object, for finding the ones nothing reads.
    struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue _: Int) { nil }
    }

    /// Item is one JSON object of the file, reading each key with an error that names the card.
    private struct Item {
        let id: String
        let values: KeyedDecodingContainer<Key>

        init(_ decoder: any Decoder, id: String) throws {
            self.id = id
            values = try decoder.container(keyedBy: Key.self)
        }

        func fail(_ message: String) -> ReviewCardsError { ReviewCardsError(message: "\(id): \(message)") }

        func has(_ key: String) -> Bool { values.contains(Key(stringValue: key)) }

        func only(_ keys: Set<String>, _ what: String) throws {
            if let extra = values.allKeys.map(\.stringValue).filter({ !keys.contains($0) }).min() { throw fail("unknown \(what) \(extra)") }
        }

        func string(_ key: String, _ rule: String) throws -> String {
            guard let value = try? values.decode(String.self, forKey: Key(stringValue: key)) else { throw fail("\(key) must be \(rule)") }
            return value
        }

        func bool(_ key: String) throws -> Bool {
            guard has(key) else { return false }
            guard let value = try? values.decode(Bool.self, forKey: Key(stringValue: key)) else { throw fail("\(key) must be true or false") }
            return value
        }

        func isNull(_ key: String) -> Bool { (try? values.decodeNil(forKey: Key(stringValue: key))) == true }
    }

    private struct Raw {
        let card: ReviewCard

        static func read(_ item: Item) throws -> ReviewCard {
            try item.only(["kind", "text", "lines", "options", "multi", "path", "side"], "key")
            for key in ["kind", "text", "lines"] where !item.has(key) { throw item.fail("missing \(key)") }
            guard let kind = ReviewCard.Kind(rawValue: (try? item.string("kind", "")) ?? "") else {
                throw item.fail("kind must be question, remark or change")
            }
            let text = try item.string("text", "a non-blank string")
            guard !ReviewText.isBlank(text) else { throw item.fail("text must be a non-blank string") }
            guard text.utf8.count <= ReviewText.maxBytes else { throw item.fail("text is over \(ReviewText.maxBytes >> 10) KB") }
            var lines: ReviewLines?
            if !item.isNull("lines") {
                lines = ReviewLines((try? item.string("lines", "")) ?? "")
                guard lines != nil else { throw item.fail("lines must be \"N\", \"N-M\" or null") }
            }
            var side: ReviewSide?
            if item.has("side") {
                side = ReviewSide(rawValue: (try? item.string("side", "")) ?? "")
                guard side != nil else { throw item.fail("side must be old or new") }
            }
            let path = item.has("path") ? try item.string("path", "a string") : nil
            let options = try readOptions(item, kind: kind)
            let multi = try item.bool("multi")
            if item.has("multi"), options.isEmpty { throw item.fail("multi needs options") }
            if !multi, options.contains(where: \.checked) { throw item.fail("checked needs multi") }
            return ReviewCard(id: item.id, kind: kind, text: text, anchor: ReviewAnchor(path: path, side: side, lines: lines),
                              options: options, multi: multi)
        }

        private static func readOptions(_ item: Item, kind: ReviewCard.Kind) throws -> [ReviewCard.Option] {
            guard item.has("options") else { return [] }
            guard kind == .question else { throw item.fail("options need kind question") }
            guard var list = try? item.values.nestedUnkeyedContainer(forKey: Key(stringValue: "options")), !list.isAtEnd else {
                throw item.fail("options must be a non-empty array")
            }
            var options: [ReviewCard.Option] = []
            while !list.isAtEnd {
                guard let raw = try? Item(list.superDecoder(), id: item.id) else { throw item.fail("each option must be an object") }
                try raw.only(["label", "description", "recommended", "checked"], "option key")
                guard let label = try? raw.string("label", ""), !ReviewText.isBlank(label) else {
                    throw item.fail("option label must be a non-blank string")
                }
                guard !options.contains(where: { $0.label == label }) else { throw item.fail("duplicate option label \(label)") }
                let option = ReviewCard.Option(label: label, description: raw.has("description") ? try raw.string("description", "a string") : "",
                                               recommended: try raw.bool("recommended"), checked: try raw.bool("checked"))
                if option.recommended, options.contains(where: \.recommended) { throw item.fail("only one option can be recommended") }
                options.append(option)
            }
            return options
        }
    }
}

extension ReviewCard {
    /// Link is a link or an image as a card's text writes it.
    public struct Link {
        public let start: String.Index
        public let isImage: Bool
        public let target: String
    }

    /// links lists the links and images `text` writes outside code, in order.
    public static func links(in text: String) -> [Link] {
        text.matches(of: /(?m)(`+)[\s\S]*?\1(?!`)|^ {0,3}~~~[\s\S]*?^ {0,3}~~~|(!?)\[[^\[\]]*\]\(<?([^)>\s]+)>?(?:\s+"[^"]*")?\)/)
            .compactMap { match in match.3.map { Link(start: match.range.lowerBound, isImage: match.2?.isEmpty == false, target: String($0)) } }
    }
}
