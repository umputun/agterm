import AppKit

/// NativeTableText is a text view whose wide markdown tables scroll sideways in place, each with its own scroll bar.
class NativeTableText: NSTextView {
    private var bars: [NativeTableBar] = []
    private weak var cover: NSView?
    /// pointer is where the mouse is, in the window, while AppKit turns its position into text.
    private var pointer: NSPoint?
    /// steady keeps the text's own origin for drawing and placing while the pointer's text is looked up.
    private var steady = false
    /// moving is the table under a trackpad gesture that began sideways, which it keeps until its momentum ends.
    private var moving: MarkdownTable?

    private var tables: NativeTextLayout? { layoutManager as? NativeTextLayout }
    private var isScrolled: Bool { tables?.tables.contains { $0.table.offset > 0 } == true }

    func setText(_ text: NSAttributedString) {
        moving = nil
        tables?.tables = []
        textStorage?.setAttributedString(text)
        tables?.tables = MarkdownTable.all(in: text)
    }

    private func scroll(_ table: MarkdownTable, to offset: CGFloat) {
        table.offset = offset
        needsDisplay = true
        placeBars()
    }

    // MARK: Points

    /// shift is what the text container's origin moves left by from `origin` for AppKit to find the text under the pointer.
    /// Beside a scrolling table that is the text at its visible edge, so a drag there selects nothing out of view.
    func shift(from origin: NSPoint) -> CGFloat {
        guard pointer != nil, !steady else { return 0 }
        // appKit tracks a drag in a loop of its own
        if let event = window?.currentEvent, event.type == .leftMouseDragged || event.type == .leftMouseUp { pointer = event.locationInWindow }
        guard let pointer else { return 0 }
        let point = convert(pointer, from: nil)
        guard let table = table(at: point.y - origin.y) else { return 0 }
        let x = point.x - origin.x - table.left
        return table.offset + min(max(x, 0), table.room) - x
    }

    func pointing<Result>(_ event: NSEvent, _ handle: () -> Result) -> Result {
        pointer = event.locationInWindow
        defer { pointer = nil }
        return handle()
    }

    /// inText is the place in the text container drawn at `point` of the view.
    func inText(_ point: NSPoint) -> NSPoint {
        var place = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        place.x += table(at: place.y)?.offset ?? 0
        return place
    }

    /// isBesideTable is true in the margins of a scrolling table, where the text under the pointer is out of view.
    func isBesideTable(_ point: NSPoint) -> Bool {
        guard let table = table(at: point.y - textContainerOrigin.y) else { return false }
        let x = point.x - textContainerOrigin.x - table.left
        return x < 0 || x >= table.room
    }

    /// onScreen is where `rect` of the text `range`, as laid out, shows in the view, cut to the part of its table in view.
    func onScreen(_ rect: NSRect, of range: NSRange) -> NSRect {
        guard let table = tables?.table(at: range.location) else { return rect }
        let left = textContainerOrigin.x + table.left
        let from = min(max(rect.minX - table.offset, left), left + table.room), to = min(max(rect.maxX - table.offset, left), left + table.room)
        return NSRect(x: from, y: rect.minY, width: to - from, height: rect.height)
    }

    /// revealCell scrolls the table holding `range` just far enough to show it.
    func revealCell(_ range: NSRange) {
        guard let layout = tables, let container = textContainer, !layout.tables.isEmpty else { return }
        // asked first, since only a laid-out table knows whether it scrolls
        let box = layout.boundingRect(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil), in: container)
        guard let table = layout.table(at: range.location) else { return }
        let from = box.minX - table.left, to = box.maxX - table.left
        if from < table.offset || to > table.offset + table.room { scroll(table, to: min(from, max(from - table.room / 3, to - table.room))) }
    }

    private func table(at y: CGFloat) -> MarkdownTable? {
        guard let container = textContainer else { return nil }
        return tables?.table(at: y, in: container)
    }

    // MARK: Events and drawing

    /// scrollTable is true for an event that moves the table under the pointer sideways.
    func scrollTable(with event: NSEvent) -> Bool {
        let isWheel = event.phase.isEmpty && event.momentumPhase.isEmpty
        if event.phase == .began || isWheel {
            let sideways = abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY)
            moving = sideways ? table(at: inText(convert(event.locationInWindow, from: nil)).y) : nil
        }
        guard let moving else { return false }
        let step = event.hasPreciseScrollingDeltas ? 1 : enclosingScrollView?.horizontalLineScroll ?? 1
        scroll(moving, to: moving.offset - event.scrollingDeltaX * step)
        if isWheel { self.moving = nil }
        return true
    }

    override func mouseEntered(with event: NSEvent) {
        if !handlesPointer(event) { super.mouseEntered(with: event) }
    }

    override func cursorUpdate(with event: NSEvent) {
        if !handlesPointer(event) { super.cursorUpdate(with: event) }
    }

    /// handlesPointer returns true to skip `NSTextView`'s cursor handling.
    func handlesPointer(_ event: NSEvent) -> Bool {
        guard let page = enclosingPage, let hit = page.viewUnderPointer(at: event.locationInWindow) else { return true }
        let last = cover
        cover = hit === self ? nil : page.host(of: hit)
        // what lies over the text sets its own pointer only where it has one
        if let cover, cover !== last { NSCursor.arrow.set() }
        return hit !== self
    }

    override func menu(for event: NSEvent) -> NSMenu? { pointing(event) { super.menu(for: event) } }

    override func quickLook(with event: NSEvent) { pointing(event) { super.quickLook(with: event) } }

    override func draw(_ dirty: NSRect) {
        steadily { super.draw(dirty) }
    }

    private func steadily<Result>(_ work: () -> Result) -> Result {
        let outer = steady
        steady = true
        defer { steady = outer }
        return work()
    }

    // appKit redraws the selected text where it was laid out
    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        if isScrolled { needsDisplay = true }
    }

    // MARK: Scroll bars

    /// showBars places the scroll bars of a text just set, whose tables take their widths as they are laid out.
    func showBars() {
        guard let layout = tables, let container = textContainer, !layout.tables.isEmpty else { return placeBars() }
        layout.ensureLayout(forBoundingRect: visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y), in: container)
        placeBars()
    }

    func placeBars() {
        guard let layout = tables, let container = textContainer, let storage = textStorage else { return }
        var shown: [(MarkdownTable, NSRect)] = []
        if !layout.tables.isEmpty {
            let origin = steadily { textContainerOrigin }
            let glyphs = layout.glyphRange(forBoundingRectWithoutAdditionalLayout: visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
            let seen = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            for (table, range) in layout.tables where table.overflow > 0 && NSLocationInRange(NSMaxRange(range) - 1, seen) {
                let last = NSMaxRange(range) - 1
                guard let cell = (storage.attribute(.paragraphStyle, at: last, effectiveRange: nil) as? NSParagraphStyle)?.textBlocks.last as? NSTextTableBlock
                else { continue }
                let bottom = layout.boundsRect(for: cell, at: layout.glyphIndexForCharacter(at: last), effectiveRange: nil).maxY - table.barRoom(below: cell)
                shown.append((table, NSRect(x: origin.x + table.left, y: origin.y + bottom + 1, width: table.room, height: NativeTableBar.height)))
            }
        }
        while bars.count < shown.count {
            let bar = NativeTableBar(frame: NSRect(x: 0, y: 0, width: 100, height: NativeTableBar.height))
            bar.onMove = { [weak self] in self?.scroll($0, to: $1) }
            addSubview(bar)
            bars.append(bar)
        }
        for (at, bar) in bars.enumerated() {
            bar.isHidden = at >= shown.count
            if at < shown.count { bar.show(shown[at].0, in: shown[at].1) }
        }
    }
}

/// NativeMarkdownBody is a markdown page's text. Only markdown pages override `scrollWheel`, which turns off AppKit's responsive
/// scrolling for the whole page.
final class NativeMarkdownBody: NativeTextBody {
    override func scrollWheel(with event: NSEvent) {
        if !scrollTable(with: event) { super.scrollWheel(with: event) }
    }
}

/// NativeTableBar is the scroll bar under a table wider than the page.
final class NativeTableBar: NSScroller {
    // a small scroller less the empty edge above its knob
    static let height = scrollerWidth(for: .small, scrollerStyle: .legacy) - 3

    var onMove: ((MarkdownTable, CGFloat) -> Void)?
    private weak var table: MarkdownTable?

    override init(frame: NSRect) {
        super.init(frame: frame)
        controlSize = .small
        scrollerStyle = .legacy
        isEnabled = true
        target = self
        action = #selector(moved)
    }

    required init?(coder: NSCoder) { nil }

    func show(_ table: MarkdownTable, in frame: NSRect) {
        self.table = table
        if self.frame != frame { self.frame = frame }
        knobStyle = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .light : .dark
        knobProportion = table.room / (table.room + table.overflow)
        doubleValue = table.offset / table.overflow
        needsDisplay = true
    }

    @objc private func moved() {
        guard let table else { return }
        switch hitPart {
        case .decrementPage: onMove?(table, table.offset - table.room * 0.8)
        case .incrementPage: onMove?(table, table.offset + table.room * 0.8)
        default: onMove?(table, doubleValue * table.overflow)
        }
    }
}
