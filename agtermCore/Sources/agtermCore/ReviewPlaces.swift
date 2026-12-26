import Foundation

/// ReviewPlaces maps the lines a viewer lays a review's text out in to places in the reviewed source and back. A line is
/// a 0-based row of the whole laid-out text, folded parts included.
public struct ReviewPlaces: Sendable {
    private enum Layout: Sendable {
        case text(count: Int, records: [Int]?)
        case blocks([ReviewLines?], source: [Bool])
        case patch(ReviewPatch)
    }

    private let layout: Layout

    /// init reads a text file of `count` lines; `records` is the first shown line of each source line once its records are
    /// laid out, then the shown line count.
    public init(count: Int, records: [Int]? = nil) { layout = .text(count: count, records: records) }

    /// init reads the patch as it is shown.
    public init(patch: ReviewPatch) { layout = .patch(patch) }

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
    /// rendered markdown. In a patch's file with no lines, such as a binary one, it is the file.
    public func anchor(at line: Int) -> ReviewAnchor? {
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
        case .patch(let patch):
            if let anchor = patch.anchor(atRow: line) { return anchor }
            return patch.files.last { $0.row <= line }.flatMap { $0.lines.isEmpty ? ReviewAnchor(path: $0.path) : nil }
        }
    }

    /// largestLine is the largest line number a patch shows, 0 for any other text.
    public var largestLine: Int {
        guard case .patch(let patch) = layout else { return 0 }
        return patch.files.compactMap(\.lines.last).map { max($0.old, $0.new) }.max() ?? 0
    }

    /// changeAnchor is the whole run of added or removed lines shown line `line` belongs to, nil outside a change.
    public func changeAnchor(at line: Int) -> ReviewAnchor? {
        guard case .patch(let patch) = layout else { return nil }
        return patch.changeAnchor(atRow: line)
    }

    /// fileAnchor is the whole document, or in a patch the file shown line `line` belongs to.
    public func fileAnchor(at line: Int) -> ReviewAnchor? {
        guard case .patch(let patch) = layout else { return ReviewAnchor() }
        return (patch.files.last { $0.row <= line } ?? patch.files.first).map { ReviewAnchor(path: $0.path) }
    }

    /// lines are the shown lines `anchor` is about, a patch file's header for the whole file. nil when none is, as for the
    /// whole document or a place this layout does not show.
    public func lines(of anchor: ReviewAnchor) -> ClosedRange<Int>? {
        switch layout {
        case .text(let count, let records):
            guard let lines = anchor.lines, lines.last <= records.map({ $0.count - 1 }) ?? count else { return nil }
            guard let records else { return (lines.first - 1)...(lines.last - 1) }
            return records[lines.first - 1]...max(records[lines.first - 1], records[lines.last] - 1)
        case .blocks(let blocks, let source):
            guard let lines = anchor.lines else { return nil }
            return Self.find(lines, in: blocks, source: source)
        case .patch(let patch):
            guard let file = patch.file(anchor.path ?? "") else { return nil }
            guard let lines = anchor.lines else { return patch.headerRows(of: file) }
            guard let found = file.lineIndexes(lines, side: anchor.side ?? .new), let first = found.first, let last = found.last else { return nil }
            return file.lines[first].row...file.lines[last].row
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
    /// headerRows are the rows of `file`'s header, down to the one before its first hunk.
    public func headerRows(of file: File) -> ClosedRange<Int> { file.row...(file.row + header(of: file).count { $0 == "\n" }) }

    /// languages maps each path a file's header names, as it spells it, to the file's language, for the files small enough to
    /// highlight.
    public var languages: [String: String] {
        var found: [String: String] = [:]
        for (index, file) in files.enumerated() where size(ofFileAt: index) <= TextPage.maxHighlightBytes {
            found.merge(TextPage.diffLanguages(in: header(of: file))) { first, _ in first }
        }
        return found
    }
}
