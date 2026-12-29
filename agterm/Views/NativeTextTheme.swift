import AppKit
import SwiftHighlight
import agtermCore

/// NativeTextTheme is a native text page's colors and font: the colors taken from the terminal theme the way the web
/// page's stylesheets take them (page.css for syntax colors, text.css for the gutter, bands and matches), the font the
/// terminal's, with text.css's sizes scaled from its 13 points to the terminal's size.
struct NativeTextTheme: Sendable, Equatable {
    private let source: HtmlOverlayTheme
    let background: ThemeColor
    let foreground: ThemeColor
    var zoom: Double
    let fontFamily: String?
    let fontSize: Double
    let syntax: Theme
    /// slots holds the 16 theme colors by index, nil where the theme gave none.
    private let slots: [ThemeColor?]

    @MainActor
    init(_ theme: HtmlOverlayTheme, zoom: Double, fontFamily: String? = GhosttyApp.shared.baseFontFamily,
         fontSize: Double = GhosttyApp.shared.baseFontSize) {
        source = theme
        background = ThemeColor(hex: theme.background) ?? ThemeColor(rgb: 0x1E1E1E)
        foreground = ThemeColor(hex: theme.foreground) ?? ThemeColor(rgb: 0xD4D4D4)
        self.zoom = zoom
        self.fontFamily = fontFamily
        self.fontSize = fontSize
        let slots = theme.palette.isEmpty ? Array(repeating: nil, count: 16) : theme.palette.map { ThemeColor(hex: $0) }
        self.slots = slots
        syntax = Self.syntax(background: background, foreground: foreground, dark: theme.dark, slots: slots)
    }

    /// everything else is worked out from these four.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source.hasSameTerminalColors(as: rhs.source) && lhs.zoom == rhs.zoom
            && lhs.fontFamily == rhs.fontFamily && lhs.fontSize == rhs.fontSize
    }

    // page.css's fallbacks, used when the theme leaves a slot empty
    private static let fallbacks: [Int: UInt32] = [1: 0xC8463C, 2: 0x5FB36A, 4: 0x3D7FD9, 5: 0xB67AD8, 6: 0x3FB5C0,
                                                   9: 0xE07A6E, 11: 0xD9B45A, 12: 0x6CA0DC]
    private static let xterm: [UInt32] = [0x000000, 0xCD0000, 0x00CD00, 0xCDCD00, 0x0000EE, 0xCD00CD, 0x00CDCD, 0xE5E5E5,
                                          0x7F7F7F, 0xFF0000, 0x00FF00, 0xFFFF00, 0x5C5CFF, 0xFF00FF, 0x00FFFF, 0xFFFFFF]

    private func slot(_ index: Int) -> ThemeColor {
        slots[index] ?? ThemeColor(rgb: Self.fallbacks[index] ?? Self.xterm[index])
    }

    // the scopes SwiftHighlight's grammars emit, mapped onto the highlight.js classes page.css colors
    private static func syntax(background: ThemeColor, foreground: ThemeColor, dark: Bool, slots: [ThemeColor?]) -> Theme {
        func color(_ index: Int) -> ThemeColor { slots[index] ?? ThemeColor(rgb: fallbacks[index] ?? 0) }
        var muted = foreground
        muted.alpha = 140
        let keyword = Style(color(5)), string = Style(color(2)), value = Style(color(6)), title = Style(color(4))
        let type = Style(color(11)), comment = Style(muted, italic: true)
        return Theme(name: "agterm", isDark: dark, foreground: foreground, background: background, styles: [
            .keyword: keyword, .keywordDeclaration: keyword, .modifier: keyword,
            .string: string, .stringRegex: string, .character: string, .inserted: string,
            .number: value, .constant: value, .key: value, .tagAttribute: value, .property: value, .variable: value,
            .function: title, .functionCall: title, .functionBuiltin: title, .heading: title,
            .type: type, .typeBuiltin: type,
            .comment: comment, .quote: comment, .preprocessor: comment,
            .deleted: Style(color(1)),
        ])
    }

    var textColor: NSColor { foreground.nsColor() }
    var backgroundColor: NSColor { background.nsColor() }
    var mutedColor: NSColor { foreground.nsColor(alpha: 0.55) }
    var faintColor: NSColor { foreground.nsColor(alpha: 0.32) }
    var ruleColor: NSColor { foreground.nsColor(alpha: 0.13) }
    var targetBand: NSColor { slot(11).nsColor(alpha: 0.22) }
    var match: NSColor { slot(11).nsColor(alpha: 0.35) }
    var currentMatch: NSColor { slot(11).nsColor() }
    var addedBand: NSColor { slot(2).nsColor(alpha: 0.16) }
    var removedBand: NSColor { slot(1).nsColor(alpha: 0.16) }
    // a reviewed diff's lines and changed words; the theme's own green and red over a dark page leave the code hard to read
    var addedLine: NSColor { source.dark ? ThemeColor(rgb: 0x022800).nsColor() : addedBand }
    var removedLine: NSColor { source.dark ? ThemeColor(rgb: 0x3D0101).nsColor() : removedBand }
    var addedWord: NSColor { source.dark ? ThemeColor(rgb: 0x044701).nsColor() : slot(2).nsColor(alpha: 0.3) }
    var removedWord: NSColor { source.dark ? ThemeColor(rgb: 0x5C0100).nsColor() : slot(1).nsColor(alpha: 0.3) }
    var addedColor: NSColor { slot(2).nsColor() }
    var removedColor: NSColor { slot(1).nsColor() }
    var changeBand: NSColor { slot(12).nsColor(alpha: 0.04) }
    var cursorBand: NSColor { slot(4).nsColor(alpha: 0.16) }
    var changeRule: NSColor { slot(12).nsColor() }
    // a markdown page's colors, as page.css takes them
    var tintColor: NSColor { foreground.nsColor(alpha: 0.05) }
    var accentColor: NSColor { slot(4).nsColor() }
    var headingColor: NSColor { slot(12).nsColor() }
    var linkColor: NSColor { slot(6).nsColor() }
    var doneColor: NSColor { slot(2).nsColor() }
    var codeColor: NSColor { slot(9).nsColor().blended(withFraction: 0.25, of: textColor) ?? textColor }

    /// color is an SGR color: the first 16 from the theme, xterm's where it gave none, then xterm's cube and gray ramp.
    func color(_ color: TextColor) -> NSColor? {
        switch color {
        case .rgb(let red, let green, let blue):
            return ThemeColor(red: red, green: green, blue: blue).nsColor()
        case .indexed(let index) where (0..<16).contains(index):
            return (slots[index] ?? ThemeColor(rgb: Self.xterm[index])).nsColor()
        case .indexed(let index) where (232..<256).contains(index):
            let gray = UInt8(8 + (index - 232) * 10)
            return ThemeColor(red: gray, green: gray, blue: gray).nsColor()
        case .indexed(let index) where (16..<232).contains(index):
            func level(_ value: Int) -> UInt8 { value == 0 ? 0 : UInt8(55 + value * 40) }
            return ThemeColor(red: level((index - 16) / 36), green: level((index - 16) / 6 % 6), blue: level((index - 16) % 6))
                .nsColor()
        case .indexed:
            return nil
        }
    }

    var font: NSFont { mono(13) }
    var boldFont: NSFont { font(size: 13, bold: true) }
    var gutterFont: NSFont { mono(12) }
    var lineHeight: CGFloat { (20 * scale).rounded() }

    /// mono is the page's monospace font at text.css's `size` points, scaled to the terminal's size and zoomed.
    func mono(_ size: Double) -> NSFont { font(size: size, bold: false) }

    /// scale is the terminal's font size over text.css's 13 points, zoomed.
    var scale: Double { fontSize / 13 * zoom }

    // the terminal's family, then text.css's --mono: JetBrains Mono when installed, the system monospace otherwise
    private func font(size: Double, bold: Bool) -> NSFont {
        let size = size * scale
        let families = [fontFamily, "JetBrainsMono Nerd Font Mono", "JetBrains Mono"].compactMap(\.self)
        let named = families.lazy.compactMap {
            NSFontManager.shared.font(withFamily: $0, traits: bold ? .boldFontMask : [], weight: 5, size: size)
        }.first
        return named ?? NSFont.monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
    }
}

extension ThemeColor {
    func nsColor(alpha: Double? = nil) -> NSColor {
        let parts = components
        return NSColor(srgbRed: parts.red, green: parts.green, blue: parts.blue, alpha: alpha ?? parts.alpha)
    }
}
