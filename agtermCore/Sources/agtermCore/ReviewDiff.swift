import Foundation

/// ReviewDiff is a reviewed patch laid out as the lines of its files alone, one file after another, for a page that shows
/// one file at a time. git's headers and marks are no part of `text`: the page draws them beside it.
public struct ReviewDiff: Sendable {
    public enum Status: String, Sendable { case added = "A", deleted = "D", modified = "M", renamed = "R" }

    /// File is one file of the patch; git prints two for a path that changed its type.
    public struct File: Sendable {
        public let path: String
        public let status: Status
        /// facts are what git says about the file besides its lines: an old name, a mode, that it is binary.
        public let facts: [String]
        /// lines are its lines in `text`, none for a file whose content did not change or is binary.
        public let lines: Range<Int>
    }

    /// Gap is a run of unchanged lines the page leaves out below line `after`, or above the file's first line when nil.
    public struct Gap: Equatable, Sendable {
        public let after: Int?
        /// lines are the left out ones the text holds; `count` adds those the patch itself lacks.
        public let lines: Range<Int>
        public let count: Int
    }

    public let text: String
    public let files: [File]
    /// layout is the rows' kinds and runs, a line of `text` each.
    public let layout: DiffLayout
    // the patch with each row counted as a line of `text`
    let patch: ReviewPatch

    public init(_ source: ReviewPatch) {
        var text: [UInt8] = [], files: [File] = [], rows: [DiffRow] = [], numbered: [ReviewPatch.File] = [], hunk = 0
        for (index, file) in source.files.enumerated() {
            let first = rows.count, header = source.header(of: file)
            let language = source.size(ofFileAt: index) <= TextPage.maxHighlightBytes ? TextPage.grammar(forFile: file.path) : nil
            var own = file, before: ReviewPatch.Line?
            own.lines = []
            var open: Set<DiffRow.Kind> = []
            for line in file.lines {
                if line.kind == .noNewline {
                    before.map { _ = open.insert($0.kind) }
                    continue
                }
                if before.map({ !Self.follows(line, $0) }) ?? true { hunk += 1 }
                before = line
                own.lines.append(ReviewPatch.Line(kind: line.kind, old: line.old, new: line.new, row: rows.count, bytes: line.bytes))
                rows.append(DiffRow(kind: line.kind, hunk: hunk, language: language))
                text.append(contentsOf: source.content(of: line))
                text.append(0x0A)
            }
            own.row = first
            numbered.append(own)
            var (status, facts) = Self.facts(header)
            if open == [.removed], status != .deleted { facts.append("line break added at the end of the file") }
            if open == [.added] { facts.append(status == .added ? "no line break at the end of the file" : "line break removed at the end of the file") }
            files.append(File(path: file.path, status: status, facts: facts, lines: first..<rows.count))
        }
        self.text = String(decoding: text, as: UTF8.self)
        self.files = files
        layout = DiffLayout(rows: rows)
        patch = source.numbered(numbered)
    }

    private static func follows(_ line: ReviewPatch.Line, _ before: ReviewPatch.Line) -> Bool {
        // the row between a removed line and its marker of a missing last break is left out
        line.row <= before.row + 2 && (line.old == 0 || before.old == 0 || line.old == before.old + 1)
            && (line.new == 0 || before.new == 0 || line.new == before.new + 1)
    }

    private static func facts(_ header: String) -> (Status, [String]) {
        if ReviewPatch.unmergedPath(header) != nil { return (.modified, ["unmerged file, its changes are not shown: use --diff HEAD"]) }
        var status = Status.modified, facts: [String] = [], mode: String?
        for row in header.split(separator: "\n").dropFirst() {
            func rest(_ prefix: String) -> String? { row.hasPrefix(prefix) ? String(row.dropFirst(prefix.count)) : nil }
            if rest("new file mode ") != nil { status = .added }
            if rest("deleted file mode ") != nil { status = .deleted }
            if let old = rest("old mode ") { mode = old }
            if let new = rest("new mode "), let mode { facts.append("mode \(mode) → \(new)") }
            if let from = rest("rename from ") { (status, facts) = (.renamed, facts + ["renamed from \(from)"]) }
            if let from = rest("copy from ") { (status, facts) = (.added, facts + ["copied from \(from)"]) }
            if rest("Binary files ") != nil || rest("GIT binary patch") != nil { facts.append("binary file") }
        }
        return (status, facts)
    }

    /// file is the index of the file line `line` is in, the last one before it for a line past the end.
    public func file(at line: Int) -> Int { files.lastIndex { $0.lines.lowerBound <= line && !$0.lines.isEmpty } ?? 0 }

    /// isRun says whether `lines` follow each other in one file, with nothing left out of the patch between them.
    public func isRun(_ lines: ClosedRange<Int>) -> Bool { layout.rows[lines.lowerBound].hunk == layout.rows[lines.upperBound].hunk }

    /// file is the index of the file `anchor` is about, the first for the whole diff.
    public func file(of anchor: ReviewAnchor) -> Int? { anchor.path == nil ? 0 : patch.fileIndex(of: anchor) }

    /// numbers are line `line`'s in the old and the new file, 0 on the side it is not on.
    public func numbers(of line: Int) -> (old: Int, new: Int) {
        let index = file(at: line), lines = files[index].lines
        guard lines.contains(line) else { return (0, 0) }
        let row = patch.files[index].lines[line - lines.lowerBound]
        return (row.old, row.new)
    }

    /// gaps are what `file` leaves out: lines the patch lacks, and unless `whole` the unchanged ones further than `context`
    /// from a change and from no anchor's, but for those in `opened`.
    public func gaps(in file: Int, whole: Bool, around anchors: Set<ReviewAnchor> = [], opened: IndexSet = IndexSet(), context: Int = 3) -> [Gap] {
        let range = files[file].lines, lines = patch.files[file].lines
        guard !range.isEmpty else { return [] }
        var shown = [Bool](repeating: whole, count: lines.count)
        if !whole {
            for run in layout.bands where range.contains(run.rows.lowerBound) {
                for line in max(range.lowerBound, run.rows.lowerBound - context)...min(range.upperBound - 1, run.rows.upperBound + context) {
                    shown[line - range.lowerBound] = true
                }
            }
            for anchor in anchors where self.file(of: anchor) == file {
                guard let lines = anchor.lines, let found = patch.files[file].lineIndexes(lines, side: anchor.side ?? .new) else { continue }
                for line in found { shown[line] = true }
            }
            for line in opened where range.contains(line) { shown[line - range.lowerBound] = true }
        }
        var gaps: [Gap] = [], after: Int?, index = 0, old = 0, new = 0
        while index < lines.count {
            let from = index
            var lacking = 0
            while index < lines.count {
                lacking += max(lines[index].new - new, lines[index].old - old, 1) - 1
                guard !shown[index] else { break }
                (old, new) = (max(old, lines[index].old), max(new, lines[index].new))
                index += 1
            }
            if index > from || lacking > 0 {
                gaps.append(Gap(after: after, lines: range.lowerBound + from..<range.lowerBound + index, count: index - from + lacking))
            }
            guard index < lines.count else { break }
            after = range.lowerBound + index
            (old, new) = (max(old, lines[index].old), max(new, lines[index].new))
            index += 1
        }
        return gaps
    }

    // MARK: Changed words

    /// words are the changed parts of each removed line and the added one it became, as UTF-16 ranges in `text`, whose line
    /// starts `starts` are.
    public func words(in file: Int, starts: [Int]) -> [Range<Int>] {
        let lines = patch.files[file].lines, first = files[file].lines.lowerBound
        var found: [Range<Int>] = [], index = 0
        while index < lines.count {
            guard lines[index].kind == .removed else { index += 1; continue }
            let removed = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let added = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            for step in 0..<min(added - removed, index - added) {
                let old = removed + step, new = added + step
                guard let pair = Self.wordDiff(content(old, of: file), content(new, of: file)) else { continue }
                found += pair.old.map { $0.lowerBound + starts[first + old]..<$0.upperBound + starts[first + old] }
                found += pair.new.map { $0.lowerBound + starts[first + new]..<$0.upperBound + starts[first + new] }
            }
        }
        return found
    }

    private func content(_ line: Int, of file: Int) -> String {
        String(decoding: patch.content(of: patch.files[file].lines[line]), as: UTF8.self)
    }

    /// wordDiff is what differs between two lines, as UTF-16 ranges, nil for lines too long to compare or with too little in
    /// common for one to have become the other.
    static func wordDiff(_ old: String, _ new: String) -> (old: [Range<Int>], new: [Range<Int>])? {
        let left = tokens(old), right = tokens(new), limit = 400
        guard left.count <= limit, right.count <= limit else { return nil }
        let width = right.count + 1
        var common = [UInt16](repeating: 0, count: (left.count + 1) * width)
        for i in left.indices.reversed() {
            for j in right.indices.reversed() {
                common[i * width + j] = left[i].text == right[j].text ? common[(i + 1) * width + j + 1] + 1
                    : max(common[(i + 1) * width + j], common[i * width + j + 1])
            }
        }
        var keptLeft = Set<Int>(), keptRight = Set<Int>(), kept = 0, i = 0, j = 0
        while i < left.count, j < right.count {
            if left[i].text == right[j].text {
                keptLeft.insert(i)
                keptRight.insert(j)
                kept += left[i].range.count
                (i, j) = (i + 1, j + 1)
            } else if common[(i + 1) * width + j] >= common[i * width + j + 1] {
                i += 1
            } else {
                j += 1
            }
        }
        guard kept > 0, kept * 2 >= min(old.utf16.count, new.utf16.count) else { return nil }
        func changed(_ tokens: [Token], _ kept: Set<Int>) -> [Range<Int>] {
            var ranges: [Range<Int>] = []
            for (index, token) in tokens.enumerated() where !kept.contains(index) && !token.isBlank {
                if let last = ranges.last, last.upperBound == token.range.lowerBound {
                    ranges[ranges.count - 1] = last.lowerBound..<token.range.upperBound
                } else {
                    ranges.append(token.range)
                }
            }
            return ranges
        }
        return (changed(left, keptLeft), changed(right, keptRight))
    }

    private struct Token {
        let text: Substring
        let range: Range<Int>
        let isBlank: Bool
    }

    // a word, a run of spaces, or any other character on its own
    private static func tokens(_ line: String) -> [Token] {
        func kind(_ character: Character) -> Int { character.isLetter || character.isNumber || character == "_" ? 0 : character.isWhitespace ? 1 : 2 }
        var tokens: [Token] = [], start = line.startIndex, at = 0
        while start < line.endIndex {
            let own = kind(line[start])
            var end = line.index(after: start)
            while own != 2, end < line.endIndex, kind(line[end]) == own { end = line.index(after: end) }
            let text = line[start..<end], length = text.utf16.count
            tokens.append(Token(text: text, range: at..<at + length, isBlank: own == 1))
            (start, at) = (end, at + length)
        }
        return tokens
    }
}
