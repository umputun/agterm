import Foundation

/// ReviewContent is the reviewed text as places in it are checked and named.
public enum ReviewContent: Sendable {
    /// document is a file's lines; in `blocks` text (markdown, HTML) a blank line draws nothing a card could sit on.
    case document(lines: [String], blocks: Bool)
    case patch(ReviewPatch)
    /// folder is a folder's files, whose lines only the machine that keeps the review checks: nil on any other.
    case folder(ReviewFiles?)

    /// document splits `text` the way the viewers number it: any line break ends a line, a last one adds none.
    public static func document(_ text: String, blocks: Bool) -> ReviewContent {
        var lines = TextPage.normalizingBreaks(text).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if lines.count > 1, lines.last?.isEmpty == true { lines.removeLast() }
        return .document(lines: lines, blocks: blocks)
    }

    /// problem says why `anchor` names no place in this content, nil when it names one.
    public func problem(with anchor: ReviewAnchor) -> String? {
        switch self {
        case .document(let lines, let blocks):
            if anchor.path != nil || anchor.side != nil { return "path and side are for a diff" }
            guard let range = anchor.lines else { return nil }
            guard range.first >= 1, range.first <= range.last, range.last <= lines.count else {
                return "lines \(range.label) are outside 1-\(lines.count)"
            }
            if blocks, lines[(range.first - 1)...(range.last - 1)].allSatisfy(ReviewText.isBlank) {
                return "lines \(range.label) are blank; pin it to the block it is about"
            }
            return nil
        case .patch(let patch):
            guard let path = anchor.path else { return "a diff needs the path of a file in it" }
            guard let file = patch.file(of: anchor) else { return "no file \(path) in the diff" }
            guard let range = anchor.lines else { return anchor.side == nil ? nil : "side needs lines" }
            guard let side = anchor.side else { return "lines in a diff need side old or new" }
            guard range.first >= 1, range.first <= range.last, file.lineIndexes(range, side: side) != nil else {
                return "lines \(range.label) are not on the \(side.rawValue) side of \(path)"
            }
            return nil
        case .folder(let files):
            guard let path = anchor.path else { return "a folder needs the path of a file in it" }
            guard anchor.side == nil else { return "side is for a diff" }
            guard let files else { return nil }
            switch files.content(path) {
            case .failure(let error): return error.message
            case .success(let content?): return content.problem(with: ReviewAnchor(lines: anchor.lines))
            case .success(nil): return anchor.lines == nil ? nil : "\(path) has no lines"
            }
        }
    }

    /// check refuses an edit that names no place, no card of `review`, or an answer its card does not take; it returns
    /// the edit as the draft stores it.
    public func check(_ edit: ReviewEdit, review: Review) -> Result<ReviewEdit, ReviewEditError> {
        switch edit {
        case .note(let anchor, let text):
            // taking a note away needs no copy of its file
            if case .folder = self, anchor.path != nil, edit.isBlankNote { return .success(edit) }
            if let problem = problem(with: anchor) { return .failure(ReviewEditError(message: problem)) }
            guard text.utf8.count <= ReviewText.maxBytes else {
                return .failure(ReviewEditError(message: "text is over \(ReviewText.maxBytes >> 10) KB"))
            }
            return .success(edit)
        case .reply(let id, let reply):
            guard let card = review.card(id) else { return .failure(ReviewEditError(message: "no card \(id)")) }
            guard let reply = card.normalized(reply) else { return .failure(ReviewEditError(message: "\(id) does not take that answer")) }
            return .success(.reply(card: id, reply))
        }
    }

    /// marker is the change mark a plain answer writes beside `anchor`'s lines: `-` for old line numbers, `+` for
    /// added lines, a space for the rest.
    func marker(_ anchor: ReviewAnchor) -> String {
        guard case .patch(let patch) = self, let side = anchor.side, let range = anchor.lines else { return " " }
        if side == .old { return "-" }
        guard let file = patch.file(of: anchor), let found = file.lineIndexes(range, side: side) else { return " " }
        return found.allSatisfy { file.lines[$0].kind == .added } ? "+" : " "
    }

    /// order sorts notes as an answer lists them: the whole document or file first, then by line, files as the page lists them.
    func order(_ lhs: ReviewAnchor, _ rhs: ReviewAnchor) -> Bool {
        if let left = lhs.path, let right = rhs.path, left != right {
            guard case .patch(let patch) = self else { return FileTree.precedes(left, right) }
            return patch.index(of: left) ?? 0 < patch.index(of: right) ?? 0
        }
        return position(lhs) < position(rhs)
    }

    private func position(_ anchor: ReviewAnchor) -> (Int, Int) {
        guard let range = anchor.lines else { return (-1, 0) }
        guard case .patch(let patch) = self, let side = anchor.side,
              let file = patch.file(of: anchor), let found = file.lineIndexes(range, side: side),
              let first = found.first, let last = found.last else { return (range.first, range.last) }
        return (file.lines[first].row, file.lines[last].row)
    }
}

/// ReviewEditError says why an edit was refused.
public struct ReviewEditError: Error, Equatable, Sendable {
    public let message: String

    public init(message: String) { self.message = message }
}

/// ReviewPatch is a git patch read into files and numbered lines, from the stored patch or from a view made of it.
public struct ReviewPatch: Sendable {
    /// Line is one row inside a hunk; `old` and `new` are its 1-based numbers, 0 on the side it is not on.
    public struct Line: Equatable, Sendable {
        public let kind: DiffRow.Kind
        public let old: Int
        public let new: Int
        /// row is the 0-based row of the patch text.
        public let row: Int
        let bytes: Range<Int>

        func number(_ side: ReviewSide) -> Int { side == .old ? old : new }
    }

    /// File is one file of the patch; one that is binary or only renamed has no lines.
    public struct File: Sendable {
        public let path: String
        /// row is the 0-based row its header starts on.
        public internal(set) var row: Int
        public internal(set) var lines: [Line] = []
        var header: Range<Int>

        /// lineIndexes finds the rows of `range` on `side`, in order; nil unless every line of it is in the patch.
        func lineIndexes(_ range: ReviewLines, side: ReviewSide) -> [Int]? {
            var low = 0, high = lines.count
            // the numbers of rows on the other side are 0, so the search counts how far the side has got at a row
            while low < high {
                let middle = (low + high) / 2
                if reached(middle, side) < range.first { low = middle + 1 } else { high = middle }
            }
            var found: [Int] = []
            var expected = range.first
            while low < lines.count, expected <= range.last {
                let number = lines[low].number(side)
                if number == expected {
                    found.append(low)
                    expected += 1
                } else if number != 0 {
                    return nil
                }
                low += 1
            }
            return expected > range.last ? found : nil
        }

        private func reached(_ index: Int, _ side: ReviewSide) -> Int {
            var index = index
            while index >= 0 {
                if lines[index].number(side) != 0 { return lines[index].number(side) }
                index -= 1
            }
            return 0
        }
    }

    public private(set) var files: [File] = []
    private let bytes: [UInt8]
    private var indexes: [String: Int] = [:]

    /// text is the patch as it is stored and shown.
    public var text: String { String(decoding: bytes, as: UTF8.self) }

    /// cleaned makes a patch git printed safe to show with every row still one row: a control character inside a line
    /// becomes its visible symbol, and a byte that is no text the replacement character.
    public static func cleaned(_ data: Data) -> String {
        var out: [UInt8] = []
        out.reserveCapacity(data.count)
        let bytes = [UInt8](data)
        for (index, byte) in bytes.enumerated() {
            if byte == 0x0D, index + 1 < bytes.count, bytes[index + 1] == 0x0A { continue }
            if byte == 0x7F {
                out.append(contentsOf: [0xE2, 0x90, 0xA1])
            } else if byte < 0x20, byte != 0x0A, byte != 0x09 {
                out.append(contentsOf: [0xE2, 0x90, 0x80 + byte])
            } else {
                out.append(byte)
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    /// init reads `text`, which `cleaned` made. A changed line that looks like a header stays a line, since hunks count.
    public init(_ text: String) {
        bytes = Array(text.utf8)
        var row = 0, start = 0
        var old = 0, new = 0, oldLeft = 0, newLeft = 0
        while start < bytes.count {
            let end = bytes[start...].firstIndex(of: 0x0A) ?? bytes.count
            defer { row += 1; start = end + 1 }
            let mark = start < end ? bytes[start] : 0x20
            if oldLeft > 0 || newLeft > 0 || (mark == UInt8(ascii: "\\") && files.last?.lines.isEmpty == false) {
                let kind: DiffRow.Kind = switch mark {
                case UInt8(ascii: "\\"): .noNewline
                case UInt8(ascii: "-"): .removed
                case UInt8(ascii: "+"): .added
                default: .context
                }
                let onOld = kind == .removed || kind == .context, onNew = kind == .added || kind == .context
                files[files.count - 1].lines.append(Line(kind: kind, old: onOld ? old : 0, new: onNew ? new : 0, row: row, bytes: start..<end))
                if onOld { old += 1; oldLeft -= 1 }
                if onNew { new += 1; newLeft -= 1 }
                continue
            }
            if Self.fileMarks.contains(where: bytes[start..<end].starts(with:)) {
                files.append(File(path: "", row: row, header: start..<end))
                continue
            }
            guard let file = files.indices.last else { continue }
            if mark == UInt8(ascii: "@"), let hunk = TextPage.hunkHeader(String(decoding: bytes[start..<end], as: UTF8.self)) {
                (old, oldLeft, new, newLeft) = (hunk.old, hunk.oldCount, hunk.new, hunk.newCount)
            } else if files[file].lines.isEmpty {
                files[file].header = files[file].header.lowerBound..<end
            }
        }
        files = files.map { file in
            var named = File(path: Self.path(ofHeader: String(decoding: bytes[file.header], as: UTF8.self)), row: file.row, header: file.header)
            named.lines = file.lines
            return named
        }
        for (index, file) in files.enumerated() where indexes[file.path] == nil { indexes[file.path] = index }
    }

    private static func path(ofHeader header: String) -> String {
        unmergedPath(header) ?? TextPage.diffSections(in: header).first?.path ?? ""
    }

    // what a file's first row starts with; git prints the second alone for a conflicted file it compares with nothing
    private static let fileMarks = [Array("diff ".utf8), Array(unmergedMark.utf8)]
    private static let unmergedMark = "* Unmerged path "

    /// unmergedPath is the path of a file with a merge conflict, whose changes are not read.
    static func unmergedPath(_ header: String) -> String? {
        let row = header.prefix { $0 != "\n" }
        // git leaves this name unquoted
        if row.hasPrefix(unmergedMark) { return String(row.dropFirst(unmergedMark.count)) }
        guard let mark = ["diff --cc ", "diff --combined "].first(where: row.hasPrefix) else { return nil }
        let path = String(row.dropFirst(mark.count))
        return path.hasPrefix("\"") ? TextPage.unquoted(path).value : path
    }

    public func index(of path: String) -> Int? { indexes[path] }

    /// file is the part of the patch `anchor` is in: git prints two for a path that changed its type, one per side.
    func file(of anchor: ReviewAnchor) -> File? {
        guard let path = anchor.path, let index = indexes[path] else { return nil }
        guard let lines = anchor.lines, let side = anchor.side, files[index].lineIndexes(lines, side: side) == nil else { return files[index] }
        return files[(index + 1)...].first { $0.path == path && $0.lineIndexes(lines, side: side) != nil } ?? files[index]
    }

    /// fileIndex is where that file is in `files`.
    func fileIndex(of anchor: ReviewAnchor) -> Int? {
        guard let file = file(of: anchor) else { return nil }
        return files.firstIndex { $0.header == file.header }
    }

    /// content is a line's text without its mark.
    func content(of line: Line) -> ArraySlice<UInt8> { bytes[line.bytes].dropFirst() }

    /// numbered is this patch with `files`, whose rows count something else than the patch's.
    func numbered(_ files: [File]) -> ReviewPatch {
        var patch = self
        patch.files = files
        return patch
    }

    func header(of file: File) -> String { String(decoding: bytes[file.header], as: UTF8.self) }

    func size(ofFileAt index: Int) -> Int {
        (index + 1 < files.count ? files[index + 1].header.lowerBound : bytes.count) - files[index].header.lowerBound
    }

    /// anchor is the place a note on patch row `row` is about: a removed line on the old side, any other line on the
    /// new one. nil for a row that is no line of a file.
    public func anchor(atRow row: Int) -> ReviewAnchor? {
        guard let (file, index) = find(row), let anchor = Self.anchor(file, index...index) else { return nil }
        return anchor
    }

    /// changeAnchor is the whole run of added or removed lines row `row` belongs to, nil when it is no change.
    public func changeAnchor(atRow row: Int) -> ReviewAnchor? {
        guard let (file, index) = find(row), [.added, .removed].contains(file.lines[index].kind) else { return nil }
        var first = index, last = index
        while first > 0, file.lines[first - 1].kind == file.lines[index].kind { first -= 1 }
        while last + 1 < file.lines.count, file.lines[last + 1].kind == file.lines[index].kind { last += 1 }
        return Self.anchor(file, first...last)
    }

    private static func anchor(_ file: File, _ range: ClosedRange<Int>) -> ReviewAnchor? {
        let first = file.lines[range.lowerBound], last = file.lines[range.upperBound]
        guard first.kind != .noNewline else { return nil }
        let side: ReviewSide = first.kind == .removed ? .old : .new
        return ReviewAnchor(path: file.path, side: side, lines: ReviewLines(first.number(side), last.number(side)))
    }

    private func find(_ row: Int) -> (File, Int)? {
        guard let file = files.last(where: { $0.row <= row }), let first = file.lines.first, row >= first.row else { return nil }
        var low = 0, high = file.lines.count
        while low < high {
            let middle = (low + high) / 2
            if file.lines[middle].row < row { low = middle + 1 } else { high = middle }
        }
        return low < file.lines.count && file.lines[low].row == row ? (file, low) : nil
    }

    /// view is this patch cut to `context` lines around each change and around each of `anchors`, as git prints it.
    public func view(context: Int = 3, around anchors: [ReviewAnchor] = []) -> String {
        var out: [UInt8] = []
        let places = Dictionary(grouping: anchors) { $0.path ?? "" }
        for file in files {
            out.append(contentsOf: bytes[file.header])
            out.append(0x0A)
            guard !file.lines.isEmpty else { continue }
            var shown = [Bool](repeating: false, count: file.lines.count)
            let show = { (index: Int, shown: inout [Bool]) in
                for near in max(0, index - context)...min(file.lines.count - 1, index + context) { shown[near] = true }
            }
            for (index, line) in file.lines.enumerated() where line.kind == .added || line.kind == .removed { show(index, &shown) }
            for anchor in places[file.path] ?? [] {
                guard let range = anchor.lines, let side = anchor.side else { continue }
                for index in file.lineIndexes(range, side: side) ?? [] { show(index, &shown) }
            }
            for (index, line) in file.lines.enumerated() where line.kind == .noNewline && index > 0 { shown[index] = shown[index - 1] }
            appendHunks(of: file, shown: shown, to: &out)
        }
        return String(decoding: out, as: UTF8.self)
    }

    private func appendHunks(of file: File, shown: [Bool], to out: inout [UInt8]) {
        var index = 0, old = 0, new = 0
        while index < file.lines.count {
            guard shown[index] else {
                old = max(old, file.lines[index].old)
                new = max(new, file.lines[index].new)
                index += 1
                continue
            }
            let first = index
            // lines apart in the patch are apart in the file, so one hunk over both would renumber the second
            repeat { index += 1 } while index < file.lines.count && shown[index] && file.lines[index].row == file.lines[index - 1].row + 1
            let lines = file.lines[first..<index]
            let olds = lines.lazy.filter { $0.old != 0 }, news = lines.lazy.filter { $0.new != 0 }
            let header = "@@ -\(olds.first?.old ?? old),\(olds.count) +\(news.first?.new ?? new),\(news.count) @@\n"
            out.append(contentsOf: Array(header.utf8))
            for line in lines {
                out.append(contentsOf: bytes[line.bytes])
                out.append(0x0A)
                old = max(old, line.old)
                new = max(new, line.new)
            }
        }
    }
}
