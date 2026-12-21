import AppKit
import SwiftHighlight
import agtermCore

/// NativeTextDocument is a text page's content as the native page draws it, kept so a theme or zoom change redraws
/// without reading the file again.
struct NativeTextDocument: Sendable {
    let plain: String
    let lines: TextLineIndex
    /// runs are the SGR styles of text that carried escapes; empty when it carried none or showed as a patch.
    let runs: [TextStyleRun]
    /// language is the grammar the text is highlighted in, nil when it shows plain or in its writer's colors.
    let language: String?
    let diff: DiffLayout?
    /// isDiff marks a patch, whose changes and files a page steps through even when no hunk laid out.
    let isDiff: Bool
    /// records are a laid-out JSON Lines file's first shown line of each source line, then the shown line count; nil
    /// when the text shows as written.
    let records: [Int]?
    /// markdown is a markdown page's laid-out file, nil on any other page.
    let markdown: NativeMarkdown?

    /// Rendered is attributed text built off the main actor and handed to the view, which copies it into its storage.
    struct Rendered: @unchecked Sendable {
        let text: NSAttributedString
    }

    /// init reads `text` as the page shows it; `expand` lays a JSON Lines file's records out, as the bar's Expand does.
    init(text: String, path: String, log: Bool, expand: Bool) {
        markdown = nil
        var raw = text
        if !log, expand, TextPage.language(forFile: path) == "jsonl" {
            let formatted = JSONLines.format(text, budget: TextPage.maxBytes)
            raw = formatted.text
            records = formatted.starts
        } else {
            records = nil
        }
        isDiff = !log && TextPage.isDiff(file: path)
        let styled = StyledText.parse(raw)
        plain = styled.plain
        lines = TextLineIndex(plain as NSString)
        // measured before escapes go and after a layout, as the web page measures it
        let highlight = raw.utf8.count <= TextPage.maxHighlightBytes
        // a unified patch shows its bands and per-file syntax whatever its escapes said, as the web page does
        if isDiff,
           let layout = TextPage.diffLayout(plain, languages: highlight ? TextPage.diffLanguages(in: plain) : [:]) {
            runs = []
            language = nil
            diff = layout
            return
        }
        diff = nil
        runs = styled.runs
        // text with escapes shows its writer's colors, never the language's, even when every run is plain
        let escaped = raw.unicodeScalars.contains { $0.value == 0x1B }
        language = highlight && !escaped ? TextPage.grammar(forFile: path) : nil
    }

    func bands(_ theme: NativeTextTheme) -> [(rows: ClosedRange<Int>, color: NSColor)] {
        diff?.bands.map { ($0.rows, $0.added ? theme.addedBand : theme.removedBand) } ?? []
    }

    func render(_ theme: NativeTextTheme) -> Rendered {
        if let markdown { return Rendered(text: markdown.render(theme)) }
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = theme.lineHeight
        paragraph.maximumLineHeight = theme.lineHeight
        let text = NSMutableAttributedString(string: plain, attributes: [.font: theme.font, .foregroundColor: theme.textColor,
                                                                         .paragraphStyle: paragraph])
        text.beginEditing()
        if let diff {
            paint(diff, into: text, theme: theme)
        } else if !runs.isEmpty {
            paintRuns(into: text, theme: theme)
        } else if let language {
            Self.highlight(plain, language: language, theme: theme) { range, attributes in
                text.addAttributes(attributes, range: range)
            }
        }
        text.endEditing()
        return Rendered(text: text)
    }

    private func paintRuns(into text: NSMutableAttributedString, theme: NativeTextTheme) {
        var at = 0
        for run in runs {
            defer { at += run.length }
            guard !run.style.isPlain else { continue }
            var attributes: [NSAttributedString.Key: Any] = [:]
            if let color = run.style.foreground.flatMap(theme.color) { attributes[.foregroundColor] = color }
            if let color = run.style.background.flatMap(theme.color) { attributes[.backgroundColor] = color }
            if run.style.bold { attributes[.font] = theme.boldFont }
            text.addAttributes(attributes, range: NSRange(location: at, length: run.length))
        }
    }

    // the names SwiftHighlight spells otherwise; a language it lacks shows plain
    private static let highlightNames = ["bash": "shell", "less": "scss", "objectivec": "objective-c"]

    /// highlight hands each colored stretch of `code` to `apply`, as ranges in `code`: its color and, for an
    /// italic or bold scope, its font, derived from `font` or the theme's.
    static func highlight(_ code: String, language name: String, theme: NativeTextTheme, font: NSFont? = nil,
                          apply: (NSRange, [NSAttributedString.Key: Any]) -> Void) {
        let language = NativeTextGrammars.language(named: highlightNames[name] ?? name)
        guard language.id != Language.plainText.id else { return }
        let highlighted = language.highlight(code).nsAttributedString(theme: theme.syntax, font: font ?? theme.font)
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
