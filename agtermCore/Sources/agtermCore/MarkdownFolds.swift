import Foundation

/// MarkdownDisclosure reads `<details>` markup out of a markdown file's raw HTML blocks and drops its
/// comments. Every other tag stays text.
public enum MarkdownDisclosure {
    public enum Token: Equatable, Sendable {
        case open(expanded: Bool)
        /// summary is the line a section shows closed, with its tags stripped.
        case summary(String)
        case close
        case text(String)
    }

    /// defaultSummary names a section written without a summary, as a browser does.
    public static let defaultSummary = "Details"

    // a comment or a preformatted region is skipped whole, so an example inside it folds nothing; the quantifiers end
    // at the block's end when a closing tag is missing, which keeps the scan linear
    private static let attributes = #"(?:\s(?:"[^"]*"|'[^']*'|[^'">])*+)?"#
    private static let markup = regex(
        "<!--.*?(?:-->|\\z)|<(pre|code|script|style|textarea)\(attributes)>.*?(?:</\\1\\s*>|\\z)"
            + "|<details(\(attributes))>|(</details\\s*>)|<summary\(attributes)>((?:<!--.*?(?:-->|\\z)|[^<]++|<)*?)(?:</summary\\s*>|(?=</?details[\\s>])|\\z)")
    private static let quoted = regex(#""[^"]*"|'[^']*'"#)
    private static let expanded = regex(#"\sopen(?=[\s=/]|\z)"#)
    private static let tag = regex(#"<!--.*?-->|</?[a-z](?:"[^"]*"|'[^']*'|[^'">])*+>"#)

    /// tokens splits one HTML block. `depth` is how many sections are open around it, and `awaiting` whether the
    /// innermost has shown nothing yet, so a summary may still name it. The parser hands neighbouring blocks over as
    /// one, so outside any section a `<details>` counts at the start of any line; a stray closing tag is text.
    public static func tokens(_ html: String, depth: Int, awaiting: Bool) -> [Token] {
        let source = html as NSString
        var tokens: [Token] = [], depth = depth, awaiting = awaiting, cursor = 0
        func flush(to end: Int) {
            guard let token = text(source.substring(with: NSRange(location: cursor, length: end - cursor))) else { return }
            tokens.append(token)
            awaiting = false
        }
        for match in markup.matches(in: html, range: NSRange(location: 0, length: source.length)) {
            let at = match.range.location
            if match.range(at: 2).location != NSNotFound {
                let line = source.range(of: "\n", options: .backwards, range: NSRange(location: cursor, length: at - cursor))
                let from = line.location == NSNotFound ? cursor : line.location
                guard depth > 0 || text(source.substring(with: NSRange(location: from, length: at - from))) == nil else { continue }
                flush(to: at)
                tokens.append(.open(expanded: opens(source.substring(with: match.range(at: 2)))))
                depth += 1
                awaiting = true
            } else if match.range(at: 3).location != NSNotFound, depth > 0 {
                flush(to: at)
                tokens.append(.close)
                depth -= 1
                awaiting = false
            } else if match.range(at: 4).location != NSNotFound, awaiting,
                      text(source.substring(with: NSRange(location: cursor, length: at - cursor))) == nil {
                tokens.append(.summary(label(source.substring(with: match.range(at: 4)))))
                awaiting = false
            } else {
                continue
            }
            cursor = NSMaxRange(match.range)
        }
        flush(to: source.length)
        return tokens
    }

    /// withoutComments drops the comments from `html`. One that never closes stays, or it would hide the rest.
    public static func withoutComments(_ html: String) -> String {
        var kept = "", rest = html[...]
        while let start = rest.range(of: "<!--", options: .literal), let end = rest[start.upperBound...].range(of: "-->", options: .literal) {
            kept += rest[..<start.lowerBound]
            rest = rest[end.upperBound...]
        }
        return kept + rest
    }

    private static func text(_ value: String) -> Token? {
        let trimmed = withoutComments(value).trimmingCharacters(in: .newlines)
        return trimmed.allSatisfy(\.isWhitespace) ? nil : .text(trimmed)
    }

    private static func opens(_ attributes: String) -> Bool {
        let bare = replace(quoted, in: attributes, with: "\"")
        return expanded.firstMatch(in: bare, range: NSRange(location: 0, length: (bare as NSString).length)) != nil
    }

    private static func label(_ html: String) -> String {
        var label = replace(tag, in: html, with: "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&nbsp;", " "), ("&amp;", "&")] {
            label = label.replacingOccurrences(of: entity, with: character)
        }
        return label.isEmpty ? defaultSummary : label
    }

    private static func replace(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        // swiftlint:disable:next force_try
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
    }
}

/// MarkdownFolds is which of a laid-out markdown file's sections are open, and how offsets in its full text map to
/// the shown text, which leaves the closed bodies out. Offsets are UTF-16 units.
public struct MarkdownFolds: Equatable, Sendable {
    public struct Section: Equatable, Sendable {
        /// marker is where the summary line's triangle is.
        public var marker: Int
        /// body is what closing hides: from the summary line's end to the end of the section's last line.
        public var body: Range<Int>
        public var expanded: Bool

        public init(marker: Int, body: Range<Int>, expanded: Bool) {
            self.marker = marker
            self.body = body
            self.expanded = expanded
        }
    }

    /// sections are in document order, an outer one before those inside it.
    public let sections: [Section]
    /// open holds the open sections' indexes in `sections`.
    public private(set) var open: Set<Int>
    /// hidden are the outermost closed bodies, ascending.
    public private(set) var hidden: [Range<Int>] = []
    // removed[i] is how much of the text hidden[..<i] leaves out
    private var removed: [Int] = []

    /// init opens `open`, nil for the sections the file marks open.
    public init(sections: [Section] = [], open: Set<Int>? = nil) {
        self.sections = sections
        self.open = []
        set(open: open ?? Set(sections.indices.filter { sections[$0].expanded }))
    }

    /// init leaves out `hidden`, ascending parts of a text that has no sections.
    public init(hiding hidden: [Range<Int>]) {
        sections = []
        open = []
        self.hidden = hidden.filter { !$0.isEmpty }
        var total = 0
        removed = self.hidden.map { part in
            defer { total += part.count }
            return total
        }
    }

    public mutating func set(open: Set<Int>) {
        self.open = open.filter(sections.indices.contains)
        hidden = []
        removed = []
        var total = 0
        for (index, section) in sections.enumerated() where !self.open.contains(index) && !section.body.isEmpty {
            if let last = hidden.last, section.body.lowerBound < last.upperBound { continue }
            hidden.append(section.body)
            removed.append(total)
            total += section.body.count
        }
    }

    /// shown is where `full` sits in the shown text, nil inside a closed section.
    public func shown(_ full: Int) -> Int? {
        guard let index = lastHidden(where: { hidden[$0].lowerBound <= full }) else { return full }
        guard full >= hidden[index].upperBound else { return nil }
        return full - removed[index] - hidden[index].count
    }

    /// shown is where all of `full` sits in the shown text, nil when a closed section holds any of it.
    public func shown(_ full: Range<Int>) -> Range<Int>? {
        guard !full.isEmpty, let lower = shown(full.lowerBound), let last = shown(full.upperBound - 1),
              last - lower == full.count - 1 else { return nil }
        return lower..<(last + 1)
    }

    /// full is the full text's offset of the character shown at `shown`.
    public func full(_ shown: Int) -> Int {
        guard let index = lastHidden(where: { hidden[$0].lowerBound - removed[$0] <= shown }) else { return shown }
        return shown + removed[index] + hidden[index].count
    }

    /// closed are the closed sections whose bodies hold any of `full`; opening them all shows it.
    public func closed(over full: Range<Int>) -> Set<Int> {
        Set(sections.indices.filter { !open.contains($0) && sections[$0].body.overlaps(full) })
    }

    /// cover is the shown offset standing for `full`: its own, or the line of the outermost closed section around it.
    public func cover(_ full: Int) -> Int {
        if let shown = shown(full) { return shown }
        let section = sections.indices.first { !open.contains($0) && sections[$0].body.contains(full) }
        return section.flatMap { shown(sections[$0].marker) } ?? 0
    }

    private func lastHidden(where holds: (Int) -> Bool) -> Int? {
        var low = 0, high = hidden.count
        while low < high {
            let mid = (low + high) / 2
            if holds(mid) { low = mid + 1 } else { high = mid }
        }
        return low > 0 ? low - 1 : nil
    }
}
