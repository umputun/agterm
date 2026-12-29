import Foundation

/// ReviewPlaces maps the lines a viewer lays a review's text out in to places in the reviewed source and back. A line is
/// a 0-based row of the whole laid-out text, folded parts included.
public struct ReviewPlaces: Sendable {
    private enum Layout: Sendable {
        case text(count: Int, records: [Int]?)
        case blocks([ReviewLines?], source: [Bool])
        case diff(ReviewDiff)
    }

    private let layout: Layout
    /// path is the file the text is one of in a folder review: the anchors here name it, and one of another file has no lines.
    public var path: String?

    /// init reads a text file of `count` lines; `records` is the first shown line of each source line once its records are
    /// laid out, then the shown line count.
    public init(count: Int, records: [Int]? = nil) { layout = .text(count: count, records: records) }

    /// init reads the patch as its files' lines alone.
    public init(diff: ReviewDiff) { layout = .diff(diff) }

    /// init reads rendered markdown: the source lines each shown line was drawn from, nil where the parser named none. A rule
    /// or a picture without a text gets no lines from it; one alone between its neighbours takes the lines left there.
    public init(blocks: [ReviewLines?], source: [String]) {
        let drawn = source.map { !ReviewText.isBlank($0) }
        var filled = blocks
        for index in blocks.indices where blocks[index] == nil {
            let before = index > 0 ? blocks[index - 1] : ReviewLines(0, 0)
            let after = index + 1 < blocks.count ? blocks[index + 1] : ReviewLines(drawn.count + 1, drawn.count + 1)
            guard let before, let after, before.last + 1 < after.first else { continue }
            let free = (before.last + 1..<after.first).filter { drawn[$0 - 1] }
            if let first = free.first, let last = free.last { filled[index] = ReviewLines(first, last) }
        }
        layout = .blocks(filled, source: drawn)
    }

    /// anchor is the place a note on shown line `line` is about, nil for a line that is no part of the source or is blank in
    /// rendered markdown.
    public func anchor(at line: Int) -> ReviewAnchor? {
        let anchor = place(of: line)
        return path == nil ? anchor : anchor.map { ReviewAnchor(path: path, side: $0.side, lines: $0.lines) }
    }

    private func place(of line: Int) -> ReviewAnchor? {
        switch layout {
        case .text(let count, nil): return line < count ? Self.anchor(line + 1) : nil
        case .text(_, let records?):
            // a CSV record over several source lines gives all of them one shown line; the gutter names the first
            guard let start = records.dropLast().last(where: { $0 <= line }), let record = records.firstIndex(of: start) else { return nil }
            return Self.anchor(record + 1)
        case .blocks(let blocks, let source):
            guard blocks.indices.contains(line), let lines = blocks[line],
                  source.dropFirst(lines.first - 1).prefix(lines.last - lines.first + 1).contains(true) else { return nil }
            return ReviewAnchor(lines: lines)
        case .diff(let diff): return diff.patch.anchor(atRow: line)
        }
    }

    /// largestLine is the largest line number shown.
    public var largestLine: Int {
        switch layout {
        case .text(let count, let records): records.map { $0.count - 1 } ?? count
        case .blocks(_, let source): source.count
        case .diff(let diff): diff.patch.files.flatMap { [$0.lines.last { $0.old > 0 }?.old, $0.lines.last { $0.new > 0 }?.new] }.compactMap(\.self).max() ?? 0
        }
    }

    /// changeAnchor is the whole run of added or removed lines shown line `line` belongs to, nil outside a change.
    public func changeAnchor(at line: Int) -> ReviewAnchor? {
        switch layout {
        case .diff(let diff): diff.patch.changeAnchor(atRow: line)
        case .text, .blocks: nil
        }
    }

    /// lines are the shown lines `anchor` is about, nil when none is, as for a whole file or a place this layout does not
    /// show.
    public func lines(of anchor: ReviewAnchor) -> ClosedRange<Int>? {
        guard path == nil || anchor.path == path else { return nil }
        switch layout {
        case .text(let count, let records):
            guard let lines = anchor.lines, lines.last <= records.map({ $0.count - 1 }) ?? count else { return nil }
            guard let records else { return (lines.first - 1)...(lines.last - 1) }
            return records[lines.first - 1]...max(records[lines.first - 1], records[lines.last] - 1)
        case .blocks(let blocks, let source):
            guard let lines = anchor.lines else { return nil }
            return Self.find(lines, in: blocks, source: source)
        case .diff(let diff): return diff.patch.rows(of: anchor)
        }
    }

    /// group is every shown line drawn from the same place as `line`, as the cells of a table's row are.
    public func group(of line: Int) -> ClosedRange<Int> {
        guard case .blocks(let blocks, _) = layout, blocks.indices.contains(line), let lines = blocks[line] else { return line...line }
        var first = line, last = line
        while first > 0, blocks[first - 1] == lines { first -= 1 }
        while last + 1 < blocks.count, blocks[last + 1] == lines { last += 1 }
        return first...last
    }

    private static func anchor(_ line: Int) -> ReviewAnchor { ReviewAnchor(lines: ReviewLines(line, line)) }

    // a line that draws nothing, such as a fence or a table's separator, belongs to the block it touches
    private static func find(_ lines: ReviewLines, in blocks: [ReviewLines?], source: [Bool]) -> ClosedRange<Int>? {
        // a note made on a newer text can come before that text does
        guard lines.last <= source.count else { return nil }
        let first = blocks.firstIndex { $0.map { $0.first <= lines.last && $0.last >= lines.first } == true }
        let last = blocks.lastIndex { $0.map { $0.first <= lines.last && $0.last >= lines.first } == true }
        if let first, let last { return first...last }
        func touching(_ from: Int, _ to: Int) -> Bool { from > to || source[(from - 1)...(to - 1)].allSatisfy(\.self) }
        if let before = blocks.lastIndex(where: { $0.map { $0.last < lines.first } == true }), let block = blocks[before],
           touching(block.last + 1, lines.last) { return before...before }
        if let after = blocks.firstIndex(where: { $0.map { $0.first > lines.last } == true }), let block = blocks[after],
           touching(lines.first, block.first - 1) { return after...after }
        return nil
    }
}

extension ReviewPatch {
    /// rows are those of the lines `anchor` is about, nil for a whole file.
    func rows(of anchor: ReviewAnchor) -> ClosedRange<Int>? {
        guard let lines = anchor.lines, let file = file(of: anchor),
              let found = file.lineIndexes(lines, side: anchor.side ?? .new), let first = found.first, let last = found.last else { return nil }
        return file.lines[first].row...file.lines[last].row
    }
}
