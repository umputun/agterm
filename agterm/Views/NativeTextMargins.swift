import AppKit
import agtermCore

/// NativeTextScrollView keeps the fades and the table header below its scroll bars. AppKit moves its own subviews below added
/// ones when the view enters a window or its bars change style.
final class NativeTextScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let first = subviews.firstIndex(where: { $0 is NSScroller }) else { return }
        // the bars stay put: one added again is no longer the view's `verticalScroller`
        let bar = subviews[first]
        for view in subviews[first...] where view is NativeTextEdge || view is NativeTextHeader {
            addSubview(view, positioned: .below, relativeTo: bar)
        }
    }
}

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

/// NativeTextGutter numbers the visible file lines at each line's first row, so a wrapped line's other rows stay blank. In a
/// review it also shows a plus beside the current line and a bubble beside one something is written on; a click writes there.
final class NativeTextGutter: NSView {
    weak var page: NativeTextView?
    private(set) var thickness: CGFloat = 0
    // where a diff's old and new numbers end
    private var columns: (old: CGFloat, new: CGFloat) = (0, 0)
    // the change whose sign is under the pointer
    private var hot: ClosedRange<Int>? { didSet { if hot != oldValue { needsDisplay = true } } }

    private var painted = false

    override var isFlipped: Bool { true }

    /// fit sizes the gutter to the widest line number, with text.css's 16 pt padding on each side.
    func fit(lineCount: Int, theme: NativeTextTheme) {
        let digits = lineCount == 0 ? 0 : String(lineCount).count
        let width = ("8" as NSString).size(withAttributes: [.font: theme.gutterFont]).width
        if page?.sides != nil {
            let digits = CGFloat(max(digits, 2)) * width
            columns = (old: Self.iconRoom * theme.scale + digits, new: Self.iconRoom * theme.scale + 2 * digits + 10 * theme.scale)
            thickness = (columns.new + 6 * theme.scale + 2.4 * width).rounded(.up)
            return
        }
        let sides = page?.takesNotes == true ? 14 * theme.zoom + Self.iconRoom * theme.scale : 32 * theme.zoom
        thickness = (CGFloat(digits) * width + sides).rounded(.up)
    }

    // the icon with the space on both sides of it
    private static let iconRoom: CGFloat = 26

    // a view beside the scroll view, so the wheel over it has to be passed on
    override func scrollWheel(with event: NSEvent) { page?.body.enclosingScrollView?.scrollWheel(with: event) }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        guard page?.takesNotes == true else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) {
        painted = isOnTop(at: event.locationInWindow)
        guard painted else { return hot = nil }
        let line = line(at: event)
        setPointer(line != nil || strip(at: event) != nil ? .pointingHand : .arrow)
        hot = line.flatMap { line in isOnSign(event, line) ? page?.bands.first { $0.rows.contains(line) }?.rows : nil }
        if let line { page?.body.onHover?(line) }
    }

    override func mouseExited(with event: NSEvent) {
        hot = nil
        if painted, page?.takesPointer == true { NSCursor.arrow.set() }
        painted = false
    }

    private func isOnSign(_ event: NSEvent, _ line: Int) -> Bool {
        guard let kind = page?.sides?(line)?.kind, kind != .context else { return false }
        return convert(event.locationInWindow, from: nil).x > columns.new + 4
    }

    override func mouseDown(with event: NSEvent) {
        guard let page, page.takesNotes else { return super.mouseDown(with: event) }
        page.body.onUserInput?()
        window?.makeFirstResponder(page.body)
        page.body.onClick?()
        if let line = line(at: event) {
            if isOnSign(event, line) { page.body.onChange?(line) } else { page.body.onLine?(line) }
        } else if let strip = strip(at: event) {
            page.body.onStrip?(strip.line)
        }
    }

    private func strip(at event: NSEvent) -> NativeReviewLayout.Strip? {
        height(at: event).flatMap { page?.body.strip(at: NSPoint(x: 0, y: $0)) }
    }

    private func line(at event: NSEvent) -> Int? {
        height(at: event).flatMap { page?.body.line(at: NSPoint(x: 0, y: $0)) }
    }

    // where in the text the pointer is, nil on a table's pinned header, which hides the row under it
    private func height(at event: NSEvent) -> CGFloat? {
        let y = convert(event.locationInWindow, from: nil).y
        return page.flatMap { y < $0.headerBand ? nil : y + $0.visibleArea.minY }
    }

    // a view no longer clips to its bounds, and the rect AppKit hands it can reach past them
    override func draw(_ dirtyRect: NSRect) {
        guard let page else { return }
        let area = dirtyRect.intersection(bounds)
        page.theme.backgroundColor.setFill()
        area.fill()
        page.theme.ruleColor.setFill()
        NSRect(x: page.sides == nil ? bounds.maxX - 1 : columns.new + 5 * page.theme.scale, y: area.minY, width: 1, height: area.height).fill()
        if page.sides != nil { drawBands(page, area) }
        drawLabels(page)
        drawHeader(page)
    }

    // a diff's bands go on under its numbers
    private func drawBands(_ page: NativeTextView, _ area: NSRect) {
        let top = page.visibleArea.minY, first = page.edgeLine, last = page.bottomLine
        var paints = page.bands
        if let cursor = page.cursor { paints.append((cursor, page.theme.cursorBand)) }
        func fill(_ rows: ClosedRange<Int>, x: CGFloat) {
            for piece in page.pieces(max(rows.lowerBound, first)...min(rows.upperBound, last)) {
                NSRect(x: x, y: piece.lowerBound - top, width: bounds.width - x, height: piece.upperBound - piece.lowerBound).fill()
            }
        }
        for (rows, color) in paints where rows.upperBound >= first && rows.lowerBound <= last {
            color.setFill()
            fill(rows, x: 0)
        }
        if let hot, hot.upperBound >= first, hot.lowerBound <= last {
            page.theme.accentColor.withAlphaComponent(0.4).setFill()
            fill(hot, x: columns.new + 5 * page.theme.scale)
        }
        page.theme.tintColor.setFill()
        for (_, frame) in page.cards?.strips(in: page.visibleArea) ?? [] {
            NSRect(x: 0, y: frame.minY - top, width: bounds.width, height: frame.height).fill()
        }
    }

    private func drawSides(_ line: Int, _ page: NativeTextView, baseline: CGFloat) {
        guard let row = page.sides?(line) else { return }
        let theme = page.theme
        func draw(_ text: String, _ color: NSColor, _ font: NSFont, end: CGFloat) {
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
            (text as NSString).draw(at: NSPoint(x: end - (text as NSString).size(withAttributes: attributes).width, y: baseline - font.ascender),
                                    withAttributes: attributes)
        }
        let plain = page.cursor?.contains(line) == true ? theme.mutedColor : theme.faintColor
        if row.old > 0 { draw("\(row.old)", row.kind == .removed ? theme.removedColor : plain, theme.gutterFont, end: columns.old) }
        if row.new > 0 { draw("\(row.new)", row.kind == .added ? theme.addedColor : plain, theme.gutterFont, end: columns.new) }
        if row.kind != .context {
            let isAdded = row.kind == .added
            draw(isAdded ? "+" : "-", isAdded ? theme.addedColor : theme.removedColor, theme.font, end: bounds.width - 2 * theme.scale)
        }
        drawIcon(line, page, x: 5 * theme.scale, middle: baseline - page.theme.gutterFont.capHeight / 2)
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
            if page.sides != nil {
                drawSides(line, page, baseline: page.body.baseline(at: min(start, length - 1)) - visible.minY)
                continue
            }
            let number = page.largestNumber == 0 ? nil : Self.label(of: line, records: page.records)
            guard page.takesNotes else {
                guard let number else { continue }
                let row = page.body.rowRect(at: min(start, length - 1))
                draw(number, page, top: row.minY - visible.minY, height: row.height)
                continue
            }
            drawNote(number, line, page, at: min(start, length - 1), baseline: page.body.baseline(at: min(start, length - 1)) - visible.minY)
        }
    }

    // on the text's own baseline: a heading's row is taller than its text, with the space above it
    private func drawNote(_ number: Int?, _ line: Int, _ page: NativeTextView, at character: Int, baseline: CGFloat) {
        let theme = page.theme, scale = theme.scale, isCurrent = page.cursor?.lowerBound == line
        if let number {
            let attributes: [NSAttributedString.Key: Any] = [.font: theme.gutterFont, .foregroundColor: isCurrent ? theme.mutedColor : theme.faintColor]
            let label = "\(number)" as NSString
            label.draw(at: NSPoint(x: bounds.width - Self.iconRoom * scale - label.size(withAttributes: attributes).width,
                                   y: baseline - theme.gutterFont.ascender), withAttributes: attributes)
        }
        drawIcon(line, page, x: bounds.width - 21 * scale, middle: baseline - page.body.letters(ofRowAt: character).middle)
    }

    private func drawIcon(_ line: Int, _ page: NativeTextView, x: CGFloat, middle: CGFloat) {
        let theme = page.theme, scale = theme.scale
        guard page.cursor?.lowerBound == line || page.noted[line] != nil else { return }
        let side = 16 * scale
        let box = NSRect(x: x, y: middle - side / 2, width: side, height: side)
        (page.noted[line] ?? theme.accentColor).setFill()
        NSBezierPath(roundedRect: box, xRadius: 3 * scale, yRadius: 3 * scale).fill()
        let look = NSImage.SymbolConfiguration(pointSize: 10 * scale, weight: .bold).applying(.init(paletteColors: [theme.backgroundColor]))
        guard let icon = NSImage(systemSymbolName: page.noted[line] == nil ? "plus" : "text.bubble", accessibilityDescription: nil)?
            .withSymbolConfiguration(look) else { return }
        icon.draw(in: NSRect(x: box.midX - icon.size.width / 2, y: box.midY - icon.size.height / 2, width: icon.size.width, height: icon.size.height),
                  from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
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

extension NativeTextView {
    /// cursorPieces are the stretches the cursor's band takes. On a laid-out page that is a table's whole row, and elsewhere
    /// the text with its letters in the middle: the rows hold the space around a block too, mostly above it.
    func cursorPieces(_ rows: ClosedRange<Int>) -> [ClosedRange<CGFloat>] {
        guard readable, let storage = body.textStorage, storage.length > 0 else { return pieces(rows) }
        return runs(rows).map { run in
            let bands = run.map { band(ofLine: $0, in: storage) }
            return (bands.map(\.lowerBound).min() ?? 0)...(bands.map(\.upperBound).max() ?? 0)
        }
    }

    private func band(ofLine line: Int, in storage: NSTextStorage) -> ClosedRange<CGFloat> {
        let start = min(lines.starts[line], storage.length - 1)
        let style = storage.attribute(.paragraphStyle, at: start, effectiveRange: nil) as? NSParagraphStyle
        if let cell = style?.textBlocks.last as? NSTextTableBlock {
            let padding = cell.width(for: .padding, edge: .minY)
            return (rowTop(line) - padding)...(rowBottom(line) + padding)
        }
        let text = storage.string as NSString, next = min(lines.starts[line + 1], storage.length)
        let last = max(start, next > 0 && text.character(at: next - 1) == 0x0A ? next - 2 : next - 1)
        if storage.containsAttachments(in: NSRange(location: start, length: last - start + 1)) {
            let top = rowTop(line) + (start == 0 ? 0 : style?.paragraphSpacingBefore ?? 0)
            return top...max(top, rowBottom(line) - (style.map { $0.paragraphSpacing + $0.lineSpacing } ?? 0))
        }
        // a horizontal rule's font is one point, so its band takes the size of the line numbers
        func half(_ size: CGFloat) -> CGFloat { max(size, theme.gutterFont.pointSize) * 0.66 }
        let first = body.letters(ofRowAt: start), final = body.letters(ofRowAt: last)
        let top = body.baseline(at: start) - first.middle - half(first.size)
        return top...max(top, body.baseline(at: last) - final.middle + half(final.size))
    }
}

private extension NativeTextBody {
    /// letters is the largest font size in the row holding `character`, since a heading can start with smaller code, and
    /// how far above the baseline its letters have their middle, between that of the capitals and of the small ones.
    func letters(ofRowAt character: Int) -> (middle: CGFloat, size: CGFloat) {
        guard let layout = layoutManager, let storage = textStorage, character < storage.length else { return (0, 0) }
        var glyphs = NSRange(), largest: NSFont?
        layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: character), effectiveRange: &glyphs)
        var row = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        // a line's end keeps the page's own font
        if row.length > 1, (storage.string as NSString).character(at: NSMaxRange(row) - 1) == 0x0A { row.length -= 1 }
        storage.enumerateAttribute(.font, in: row) { font, _, _ in
            if let font = font as? NSFont, font.pointSize > largest?.pointSize ?? 0 { largest = font }
        }
        return largest.map { (($0.capHeight + $0.xHeight) / 4, $0.pointSize) } ?? (0, 0)
    }
}
