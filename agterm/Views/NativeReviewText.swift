import AppKit
import SwiftUI
import agtermCore

/// NativeReviewText is a card's rendered text: it selects and copies like the page's own, a click on a link follows it
/// and any other click goes to the card.
struct NativeReviewText: NSViewRepresentable {
    let text: NSAttributedString
    let onLink: (URL) -> Void
    let onClick: () -> Void
    let onKey: (NSEvent) -> Void
    let onFocus: () -> Void
    let onPress: () -> Void

    func makeNSView(context _: Context) -> NativeReviewTextView { NativeReviewTextView() }

    func updateNSView(_ view: NativeReviewTextView, context _: Context) {
        view.onLink = onLink
        view.onClick = onClick
        view.onKey = onKey
        view.onFocus = onFocus
        view.onPress = onPress
        view.show(text)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NativeReviewTextView, context _: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: nsView.height(at: width))
    }
}

/// NativeReviewTextView hands every key to the page, so a click into a card's text leaves the page's keys working.
final class NativeReviewTextView: NSTextView {
    var onLink: ((URL) -> Void)?
    var onClick: (() -> Void)?
    var onKey: ((NSEvent) -> Void)?
    var onFocus: (() -> Void)?
    var onPress: (() -> Void)?

    init() {
        let storage = NSTextStorage(), layout = NativeReviewTextLayout()
        layout.usesFontLeading = false
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = true
        layout.addTextContainer(container)
        super.init(frame: .zero, textContainer: container)
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
    }

    required init?(coder: NSCoder) { nil }

    func show(_ text: NSAttributedString) {
        guard let textStorage, !textStorage.isEqual(to: text) else { return }
        textStorage.setAttributedString(text)
    }

    func height(at width: CGFloat) -> CGFloat {
        guard let layoutManager, let textContainer else { return 0 }
        if frame.width != width { setFrameSize(NSSize(width: width, height: frame.height)) }
        layoutManager.ensureLayout(for: textContainer)
        return ceil(layoutManager.usedRect(for: textContainer).height)
    }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became { onFocus?() }
        return became
    }

    override func mouseDown(with event: NSEvent) {
        onPress?()
        let link = event.clickCount == 1 ? link(at: event.locationInWindow) : nil
        super.mouseDown(with: event)
        guard selectedRange().length == 0 else {
            if GhosttyApp.shared.copiesSelection { copy(nil) }
            return
        }
        if let link { onLink?(link) } else if event.clickCount == 1 { onClick?() }
    }

    // the whole card takes a click, its text too
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }

    override func mouseMoved(with event: NSEvent) { if isOnTop(at: event.locationInWindow) { setPointer(.pointingHand) } }

    override func cursorUpdate(with event: NSEvent) { mouseMoved(with: event) }

    private func link(at point: NSPoint) -> URL? {
        guard let layoutManager, let textContainer, let textStorage, textStorage.length > 0 else { return nil }
        let local = convert(point, from: nil)
        let glyph = layoutManager.glyphIndex(for: local, in: textContainer)
        guard layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textContainer).contains(local) else { return nil }
        return textStorage.attribute(.reviewLink, at: layoutManager.characterIndexForGlyph(at: glyph), effectiveRange: nil) as? URL
    }

    override func keyDown(with event: NSEvent) { onKey?(event) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, NativeReview.isSubmit(event) else { return super.performKeyEquivalent(with: event) }
        onKey?(event)
        return true
    }

    // the page takes drops for everything on it
    override func updateDragTypeRegistration() { unregisterDraggedTypes() }
}

extension NSAttributedString.Key {
    /// reviewLink is the web address a click on the text opens.
    static let reviewLink = Self("reviewLink")
    /// reviewFrame draws a rounded frame of its color around the text.
    static let reviewFrame = Self("reviewFrame")
}

/// NativeTextLayout draws a page's scrolled tables where they show, and keeps the box behind inline code to the text: AppKit
/// fills it through the line spacing below.
final class NativeTextLayout: NSLayoutManager {
    var tables: [(table: MarkdownTable, range: NSRange)] = []

    /// table is the one holding `character`, nil when it fits the page.
    func table(at character: Int) -> MarkdownTable? {
        tables.first { NSLocationInRange(character, $0.range) }.flatMap { $0.table.overflow > 0 ? $0.table : nil }
    }

    /// table is the one with the rows at `y` of `container`, nil when it fits the page.
    func table(at y: CGFloat, in container: NSTextContainer) -> MarkdownTable? {
        guard tables.contains(where: { $0.table.overflow > 0 }) else { return nil }
        return table(at: characterIndexForGlyph(at: glyphIndex(for: NSPoint(x: 0, y: y), in: container)))
    }

    // a scrolled cell is drawn away from where it was laid out, so a part of a row asks for the whole row
    override func glyphRange(forBoundingRect rect: NSRect, in container: NSTextContainer) -> NSRange {
        super.glyphRange(forBoundingRect: rows(rect), in: container)
    }

    override func glyphRange(forBoundingRectWithoutAdditionalLayout rect: NSRect, in container: NSTextContainer) -> NSRange {
        super.glyphRange(forBoundingRectWithoutAdditionalLayout: rows(rect), in: container)
    }

    private func rows(_ rect: NSRect) -> NSRect {
        guard let widest = tables.map({ $0.table.left + $0.table.room + $0.table.overflow }).max() else { return rect }
        return NSRect(x: min(0, rect.minX), y: rect.minY, width: max(rect.maxX, widest) - min(0, rect.minX), height: rect.height)
    }

    override func drawGlyphs(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        var from = glyphs.location
        for (table, range) in tables where table.overflow > 0 {
            guard let part = glyphRange(forCharacterRange: range, actualCharacterRange: nil).intersection(glyphs), part.length > 0 else { continue }
            super.drawGlyphs(forGlyphRange: NSRange(location: from, length: part.location - from), at: origin)
            clipped(to: table, at: origin.x) { super.drawGlyphs(forGlyphRange: part, at: NSPoint(x: origin.x - table.offset, y: origin.y)) }
            from = NSMaxRange(part)
        }
        super.drawGlyphs(forGlyphRange: NSRange(location: from, length: NSMaxRange(glyphs) - from), at: origin)
    }

    private func clipped(to table: MarkdownTable, at x: CGFloat, _ draw: () -> Void) {
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: x + table.left, y: -1e7, width: table.room, height: 2e7).clip()
        draw()
        NSGraphicsContext.restoreGraphicsState()
    }

    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        var boxes = Array(UnsafeBufferPointer(start: rects, count: count))
        // a selection comes through here too and keeps its full rows
        if let textStorage, textStorage.attribute(.backgroundColor, at: range.location, effectiveRange: nil) as? NSColor == color,
           let style = textStorage.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle {
            for at in boxes.indices { boxes[at].size.height -= style.lineSpacing }
        }
        // the selection and inline code's boxes; the table draws its cells' own
        guard let view = firstTextView, let container = view.textContainer,
              tables.contains(where: { $0.table.overflow > 0 && $0.range.intersection(range) != nil }) else {
            return super.fillBackgroundRectArray(boxes, count: count, forCharacterRange: range, color: color)
        }
        // one call can hold rows of a table and the text around it
        let origin = view.textContainerOrigin
        for box in boxes {
            guard let table = table(at: box.midY - origin.y, in: container) else {
                super.fillBackgroundRectArray([box], count: 1, forCharacterRange: range, color: color)
                continue
            }
            clipped(to: table, at: origin.x) {
                super.fillBackgroundRectArray([box.offsetBy(dx: -table.offset, dy: 0)], count: 1, forCharacterRange: range, color: color)
            }
        }
    }
}

/// NativeReviewTextLayout rounds the box behind inline code and draws the frame around a tag.
private final class NativeReviewTextLayout: NSLayoutManager {
    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphs, at: origin)
        guard let textStorage, let container = textContainers.first else { return }
        textStorage.enumerateAttribute(.reviewFrame, in: characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)) { value, range, _ in
            guard let color = value as? NSColor, let font = textStorage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let row = lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let baseline = row.minY + location(forGlyphAt: glyphs.location).y
            let text = boundingRect(forGlyphRange: glyphs, in: container)
            let box = NSRect(x: text.minX, y: baseline - font.ascender, width: text.width, height: font.ascender - font.descender)
            color.setStroke()
            NSBezierPath(roundedRect: box.offsetBy(dx: origin.x, dy: origin.y).insetBy(dx: 0.5, dy: 0), xRadius: 3, yRadius: 3).stroke()
        }
    }

    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange _: NSRange, color: NSColor) {
        color.setFill()
        for rect in UnsafeBufferPointer(start: rects, count: count) { NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3).fill() }
    }
}
