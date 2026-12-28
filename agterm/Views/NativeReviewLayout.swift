import AppKit
import SwiftUI
import agtermCore

/// NativeReviewLayout makes room for a review's cards and notes in the text and keeps their views there. Items under
/// one line share a gap below it; those of the whole document sit above the first line.
@MainActor
final class NativeReviewLayout: NSObject {
    /// Spot is where an item goes: above the text, below shown lines that sit side by side (a table's row) or a single
    /// one, or nowhere while a closed section hides its place.
    enum Spot: Equatable { case top, below(ClosedRange<Int>), hidden }

    private final class Card {
        let host: NSHostingController<NativeReviewItemView>
        var item: NativeReviewItem
        var height: CGFloat = 0
        /// left and right are how far the card stands in from the text's edges.
        var left: CGFloat = 0
        var right: CGFloat = 0

        init(_ item: NativeReviewItem, review: NativeReview) {
            self.item = item
            host = NSHostingController(rootView: NativeReviewItemView(item: item, review: review))
            host.sizingOptions = []
            host.view.isHidden = true
        }
    }

    /// Strip is a row in place of the lines a diff leaves out below shown line `line`, -1 above the first; a click shows them.
    struct Strip: Equatable {
        let line: Int
        let title: String
        let opens: Bool
    }

    private struct Gap: Equatable {
        let rows: ClosedRange<Int>
        var ids: [NativeReviewItem.Key]
        /// strip goes under the cards.
        var strip: Strip?
        var height: CGFloat = 0
        /// lead is what the boxes ending at the line draw below it, which the cards go under.
        var lead: CGFloat = 0
        // a gap under a table's row is padding in every cell of it, since spacing after a cell does not make its row grow
        var cells: [NSTextTableBlock] = []
        /// ends is true under a last line without a line break, which TextKit gives no spacing.
        var ends = false
    }

    private unowned let view: NativeTextView
    private weak var review: NativeReview?
    private var cards: [NativeReviewItem.Key: Card] = [:]
    private var top: [NativeReviewItem.Key] = []
    private var topStrip: Strip?
    /// heading is the row of facts about a diff's file, above everything else.
    private var heading: String?
    /// gaps are the ones under a line, in line order, and index finds one by its last line.
    private var gaps: [Gap] = []
    private var index: [Int: Int] = [:]
    /// cellPadding is each widened cell's own bottom padding.
    private var cellPadding: [ObjectIdentifier: CGFloat] = [:]
    private var width: CGFloat = 0
    private var placing = false
    private var above: CGFloat { 4 * view.theme.zoom }
    private var below: CGFloat { 12 * view.theme.zoom }

    init(view: NativeTextView, review: NativeReview) {
        self.view = view
        self.review = review
        super.init()
        view.body.layoutManager?.delegate = self
    }

    /// lines are the shown lines with cards under them, ascending.
    var lines: [Int] { gaps.map(\.rows.upperBound) }

    /// gap is the room kept under shown line `line`.
    func gap(below line: Int) -> CGFloat { index[line].map { gaps[$0].height } ?? 0 }

    /// spacing is the part of that room TextKit counts as part of the line's last row.
    func spacing(below line: Int) -> CGFloat {
        guard let gap = index[line].map({ gaps[$0] }), !gap.ends, gap.cells.isEmpty else { return 0 }
        return gap.height
    }

    /// clear forgets the gaps before the text they belong to goes.
    func clear() {
        for gap in gaps { widen(gap.cells, by: 0) }
        cellPadding = [:]
        gaps = []
        index = [:]
    }

    /// textChanged fills the gaps for the text just set.
    func textChanged() { review?.fill(keepingPlace: false) }

    /// show puts `items` at their spots, in order. An item that did not change keeps its view and its measured height.
    /// `keepingPlace` holds the text still on screen, which a caller setting a new text does itself.
    func show(_ items: [(item: NativeReviewItem, spot: Spot)], strips: [Strip] = [], heading: String? = nil, keepingPlace: Bool) {
        guard let review else { return }
        width = cardWidth
        let ids = Set(items.map(\.item.id))
        for id in cards.keys where !ids.contains(id) { cards.removeValue(forKey: id)?.host.view.removeFromSuperview() }
        for (item, spot) in items {
            let (left, right) = insets(at: spot)
            if let card = cards[item.id] {
                guard card.item != item || (card.left, card.right) != (left, right) else { continue }
                card.item = item
                (card.left, card.right) = (left, right)
                card.host.rootView = NativeReviewItemView(item: item, review: review)
                measure(card)
            } else {
                let card = Card(item, review: review)
                (card.left, card.right) = (left, right)
                cards[item.id] = card
                view.body.addSubview(card.host.view)
                measure(card)
            }
        }
        var top: [NativeReviewItem.Key] = [], next: [Gap] = []
        for (item, spot) in items {
            switch spot {
            case .top: top.append(item.id)
            case .hidden: cards[item.id]?.host.view.isHidden = true
            case .below(let rows):
                if next.last?.rows == rows { next[next.count - 1].ids.append(item.id) } else { next.append(Gap(rows: rows, ids: [item.id])) }
            }
        }
        let places = Dictionary(next.enumerated().map { ($1.rows.upperBound, $0) }, uniquingKeysWith: { first, _ in first })
        for strip in strips where strip.line >= 0 {
            if let at = places[strip.line] {
                next[at].strip = strip
            } else {
                next.append(Gap(rows: strip.line...strip.line, ids: [], strip: strip))
            }
        }
        if !strips.isEmpty { next.sort { $0.rows.upperBound < $1.rows.upperBound } }
        for at in next.indices { fitBox(&next[at]) }
        let strip = strips.first { $0.line < 0 }
        let change = { [self] in
            (topStrip, self.heading) = (strip, heading)
            apply(top, next)
        }
        if keepingPlace, top != self.top || strip != topStrip || heading != self.heading || size(next) != gaps || roomAbove(top) != view.body.topRoom {
            view.keepingPlace(change)
        } else {
            change()
        }
        place()
    }

    /// fit measures every card again once the view's width changed.
    func fit() {
        guard cardWidth != width, !cards.isEmpty || !gaps.isEmpty else { return }
        width = cardWidth
        for card in cards.values { measure(card) }
        view.keepingPlace { apply(top, gaps) }
        place()
    }

    /// height is what all the items take at `width`, with their spacing, the heading and the strips.
    func height(at width: CGFloat) -> CGFloat {
        let strips = gaps.count { $0.strip != nil } + (topStrip == nil ? 0 : 1)
        return cards.values.reduce(headingHeight + CGFloat(strips) * stripHeight) { $0 + Self.height(of: $1, width: width) + above + below }
    }

    private var cardWidth: CGFloat { max(200, view.visibleArea.width - 2 * view.body.textContainerInset.width) }

    private static func height(of card: Card, width: CGFloat) -> CGFloat {
        ceil(card.host.sizeThatFits(in: NSSize(width: max(200, width - card.left - card.right), height: 100_000)).height)
    }

    private func measure(_ card: Card) { card.height = Self.height(of: card, width: width) }

    private func height(of ids: [NativeReviewItem.Key]) -> CGFloat {
        ids.isEmpty ? 0 : ids.reduce(above) { $0 + (cards[$1]?.height ?? 0) + below }
    }

    private func roomAbove(_ ids: [NativeReviewItem.Key]) -> CGFloat {
        max(0, height(of: ids) - above) + headingHeight + (topStrip == nil ? 0 : stripHeight)
    }

    private var stripHeight: CGFloat { view.theme.lineHeight }
    private var headingHeight: CGFloat { heading == nil ? 0 : view.theme.lineHeight + 4 * view.theme.zoom }

    private func size(_ gaps: [Gap]) -> [Gap] {
        gaps.map { gap in
            var gap = gap
            gap.height = height(of: gap.ids) + (gap.strip == nil ? 0 : stripHeight)
            return gap
        }
    }

    private func apply(_ top: [NativeReviewItem.Key], _ next: [Gap]) {
        let before = gaps, after = size(next)
        self.top = top
        gaps = after
        index = Dictionary(uniqueKeysWithValues: after.indices.map { (after[$0].rows.upperBound, $0) })
        if before != after, let layout = view.body.layoutManager {
            var stale: [ClosedRange<Int>] = []
            let old = Dictionary(uniqueKeysWithValues: before.map { ($0.rows.upperBound, $0) })
            for gap in after where old[gap.rows.upperBound].map({ $0.height != gap.height || $0.cells != gap.cells }) ?? true {
                widen(gap.cells, by: gap.height)
                stale.append(gap.rows)
            }
            for gap in before where index[gap.rows.upperBound] == nil {
                widen(gap.cells, by: 0)
                stale.append(gap.rows)
            }
            for rows in stale { layout.invalidateLayout(forCharacterRange: characters(rows), actualCharacterRange: nil) }
            if !stale.isEmpty { view.body.sizeToFit() }
        }
        view.body.setRoom(top: roomAbove(top), bottom: after.last.map { $0.ends ? $0.height + $0.lead : 0 } ?? 0)
    }

    private func characters(_ rows: ClosedRange<Int>) -> NSRange {
        let starts = view.lines.starts
        let start = starts[min(rows.lowerBound, starts.count - 1)]
        return NSRange(location: start, length: starts[min(rows.upperBound + 1, starts.count - 1)] - start)
    }

    private func widen(_ cells: [NSTextTableBlock], by height: CGFloat) {
        for cell in cells {
            let own = cellPadding[ObjectIdentifier(cell)] ?? cell.width(for: .padding, edge: .maxY)
            cellPadding[ObjectIdentifier(cell)] = own
            cell.setWidth(own + height, type: .absoluteValueType, for: .padding, edge: .maxY)
        }
    }

    // a box ends at a line when the next line is outside it
    private func fitBox(_ gap: inout Gap) {
        guard let storage = view.body.textStorage, storage.length > 0 else { return }
        let starts = view.lines.starts, line = gap.rows.upperBound
        func boxes(_ line: Int) -> [NSTextBlock] {
            guard line + 1 < starts.count, starts[line] < storage.length else { return [] }
            return (storage.attribute(.paragraphStyle, at: starts[line], effectiveRange: nil) as? NSParagraphStyle)?.textBlocks ?? []
        }
        let own = boxes(line)
        gap.cells = own.last is NSTextTableBlock ? gap.rows.compactMap { boxes($0).last as? NSTextTableBlock } : []
        guard gap.cells.isEmpty else { return }
        let next = boxes(line + 1)
        gap.lead = own.filter { box in !next.contains { $0 === box } }.reduce(0) { sum, box in
            sum + [NSTextBlock.Layer.padding, .border, .margin].reduce(0) { $0 + box.width(for: $1, edge: .maxY) }
        }
        gap.ends = line == view.lines.lineCount - 1 && !(storage.string as NSString).hasSuffix("\n")
    }

    // MARK: Placing

    /// place moves the views of the cards in sight to their gaps and hides the others. The card being written in always
    /// stays, since hiding it would take the keyboard from its editor.
    func place() {
        guard !placing, !cards.isEmpty else { return }
        placing = true
        defer { placing = false }
        let area = view.visibleArea
        var y = view.body.margin + headingHeight
        for id in top { y = put(id, at: y, in: area) }
        guard !gaps.isEmpty else { return }
        let first = view.edgeLine, last = view.bottomLine
        // the row at the view's edge can be the one after the gap that fills the view
        let from = max(0, (gaps.firstIndex { $0.rows.upperBound >= first } ?? gaps.count) - 1)
        for (at, gap) in gaps.enumerated() {
            if (at >= from && gap.rows.lowerBound <= last) || gap.ids.contains(where: { $0 == review?.editing }) {
                var y = start(of: gap)
                for id in gap.ids { y = put(id, at: y, in: area) }
            } else {
                for id in gap.ids { cards[id]?.host.view.isHidden = true }
            }
        }
    }

    private func put(_ id: NativeReviewItem.Key, at y: CGFloat, in area: NSRect) -> CGFloat {
        guard let card = cards[id] else { return y }
        let frame = frame(of: card, at: y)
        if card.host.view.frame != frame { card.host.view.frame = frame }
        let hidden = !frame.intersects(area) && review?.editing != id
        if card.host.view.isHidden != hidden { card.host.view.isHidden = hidden }
        return y + card.height + below
    }

    private func frame(of card: Card, at y: CGFloat) -> NSRect {
        NSRect(x: view.visibleArea.minX + view.body.textContainerInset.width + card.left, y: y,
               width: max(200, width - card.left - card.right), height: card.height)
    }

    // a card under an item of a list starts where the item's text does, and one inside a box stands in from its edges
    private func insets(at spot: Spot) -> (CGFloat, CGFloat) {
        guard case .below(let rows) = spot, let storage = view.body.textStorage else { return (0, 0) }
        let starts = view.lines.starts, line = rows.upperBound
        func style(_ line: Int) -> NSParagraphStyle? {
            guard line < starts.count, starts[line] < storage.length else { return nil }
            return storage.attribute(.paragraphStyle, at: starts[line], effectiveRange: nil) as? NSParagraphStyle
        }
        guard let own = style(line) else { return (0, 0) }
        guard let box = own.textBlocks.last, !(box is NSTextTableBlock) else { return (own.headIndent, 0) }
        guard style(line + 1)?.textBlocks.contains(where: { $0 === box }) == true else { return (0, 0) }
        return (12 * view.theme.zoom, 12 * view.theme.zoom)
    }

    private func start(of gap: Gap) -> CGFloat {
        let line = gap.rows.upperBound
        guard let cell = gap.cells.last, let layout = view.body.layoutManager else {
            return view.rowBottom(line) + (gap.ends ? gap.lead : 0) + above
        }
        let glyph = layout.glyphIndexForCharacter(at: view.lines.starts[line])
        // the row's text asked for first, or the box comes from before the gap opened
        _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let box = layout.boundsRect(for: cell, at: glyph, effectiveRange: nil)
        let bar = (cell.table as? MarkdownTable)?.barRoom(below: cell) ?? 0
        return box.maxY - bar + view.body.textContainerOrigin.y - cell.width(for: .border, edge: .maxY) - gap.height + above
    }

    /// frame is where item `id` sits in the text view, placed there or not; nil while a closed section hides it.
    func frame(of id: NativeReviewItem.Key) -> NSRect? {
        var y: CGFloat, ids: [NativeReviewItem.Key]
        if top.contains(id) {
            (y, ids) = (view.body.margin + headingHeight, top)
        } else if let gap = gaps.first(where: { $0.ids.contains(id) }) {
            (y, ids) = (start(of: gap), gap.ids)
        } else {
            return nil
        }
        for other in ids.prefix(while: { $0 != id }) { y += (cards[other]?.height ?? 0) + below }
        return cards[id].map { frame(of: $0, at: y) }
    }

    /// frames are the cards on screen in `rect` of the text view.
    func frames(in rect: NSRect) -> [NSRect] {
        cards.values.filter { !$0.host.view.isHidden }.map(\.host.view.frame).filter { $0.intersects(rect) }
    }

    /// strips are the ones in `rect` of the text view and where each is, across the whole view.
    func strips(in rect: NSRect) -> [(strip: Strip, frame: NSRect)] {
        var found: [(strip: Strip, frame: NSRect)] = []
        func add(_ strip: Strip, _ y: CGFloat) {
            let frame = NSRect(x: view.visibleArea.minX, y: y, width: view.visibleArea.width, height: stripHeight)
            if frame.intersects(rect) { found.append((strip, frame)) }
        }
        if let topStrip { add(topStrip, view.body.margin + view.body.topRoom - stripHeight) }
        guard gaps.contains(where: { $0.strip != nil }) else { return found }
        let first = view.edgeLine - 1, last = view.bottomLine
        for gap in gaps where gap.rows.upperBound >= first && gap.rows.lowerBound <= last {
            if let strip = gap.strip { add(strip, view.rowBottom(gap.rows.upperBound) + height(of: gap.ids)) }
        }
        return found
    }

    /// headingRow is where the row of facts is, with its text.
    var headingRow: (text: String, frame: NSRect)? {
        heading.map { ($0, NSRect(x: view.visibleArea.minX, y: view.body.margin, width: view.visibleArea.width, height: view.theme.lineHeight)) }
    }

    func covers(_ point: NSPoint) -> Bool { cards.values.contains { !$0.host.view.isHidden && $0.host.view.frame.contains(point) } }

    func close() {
        cards.values.forEach { $0.host.view.removeFromSuperview() }
        cards = [:]
        view.body.layoutManager?.delegate = nil
    }
}

extension NativeReviewLayout: @preconcurrency NSLayoutManagerDelegate {
    func layoutManager(_ layout: NSLayoutManager, paragraphSpacingAfterGlyphAt glyph: Int,
                       withProposedLineFragmentRect _: NSRect) -> CGFloat {
        let character = layout.characterIndexForGlyph(at: glyph)
        let style = layout.textStorage?.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle
        let own = style?.paragraphSpacing ?? 0
        guard !gaps.isEmpty, let gap = index[view.line(at: character)].map({ gaps[$0] }), gap.cells.isEmpty, !gap.ends else { return own }
        return max(own, gap.lead) + gap.height
    }
}
