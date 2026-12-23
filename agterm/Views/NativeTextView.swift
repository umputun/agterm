import AppKit
import agtermCore

/// NativeTextView is a native text page's view: a read-only TextKit 1 text view in a scroll view, a gutter numbering
/// file lines, and the bands, target line, current change and search matches drawn under the text.
@MainActor
final class NativeTextView: NSView, OverlayPageView {
    let body: NativeTextBody
    private let scrollView = NSScrollView()
    private let gutter: NativeTextGutter?
    private let leftEdge = NativeTextEdge(fadesLeft: true)
    private let rightEdge = NativeTextEdge(fadesLeft: false)
    private let header = NativeTextHeader()
    private var list: NSView?
    private var find: NSView?

    /// listHoldsFocus is true while the file list or a view inside it is its window's first responder.
    var listHoldsFocus: Bool {
        guard let list, let responder = window?.firstResponder as? NSView else { return false }
        return responder.isDescendant(of: list)
    }
    /// listFrame places the file list under the bar, top-left based; nil hides it.
    var listFrame: NSRect? { didSet { needsLayout = true } }
    /// onScroll hears every move of the visible area.
    var onScroll: (() -> Void)?
    /// onUserScroll hears the view move up or down by the user's wheel, scroll bar, key or drag, never by the page.
    var onUserScroll: (() -> Void)?
    /// sticksToEnd keeps the end in view over any change of the text, size or layout, as a following log does.
    var sticksToEnd = false { didSet { if sticksToEnd { scrollToEnd() } } }
    // set while the page itself moves the view, whose moves never count as the user's
    private var placing = false
    private var moved = false
    private var lastTop: CGFloat = 0
    /// onResize hears a change of the view's width, which leaves the file list placed for the old one.
    var onResize: (() -> Void)?
    /// onDetach hears the view leave its window, which a split collapse or pane move does with no visibility update.
    var onDetach: (() -> Void)?
    private var laidWidth: CGFloat?
    private(set) var lines = TextLineIndex("")
    /// records are a laid-out JSON Lines, CSV or TSV page's first shown line of each source line, then the shown line count, so
    /// the gutter numbers source lines; nil on any other page.
    private(set) var records: [Int]?
    /// isTable keeps the first row in view, as a CSV or TSV page's column names.
    private var isTable = false
    private(set) var theme: NativeTextTheme
    private(set) var wrapped = false
    /// readable sets the text in a centered column at most page.css's 980 px wide, as a markdown page lays out.
    var readable = false { didSet { fitInset() } }
    /// bands are row ranges shaded across the full width, in draw order.
    private(set) var bands: [(rows: ClosedRange<Int>, color: NSColor)] = []
    /// target is the 0-based shown lines of the line the page opened on, shaded, and centered on first show.
    private(set) var target: ClosedRange<Int>?
    /// change is the diff page's current change, as its shown lines.
    private(set) var change: ClosedRange<Int>?
    /// matches are the search hits in text order; `current` indexes the one shown solid.
    private(set) var matches: [NSRange] = []
    private(set) var current: Int?
    private var dropsEnabled = true

    // the terminal's own drag types: a page on screen claims every drop the terminal beneath would take
    private static let dropTypes: [NSPasteboard.PasteboardType] = [.fileURL, .string, .URL, .png, .tiff]

    init(theme: NativeTextTheme, gutter showsGutter: Bool) {
        self.theme = theme
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        layout.usesFontLeading = false
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        body = NativeTextBody(frame: .zero, textContainer: container)
        gutter = showsGutter ? NativeTextGutter() : nil
        super.init(frame: .zero)
        // a gutter row scrolled partly off the top would otherwise paint over the overlay's strip above the page
        clipsToBounds = true
        body.isEditable = false
        body.isSelectable = true
        body.isRichText = false
        body.importsGraphics = false
        body.isAutomaticLinkDetectionEnabled = false
        body.isAutomaticDataDetectionEnabled = false
        body.allowsUndo = false
        body.usesFindBar = false
        body.isVerticallyResizable = true
        body.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        body.autoresizingMask = [.width]
        body.page = self
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.drawsBackground = true
        scrollView.documentView = body
        addSubview(scrollView)
        header.page = self
        header.isHidden = true
        scrollView.addSubview(header, positioned: .above, relativeTo: scrollView.contentView)
        // above the text and below the scroll bars
        for edge in [leftEdge, rightEdge] {
            edge.page = self
            scrollView.addSubview(edge, positioned: .above, relativeTo: header)
        }
        // a sibling, not the scroll view's ruler: a ruler floats over the text and shifts it by insets AppKit
        // recomputes on its own schedule
        if let gutter {
            gutter.page = self
            addSubview(gutter)
        }
        scrollView.contentView.postsBoundsChangedNotifications = true
        body.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(fitEdges), name: NSView.frameDidChangeNotification, object: body)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
        // posted for the wheel, the trackpad and the scroll bar; a scroll by key or by a drag selection posts none
        NotificationCenter.default.addObserver(self, selector: #selector(userScrolled), name: NSScrollView.didLiveScrollNotification,
                                               object: scrollView)
        registerForDraggedTypes(Self.dropTypes)
        applyTheme(theme)
        setWrap(false)
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { onDetach?() }
    }

    // a text view whose width changes keeps its first visible glyph in place, which at the top of the page scrolls
    // the inset above it out of view
    override func layout() {
        let atTop = scrollView.contentView.bounds.minY <= 0
        super.layout()
        if let laidWidth, laidWidth != bounds.width { onResize?() }
        laidWidth = bounds.width
        let height = bounds.height
        let width = gutter?.thickness ?? 0
        gutter?.frame = NSRect(x: 0, y: 0, width: width, height: height)
        scrollView.frame = NSRect(x: width, y: 0, width: max(0, bounds.width - width), height: height)
        fitInset()
        if let find {
            let size = find.fittingSize
            find.frame = NSRect(x: bounds.width - size.width - 8, y: height - size.height - 8, width: size.width, height: size.height)
        }
        if let list {
            list.isHidden = listFrame == nil
            if let place = listFrame {
                list.frame = NSRect(x: place.minX, y: height - place.minY - place.height, width: place.width, height: place.height)
            }
        }
        if wrapped { fitWidth() }
        fitHeader()
        fitEdges()
        if sticksToEnd { showEnd(x: visibleArea.minX) } else if atTop, scrollView.contentView.bounds.minY > 0 { scrollToTop() }
    }

    /// install mounts the page's Find over the text's top right corner and the file list above both.
    func install(find: NSView, list: NSView) {
        self.find = find
        self.list = list
        addSubview(find, positioned: .above, relativeTo: nil)
        addSubview(list, positioned: .above, relativeTo: nil)
        find.isHidden = true
        list.isHidden = true
        needsLayout = true
    }

    /// findShown shows Find where the terminal shows its search, with room kept above the first line so a match
    /// there never sits under it; the text keeps its place on screen.
    var findShown = false {
        didSet {
            guard findShown != oldValue else { return }
            find?.isHidden = !findShown
            let y = scrollView.contentView.bounds.minY, before = body.textContainerInset.height
            fitInset()
            body.sizeToFit()
            if y > 0 { scroll(toY: y + body.textContainerInset.height - before) }
            needsLayout = true
        }
    }

    func scrollToTop() {
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.minX, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    @objc private func scrolled() {
        fitHeader()
        gutter?.needsDisplay = true
        let top = scrollView.contentView.bounds.minY
        moved = top != lastTop && !placing
        lastTop = top
        fitEdges()
        onScroll?()
        if body.dragging { userScrolled() }
    }

    @objc private func userScrolled() {
        guard moved else { return }
        moved = false
        onUserScroll?()
    }

    /// watchScroll runs a key press or a drag of the user's and reports the scroll it made.
    func watchScroll(_ input: () -> Void) {
        moved = false
        input()
        userScrolled()
    }

    private func place(_ move: () -> Void) {
        let outer = placing
        placing = true
        move()
        placing = outer
    }

    /// atEnd is true with the last line in view, always for text shorter than the view.
    var atEnd: Bool {
        let clip = scrollView.contentView.bounds
        return max(0, clip.minY) >= max(0, body.frame.height - clip.height) - 4
    }

    /// append follows a log's own edit: `cut` UTF-16 units leave the front and `tail` goes after the rest, with `lines`
    /// the index of the result. The matches are dropped, as `show` drops them.
    func append(_ tail: NSAttributedString, cut: Int, lines: TextLineIndex) {
        guard let storage = body.textStorage else { return }
        setMatches([], current: nil)
        self.lines = lines
        let x = visibleArea.minX
        // two edits: merged, they replace the whole text and drop the selection
        place {
            if cut > 0 { storage.deleteCharacters(in: NSRange(location: 0, length: cut)) }
            storage.append(tail)
        }
        if sticksToEnd { scrollToEnd(x: x) }
    }

    // an edge comes in as the text's own margin on that side scrolls out, so the text never touches the border
    @objc private func fitEdges() {
        let clip = scrollView.contentView.frame, shown = scrollView.contentView.bounds, margin = body.textContainerInset.width
        guard margin > 0 else { return }
        let width = edgeWidth
        leftEdge.frame = NSRect(x: clip.minX, y: clip.minY, width: width, height: clip.height)
        rightEdge.frame = NSRect(x: clip.maxX - width, y: clip.minY, width: width, height: clip.height)
        leftEdge.alphaValue = min(1, max(0, shown.minX / margin))
        rightEdge.alphaValue = min(1, max(0, (body.frame.width - shown.maxX) / margin))
        for edge in [leftEdge, rightEdge] where edge.alphaValue > 0 { edge.needsDisplay = true }
    }

    private var edgeWidth: CGFloat { 44 * theme.zoom }

    /// headerHeight is the band at the top of the view the first row stays in, clear of Find; 0 on a page without one.
    /// A header wrapped over many rows is cut so the text keeps most of the view.
    private var headerHeight: CGFloat {
        guard isTable, lines.lineCount > 1 else { return 0 }
        let height = headerInset + rowBottom(0) - rowTop(0) + 6 * theme.zoom
        return min(height, max(scrollView.contentSize.height / 3, headerInset + theme.lineHeight))
    }

    /// headerInset is the room above the first row in its band.
    var headerInset: CGFloat { body.textContainerInset.height - 6 * theme.zoom }

    /// headerBand is the height of the band while it shows: once the first row would scroll above its place there.
    var headerBand: CGFloat { header.isHidden ? 0 : header.frame.height }

    private func fitHeader() {
        let height = headerHeight, clip = scrollView.contentView.frame
        // a click in the scroll bar's track; the page keys are `turnPage`
        scrollView.verticalPageScroll = 10 + height
        header.isHidden = height == 0 || visibleArea.minY <= rowTop(0) - headerInset
        guard !header.isHidden else { return }
        header.frame = NSRect(x: clip.minX, y: clip.minY, width: clip.width, height: height)
        header.needsDisplay = true
    }

    private func fitGutter() {
        guard let gutter else { return }
        let thickness = gutter.thickness
        gutter.fit(lineCount: records.map { $0.count - 1 } ?? lines.lineCount, theme: theme)
        if gutter.thickness != thickness { needsLayout = true }
        gutter.needsDisplay = true
    }

    /// Place is where a shown text opens: where the page was, at a shown line, or the first show's target or top.
    enum Place { case keep, line(Int), character(Int), initial }

    /// Content is what one paint shows: the text, its line index, a laid-out page's records, the bands, the target
    /// line, shaded and on an initial place centered, and whether the first row stays in view.
    struct Content {
        let text: NSAttributedString
        let lines: TextLineIndex
        let records: [Int]?
        let bands: [(rows: ClosedRange<Int>, color: NSColor)]
        let target: ClosedRange<Int>?
        let isTable: Bool
    }

    /// show replaces the text and drops the matches and the current change.
    func show(_ content: Content, place: Place) {
        let top: Anchor? = switch place {
        case .keep: anchor
        case .line(let line): Anchor(line: line, underHeader: content.isTable)
        case .character, .initial: nil
        }
        lines = content.lines
        records = content.records
        bands = content.bands
        target = content.target
        isTable = content.isTable
        matches = []
        current = nil
        change = nil
        body.textStorage?.setAttributedString(content.text)
        fitGutter()
        if wrapped { fitWidth() }
        body.needsDisplay = true
        fitHeader()
        fitEdges()
        if sticksToEnd { return scrollToEnd(x: top?.x ?? 0) }
        if let top { return restore(top) }
        if case .character(let character) = place { return scroll(toCharacter: character) }
        if let target { return scroll(toRows: target) }
        scrollToTop()
    }

    /// setChange draws `rows` as the current change, nil for none.
    func setChange(_ rows: ClosedRange<Int>?) {
        change = rows
        body.needsDisplay = true
        fitEdges()
    }

    func applyTheme(_ theme: NativeTextTheme) {
        self.theme = theme
        fitInset()
        body.backgroundColor = theme.backgroundColor
        body.selectedTextAttributes = [.backgroundColor: theme.foreground.nsColor(alpha: 0.25)]
        scrollView.backgroundColor = theme.backgroundColor
        fitEdges()
        scrollView.scrollerKnobStyle = theme.syntax.isDark ? .light : .dark
        fitGutter()
        markCurrent()
    }

    /// setWrap breaks long lines at the visible width, the container sized to it so no character sits past the edge.
    func setWrap(_ wrap: Bool) {
        let top = lines.lineCount > 0 ? anchor : nil
        wrapped = wrap
        guard let container = body.textContainer else { return }
        body.isHorizontallyResizable = !wrap
        container.widthTracksTextView = wrap
        if wrap {
            fitWidth()
        } else {
            container.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            body.sizeToFit()
        }
        body.needsDisplay = true
        gutter?.needsDisplay = true
        fitHeader()
        if sticksToEnd { scrollToEnd(x: top?.x ?? 0) } else if let top { restore(top) }
    }

    private func fitInset() {
        let zoom = theme.zoom
        let room = findShown ? (find?.fittingSize.height ?? 0) + 8 : 0
        let inset = readable ? NSSize(width: max(32 * zoom, (scrollView.contentSize.width - 980 * zoom) / 2), height: 20 * zoom + room)
            : NSSize(width: 16 * zoom, height: 12 * zoom + room)
        if body.textContainerInset != inset { body.textContainerInset = inset }
    }

    private func fitWidth() {
        let width = scrollView.contentSize.width
        guard width > 0, body.frame.width != width else { return }
        body.setFrameSize(NSSize(width: width, height: body.frame.height))
    }

    /// setMatches draws `matches`, `current` among them solid in the theme's colors.
    func setMatches(_ matches: [NSRange], current: Int?) {
        clearCurrent()
        self.matches = matches
        self.current = current.flatMap { matches.indices.contains($0) ? $0 : nil }
        markCurrent()
        body.needsDisplay = true
        header.needsDisplay = true
    }

    // the current hit's text takes the page background over its solid band; a temporary attribute leaves the
    // storage alone and goes with any storage edit, so a theme change marks it again
    private func markCurrent() {
        guard let current, let layout = body.layoutManager else { return }
        layout.addTemporaryAttribute(.foregroundColor, value: theme.backgroundColor, forCharacterRange: matches[current])
    }

    private func clearCurrent() {
        guard let current, let layout = body.layoutManager else { return }
        layout.removeTemporaryAttribute(.foregroundColor, forCharacterRange: matches[current])
    }

    /// line is the shown line holding `character`.
    func line(at character: Int) -> Int { lines.line(at: character) }

    /// topLine is the shown line at the top of the visible area, under a table's header.
    var topLine: Int { lines.line(at: firstUncovered) }

    /// firstUncovered is `topCharacter`, or the first character of the row under a table's header while it shows.
    var firstUncovered: Int { header.isHidden ? topCharacter : character(at: headerBand - body.textContainerInset.height) }

    /// edgeLine is the line at the view's very edge, above the row `topLine` reads under the top inset and Find's room.
    var edgeLine: Int { lines.line(at: character(at: -body.textContainerOrigin.y)) }

    /// firstIndex is the first of `count` ordered places whose top is below `y`, a position on line `near` at the view's
    /// top. Lines decide, and only a place on that line or next to it is measured: a position lays its row out, seconds
    /// for a whole long page.
    func firstIndex(of count: Int, below y: CGFloat, near: Int, line: (Int) -> Int, top: (Int) -> CGFloat) -> Int? {
        var low = 0, high = count
        while low < high {
            let mid = (low + high) / 2, at = line(mid)
            if abs(at - near) <= 1 ? top(mid) > y : at > near { high = mid } else { low = mid + 1 }
        }
        return low < count ? low : nil
    }

    /// topCharacter is the first character of the row at the top of the visible area, read from text drawing has laid
    /// out, so unlike a row position below the view it is never an estimate.
    var topCharacter: Int { character(at: 0) }

    // `offset` is from the row just under the top inset, where restore puts a line
    private func character(at offset: CGFloat) -> Int {
        guard let layout = body.layoutManager, let container = body.textContainer, body.string.utf16.count > 0 else { return 0 }
        // the first probe after a relayout lays out the text above, and AppKit scrolls to keep the shown text in place,
        // so the answer comes from a second probe
        var point: NSPoint { NSPoint(x: 0, y: max(0, scrollView.documentVisibleRect.minY + offset)) }
        _ = layout.glyphIndex(for: point, in: container)
        let glyph = layout.glyphIndex(for: point, in: container)
        return layout.characterIndexForGlyph(at: glyph)
    }

    // Anchor is the row at the top of the view, as a line and the offset of the row's first character in it, how far
    // into that row the view starts and the view's left side, so a relayout keeps the view where the user left it
    // inside a long wrapped line too. New text narrows the view until it is laid out, so x has to be read before the
    // change
    private struct Anchor {
        let line: Int
        var column = 0
        var offset: CGFloat = 0
        var x: CGFloat = 0
        /// underHeader measures from the bottom of a table's header, which hides the rows above.
        var underHeader = false
    }

    private var anchor: Anchor {
        let top = firstUncovered, line = lines.line(at: top)
        let covered = header.isHidden ? 0 : headerBand - body.textContainerInset.height
        let row = body.rowRect(at: top)
        let offset = visibleArea.minY + covered - (row.minY - body.textContainerOrigin.y)
        return Anchor(line: line, column: top - lines.starts[line], offset: min(max(0, offset), row.height), x: visibleArea.minX,
                      underHeader: !header.isHidden)
    }

    private func restore(_ anchor: Anchor) {
        layoutSubtreeIfNeeded()
        let line = min(anchor.line, lines.starts.count - 2)
        let top = min(lines.starts[line] + anchor.column, max(lines.starts[line], lines.starts[line + 1] - 1))
        settle(NSRange(location: top, length: 0))
        let covered = anchor.underHeader ? headerHeight - body.textContainerInset.height : 0
        scroll(toY: body.rowRect(at: top).minY - body.textContainerOrigin.y + anchor.offset - covered, x: anchor.x)
    }

    /// scroll(toCharacter:) puts the row holding `character` at the top of the view, a position past the end at the end.
    func scroll(toCharacter character: Int) {
        layoutSubtreeIfNeeded()
        let length = (body.string as NSString).length
        let at = NSRange(location: min(max(0, character), length), length: character < length ? 1 : 0)
        settle(at)
        scroll(toY: rect(of: at).minY - body.textContainerOrigin.y)
    }

    // rows taller than the view keep their first row in view
    private func scroll(toRows rows: ClosedRange<Int>) {
        layoutSubtreeIfNeeded()
        settle(rows.lowerBound)
        let top = rowTop(rows.lowerBound), bottom = rowBottom(rows.upperBound)
        let height = scrollView.contentSize.height
        scroll(toY: bottom - top > height ? top - headerHeight : (top + bottom) / 2 - height / 2)
    }

    /// visibleArea is the shown part of the text view, in its coordinates.
    var visibleArea: NSRect { scrollView.documentVisibleRect }

    /// rowTop is the top of shown line `line`'s first row in the text view.
    func rowTop(_ line: Int) -> CGFloat { body.lineRect(line, last: false).minY }

    /// rowBottom is the bottom of shown line `line`'s last row in the text view.
    func rowBottom(_ line: Int) -> CGFloat { body.lineRect(line, last: true).maxY }

    /// rect is the box around `range` in the text view, its first row's when it spans several.
    func rect(of range: NSRange) -> NSRect {
        guard let layout = body.layoutManager, let container = body.textContainer else { return .zero }
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        let origin = body.textContainerOrigin
        return layout.boundingRect(forGlyphRange: glyphs, in: container).offsetBy(dx: origin.x, dy: origin.y)
    }

    /// scroll moves the view's top to `y`, kept inside the text, leaving x where it is unless `x` is given.
    func scroll(toY y: CGFloat, x: CGFloat? = nil) {
        let size = scrollView.contentSize
        let maxY = max(0, body.frame.height - size.height), maxX = max(0, body.frame.width - size.width)
        let left = min(max(0, x ?? scrollView.contentView.bounds.minX), maxX)
        place {
            scrollView.contentView.scroll(to: NSPoint(x: left, y: min(max(0, y), maxY)))
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
    }

    /// turnPage moves a table by the rows its header leaves uncovered, one row kept; false on a page without a header,
    /// where the text view's own paging hides nothing.
    func turnPage(down: Bool) -> Bool {
        let covered = headerHeight
        guard covered > 0 else { return false }
        let step = max(theme.lineHeight, visibleArea.height - covered - theme.lineHeight)
        scroll(toY: visibleArea.minY + (down ? step : -step))
        return true
    }

    /// reveal brings `range` into view a third of the way down, only when it is not already fully shown below Find and a table's
    /// header.
    func reveal(_ range: NSRange) {
        layoutSubtreeIfNeeded()
        var box = rect(of: range), area = unhidden
        let far = box.minY < area.minY || box.maxY > area.maxY
        if far {
            settle(range)
            box = rect(of: range)
            area = unhidden
        }
        let y = far ? box.minY - area.height / 3 : area.minY
        let left = visibleArea.minX
        let x = box.minX < area.minX || box.maxX > area.maxX ? box.minX - area.width / 3 : left
        if y != area.minY || x != left { scroll(toY: y - (area.minY - visibleArea.minY), x: x) }
    }

    // the shown text minus the band Find covers and the sides that fade
    private var unhidden: NSRect {
        let area = visibleArea, find = findShown ? (find?.fittingSize.height ?? 0) + 8 : 0
        let band = max(find, headerHeight - 6 * theme.zoom)
        let edge = wrapped ? 0 : min(edgeWidth, area.width / 4)
        return NSRect(x: area.minX + edge, y: area.minY + band, width: area.width - 2 * edge, height: max(0, area.height - band))
    }

    /// settle scrolls shown line `line` into view, so its row positions are the ones drawing uses.
    func settle(_ line: Int) {
        guard !lines.starts.isEmpty else { return }
        settle(NSRange(location: lines.starts[min(line, lines.starts.count - 1)], length: 0))
    }

    // non-contiguous layout places text it has not laid out at an estimated height, which drawing then corrects, so a
    // jump computed from it lands off screen; the text view's own scroll lays the target out where it will be drawn
    private func settle(_ range: NSRange) {
        place { body.scrollRangeToVisible(range) }
    }

    func scrollToEnd(x: CGFloat? = nil) {
        let x = x ?? visibleArea.minX
        layoutSubtreeIfNeeded()
        showEnd(x: x)
    }

    // the text view's own scroll lays the end out, which gives the height the scroll to the bottom inset needs, but it
    // also goes back to the first column
    private func showEnd(x: CGFloat) {
        place { body.scrollRangeToVisible(NSRange(location: (body.string as NSString).length, length: 0)) }
        scroll(toY: body.frame.height, x: x)
    }

    /// setDropsEnabled keeps a page that is not on screen out of drag-destination lookup, as the web page does.
    func setDropsEnabled(_ enabled: Bool) {
        guard enabled != dropsEnabled else { return }
        dropsEnabled = enabled
        if enabled { registerForDraggedTypes(Self.dropTypes) } else { unregisterDraggedTypes() }
    }

    // a shown text page takes no drop, and refusing here keeps it from the terminal beneath
    override func draggingEntered(_: any NSDraggingInfo) -> NSDragOperation { [] }

    override func draggingUpdated(_: any NSDraggingInfo) -> NSDragOperation { [] }

    override func performDragOperation(_: any NSDraggingInfo) -> Bool { false }
}

/// NativeTextBody is the text view of a native text page: read-only, never a drop target of its own, and the
/// first responder the page's keys reach.
final class NativeTextBody: NSTextView {
    weak var page: NativeTextView?
    var onFocus: (() -> Void)?
    var onClick: (() -> Void)?
    /// onKey offers a fresh key press to the page first; true when it took it.
    var onKey: ((NSEvent) -> Bool)?
    var onUserInput: (() -> Void)?
    var onCancel: (() -> Void)?
    /// onLink hears a click on a followable link, with its index into the page's links.
    var onLink: ((Int) -> Void)?
    /// onSection hears a click on a section's summary line, with its index into the page's sections.
    var onSection: ((Int) -> Void)?
    /// pageHidden is true while the failure or the loading screen covers the page.
    var pageHidden: (() -> Bool)?
    private var droppedKeys = Set<UInt16>()
    /// dragging is true while the text view tracks a press, whose selection can scroll the view.
    private(set) var dragging = false

    // the page view claims drops for the whole page, gutter and margins included
    override func updateDragTypeRegistration() {
        unregisterDraggedTypes()
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    override func mouseDown(with event: NSEvent) {
        onUserInput?()
        onFocus?()
        onClick?()
        let link = event.clickCount == 1 ? index(.markdownLink, at: event.locationInWindow) : nil
        let section = index(.markdownSection, at: event.locationInWindow)
        dragging = true
        super.mouseDown(with: event)
        dragging = false
        // the text view tracks the press until it ends, and a drag that selected text was no click on the link
        if let link, selectedRange().length == 0 { onLink?(link) }
        // a second quick click selects the word under it, and closes again what the first one opened
        if let section, event.clickCount > 1 || selectedRange().length == 0 {
            setSelectedRange(NSRange(location: selectedRange().location, length: 0))
            return onSection?(section) ?? ()
        }
        if selectedRange().length > 0, GhosttyApp.shared.copiesSelection { copy(nil) }
    }

    // the glyph under the point, not the nearest one, so a click beside a line's end follows nothing
    private func index(_ key: NSAttributedString.Key, at point: NSPoint) -> Int? {
        guard let layout = layoutManager, let container = textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let local = convert(point, from: nil)
        let inContainer = NSPoint(x: local.x - textContainerOrigin.x, y: local.y - textContainerOrigin.y)
        let glyph = layout.glyphIndex(for: inContainer, in: container)
        guard layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container).contains(inContainer) else { return nil }
        return storage.attribute(key, at: layout.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? Int
    }

    // a viewer steps back one layer per press, so a held cancel's repeats close nothing behind it; the hidden-page
    // handling is `HtmlOverlayWebView`'s
    override func keyDown(with event: NSEvent) {
        onUserInput?()
        if event.isARepeat, HtmlOverlayWebView.cancels(event) { return }
        guard HtmlOverlayWebView.drops(event, hidden: pageHidden?() == true, keys: &droppedKeys) else {
            if onKey?(event) == true { return }
            guard let page else { return super.keyDown(with: event) }
            return page.watchScroll { super.keyDown(with: event) }
        }
        if HtmlOverlayWebView.cancels(event, hidden: true) { onCancel?() }
    }

    override func scrollPageDown(_ sender: Any?) {
        if page?.turnPage(down: true) != true { super.scrollPageDown(sender) }
    }

    override func scrollPageUp(_ sender: Any?) {
        if page?.turnPage(down: false) != true { super.scrollPageUp(sender) }
    }

    override func keyUp(with event: NSEvent) {
        if droppedKeys.remove(event.keyCode) == nil, pageHidden?() != true { super.keyUp(with: event) }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        pageHidden?() != true && super.validateUserInterfaceItem(item)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let hidden = pageHidden?() == true, focused = window?.firstResponder === self
        if focused, HtmlOverlayWebView.drops(event, hidden: hidden, keys: &droppedKeys), !hidden { return true }
        guard HtmlOverlayWebView.cancels(event, hidden: hidden), focused else {
            return hidden ? false : super.performKeyEquivalent(with: event)
        }
        if event.isARepeat { return true }
        guard hidden else { return super.performKeyEquivalent(with: event) }
        onCancel?()
        return true
    }

    override func cancelOperation(_: Any?) {
        guard window?.firstResponder === self, pageHidden?() != true else { return }
        onCancel?()
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let page, let layout = layoutManager, let container = textContainer, !string.isEmpty else { return }
        paintBands(in: rect)
        if let change = page.change {
            let top = lineRect(change.lowerBound, last: false).minY
            page.theme.changeRule.setFill()
            NSRect(x: 0, y: top, width: 4 * page.theme.zoom, height: lineRect(change.upperBound, last: true).maxY - top).fill()
        }
        let glyphs = layout.glyphRange(forBoundingRect: rect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y), in: container)
        paintMatches(in: layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil), layout: layout, container: container)
    }

    /// paintBands shades the rows of `rect` that a band, the target or the current change covers.
    func paintBands(in rect: NSRect) {
        guard let page, let layout = layoutManager, let container = textContainer, !string.isEmpty else { return }
        let glyphs = layout.glyphRange(forBoundingRect: rect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y), in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let first = page.lines.line(at: chars.location), last = page.lines.line(at: NSMaxRange(chars))
        var paints = page.bands
        if let target = page.target { paints.append((target, page.theme.targetBand)) }
        if let change = page.change { paints.append((change, page.theme.changeBand)) }
        for (rows, color) in paints where rows.upperBound >= first && rows.lowerBound <= last {
            let top = lineRect(rows.lowerBound, last: false).minY
            let bottom = lineRect(rows.upperBound, last: true).maxY
            color.setFill()
            NSRect(x: rect.minX, y: top, width: rect.width, height: bottom - top).fill()
        }
    }

    // matches are sorted, so only the visible slice is walked, each drawn per line fragment when wrapped
    private func paintMatches(in chars: NSRange, layout: NSLayoutManager, container: NSTextContainer) {
        guard let page, !page.matches.isEmpty else { return }
        let matches = page.matches
        var low = 0, high = matches.count
        while low < high {
            let mid = (low + high) / 2
            if NSMaxRange(matches[mid]) <= chars.location { low = mid + 1 } else { high = mid }
        }
        let origin = textContainerOrigin
        var index = low
        while index < matches.count, matches[index].location < NSMaxRange(chars) {
            (index == page.current ? page.theme.currentMatch : page.theme.match).setFill()
            let glyphs = layout.glyphRange(forCharacterRange: matches[index], actualCharacterRange: nil)
            layout.enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0),
                                           in: container) { rect, _ in rect.offsetBy(dx: origin.x, dy: origin.y).fill() }
            index += 1
        }
    }

    /// drawFirstLine draws the first line and its matches where they lie in the text view.
    func drawFirstLine() {
        guard let page, let layout = layoutManager, page.lines.starts.count > 1 else { return }
        let line = NSRange(location: 0, length: page.lines.starts[1])
        if let textContainer { paintMatches(in: line, layout: layout, container: textContainer) }
        let glyphs = layout.glyphRange(forCharacterRange: line, actualCharacterRange: nil)
        layout.drawGlyphs(forGlyphRange: glyphs, at: textContainerOrigin)
    }

    /// lineRect is the line fragment of file line `line` in view coordinates: its first, or with `last` its final
    /// fragment, so a band covers every row of a wrapped line.
    func lineRect(_ line: Int, last: Bool) -> NSRect {
        guard let page else { return .zero }
        let starts = page.lines.starts
        let start = starts[min(line, starts.count - 1)]
        return rowRect(at: last ? max(start, starts[min(line + 1, starts.count - 1)] - 1) : start)
    }

    /// rowRect is the line fragment holding `character` in view coordinates, the last one for a position at the end.
    func rowRect(at character: Int) -> NSRect {
        guard let page, let layout = layoutManager else { return .zero }
        let length = (string as NSString).length
        guard length > 0 else { return NSRect(x: 0, y: textContainerOrigin.y, width: 0, height: page.theme.lineHeight) }
        let glyph = layout.glyphIndexForCharacter(at: min(character, length - 1))
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: 0, dy: textContainerOrigin.y)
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
        let offset = origin.y - visible.minY
        var line = page.lines.line(at: chars.location)
        while line < page.lines.lineCount {
            let start = page.lines.starts[line]
            guard start <= NSMaxRange(chars) else { break }
            defer { line += 1 }
            guard let number = Self.label(of: line, records: page.records) else { continue }
            let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: min(start, length - 1)),
                                                   effectiveRange: nil)
            draw(number, page, top: fragment.minY + offset, height: fragment.height)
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
