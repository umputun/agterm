import AppKit
import agtermCore

/// NativeTextView is a native text page's view: a read-only TextKit 1 text view in a scroll view, a gutter numbering
/// file lines, and the bands, target line and search matches drawn under the text.
@MainActor
final class NativeTextView: NSView, OverlayPageView {
    let body: NativeTextBody
    private let scrollView = NSScrollView()
    private let gutter: NativeTextGutter?
    private(set) var lines = TextLineIndex("")
    private(set) var theme: NativeTextTheme
    private(set) var wrapped = false
    /// bands are row ranges shaded across the full width, in draw order.
    private(set) var bands: [(rows: ClosedRange<Int>, color: NSColor)] = []
    /// target is the 0-based line the page opened on, shaded and centered on first show.
    private(set) var target: Int?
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
        // a sibling, not the scroll view's ruler: a ruler floats over the text and shifts it by insets AppKit
        // recomputes on its own schedule
        if let gutter {
            gutter.page = self
            addSubview(gutter)
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                                   object: scrollView.contentView)
        }
        registerForDraggedTypes(Self.dropTypes)
        applyTheme(theme)
        setWrap(false)
    }

    required init?(coder: NSCoder) { nil }

    // a text view whose width changes keeps its first visible glyph in place, which at the top of the page scrolls
    // the inset above it out of view
    override func layout() {
        let atTop = scrollView.contentView.bounds.minY <= 0
        super.layout()
        let width = gutter?.thickness ?? 0
        gutter?.frame = NSRect(x: 0, y: 0, width: width, height: bounds.height)
        scrollView.frame = NSRect(x: width, y: 0, width: max(0, bounds.width - width), height: bounds.height)
        if wrapped { fitWidth() }
        if atTop, scrollView.contentView.bounds.minY > 0 { scrollToTop() }
    }

    private func scrollToTop() {
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.minX, y: 0))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        needsLayout = true
    }

    @objc private func scrolled() {
        gutter?.needsDisplay = true
    }

    private func fitGutter() {
        guard let gutter else { return }
        let thickness = gutter.thickness
        gutter.fit(lineCount: lines.lineCount, theme: theme)
        if gutter.thickness != thickness { needsLayout = true }
        gutter.needsDisplay = true
    }

    /// show replaces the text and drops the matches, keeping the top line in view when `keepTop` is set; `target` is
    /// shaded either way and centered otherwise.
    func show(_ text: NSAttributedString, lines: TextLineIndex, bands: [(rows: ClosedRange<Int>, color: NSColor)],
              target: Int?, keepTop: Bool) {
        let top = keepTop ? topLine : nil
        self.lines = lines
        self.bands = bands
        self.target = target
        matches = []
        current = nil
        body.textStorage?.setAttributedString(text)
        fitGutter()
        if wrapped { fitWidth() }
        body.needsDisplay = true
        if let top { return scroll(toLine: top, position: .top) }
        if let target { return scroll(toLine: target, position: .center) }
        scrollToTop()
    }

    func applyTheme(_ theme: NativeTextTheme) {
        self.theme = theme
        let inset = NSSize(width: 16 * theme.zoom, height: 12 * theme.zoom)
        body.textContainerInset = inset
        body.backgroundColor = theme.backgroundColor
        body.selectedTextAttributes = [.backgroundColor: theme.foreground.nsColor(alpha: 0.25)]
        scrollView.backgroundColor = theme.backgroundColor
        scrollView.scrollerKnobStyle = theme.syntax.isDark ? .light : .dark
        fitGutter()
        markCurrent()
    }

    /// setWrap breaks long lines at the visible width, the container sized to it so no character sits past the edge.
    func setWrap(_ wrap: Bool) {
        let top = lines.lineCount > 0 ? topLine : nil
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
        if let top { scroll(toLine: top, position: .top) }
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

    enum Position { case top, center }

    /// topLine is the file line at the top of the visible area.
    var topLine: Int {
        guard let layout = body.layoutManager, let container = body.textContainer, body.string.utf16.count > 0 else { return 0 }
        let visible = scrollView.documentVisibleRect
        let point = NSPoint(x: 0, y: max(0, visible.minY - body.textContainerOrigin.y))
        let glyph = layout.glyphIndex(for: point, in: container)
        return lines.line(at: layout.characterIndexForGlyph(at: glyph))
    }

    func scroll(toLine line: Int, position: Position) {
        layoutSubtreeIfNeeded()
        let rect = body.lineRect(line, last: false)
        let height = scrollView.contentSize.height
        let y = switch position {
        case .top: rect.minY - body.textContainerOrigin.y
        case .center: rect.midY - height / 2
        }
        let maxY = max(0, body.frame.height - height)
        scrollView.contentView.scroll(to: NSPoint(x: scrollView.contentView.bounds.minX, y: min(max(0, y), maxY)))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func scrollToEnd() {
        layoutSubtreeIfNeeded()
        body.scrollRangeToVisible(NSRange(location: (body.string as NSString).length, length: 0))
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
    var onUserInput: (() -> Void)?
    var onCancel: (() -> Void)?
    /// loadFailed is true while the failure cover hides the page: keys and the Edit items then reach nothing under it.
    var loadFailed: (() -> Bool)?
    private var droppedKeys = Set<UInt16>()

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
        super.mouseDown(with: event)
    }

    // a viewer steps back one layer per press, so a held cancel's repeats close nothing behind it; the failed-state
    // handling is `HtmlOverlayWebView`'s
    override func keyDown(with event: NSEvent) {
        onUserInput?()
        if event.isARepeat, HtmlOverlayWebView.cancels(event) { return }
        guard loadFailed?() == true else {
            droppedKeys.remove(event.keyCode)
            return super.keyDown(with: event)
        }
        droppedKeys.insert(event.keyCode)
        if HtmlOverlayWebView.cancels(event, failed: true) { onCancel?() }
    }

    override func keyUp(with event: NSEvent) {
        if droppedKeys.remove(event.keyCode) == nil { super.keyUp(with: event) }
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        loadFailed?() != true && super.validateUserInterfaceItem(item)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let failed = loadFailed?() == true
        guard HtmlOverlayWebView.cancels(event, failed: failed), window?.firstResponder === self else {
            return failed ? false : super.performKeyEquivalent(with: event)
        }
        if event.isARepeat { return true }
        guard failed else { return super.performKeyEquivalent(with: event) }
        onCancel?()
        return true
    }

    override func cancelOperation(_: Any?) {
        guard window?.firstResponder === self, loadFailed?() != true else { return }
        onCancel?()
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard let page, let layout = layoutManager, let container = textContainer, !string.isEmpty else { return }
        let glyphs = layout.glyphRange(forBoundingRect: rect, in: container)
        let chars = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let first = page.lines.line(at: chars.location), last = page.lines.line(at: NSMaxRange(chars))
        var paints = page.bands
        if let target = page.target { paints.append((target...target, page.theme.targetBand)) }
        for (rows, color) in paints where rows.upperBound >= first && rows.lowerBound <= last {
            let top = lineRect(rows.lowerBound, last: false).minY
            let bottom = lineRect(rows.upperBound, last: true).maxY
            color.setFill()
            NSRect(x: rect.minX, y: top, width: rect.width, height: bottom - top).fill()
        }
        paintMatches(in: chars, layout: layout, container: container)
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

    /// lineRect is the line fragment of file line `line` in view coordinates: its first, or with `last` its final
    /// fragment, so a band covers every row of a wrapped line.
    func lineRect(_ line: Int, last: Bool) -> NSRect {
        guard let page, let layout = layoutManager else { return .zero }
        let starts = page.lines.starts
        let length = (string as NSString).length
        guard length > 0 else { return NSRect(x: 0, y: textContainerOrigin.y, width: 0, height: page.theme.lineHeight) }
        let start = starts[min(line, starts.count - 1)]
        let end = last ? max(start, starts[min(line + 1, starts.count - 1)] - 1) : start
        let glyph = layout.glyphIndexForCharacter(at: min(end, length - 1))
        return layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).offsetBy(dx: 0, dy: textContainerOrigin.y)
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
        let attributes: [NSAttributedString.Key: Any] = [.font: page.theme.gutterFont, .foregroundColor: page.theme.mutedColor]
        let offset = origin.y - visible.minY
        let padding = 16 * page.theme.zoom
        var line = page.lines.line(at: chars.location)
        while line < page.lines.lineCount {
            let start = page.lines.starts[line]
            guard start <= NSMaxRange(chars) else { break }
            let fragment = layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: min(start, length - 1)),
                                                   effectiveRange: nil)
            let label = "\(line + 1)" as NSString
            let size = label.size(withAttributes: attributes)
            label.draw(at: NSPoint(x: bounds.width - padding - size.width, y: fragment.minY + offset + (fragment.height - size.height) / 2),
                       withAttributes: attributes)
            line += 1
        }
    }
}
