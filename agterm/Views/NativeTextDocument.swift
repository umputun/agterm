import AppKit
import SwiftHighlight
import agtermCore

/// NativeTextDocument is a text page's content as the native page draws it, kept so a theme or zoom change redraws
/// without reading the file again.
struct NativeTextDocument: Sendable {
    /// styled is the shown text and its SGR styles, which a patch does not draw.
    var styled: StyledText
    var lines: TextLineIndex
    /// log is the read a log page's text came from, nil on any other page and while its file has shown nothing.
    private(set) var log: LogFollower.Text?
    /// language is the grammar the text is highlighted in, nil when it shows plain or in its writer's colors.
    let language: String?
    let diff: DiffLayout?
    /// isDiff marks a patch, whose changes and files a page steps through even when no hunk laid out.
    let isDiff: Bool
    /// records are a laid-out JSON Lines, CSV or TSV file's first shown line of each source line, then the shown line count; nil
    /// when the text shows as written.
    let records: [Int]?
    /// isTable marks a CSV or TSV file laid out in columns, whose first row stays in view.
    let isTable: Bool
    /// markdown is a markdown page's laid-out file, nil on any other page.
    let markdown: NativeMarkdown?

    /// places maps a review's lines to places in its source, nil on any other page.
    var places: ReviewPlaces?

    var plain: String { styled.plain }

    /// Rendered is attributed text built off the main actor and handed to the view, which copies it into its storage.
    struct Rendered: @unchecked Sendable {
        let text: NSAttributedString
    }

    /// init reads `text` as the page shows it; `expand` lays its records out, as the bar's Expand does. `languages` are a
    /// patch's files to highlight by path, nil for all of them within the size limit of the whole patch.
    init(text: String, path: String, log: Bool, expand: Bool, languages: [String: String]? = nil, from start: TextStyle = TextStyle()) {
        markdown = nil
        var raw = text
        if !log, expand, let formatted = TextPage.expanded(text, language: TextPage.language(forFile: path)) {
            raw = formatted.text
            records = formatted.starts
        } else {
            records = nil
        }
        isTable = records != nil && TextPage.isTable(file: path)
        isDiff = !log && TextPage.isDiff(file: path)
        styled = StyledText.parse(raw, from: start)
        lines = TextLineIndex(styled.plain as NSString)
        // measured before escapes go and after a layout, as the web page measures it
        let highlight = raw.utf8.count <= TextPage.maxHighlightBytes
        // a unified patch shows its bands and per-file syntax whatever its escapes said, as the web page does
        if isDiff,
           let layout = TextPage.diffLayout(styled.plain, languages: languages ?? (highlight ? TextPage.diffLanguages(in: styled.plain) : [:])) {
            language = nil
            diff = layout
            return
        }
        diff = nil
        language = start.isPlain ? Self.language(of: raw, path: path) : nil
    }

    /// init reads a log's last read, empty while its file has shown nothing, opening in `start`.
    init(log: LogFollower.Text?, path: String, from start: TextStyle = TextStyle()) {
        self.init(text: log?.snapshot.text ?? "", path: path, log: true, expand: false, from: start)
        self.log = log
    }

    // text with escapes shows its writer's colors, never the language's, even when every run is plain
    private static func language(of raw: String, path: String) -> String? {
        guard raw.utf8.count <= TextPage.maxHighlightBytes, !raw.utf8.contains(0x1B) else { return nil }
        return TextPage.grammar(forFile: path)
    }

    /// cut is where the shown text starts once the raw text's first `dropped` lines are gone, nil when an escape hides
    /// line breaks and the two do not count alike, or when no such line is shown.
    func cut(dropping dropped: Int) -> Int? {
        guard dropped > 0 else { return 0 }
        return styled.hidesBreaks || dropped >= lines.starts.count - 1 ? nil : lines.starts[dropped]
    }

    /// Append is a log document after a read that only added to it: `cut` UTF-16 units left the front, `tail` came after.
    struct Append {
        let document: NativeTextDocument
        let cut: Int
        let tail: StyledText
    }

    /// appending is this log after its first `dropped` lines left and `raw` followed, as `log` holds it; nil when the
    /// text has to be laid out whole, as an escape the old end left open or syntax colors on either side need.
    func appending(_ raw: String, dropped: Int, log: LogFollower.Text, path: String) -> Append? {
        guard !styled.incomplete, language == nil, Self.language(of: log.snapshot.text, path: path) == nil,
              let cut = cut(dropping: dropped) else { return nil }
        let tail = StyledText.parse(raw, from: styled.endStyle)
        var next = self
        next.styled = styled.joined(cut: cut, with: tail)
        next.lines.apply(cut: cut, appendedFrom: styled.plain.utf16.count - cut, in: next.plain as NSString)
        next.log = log
        return Append(document: next, cut: cut, tail: tail)
    }

    func bands(_ theme: NativeTextTheme) -> [(rows: ClosedRange<Int>, color: NSColor)] {
        diff?.bands.map { ($0.rows, $0.added ? theme.addedBand : theme.removedBand) } ?? []
    }

    func render(_ theme: NativeTextTheme) -> Rendered {
        if let markdown { return Rendered(text: markdown.render(theme)) }
        if let grammar = language.flatMap(Self.grammar) {
            let text = NSMutableAttributedString(attributedString: grammar.highlight(plain).nsAttributedString(theme: theme.syntax, font: theme.font))
            text.addAttribute(.paragraphStyle, value: Self.paragraph(theme), range: NSRange(location: 0, length: text.length))
            return Rendered(text: text)
        }
        let text = Self.draw(diff == nil ? styled : StyledText(plain: plain), theme)
        if let diff {
            text.beginEditing()
            paint(diff, into: text, theme: theme)
            text.endEditing()
        }
        if isTable {
            // a right-to-left first cell would otherwise turn its whole row around
            text.addAttribute(.paragraphStyle, value: Self.paragraph(theme, direction: .leftToRight), range: NSRange(location: 0, length: text.length))
            Self.fitCells(text, theme)
        }
        return Rendered(text: text)
    }

    // a character the font lacks comes from another font, whose advance is not whole columns
    private static func fitCells(_ text: NSMutableAttributedString, _ theme: NativeTextTheme) {
        let string = text.string as NSString, font = theme.font
        func advance(_ value: String) -> CGFloat {
            CTLineGetTypographicBounds(CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: [.font: font])), nil, nil, nil)
        }
        let column = advance("8")
        var kerns: [String: CGFloat] = [:]
        text.beginEditing()
        string.enumerateNonASCII { range in
            let value = string.substring(with: range)
            let kern = kerns[value] ?? value.reduce(0) { $0 + CGFloat(DelimitedText.width(of: $1)) } * column - advance(value)
            kerns[value] = kern
            if abs(kern) > 0.01 { text.addAttribute(.kern, value: kern, range: range) }
        }
        text.endEditing()
    }

    private static func paragraph(_ theme: NativeTextTheme, direction: NSWritingDirection = .natural) -> NSParagraphStyle {
        let paragraph = NSMutableParagraphStyle()
        paragraph.baseWritingDirection = direction
        paragraph.minimumLineHeight = theme.lineHeight
        paragraph.maximumLineHeight = theme.lineHeight
        return paragraph
    }

    /// draw is `styled` in the page's font with its SGR colors.
    static func draw(_ styled: StyledText, _ theme: NativeTextTheme) -> NSMutableAttributedString {
        let text = NSMutableAttributedString(string: styled.plain, attributes: [.font: theme.font, .foregroundColor: theme.textColor,
                                                                                .paragraphStyle: paragraph(theme)])
        text.beginEditing()
        var at = 0
        for run in styled.runs {
            defer { at += run.length }
            guard !run.style.isPlain else { continue }
            var attributes: [NSAttributedString.Key: Any] = [:]
            if let color = run.style.foreground.flatMap(theme.color) { attributes[.foregroundColor] = color }
            if let color = run.style.background.flatMap(theme.color) { attributes[.backgroundColor] = color }
            if run.style.bold { attributes[.font] = theme.boldFont }
            text.addAttributes(attributes, range: NSRange(location: at, length: run.length))
        }
        text.endEditing()
        return text
    }

    // the names SwiftHighlight spells otherwise; a language it lacks shows plain
    private static let highlightNames = ["bash": "shell", "less": "scss", "objectivec": "objective-c"]

    private static func grammar(_ name: String) -> Language? {
        let language = NativeTextGrammars.language(named: highlightNames[name] ?? name)
        return language.id == Language.plainText.id ? nil : language
    }

    /// highlight hands each colored stretch of `code` to `apply`, as ranges in `code`: its color and, for an
    /// italic or bold scope, its font, derived from `font` or the theme's.
    static func highlight(_ code: String, language name: String, theme: NativeTextTheme, font: NSFont? = nil,
                          apply: (NSRange, [NSAttributedString.Key: Any]) -> Void) {
        guard let grammar = grammar(name) else { return }
        let highlighted = grammar.highlight(code).nsAttributedString(theme: theme.syntax, font: font ?? theme.font)
        highlighted.enumerateAttributes(in: NSRange(location: 0, length: highlighted.length)) { attributes, range, _ in
            var kept: [NSAttributedString.Key: Any] = [:]
            if let color = attributes[.foregroundColor] { kept[.foregroundColor] = color }
            if let font = attributes[.font] { kept[.font] = font }
            apply(range, kept)
        }
    }

    // offsets are ascending row starts; the row holding `location` is the last one starting at or before it
    private static func row(at location: Int, in offsets: [Int]) -> Int {
        var low = 0, high = offsets.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if offsets[mid] <= location { low = mid } else { high = mid - 1 }
        }
        return low
    }

    // a row's marker column is kept in the text for search and copy but drawn zero width, as text.css does; each
    // hunk's old and new sides are highlighted as one piece of code each, so a construct spanning rows stays whole
    private func paint(_ diff: DiffLayout, into text: NSMutableAttributedString, theme: NativeTextTheme) {
        let string = plain as NSString
        let starts = lines.starts
        let marker: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedSystemFont(ofSize: 0.01, weight: .regular),
                                                     .foregroundColor: NSColor.clear]
        func content(_ row: Int) -> NSRange {
            NSRange(location: starts[row], length: max(0, starts[row + 1] - starts[row] - (row + 2 < starts.count ? 1 : 0)))
        }
        for (index, row) in diff.rows.enumerated() where index + 1 < starts.count {
            let range = content(index)
            guard range.length > 0 else { continue }
            switch row.kind {
            case .meta: text.addAttribute(.foregroundColor, value: theme.mutedColor, range: range)
            case .noNewline: break
            case .context, .removed, .added: text.addAttributes(marker, range: NSRange(location: range.location, length: 1))
            }
        }
        for side in diff.sides {
            for (rows, keep) in [(side.old, DiffRow.Kind.removed), (side.new, nil)] {
                let pieces = rows.map { row -> NSRange in
                    let range = content(row)
                    return range.length > 0 ? NSRange(location: range.location + 1, length: range.length - 1) : range
                }
                let code = pieces.map { string.substring(with: $0) }.joined(separator: "\n")
                var offsets: [Int] = []
                var at = 0
                for piece in pieces {
                    offsets.append(at)
                    at += piece.length + 1
                }
                Self.highlight(code, language: side.language, theme: theme) { range, attributes in
                    var row = Self.row(at: range.location, in: offsets)
                    var location = range.location
                    let end = NSMaxRange(range)
                    // a colored stretch can cross rows, so it is cut at each row's end
                    while row < pieces.count, location < end {
                        let rowEnd = offsets[row] + pieces[row].length
                        let length = min(end, rowEnd) - location
                        if length > 0, keep == nil || diff.rows[rows[row]].kind == keep {
                            text.addAttributes(attributes, range: NSRange(location: pieces[row].location + location - offsets[row],
                                                                          length: length))
                        }
                        row += 1
                        location = row < pieces.count ? max(location, offsets[row]) : end
                    }
                }
            }
        }
    }
}

private extension NSString {
    /// enumerateNonASCII visits each composed character outside ASCII.
    func enumerateNonASCII(_ visit: (NSRange) -> Void) {
        let units = Array((self as String).utf16)
        var at = 0
        while at < units.count {
            guard units[at] >= 0x80 else { at += 1; continue }
            let range = rangeOfComposedCharacterSequence(at: at)
            visit(range)
            at = NSMaxRange(range)
        }
    }
}
