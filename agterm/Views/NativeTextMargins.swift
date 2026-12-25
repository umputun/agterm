import AppKit
import agtermCore

/// NativeTextEdge fades the text out at one side of the view while more of it lies past that side; the rows' own shading
/// stays, painted again over the text.
final class NativeTextEdge: NSView {
    weak var page: NativeTextView?
    private let fadesLeft: Bool

    override var isFlipped: Bool { true }

    init(fadesLeft: Bool) {
        self.fadesLeft = fadesLeft
        super.init(frame: .zero)
        alphaValue = 0
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_: NSPoint) -> NSView? { nil }

    override func draw(_: NSRect) {
        guard let page, let context = NSGraphicsContext.current else { return }
        let shown = convert(bounds, to: page.body)
        if let frames = page.cards?.frames(in: shown), !frames.isEmpty {
            let clear = NSBezierPath(rect: bounds)
            for frame in frames { clear.append(NSBezierPath(rect: frame.offsetBy(dx: -shown.minX, dy: -shown.minY))) }
            clear.windingRule = .evenOdd
            clear.addClip()
        }
        context.cgContext.beginTransparencyLayer(auxiliaryInfo: nil)
        page.theme.backgroundColor.setFill()
        bounds.fill()
        context.saveGraphicsState()
        // a row's band hidden under a table's header stays hidden here too
        NSRect(x: 0, y: page.headerBand, width: bounds.width, height: max(0, bounds.height - page.headerBand)).clip()
        context.cgContext.translateBy(x: -shown.minX, y: -shown.minY)
        page.body.paintBands(in: shown)
        context.restoreGraphicsState()
        context.compositingOperation = .destinationIn
        NSGradient(colorsAndLocations: (.black, 0), (.black, 0.3), (.clear, 1))?.draw(in: bounds, angle: fadesLeft ? 0 : 180)
        context.cgContext.endTransparencyLayer()
    }
}

/// NativeTextHeader keeps a table's first row at the top of the view once it scrolls off, moving sideways with the text.
final class NativeTextHeader: NSView {
    weak var page: NativeTextView?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    required init?(coder: NSCoder) { nil }

    // a press takes the page's focus and never reaches the row hidden underneath
    override func mouseDown(with _: NSEvent) {
        guard let body = page?.body else { return }
        body.onUserInput?()
        window?.makeFirstResponder(body)
        body.onClick?()
    }

    override func draw(_: NSRect) {
        guard let page, let context = NSGraphicsContext.current else { return }
        page.theme.backgroundColor.setFill()
        bounds.fill()
        context.saveGraphicsState()
        context.cgContext.translateBy(x: -page.visibleArea.minX, y: page.headerInset - page.rowTop(0))
        page.body.drawFirstLine()
        context.restoreGraphicsState()
        page.theme.ruleColor.setFill()
        NSRect(x: 0, y: bounds.maxY - 1, width: bounds.width, height: 1).fill()
    }
}

/// NativeTextGutter numbers the visible file lines at each line's first row, so a wrapped line's other rows stay blank.
final class NativeTextGutter: NSView {
    weak var page: NativeTextView?
    private(set) var thickness: CGFloat = 0

    override var isFlipped: Bool { true }

    /// fit sizes the gutter to the widest line number, with text.css's 16 pt padding on each side.
    func fit(lineCount: Int, theme: NativeTextTheme) {
        let digits = String(max(lineCount, 1)).count
        let width = ("8" as NSString).size(withAttributes: [.font: theme.gutterFont]).width
        thickness = (CGFloat(digits) * width + 32 * theme.zoom).rounded(.up)
    }

    // a view no longer clips to its bounds, and the rect AppKit hands it can reach past them
    override func draw(_ dirtyRect: NSRect) {
        guard let page else { return }
        let area = dirtyRect.intersection(bounds)
        page.theme.backgroundColor.setFill()
        area.fill()
        page.theme.ruleColor.setFill()
        NSRect(x: bounds.maxX - 1, y: area.minY, width: 1, height: area.height).fill()
        drawLabels(page)
        drawHeader(page)
    }

    private func drawHeader(_ page: NativeTextView) {
        let band = page.headerBand
        guard band > 0 else { return }
        page.theme.backgroundColor.setFill()
        NSRect(x: 0, y: 0, width: bounds.width - 1, height: band).fill()
        page.theme.ruleColor.setFill()
        NSRect(x: 0, y: band - 1, width: bounds.width - 1, height: 1).fill()
        draw(1, page, top: page.headerInset, height: page.theme.lineHeight)
    }

    private func draw(_ number: Int, _ page: NativeTextView, top: CGFloat, height: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: page.theme.gutterFont, .foregroundColor: page.theme.mutedColor]
        let label = "\(number)" as NSString
        let size = label.size(withAttributes: attributes)
        label.draw(at: NSPoint(x: bounds.width - 16 * page.theme.zoom - size.width, y: top + (height - size.height) / 2),
                   withAttributes: attributes)
    }

    private func drawLabels(_ page: NativeTextView) {
        guard let scrollView = page.body.enclosingScrollView, let layout = page.body.layoutManager,
              let container = page.body.textContainer else { return }
        let length = (page.body.string as NSString).length
        guard length > 0 else { return }
        let visible = scrollView.documentVisibleRect
        let origin = page.body.textContainerOrigin
        let glyphs = layout.glyphRange(forBoundingRect: visible.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        var line = page.lines.line(at: chars.location)
        while line < page.lines.lineCount {
            let start = page.lines.starts[line]
            guard start <= NSMaxRange(chars) else { break }
            defer { line += 1 }
            guard let number = page.numbers.map({ $0.of(line) }) ?? Self.label(of: line, records: page.records) else { continue }
            let row = page.body.rowRect(at: min(start, length - 1))
            draw(number, page, top: row.minY - visible.minY, height: row.height)
        }
    }

    // a laid-out record is numbered on its first shown line only
    private static func label(of line: Int, records: [Int]?) -> Int? {
        guard let records else { return line + 1 }
        var low = 0, high = records.count - 1
        while low < high {
            let mid = (low + high) / 2
            if records[mid] < line { low = mid + 1 } else { high = mid }
        }
        return low < records.count - 1 && records[low] == line ? low + 1 : nil
    }
}
