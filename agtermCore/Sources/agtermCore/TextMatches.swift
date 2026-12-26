import Foundation

/// TextMatches holds a query's matches in a text page's shown text: case-insensitive but code unit for code unit as `text.js` matches, never overlapping, in text order,
/// as UTF-16 offset ranges. `current` is the index of the match the page has made current, nil when none.
public struct TextMatches: Equatable, Sendable {
    public let query: String
    public private(set) var matches: [Range<Int>] = []
    public var current: Int?

    /// init finds `query` in `text`, without the matches `isShowable` turns down.
    public init(query: String, in text: NSString, where isShowable: (Range<Int>) -> Bool = { _ in true }) {
        self.query = query
        matches = find(in: text, from: 0, to: text.length, where: isShowable)
    }

    /// apply follows the same edit as `TextLineIndex.apply`: the first `cut` units removed and the text from `tail` on
    /// appended. Kept matches shift, and only the first line and the text from the start of the old last line on are
    /// scanned again, so a match split across the old end is found. A query holding a line break scans everything.
    /// The current match stays on its occurrence while it survives the cut.
    public mutating func apply(cut: Int, appendedFrom tail: Int, in text: NSString) {
        let currentStart = current.map { matches[$0].lowerBound - cut }
        current = nil
        guard !query.isEmpty else { return }
        let tailBreak = text.range(of: "\n", options: [.literal, .backwards], range: NSRange(location: 0, length: tail))
        guard !query.contains("\n"), tailBreak.location != NSNotFound else {
            matches = find(in: text, from: 0, to: text.length)
            return restore(currentStart)
        }
        let headEnd = text.range(of: "\n", options: .literal, range: NSRange(location: 0, length: tail)).location
        let rescan = tailBreak.location + 1
        var next = find(in: text, from: 0, to: headEnd)
        for match in matches where match.lowerBound - cut >= headEnd && match.upperBound - cut <= rescan {
            next.append((match.lowerBound - cut)..<(match.upperBound - cut))
        }
        next += find(in: text, from: max(rescan, next.last?.upperBound ?? 0), to: text.length)
        matches = next
        restore(currentStart)
    }

    private mutating func restore(_ start: Int?) {
        current = start.flatMap(index(startingAt:))
    }

    /// index is the match starting at `offset`, nil when none does.
    public func index(startingAt offset: Int) -> Int? {
        let index = firstMatch(atOrAfter: offset)
        return index < matches.count && matches[index].lowerBound == offset ? index : nil
    }

    /// firstMatch is the index of the first match starting at or after `offset`, `matches.count` when none does.
    public func firstMatch(atOrAfter offset: Int) -> Int {
        var low = 0, high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if matches[mid].lowerBound < offset { low = mid + 1 } else { high = mid }
        }
        return low
    }

    private func find(in text: NSString, from start: Int, to end: Int, where isShowable: (Range<Int>) -> Bool = { _ in true }) -> [Range<Int>] {
        guard !query.isEmpty else { return [] }
        var found: [Range<Int>] = []
        var from = start
        while from < end {
            let hit = text.range(of: query, options: [.literal, .caseInsensitive], range: NSRange(location: from, length: end - from))
            guard hit.location != NSNotFound else { break }
            guard isShowable(hit.location..<NSMaxRange(hit)) else {
                from = hit.location + 1
                continue
            }
            found.append(hit.location..<NSMaxRange(hit))
            from = NSMaxRange(hit)
        }
        return found
    }
}
