import Foundation

/// TextColor is an SGR color as the text asked for it: one of the 256 indexed colors, whose first 16 the terminal
/// theme supplies, or a truecolor value. It stays symbolic so a theme change recolors text already shown.
public enum TextColor: Equatable, Hashable, Sendable {
    case indexed(Int)
    case rgb(UInt8, UInt8, UInt8)
}

/// TextStyle is what a text page draws from SGR codes: foreground, background and bold. Italic and underline are
/// ignored.
public struct TextStyle: Equatable, Hashable, Sendable {
    public var foreground: TextColor?
    public var background: TextColor?
    public var bold = false

    public init(foreground: TextColor? = nil, background: TextColor? = nil, bold: Bool = false) {
        self.foreground = foreground
        self.background = background
        self.bold = bold
    }

    public var isPlain: Bool { foreground == nil && background == nil && !bold }
}

/// TextStyleRun is a stretch of shown text, `length` UTF-16 units long, in one style.
public struct TextStyleRun: Equatable, Sendable {
    public let length: Int
    public let style: TextStyle
}

/// StyledText is text with its escapes removed, every line break a LF, and the styles its SGR codes set.
/// `incomplete` says the text ended inside an escape, which a later read may finish; `hidesBreaks` that an escape held
/// a line break, so the raw text has more lines than the shown one.
public struct StyledText: Equatable, Sendable {
    public let plain: String
    public let runs: [TextStyleRun]
    public let endStyle: TextStyle
    public let incomplete: Bool
    public let hidesBreaks: Bool

    init(plain: String, runs: [TextStyleRun], endStyle: TextStyle, incomplete: Bool, hidesBreaks: Bool = false) {
        self.plain = plain
        self.runs = runs
        self.endStyle = endStyle
        self.incomplete = incomplete
        self.hidesBreaks = hidesBreaks
    }

    /// init is `plain` in no style, for text that carries no escapes.
    public init(plain: String) {
        self.init(plain: plain, runs: [], endStyle: TextStyle(), incomplete: false)
    }

    /// parse reads `raw` from `start`, the style an earlier part of the same stream ended in. CRLF and a lone CR are
    /// one break each, as `LogTail.edit` counts them. Escapes are dropped by
    /// `TerminalText.escapeEnd`, so the plain text is what `strippingEscapes` returns; only a CSI ending in `m`
    /// without a private marker (`ESC[>4;1m` is modifyOtherKeys) changes the style.
    public static func parse(_ raw: String, from start: TextStyle = TextStyle()) -> StyledText {
        let normalized = TextPage.normalizingBreaks(raw)
        guard normalized.utf8.contains(0x1B) else {
            let length = normalized.utf16.count
            let runs = start.isPlain || length == 0 ? [] : [TextStyleRun(length: length, style: start)]
            return StyledText(plain: normalized, runs: runs, endStyle: start, incomplete: false)
        }
        let scalars = Array(normalized.unicodeScalars)
        var plain = String.UnicodeScalarView()
        var runs: [TextStyleRun] = []
        var style = start
        var pending = 0
        let flush = {
            guard pending > 0 else { return }
            if let last = runs.last, last.style == style {
                runs[runs.count - 1] = TextStyleRun(length: last.length + pending, style: style)
            } else {
                runs.append(TextStyleRun(length: pending, style: style))
            }
            pending = 0
        }
        var index = 0
        var incomplete = false
        var hidesBreaks = false
        while index < scalars.count {
            let scalar = scalars[index]
            guard scalar.value == 0x1B else {
                plain.append(scalar)
                pending += scalar.utf16.count
                index += 1
                continue
            }
            let end = TerminalText.escapeEnd(scalars, at: index)
            if scalars[index..<min(end, scalars.count)].contains("\n") { hidesBreaks = true }
            if end > scalars.count {
                incomplete = true
                break
            }
            if scalars[index + 1].value == 0x5B, scalars[end - 1] == "m" {
                let params = String(String.UnicodeScalarView(scalars[(index + 2)..<(end - 1)]))
                if !(params.first.map { "<=>?".contains($0) } ?? false) {
                    let next = sgr(style, params)
                    if next != style {
                        flush()
                        style = next
                    }
                }
            }
            index = end
        }
        flush()
        return StyledText(plain: String(plain), runs: runs.allSatisfy(\.style.isPlain) ? [] : runs, endStyle: style,
                          incomplete: incomplete, hidesBreaks: hidesBreaks)
    }

    /// style(at:) is the style of the UTF-16 unit at `offset`, `endStyle` at the end.
    public func style(at offset: Int) -> TextStyle {
        guard offset < plain.utf16.count else { return endStyle }
        var end = 0
        return runs.first { end += $0.length; return offset < end }?.style ?? TextStyle()
    }

    /// joined is this text without its first `cut` UTF-16 units and with `tail` after it, `tail` parsed from this text's
    /// `endStyle`. Text whose color started ahead of the cut keeps it.
    public func joined(cut: Int, with tail: StyledText) -> StyledText {
        let kept = String(plain[String.Index(utf16Offset: cut, in: plain)...])
        var next: [TextStyleRun] = []
        func add(_ length: Int, _ style: TextStyle) {
            guard length > 0 else { return }
            if let last = next.last, last.style == style {
                next[next.count - 1] = TextStyleRun(length: last.length + length, style: style)
            } else {
                next.append(TextStyleRun(length: length, style: style))
            }
        }
        var skip = cut
        for run in runs.isEmpty ? [TextStyleRun(length: plain.utf16.count, style: TextStyle())] : runs {
            let gone = min(skip, run.length)
            skip -= gone
            add(run.length - gone, run.style)
        }
        for run in tail.runs.isEmpty ? [TextStyleRun(length: tail.plain.utf16.count, style: TextStyle())] : tail.runs {
            add(run.length, run.style)
        }
        return StyledText(plain: kept + tail.plain, runs: next.allSatisfy(\.style.isPlain) ? [] : next, endStyle: tail.endStyle,
                          incomplete: tail.incomplete, hidesBreaks: hidesBreaks || tail.hidesBreaks)
    }

    // the SGR codes text.js's `sgr` reads; colon subparameters belong to one attribute, so their zeros are never resets
    private static func sgr(_ style: TextStyle, _ params: String) -> TextStyle {
        var next = style
        let codes = params.split(separator: ";", omittingEmptySubsequences: false).map(String.init)
        func extended(_ args: [Int]) -> TextColor? {
            if args.first == 5, args.count > 1, (0..<256).contains(args[1]) { return .indexed(args[1]) }
            guard args.first == 2, args.count >= 4 else { return nil }
            let rgb = args.suffix(3)
            guard rgb.allSatisfy({ (0...255).contains($0) }) else { return nil }
            let values = rgb.map { UInt8($0) }
            return .rgb(values[0], values[1], values[2])
        }
        func set(_ code: Int, _ color: TextColor?) {
            guard let color else { return }
            if code == 38 { next.foreground = color } else { next.background = color }
        }
        var at = 0
        while at < codes.count {
            defer { at += 1 }
            let parts = codes[at].split(separator: ":", omittingEmptySubsequences: false).map { Int($0) ?? 0 }
            let code = parts.first ?? 0
            if parts.count > 1 {
                if code == 38 || code == 48 { set(code, extended(Array(parts.dropFirst()))) }
                continue
            }
            switch code {
            case 0: next = TextStyle()
            case 1: next.bold = true
            case 22: next.bold = false
            case 30...37: next.foreground = .indexed(code - 30)
            case 90...97: next.foreground = .indexed(code - 82)
            case 39: next.foreground = nil
            case 40...47: next.background = .indexed(code - 40)
            case 100...107: next.background = .indexed(code - 92)
            case 49: next.background = nil
            case 38, 48:
                let selector = at + 1 < codes.count ? Int(codes[at + 1]) : nil
                let used = selector == 5 ? 2 : selector == 2 ? 4 : codes.count
                let args = codes[(at + 1)..<min(codes.count, at + 1 + used)].map { Int($0) ?? -1 }
                set(code, extended(args))
                at += used
            default: break
            }
        }
        return next
    }
}
