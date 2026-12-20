import Foundation

/// Parses Markdown into styled runs and wraps them to the native panel grid.
public enum HudMarkdown {
    public struct Style: OptionSet, Hashable, Sendable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }
        public static let bold = Style(rawValue: 1)
        public static let italic = Style(rawValue: 2)
        public static let strikethrough = Style(rawValue: 4)
        public static let dim = Style(rawValue: 8)
        public static let underline = Style(rawValue: 16)
        public static let detectedLink = Style(rawValue: 32)
    }

    public struct Run: Equatable, Sendable {
        public var text: String
        public var style: Style
        /// A Markdown destination or a detected URL or path, preserved across line breaks.
        public var link: String?
        /// span places this fragment in the visible text of its link, so a cut one can be found.
        var span: Span?
    }

    /// Span is a fragment's scalar offset into the visible text of one link occurrence, and that text.
    struct Span: Equatable, Sendable {
        var offset: Int
        var text: String
    }

    /// Line is one logical row. `lead` prefixes its first wrapped row (indent, quote bars, list marker) and `hang`
    /// every continuation, so wrapped list text hangs under the item rather than under the marker.
    struct Line: Equatable, Sendable {
        enum Kind: Equatable, Sendable {
            /// text wraps at word boundaries.
            case text
            /// code wraps at the width, keeping every space.
            case code
            /// table never wraps; a row wider than the panel is clipped.
            case table
            /// rule is a thematic break, drawn across whatever width the row is laid out at.
            case rule
        }

        var lead: String
        var hang: String
        var runs: [Run]
        var kind: Kind = .text

        static let blank = Line(lead: "", hang: "", runs: [])
    }

    static let codeIndent = "  "
    static let quoteBar = "│ "
    static let bullet = "• "
    static let minRuleWidth = 3
    static let tabWidth = 4

    /// lines parses `source` as standard markdown. Blocks are separated by one blank row, except blocks
    /// sharing a list, since the parser does not say whether a list was tight or loose.
    /// off Darwin the source comes back as plain lines, so nothing measured from them may be published as a panel's size.
    static func lines(_ source: String) -> [Line] {
        let text = source.precomposedStringWithCanonicalMapping
        #if canImport(Darwin)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .full,
                                                              failurePolicy: .returnPartiallyParsedIfPossible)
        if let parsed = try? AttributedString(markdown: text, options: options) {
            var walker = Walker()
            for run in parsed.runs {
                walker.add(Segment(text: String(parsed[run.range].characters),
                                   inline: run.inlinePresentationIntent ?? [], link: run.link),
                           block: run.presentationIntent?.components ?? [])
            }
            return walker.finish()
        }
        #endif
        return text.split(separator: "\n", omittingEmptySubsequences: false).map {
            Line(lead: "", hang: "", runs: [Run(text: sanitized(String($0)), style: [])])
        }
    }

    /// rendersVisibleText reports whether `source` lays out to at least one non-space cell.
    static func rendersVisibleText(_ source: String) -> Bool {
        #if !canImport(Darwin) && canImport(Markdown)
        return paintsVisibleText(source)
        #else
        return rows(lines(source), width: HudLayout.maxColumns).contains { row in
            row.contains { run in run.text.unicodeScalars.contains { !$0.properties.isWhitespace } }
        }
        #endif
    }

    /// sanitized replaces control characters the parser decoded from entities (`&#27;`, `&#10;`) so none can
    /// reach the terminal or split a row. A tab in running text becomes a space; code blocks expand theirs
    /// before this runs.
    static func sanitized(_ text: String) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x09: out.append(" ")
            case 0..<0x20, 0x7f: out.append("\u{FFFD}")
            default: out.append(scalar)
            }
        }
        return String(out)
    }

    /// Mark visible URLs and absolute paths before wrapping so every fragment has the full destination.
    /// Explicit Markdown destinations always win over the text of their labels.
    private static let linkPattern: NSRegularExpression? = {
        // Follow Ghostty's URL and rooted-path branches. Dotted paths only extend across spaces
        // into another path component. A diagnostic's trailing colon ends either kind of path.
        let url = #"(?:(?:https?|ftp)://|mailto:|file:)[\w\-.~:/?#@!$&*+,;=%()\[\]]+"#
        let part = #"[\w\-.~:/?#@!$&*+;=%]"#
        let space = #"(?<!:) (?!\w+://|\.{0,2}/|~/)"#
        let dotted = #"(?=\#(part)*\.)\#(part)+(?:\#(space)\#(part)*[/.])*"#
        let directory = #"(?!\#(part)*\.)\#(part)+(?:\#(space)\#(part)+)*"#
        let path = #"~?/(?!/)(?:\#(dotted)|\#(directory))(?<!:)"#
        return try? NSRegularExpression(pattern: #"(?i)(?<![\w:/.])(?:\#(url)|\#(path))"#)
    }()

    /// Keep balanced URL brackets (including IPv6 hosts). Leave path punctuation intact so
    /// LinkPolicy can try the literal filename before its trimmed spellings.
    private static func destination(_ match: Substring) -> Substring {
        if match.hasPrefix("/") || match.hasPrefix("~/") { return match }
        var brackets: [(Character, String.Index)] = []
        var end = match.endIndex
        for index in match.indices {
            let ch = match[index]
            if ch == "(" || ch == "[" {
                brackets.append((ch == "(" ? ")" : "]", index))
            } else if ch == ")" || ch == "]" {
                guard brackets.last?.0 == ch else { end = index; break }
                brackets.removeLast()
            }
        }
        var url = match[..<(brackets.first?.1 ?? end)]
        while url.last == "." || url.last == "," { url.removeLast() }
        return url
    }

    /// isSlashCommand tells a bare command such as /help from a path. The matcher carries a rooted path across
    /// spaces into the prose after one ("/help for help."), so the first word alone decides, and a root-level
    /// name with no extension needs an explicit Markdown link.
    private static func isSlashCommand(_ raw: String) -> Bool {
        guard raw.hasPrefix("/") else { return false }
        var head = raw.prefix { $0 != " " }
        while let last = head.last, ".,;:!?".contains(last) { head = head.dropLast() }
        return !head.dropFirst().contains("/") && !head.contains(".")
    }

    static func detectingLinks(_ run: Run) -> [Run] {
        guard run.link == nil, let linkPattern else { return [run] }
        let text = run.text
        var start = text.startIndex
        var result: [Run] = []
        for match in linkPattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text) else { continue }
            let candidate = destination(text[range])
            let raw = String(candidate)
            if isSlashCommand(raw) { continue }
            guard LinkPolicy.disposition(for: raw) != .ignore else { continue }
            if start < range.lowerBound {
                result.append(Run(text: String(text[start..<range.lowerBound]), style: run.style))
            }
            result.append(Run(text: raw, style: run.style.union(.detectedLink), link: raw))
            start = candidate.endIndex
        }
        guard !result.isEmpty else { return [run] }
        if start < text.endIndex { result.append(Run(text: String(text[start...]), style: run.style)) }
        return result
    }

    /// Keep explicit targets printable and restrict their schemes through the normal link policy.
    static func linkTarget(_ url: URL) -> String? {
        let raw = url.absoluteString
        guard LinkPolicy.disposition(for: raw) != .ignore,
              raw.unicodeScalars.allSatisfy({ (0x21...0x7e).contains($0.value) }) else { return nil }
        return raw
    }

    /// expandTabs replaces tabs with spaces up to the next `tabWidth` stop, counted from the line start.
    static func expandTabs(_ line: String) -> String {
        var out = ""
        var column = 0
        for scalar in line.unicodeScalars {
            if scalar == "\t" {
                let pad = tabWidth - column % tabWidth
                out += String(repeating: " ", count: pad)
                column += pad
                continue
            }
            out.unicodeScalars.append(scalar)
            column += 1
        }
        return out
    }

    #if canImport(Darwin)
    fileprivate struct Segment {
        let text: String
        let inline: InlinePresentationIntent
        let link: URL?
    }

    /// Block is one parsed block: consecutive runs sharing the innermost block identity.
    fileprivate struct Block {
        /// components run innermost first, as Foundation orders them.
        let components: [PresentationIntent.IntentType]
        var segments: [Segment]

        var kind: PresentationIntent.Kind? { components.first?.kind }

        var listIDs: Set<Int> {
            Set(components.compactMap { component in
                switch component.kind {
                case .orderedList, .unorderedList: return component.identity
                default: return nil
                }
            })
        }

        var tableID: Int? {
            components.first { if case .table = $0.kind { return true } else { return false } }?.identity
        }

        var tableColumns: Int {
            for component in components { if case .table(let columns) = component.kind { return columns.count } }
            return 0
        }
    }

    /// PendingTable collects a table's cells by position: Foundation emits no run for an empty cell, nor for
    /// a body row whose cells are all empty, so arrival order alone would shift later cells left.
    fileprivate struct PendingTable {
        let id: Int
        let first: Block
        let columns: Int
        var header: [Int: [Run]]?
        /// body rows keyed by the parser's 1-based row index, cells by column index
        var rows: [Int: [Int: [Run]]] = [:]

        var grid: [[[Run]]] {
            let last = rows.keys.max() ?? 0
            let body = last > 0 ? (1...last).map { rows[$0] ?? [:] } : []
            return ((header.map { [$0] } ?? []) + body).map { row in (0..<columns).map { row[$0] ?? [] } }
        }
    }

    fileprivate struct Walker {
        var out: [Line] = []
        var current: Block?
        var table: PendingTable?
        var seenItems: Set<Int> = []
        var lastListIDs: Set<Int>?

        mutating func add(_ segment: Segment, block components: [PresentationIntent.IntentType]) {
            // a run with no block intent (a raw HTML block) never merges with its neighbor
            let key = components.first?.identity
            if let current, key != nil, current.components.first?.identity == key {
                self.current?.segments.append(segment)
                return
            }
            flushBlock()
            current = Block(components: components, segments: [segment])
        }

        mutating func finish() -> [Line] {
            flushBlock()
            flushTable()
            return out
        }

        private mutating func flushBlock() {
            guard let block = current else { return }
            current = nil
            if case .tableCell = block.kind, let tableID = block.tableID {
                addCell(block, tableID: tableID)
                return
            }
            flushTable()
            emit(render(block), for: block)
        }

        private mutating func addCell(_ block: Block, tableID: Int) {
            if table?.id != tableID { flushTable() }
            guard case .tableCell(let column) = block.kind, let row = block.components.dropFirst().first else { return }
            var pending = table ?? PendingTable(id: tableID, first: block, columns: block.tableColumns)
            switch row.kind {
            case .tableHeaderRow:
                pending.header = (pending.header ?? [:]).merging([column: cellRuns(block, base: .bold)]) { $1 }
            case .tableRow(let index):
                pending.rows[index, default: [:]][column] = cellRuns(block, base: [])
            default:
                return
            }
            table = pending
        }

        private func cellRuns(_ block: Block, base: Style) -> [Run] {
            inlineRows(block.segments, base: base).flatMap { $0 }
        }

        /// flushTable frames the table in box-drawing borders, with a rule under the header when it has one.
        /// The top border takes the container's lead, so a table opening a list item carries its marker once.
        private mutating func flushTable() {
            guard let pending = table else { return }
            table = nil
            let grid = pending.grid
            var widths = [Int](repeating: 0, count: pending.columns)
            for row in grid {
                for (index, cell) in row.enumerated() { widths[index] = max(widths[index], HudMarkdown.width(cell)) }
            }
            let (lead, hang) = prefixes(pending.first.components.dropFirst(3))
            func border(_ left: String, _ join: String, _ right: String) -> [Run] {
                let segments = widths.map { String(repeating: "─", count: $0 + 2) }
                return [Run(text: left + segments.joined(separator: join) + right, style: [])]
            }
            func framed(_ row: [[Run]]) -> [Run] {
                var runs = [Run(text: "│ ", style: [])]
                for (index, cell) in row.enumerated() {
                    if index > 0 { runs.append(Run(text: " ", style: [])) }
                    runs += cell
                    let pad = String(repeating: " ", count: widths[index] - HudMarkdown.width(cell) + 1)
                    runs.append(Run(text: pad + "│", style: []))
                }
                return runs
            }
            var rows = [border("┌", "┬", "┐")]
            for (offset, row) in grid.enumerated() {
                rows.append(framed(row))
                if offset == 0, pending.header != nil { rows.append(border("├", "┼", "┤")) }
            }
            rows.append(border("└", "┴", "┘"))
            emit(rows.enumerated().map { Line(lead: $0.offset == 0 ? lead : hang, hang: hang, runs: $0.element, kind: .table) },
                 for: pending.first)
        }

        private mutating func emit(_ lines: [Line], for block: Block) {
            guard !lines.isEmpty else { return }
            let listIDs = block.listIDs
            if let last = lastListIDs, last.isDisjoint(with: listIDs) || listIDs.isEmpty {
                out.append(.blank)
            }
            lastListIDs = listIDs
            out += lines
        }

        private mutating func render(_ block: Block) -> [Line] {
            let (lead, hang) = prefixes(block.components.dropFirst())
            switch block.kind {
            case .codeBlock:
                var body = block.segments.map(\.text).joined().split(separator: "\n", omittingEmptySubsequences: false)
                if body.last?.isEmpty == true { body.removeLast() }
                return body.enumerated().map { index, raw in
                    Line(lead: (index == 0 ? lead : hang) + HudMarkdown.codeIndent, hang: hang + HudMarkdown.codeIndent,
                         runs: [Run(text: sanitized(expandTabs(String(raw))), style: [])], kind: .code)
                }
            case .thematicBreak:
                return [Line(lead: lead, hang: hang, runs: [], kind: .rule)]
            case .header:
                return textLines(inlineRows(block.segments, base: .bold), lead: lead, hang: hang)
            case nil:
                // a raw HTML block: its source, one row per line
                var body = block.segments.map(\.text).joined().split(separator: "\n", omittingEmptySubsequences: false)
                while body.last?.isEmpty == true { body.removeLast() }
                return textLines(body.map { [Run(text: sanitized(String($0)), style: [])] }, lead: lead, hang: hang)
            default:
                return textLines(inlineRows(block.segments, base: []), lead: lead, hang: hang)
            }
        }

        private func textLines(_ rows: [[Run]], lead: String, hang: String) -> [Line] {
            rows.enumerated().map { Line(lead: $0.offset == 0 ? lead : hang, hang: hang, runs: $0.element) }
        }

        /// inlineRows maps inline intents onto styles and splits at hard breaks; a soft break is a space.
        /// A link is its label, underlined when a click can open it.
        private func inlineRows(_ segments: [Segment], base: Style) -> [[Run]] {
            var rows: [[Run]] = [[]]
            for segment in segments {
                if segment.inline.contains(.lineBreak) {
                    rows.append([])
                    continue
                }
                var style = base
                if segment.inline.contains(.stronglyEmphasized) { style.insert(.bold) }
                if segment.inline.contains(.emphasized) { style.insert(.italic) }
                if segment.inline.contains(.strikethrough) { style.insert(.strikethrough) }
                let target = segment.link.flatMap(HudMarkdown.linkTarget)
                if target != nil { style.insert(.underline) }
                let text = segment.inline.contains(.softBreak) ? " " : sanitized(segment.text)
                rows[rows.count - 1].append(Run(text: text, style: style, link: target))
            }
            return rows
        }

        /// prefixes walks the containers outermost first: a quote adds a bar to both prefixes, and a list
        /// item adds its marker to `lead` only for the item's first block, spaces of the same width otherwise.
        private mutating func prefixes(_ containers: ArraySlice<PresentationIntent.IntentType>) -> (String, String) {
            var lead = ""
            var hang = ""
            var ordered = false
            for component in containers.reversed() {
                switch component.kind {
                case .blockQuote:
                    lead += HudMarkdown.quoteBar
                    hang += HudMarkdown.quoteBar
                case .orderedList:
                    ordered = true
                case .unorderedList:
                    ordered = false
                case .listItem(let ordinal):
                    let marker = ordered ? "\(ordinal). " : HudMarkdown.bullet
                    let pad = String(repeating: " ", count: HudLayout.cellCount(marker))
                    lead += seenItems.insert(component.identity).inserted ? marker : pad
                    hang += pad
                default:
                    break
                }
            }
            return (lead, hang)
        }
    }
    #endif
}

extension HudMarkdown {
    private struct Cell {
        let scalar: Unicode.Scalar
        let style: Style
        let link: String?
        let span: Span?
    }

    static let ellipsis = "…"
    static let ruleGlyph = "─"

    /// rows wraps `lines` at `width` cells. Every row starts with its line's lead (first row) or hang
    /// (continuations); a blank line is one empty row. A rule spans the widest other row, and its glyphs
    /// number at least `minRuleWidth` after any container prefix.
    static func rows(_ lines: [Line], width: Int) -> [[Run]] {
        var widest = 0
        let rows = lines.map { line -> [[Run]] in
            guard line.kind != .rule else { return [] }
            var linked = line
            linked.runs = placingLinks(line.runs.flatMap(detectingLinks))
            let result = wrapped(linked, width: width)
            widest = max(widest, result.map(HudMarkdown.width).max() ?? 0)
            return result
        }
        let ruleWidth = min(max(widest, minRuleWidth), width)
        return zip(lines, rows).flatMap { line, result in
            line.kind == .rule ? wrapped(line, width: ruleWidth) : result
        }
    }

    /// placingLinks gives each linked run its span: adjacent runs with one target, such as the styled parts
    /// of `[read **this**](url)`, form one occurrence, as HudLinkClick reads them.
    private static func placingLinks(_ runs: [Run]) -> [Run] {
        var out = runs
        var start = 0
        while start < out.count {
            guard let link = out[start].link else {
                start += 1
                continue
            }
            var end = start + 1
            while end < out.count, out[end].link == link { end += 1 }
            let text = out[start..<end].map(\.text).joined()
            var offset = 0
            for index in start..<end {
                out[index].span = Span(offset: offset, text: text)
                offset += out[index].text.unicodeScalars.count
            }
            start = end
        }
        return out
    }

    /// fitted clips `rows` to a `columns` x `rows` budget. A row too wide keeps `columns - 1` cells and ends in
    /// `…`; too many rows keep `limit - 1` and end in a dimmed `… N more`, N counting every hidden row.
    static func fitted(_ rows: [[Run]], columns: Int, rows limit: Int) -> [[Run]] {
        guard limit > 0, columns > 0 else { return [] }
        var kept = rows
        if rows.count > limit {
            kept = Array(rows.prefix(limit - 1))
            kept.append([Run(text: "\(ellipsis) \(rows.count - kept.count) more", style: .dim)])
        }
        return unlinkingCutTargets(kept.map { clipped($0, columns: columns) })
    }

    /// unlinkingCutTargets drops the target of every link whose visible text the budget cut, labels included:
    /// a click opens the whole target, and a parser-normalized one cannot be checked against what is shown.
    /// Fragments of one link chain by offset in reading order; only the spaces a wrap drops may lie between two,
    /// before the first or after the last.
    private static func unlinkingCutTargets(_ rows: [[Run]]) -> [[Run]] {
        func blank(_ scalars: ArraySlice<Unicode.Scalar>) -> Bool { scalars.allSatisfy { $0 == " " } }
        struct Chain {
            let link: String
            let text: [Unicode.Scalar]
            let whole: Bool
            var reached: Int
        }
        var chains: [Chain] = []
        var chainOf: [Int] = []
        for run in rows.joined() {
            guard let span = run.span, let link = run.link else { continue }
            let end = span.offset + run.text.unicodeScalars.count
            let text = Array(span.text.unicodeScalars)
            if let last = chains.last, last.link == link, last.text == text,
               last.reached <= span.offset, blank(text[last.reached..<span.offset]) {
                chains[chains.count - 1].reached = end
            } else {
                chains.append(Chain(link: link, text: text, whole: blank(text[..<span.offset]), reached: end))
            }
            chainOf.append(chains.count - 1)
        }
        var next = chainOf.makeIterator()
        return rows.map { row in
            row.map { run in
                guard run.span != nil, let index = next.next() else { return run }
                let chain = chains[index]
                guard !chain.whole || !blank(chain.text[chain.reached...]) else { return run }
                return Run(text: run.text, style: run.style.subtracting([.detectedLink, .underline]))
            }
        }
    }

    static func clipped(_ row: [Run], columns: Int) -> [Run] {
        guard width(row) > columns else { return row }
        guard columns > 0 else { return [] }
        return merged(Array(cells(row).prefix(columns - 1))) + [Run(text: ellipsis, style: [])]
    }

    static func width(_ row: [Run]) -> Int {
        row.reduce(0) { $0 + HudLayout.cellCount($1.text) }
    }

    private static func wrapped(_ line: Line, width: Int) -> [[Run]] {
        let leadWidth = HudLayout.cellCount(line.lead)
        switch line.kind {
        case .rule:
            let glyphs = String(repeating: ruleGlyph, count: max(width - leadWidth, minRuleWidth))
            return [prefixed(line.lead, [Run(text: glyphs, style: [])])]
        case .table:
            return [prefixed(line.lead, line.runs)]
        case .code, .text:
            let limits = (first: max(width - leadWidth, 1), rest: max(width - HudLayout.cellCount(line.hang), 1))
            let broken = line.kind == .code ? hardWrapped(cells(line.runs), limits: limits)
                : wordWrapped(cells(line.runs), limits: limits)
            return broken.enumerated().map { prefixed($0.offset == 0 ? line.lead : line.hang, merged($0.element)) }
        }
    }

    private static func hardWrapped(_ cells: [Cell], limits: (first: Int, rest: Int)) -> [[Cell]] {
        var rows: [[Cell]] = []
        var rest = cells[...]
        repeat {
            let limit = rows.isEmpty ? limits.first : limits.rest
            rows.append(Array(rest.prefix(limit)))
            rest = rest.dropFirst(limit)
        } while !rest.isEmpty
        return rows
    }

    /// wordWrapped breaks at spaces, carrying each word's styles across the break, and splits a word longer
    /// than the row. Spaces are kept as written, the line's leading ones included, since code spans and raw
    /// HTML carry their spacing as content; they are dropped at a row break and at the line's end.
    private static func wordWrapped(_ cells: [Cell], limits: (first: Int, rest: Int)) -> [[Cell]] {
        var rows: [[Cell]] = []
        var current: [Cell] = []
        var limit: Int { rows.isEmpty ? limits.first : limits.rest }
        for (index, entry) in words(cells).enumerated() {
            var word = (index == 0 ? entry.separator + entry.word : entry.word)[...]
            if !current.isEmpty {
                if current.count + entry.separator.count + word.count <= limit {
                    current += entry.separator + word
                    continue
                }
                rows.append(current)
                current = []
            }
            while word.count > limit {
                rows.append(Array(word.prefix(limit)))
                word = word.dropFirst(limit)
            }
            current = Array(word)
        }
        if !current.isEmpty || rows.isEmpty { rows.append(current) }
        return rows
    }

    /// words splits `cells` at spaces, pairing each word with the run of spaces before it.
    private static func words(_ cells: [Cell]) -> [(word: [Cell], separator: [Cell])] {
        var out: [(word: [Cell], separator: [Cell])] = []
        var word: [Cell] = []
        var separator: [Cell] = []
        for cell in cells {
            if cell.scalar == " " {
                if !word.isEmpty {
                    out.append((word, separator))
                    word = []
                    separator = []
                }
                separator.append(cell)
                continue
            }
            word.append(cell)
        }
        if !word.isEmpty { out.append((word, separator)) }
        return out
    }

    private static func cells(_ runs: [Run]) -> [Cell] {
        runs.flatMap { run in
            run.text.unicodeScalars.enumerated().map { index, scalar in
                Cell(scalar: scalar, style: run.style, link: run.link,
                     span: run.span.map { Span(offset: $0.offset + index, text: $0.text) })
            }
        }
    }

    private static func merged(_ cells: [Cell]) -> [Run] {
        var runs: [Run] = []
        for cell in cells {
            if let last = runs.last, last.style == cell.style, last.link == cell.link,
               last.span.map({ $0.offset + last.text.unicodeScalars.count }) == cell.span?.offset {
                runs[runs.count - 1].text.unicodeScalars.append(cell.scalar)
            } else {
                runs.append(Run(text: String(cell.scalar), style: cell.style, link: cell.link, span: cell.span))
            }
        }
        return runs
    }

    private static func prefixed(_ prefix: String, _ runs: [Run]) -> [Run] {
        prefix.isEmpty ? runs : [Run(text: prefix, style: [])] + runs
    }
}
