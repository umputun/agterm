import CoreText
import UIKit

/// TerminalCanvas draws a terminal's viewport with CoreText, with a margin one row tall at either edge for the rows
/// beyond it. Each row's drawing is kept while the row it was drawn for, found by id, still has the same cells.
@MainActor
final class TerminalCanvas: UIView {
    var terminal: VTerminal? {
        didSet {
            guard terminal !== oldValue else { return }
            drawn = [:]
            oldValue?.selection = nil
            select(nil)
        }
    }
    var held: () -> VTFrame? = { nil }
    /// selection is as of the last draw or `current()`. It follows its text as rows move, and ends once any of that text
    /// has changed or an end is no longer visible.
    private(set) var selection: TerminalSelection?
    private(set) var selectedText = ""
    /// visibleHeight is how much of the canvas the keyboard or an editor over its bottom leaves; the drawing moves up so the cursor row shows in it.
    var visibleHeight: CGFloat? {
        didSet { if visibleHeight != oldValue { setNeedsDisplay() } }
    }
    private(set) var shift: CGFloat = 0
    /// framed is told the terminal's background and where its last row ends in the host after every draw.
    var framed: (_ background: CGColor, _ bottom: CGFloat) -> Void = { _, _ in }
    /// pans draws a grid larger than the view, moved by `origin`, in place of shifting for the keyboard.
    var pans = false {
        didSet { if pans != oldValue { setNeedsDisplay() } }
    }
    /// origin is the grid point at the view's top left while `pans`; each draw keeps it within the grid.
    var origin = CGPoint.zero
    /// follows has each draw move `origin` to show the cursor, from typing until a manual pan.
    var follows = false
    /// size is the font's point size; a change rebuilds the fonts, the cell and every cached row.
    var size: CGFloat {
        didSet {
            guard size != oldValue else { return }
            face = Face(size: size)
            drawn = [:]
            setNeedsDisplay()
        }
    }
    var cell: CGSize { face.cell }
    /// blinks is whether a blinking cursor may blink now; the host sets it while input is open.
    var blinks = false {
        didSet { if blinks != oldValue { syncBlink() } }
    }
    /// hidesCursor hides the cursor while another editor holds the caret.
    var hidesCursor = false {
        didSet {
            guard hidesCursor != oldValue else { return }
            syncBlink()
            // a steady cursor has no timer for syncBlink to restart, so its visibility is set here
            if blinkTimer == nil { setCursorHidden(hidesCursor) }
        }
    }
    private var drawn: [VTRowID: (cells: [VTCell], row: Row)] = [:]
    private var drawnColors: Colors?
    // images at the size they are drawn, since scaling one again for every frame of a scroll drops frames
    private let scaled = NSCache<NSString, CGImage>()
    private var face: Face
    // the cursor has a layer of its own so a blink toggles it without redrawing the rows
    private let cursorLayer = CALayer()
    private var cursorBlinks = false
    private var blinkTimer: Timer?

    /// Run is text drawn from column `x`, scaled down when a glyph is wider than its cells.
    private struct Run {
        let x: Int
        let line: CTLine
        let scale: CGFloat
    }

    private struct Colors: Equatable {
        let fg: UInt32
        let bg: UInt32
        let readable: Bool
    }

    /// Row is one row's drawing: merged backgrounds, text runs and box-drawing cells.
    private struct Row {
        var backgrounds: [(from: Int, to: Int, color: CGColor)] = []
        var runs: [Run] = []
        var boxes: [(x: Int, arms: BoxDrawing.Arms, color: CGColor)] = []
    }

    init(size: CGFloat = TerminalFontSize.standard) {
        self.size = size
        face = Face(size: size)
        super.init(frame: .zero)
        isOpaque = true
        contentMode = .redraw
        layer.addSublayer(cursorLayer)
        scaled.totalCostLimit = 32 << 20
    }

    /// Face is the three fonts of one size and the cell they share.
    private struct Face {
        let regular: CTFont
        let bold: CTFont
        let italic: CTFont
        let cell: CGSize

        init(size: CGFloat) {
            regular = CTFontCreateWithFontDescriptor(UIFont.monospacedSystemFont(ofSize: size, weight: .regular).fontDescriptor as CTFontDescriptor,
                                                     size, nil)
            bold = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, .traitBold, .traitBold) ?? regular
            italic = CTFontCreateCopyWithSymbolicTraits(regular, size, nil, .traitItalic, .traitItalic) ?? regular
            var glyph = CGGlyph()
            var character: UniChar = 0x4D
            CTFontGetGlyphsForCharacters(regular, &character, &glyph, 1)
            var advance = CGSize.zero
            CTFontGetAdvancesForGlyphs(regular, .horizontal, &glyph, &advance, 1)
            cell = CGSize(width: advance.width, height: (CTFontGetAscent(regular) + CTFontGetDescent(regular) + CTFontGetLeading(regular)).rounded(.up))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    /// place lays the canvas over a host of `size`, its margins outside it, and keeps any transform the host set.
    func place(in size: CGSize) {
        bounds = CGRect(x: 0, y: 0, width: size.width, height: size.height + 2 * cell.height)
        center = CGPoint(x: size.width / 2, y: size.height / 2)
    }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext(), let terminal else { return }
        let frame = held() ?? terminal.frame()
        context.setFillColor(Self.color(frame.background))
        context.fill(bounds)
        let visible = shownHeight
        if pans {
            shift = 0
            let content = CGSize(width: CGFloat(frame.cols) * cell.width, height: CGFloat(frame.cells.count) * cell.height)
            let cursor = follows ? cursorCell(frame)?.rect : nil
            origin = TerminalGrid.following(origin, cell: cursor, content: content, visible: CGSize(width: bounds.width, height: visible))
        } else {
            shift = TerminalGrid.shift(cursorRow: frame.cursor?.y, cell: cell, visible: visible)
            origin = .zero
        }
        track(frame, in: terminal)
        context.translateBy(x: -origin.x, y: cell.height - shift - origin.y)
        context.textMatrix = .identity
        let rows = prepare(frame)
        drawImages(of: frame, .belowBackground, in: context)
        for (y, row) in rows { drawBackgrounds(row, at: CGFloat(y) * cell.height, in: context) }
        drawImages(of: frame, .belowText, in: context)
        for (y, row) in rows { drawText(row, at: CGFloat(y) * cell.height, in: context) }
        drawImages(of: frame, .aboveText, in: context)
        drawSelection(frame, in: context)
        drawCursor(frame)
        framed(Self.color(frame.background), CGFloat(frame.cells.count) * cell.height - shift - origin.y)
    }

    private func drawCursor(_ frame: VTFrame) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        cursorBlinks = frame.cursor?.blinking ?? false
        syncBlink()
        cursorLayer.contents = nil
        cursorLayer.borderWidth = 0
        cursorLayer.backgroundColor = nil
        guard let cursor = frame.cursor, let under = cursorCell(frame) else {
            cursorLayer.frame = .zero
            return
        }
        let box = under.rect.offsetBy(dx: -origin.x, dy: cell.height - shift - origin.y)
        let line = max(1, (cell.height / 10).rounded())
        let color = Self.color(cursor.color ?? frame.foreground)
        switch cursor.shape {
        case .block:
            cursorLayer.frame = box
            cursorLayer.backgroundColor = color
            cursorLayer.contentsScale = window?.screen.scale ?? 3
            cursorLayer.contents = under.cell.flatMap { glyph($0, ink: frame.background, size: box.size) }
        case .hollow:
            cursorLayer.frame = box
            cursorLayer.borderWidth = 1
            cursorLayer.borderColor = color
        case .bar:
            cursorLayer.frame = CGRect(x: box.minX, y: box.minY, width: line, height: box.height)
            cursorLayer.backgroundColor = color
        case .underline:
            cursorLayer.frame = CGRect(x: box.minX, y: box.maxY - line, width: box.width, height: line)
            cursorLayer.backgroundColor = color
        }
    }

    /// cursorCell is the grid rect the cursor covers and the cell drawn under it: both columns of a wide glyph,
    /// from either half, as Ghostty draws it.
    private func cursorCell(_ frame: VTFrame) -> (rect: CGRect, cell: VTCell?)? {
        guard let cursor = frame.cursor else { return nil }
        let row = frame.cells.indices.contains(cursor.y) ? frame.cells[cursor.y] : []
        var x = cursor.x
        if row.indices.contains(x), row[x].spacer, x > 0 { x -= 1 }
        let under = row.indices.contains(x) ? row[x] : nil
        var rect = cellRect(x: x, y: cursor.y)
        if under?.wide == true { rect.size.width *= 2 }
        return (rect, under)
    }

    /// glyph is `cell`'s character alone in `ink` on a clear ground, as Ghostty draws text under a block cursor;
    /// nil when the cell draws nothing.
    private func glyph(_ cell: VTCell, ink: UInt32, size: CGSize) -> CGImage? {
        var cell = cell
        cell.fg = ink
        cell.bg = nil
        cell.inverse = false
        cell.faint = false
        let row = build([cell], colors: Colors(fg: ink, bg: ink, readable: false))
        guard !row.runs.isEmpty || !row.boxes.isEmpty else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = window?.screen.scale ?? 3
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            context.cgContext.textMatrix = .identity
            drawText(row, at: 0, in: context.cgContext)
        }.cgImage
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncBlink()
    }

    // 0.6 s is Ghostty's blink interval
    private func syncBlink() {
        let run = cursorBlinks && blinks && !hidesCursor && window != nil
        guard run != (blinkTimer != nil) else { return }
        blinkTimer?.invalidate()
        blinkTimer = nil
        setCursorHidden(hidesCursor)
        guard run else { return }
        blinkTimer = Timer.scheduledTimer(withTimeInterval: 0.6, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.setCursorHidden(!(self?.cursorLayer.isHidden ?? true)) }
        }
    }

    private func setCursorHidden(_ hidden: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cursorLayer.isHidden = hidden
        CATransaction.commit()
    }

    private func prepare(_ frame: VTFrame) -> [(y: Int, row: Row)] {
        let colors = Colors(fg: frame.foreground, bg: frame.background, readable: frame.readable)
        if colors != drawnColors { drawn = [:] }
        drawnColors = colors
        var lines = Array(frame.cells.enumerated()).map { (y: $0.offset, cells: $0.element) }
        if let above = frame.above { lines.insert((-1, above), at: 0) }
        if let below = frame.below { lines.append((frame.cells.count, below)) }
        var next: [VTRowID: (cells: [VTCell], row: Row)] = [:]
        // every scroll marks every row dirty, so a row's id only finds the drawing its cells are checked against
        let placed = zip(lines, frame.ids).map { line, id in
            let row = drawn[id].flatMap { $0.cells == line.cells ? $0.row : nil } ?? build(line.cells, colors: colors)
            next[id] = (line.cells, row)
            return (y: line.y, row: row)
        }
        drawn = next
        return placed
    }

    private func build(_ cells: [VTCell], colors: Colors) -> Row {
        var row = Row()
        for (x, cell) in cells.enumerated() {
            guard let bg = cell.inverse ? (cell.fg ?? colors.fg) : cell.bg else { continue }
            let color = Self.color(bg)
            if let last = row.backgrounds.last, last.to == x, last.color == color {
                row.backgrounds[row.backgrounds.count - 1].to = x + (cell.wide ? 2 : 1)
            } else {
                row.backgrounds.append((x, x + (cell.wide ? 2 : 1), color))
            }
        }
        var x = 0
        while x < cells.count {
            x = addRun(cells, at: x, colors: colors, to: &row)
        }
        return row
    }

    /// addRun adds the text that starts at `x` and returns the column after it. Narrow ASCII cells of one style join one
    /// run; a wide or non-ASCII glyph is drawn alone at its own column.
    private func addRun(_ cells: [VTCell], at x: Int, colors: Colors, to row: inout Row) -> Int {
        let cell = cells[x]
        let span = cell.wide ? 2 : 1
        // concealed text (SGR 8) keeps its background and draws nothing, as the Mac's Ghostty does
        guard !cell.spacer, !cell.invisible, !cell.text.isEmpty, cell.text != " " else { return x + 1 }
        let fg = Self.ink(cell, colors: colors)
        if let scalar = cell.text.unicodeScalars.first, cell.text.unicodeScalars.count == 1, let arms = BoxDrawing.arms(scalar) {
            row.boxes.append((x, arms, fg))
            return x + 1
        }
        var end = x + span
        var text = cell.text
        if !cell.wide, Self.ascii(cell.text) {
            while end < cells.count, Self.joins(cells[end], cell) {
                text += cells[end].text.isEmpty ? " " : cells[end].text
                end += 1
            }
        }
        // a narrow symbol such as the record mark is text in a terminal; without VS15 iOS draws the color emoji
        if !cell.wide, text.unicodeScalars.count == 1, let only = text.unicodeScalars.first, only.value > 0xff,
           only.properties.isEmoji, !only.properties.isEmojiPresentation {
            text += "\u{fe0e}"
        }
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): cell.bold ? face.bold : (cell.italic ? face.italic : face.regular),
            .init(kCTForegroundColorAttributeName as String): fg,
            .init(kCTUnderlineStyleAttributeName as String): cell.underline ? CTUnderlineStyle.single.rawValue : 0,
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        let room = CGFloat(end - x) * self.cell.width
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        row.runs.append(Run(x: x, line: line, scale: end - x <= 2 && width > room ? room / width : 1))
        return end
    }

    private func drawImages(of frame: VTFrame, _ layer: VTImage.Layer, in context: CGContext) {
        for piece in frame.images where piece.layer == layer {
            let box = CGRect(x: piece.rect.minX * cell.width, y: piece.rect.minY * cell.height,
                             width: piece.rect.width * cell.width, height: piece.rect.height * cell.height)
            let (x, y) = (box.width / piece.source.width, box.height / piece.source.height)
            let scale = window?.screen.scale ?? 3
            func pixels(_ length: CGFloat) -> CGFloat { (length * scale).rounded() / scale }
            let size = CGSize(width: pixels(CGFloat(piece.image.width) * x), height: pixels(CGFloat(piece.image.height) * y))
            context.saveGState()
            // the whole image clipped, since a cell that covers part of it leaves pieces, and crops would show their edges
            context.clip(to: box)
            // a placement can run past the last column, where a kept-size pane leaves empty space
            context.clip(to: CGRect(x: 0, y: box.minY, width: CGFloat(frame.cols) * cell.width, height: box.height))
            context.translateBy(x: pixels(box.minX - piece.source.minX * x), y: pixels(box.minY - piece.source.minY * y) + size.height)
            context.scaleBy(x: 1, y: -1)
            context.draw(sized(piece, to: size, scale: scale), in: CGRect(origin: .zero, size: size))
            context.restoreGState()
        }
    }

    /// sized is the piece's image in the canvas's own pixels, or as it came when that would take more than two screens.
    private func sized(_ piece: VTImage, to size: CGSize, scale: CGFloat) -> CGImage {
        let (width, height) = (Int((size.width * scale).rounded()), Int((size.height * scale).rounded()))
        guard width > 0, height > 0, size.width * size.height <= 2 * bounds.width * bounds.height else { return piece.image }
        let key = "\(piece.generation) \(width) \(height)" as NSString
        if let image = scaled.object(forKey: key) { return image }
        guard let space = PngDecoder.space,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else {
            return piece.image
        }
        context.interpolationQuality = .high
        context.draw(piece.image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { return piece.image }
        scaled.setObject(image, forKey: key, cost: width * height * 4)
        return image
    }

    private func drawBackgrounds(_ row: Row, at top: CGFloat, in context: CGContext) {
        let scale = window?.screen.scale ?? 3
        for background in row.backgrounds {
            // both edges on device pixels, so neighboring cells share an edge and no seam shows between them
            let left = (CGFloat(background.from) * cell.width * scale).rounded(.down) / scale
            let right = (CGFloat(background.to) * cell.width * scale).rounded(.down) / scale
            context.setFillColor(background.color)
            context.fill(CGRect(x: left, y: top, width: right - left, height: cell.height))
        }
    }

    private func drawText(_ row: Row, at top: CGFloat, in context: CGContext) {
        let scale = window?.screen.scale ?? 3
        let ascent = CTFontGetAscent(face.regular)
        for run in row.runs {
            context.saveGState()
            context.translateBy(x: CGFloat(run.x) * cell.width, y: top + ascent)
            context.scaleBy(x: run.scale, y: -run.scale)
            context.textPosition = .zero
            CTLineDraw(run.line, context)
            context.restoreGState()
        }
        for box in row.boxes {
            let left = (CGFloat(box.x) * cell.width * scale).rounded(.down) / scale
            let right = (CGFloat(box.x + 1) * cell.width * scale).rounded(.down) / scale
            BoxDrawing.draw(box.arms, in: CGRect(x: left, y: top, width: right - left, height: cell.height), color: box.color, scale: scale,
                            context: context)
        }
    }

    func select(_ range: TerminalSelection?) {
        let frame = terminal?.frame()
        selection = frame.flatMap { range.flatMap(clipped)?.widened(in: $0) }
        selectedText = frame.flatMap { selection?.text(in: $0) } ?? ""
        terminal?.selection = selection
        setNeedsDisplay()
    }

    /// current brings the selection up to output that no draw has shown yet; a drag extends this one.
    func current() -> TerminalSelection? {
        if let terminal { track(terminal.frame(), in: terminal) }
        return selection
    }

    private func track(_ frame: VTFrame, in terminal: VTerminal) {
        guard selection != nil else { return }
        // the terminal keeps the range on its cells, but a program can print other text into those
        selection = terminal.selection.flatMap { $0.text(in: frame) == selectedText && clipped($0)?.widened(in: frame) == $0 ? $0 : nil }
        if selection == nil { terminal.selection = nil }
    }

    /// clipped ends a range at its first and last cells in view, nil when it has none: the keyboard, a zoom or a pan hides
    /// cells where no handle can be reached.
    func clipped(_ range: TerminalSelection) -> TerminalSelection? {
        let top = point(at: CGPoint(x: 0, y: cell.height)), bottom = point(at: CGPoint(x: bounds.width, y: cell.height + shownHeight))
        var first = max(range.first, top), last = min(range.last, bottom)
        // a row whose part of the range is all to one side of the view has no cell to end on
        first = first.x > bottom.x ? .init(x: top.x, y: first.y + 1) : .init(x: max(first.x, top.x), y: first.y)
        last = last.x < top.x ? .init(x: bottom.x, y: last.y - 1) : .init(x: min(last.x, bottom.x), y: last.y)
        guard first <= last else { return nil }
        return range.end < range.anchor ? TerminalSelection(anchor: last, end: first) : TerminalSelection(anchor: first, end: last)
    }

    private var shownHeight: CGFloat { visibleHeight ?? bounds.height - 2 * cell.height }

    private func drawSelection(_ frame: VTFrame, in context: CGContext) {
        guard let selection else { return }
        context.setFillColor(UIColor.systemBlue.withAlphaComponent(0.35).cgColor)
        for span in selection.spans(cols: frame.cols, rows: frame.cells.count) {
            context.fill(CGRect(x: CGFloat(span.from) * cell.width, y: CGFloat(span.y) * cell.height,
                                width: CGFloat(span.to - span.from + 1) * cell.width, height: cell.height))
        }
    }

    /// point is the viewport cell under a location in the view, the nearest visible one for a location outside.
    func point(at location: CGPoint) -> TerminalSelection.Point {
        let cols = terminal?.cols ?? 1
        let rows = terminal?.rows ?? 1
        let x = min(max(0, location.x) + origin.x, (origin.x + bounds.width).nextDown)
        let top = shift + origin.y
        let y = min(max(0, location.y - cell.height) + top, (top + shownHeight).nextDown)
        return TerminalSelection.Point(x: min(cols - 1, max(0, Int(x / cell.width))),
                                       y: min(rows - 1, max(0, Int(y / cell.height))))
    }

    /// place is where a viewport cell shows in the view.
    func place(of point: TerminalSelection.Point) -> CGRect {
        cellRect(x: point.x, y: point.y).offsetBy(dx: -origin.x, dy: cell.height - shift - origin.y)
    }

    private func cellRect(x: Int, y: Int) -> CGRect {
        CGRect(x: CGFloat(x) * cell.width, y: CGFloat(y) * cell.height, width: cell.width, height: cell.height)
    }

    static func cell(size: CGFloat) -> CGSize { Face(size: size).cell }

    /// ink is the color a cell's text is drawn in. Faint is blended before the raise, since it is the blend that has to read.
    private static func ink(_ cell: VTCell, colors: Colors) -> CGColor {
        let pair = (cell.fg ?? colors.fg, cell.bg ?? colors.bg)
        let (fg, bg) = cell.inverse ? (pair.1, pair.0) : pair
        guard colors.readable, !cell.blended, !isFill(cell.text) else {
            return cell.faint ? color(fg).copy(alpha: 0.5) ?? color(fg) : color(fg)
        }
        return color(ContrastFloor.raise(cell.faint ? (fg & 0xfefefe) >> 1 + (bg & 0xfefefe) >> 1 : fg, on: bg))
    }

    /// isFill is whether `text` is a block element or a powerline shape, whose color matches a neighboring background.
    private static func isFill(_ text: String) -> Bool {
        guard let value = text.unicodeScalars.first?.value else { return false }
        return (0x2580...0x259f).contains(value) || (0xe0b0...0xe0d4).contains(value)
    }

    private static func joins(_ next: VTCell, _ first: VTCell) -> Bool {
        !next.wide && !next.spacer && !next.invisible && next.fg == first.fg && next.bg == first.bg && next.bold == first.bold && next.italic == first.italic
            && next.faint == first.faint && next.inverse == first.inverse && next.underline == first.underline && next.blended == first.blended && ascii(next.text)
            && !(next.text.unicodeScalars.first.map { BoxDrawing.arms($0) != nil } ?? false)
    }

    private static func ascii(_ text: String) -> Bool { text.unicodeScalars.allSatisfy { $0.value < 0x80 } }

    static func color(_ rgb: UInt32) -> CGColor {
        CGColor(red: CGFloat(rgb >> 16 & 0xff) / 255, green: CGFloat(rgb >> 8 & 0xff) / 255, blue: CGFloat(rgb & 0xff) / 255, alpha: 1)
    }
}

/// TerminalFontSize is the terminal's point size, one setting for every pane, stored in `defaults`.
enum TerminalFontSize {
    static let standard: CGFloat = 11
    static let range: ClosedRange<CGFloat> = 8...20
    static let key = "terminalFontSize"

    static func clamped(_ size: CGFloat) -> CGFloat { min(max(size.rounded(), range.lowerBound), range.upperBound) }

    static func stored(in defaults: UserDefaults) -> CGFloat {
        defaults.object(forKey: key) == nil ? standard : clamped(CGFloat(defaults.double(forKey: key)))
    }

    static func store(_ size: CGFloat, in defaults: UserDefaults) { defaults.set(Double(size), forKey: key) }
}
