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

        init(_ item: NativeReviewItem, review: NativeReview) {
            self.item = item
            host = NSHostingController(rootView: NativeReviewItemView(item: item, review: review))
            host.sizingOptions = []
            host.view.isHidden = true
        }
    }

    private struct Gap: Equatable {
        let rows: ClosedRange<Int>
        var ids: [NativeReviewItem.Key]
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
    /// gaps are the ones under a line, in line order, and index finds one by its last line.
    private var gaps: [Gap] = []
    private var index: [Int: Int] = [:]
    /// cellPadding is each widened cell's own bottom padding.
    private var cellPadding: [ObjectIdentifier: CGFloat] = [:]
    private var width: CGFloat = 0
    private var placing = false
    private var spacing: CGFloat { 6 * view.theme.zoom }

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
    func show(_ items: [(item: NativeReviewItem, spot: Spot)], keepingPlace: Bool) {
        guard let review else { return }
        width = cardWidth
        let ids = Set(items.map(\.item.id))
        for id in cards.keys where !ids.contains(id) { cards.removeValue(forKey: id)?.host.view.removeFromSuperview() }
        for (item, _) in items {
            if let card = cards[item.id] {
                guard card.item != item else { continue }
                card.item = item
                card.host.rootView = NativeReviewItemView(item: item, review: review)
                measure(card)
            } else {
                let card = Card(item, review: review)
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
        for at in next.indices { fitBox(&next[at]) }
        if keepingPlace, top != self.top || size(next) != gaps || roomAbove(top) != view.body.topRoom {
            view.keepingPlace { apply(top, next) }
        } else {
            apply(top, next)
        }
        place()
    }

    /// fit measures every card again once the view's width changed.
    func fit() {
        guard cardWidth != width, !cards.isEmpty else { return }
        width = cardWidth
        for card in cards.values { measure(card) }
        view.keepingPlace { apply(top, gaps) }
        place()
    }

    /// height is what all the items take at `width`, their spacing included.
    func height(at width: CGFloat) -> CGFloat {
        cards.values.reduce(0) { $0 + Self.height(of: $1, width: width) + 2 * spacing }
    }

    private var cardWidth: CGFloat { max(200, view.visibleArea.width - 2 * view.body.textContainerInset.width) }

    private static func height(of card: Card, width: CGFloat) -> CGFloat {
        ceil(card.host.sizeThatFits(in: NSSize(width: width, height: 100_000)).height)
    }

    private func measure(_ card: Card) { card.height = Self.height(of: card, width: width) }

    private func height(of ids: [NativeReviewItem.Key]) -> CGFloat {
        ids.reduce(spacing) { $0 + (cards[$1]?.height ?? 0) + spacing }
    }

    private func roomAbove(_ ids: [NativeReviewItem.Key]) -> CGFloat { ids.isEmpty ? 0 : height(of: ids) + spacing }

    private func size(_ gaps: [Gap]) -> [Gap] {
        gaps.map { gap in
            var gap = gap
            gap.height = height(of: gap.ids)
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
        var y = view.body.margin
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
        let frame = NSRect(x: area.minX + view.body.textContainerInset.width, y: y, width: width, height: card.height)
        if card.host.view.frame != frame { card.host.view.frame = frame }
        let hidden = !frame.intersects(area) && review?.editing != id
        if card.host.view.isHidden != hidden { card.host.view.isHidden = hidden }
        return y + card.height + spacing
    }

    private func start(of gap: Gap) -> CGFloat {
        let line = gap.rows.upperBound
        guard let cell = gap.cells.last, let layout = view.body.layoutManager else {
            return view.rowBottom(line) + (gap.ends ? gap.lead : 0) + spacing
        }
        let glyph = layout.glyphIndexForCharacter(at: view.lines.starts[line])
        // the row's text asked for first, or the box comes from before the gap opened
        _ = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let box = layout.boundsRect(for: cell, at: glyph, effectiveRange: nil)
        return box.maxY + view.body.textContainerOrigin.y - cell.width(for: .border, edge: .maxY) - gap.height + spacing
    }

    /// frame is where item `id` sits in the text view, placed there or not; nil while a closed section hides it.
    func frame(of id: NativeReviewItem.Key) -> NSRect? {
        var y: CGFloat, ids: [NativeReviewItem.Key]
        if top.contains(id) {
            (y, ids) = (view.body.margin, top)
        } else if let gap = gaps.first(where: { $0.ids.contains(id) }) {
            (y, ids) = (start(of: gap), gap.ids)
        } else {
            return nil
        }
        for other in ids.prefix(while: { $0 != id }) { y += (cards[other]?.height ?? 0) + spacing }
        return NSRect(x: view.visibleArea.minX + view.body.textContainerInset.width, y: y, width: width, height: cards[id]?.height ?? 0)
    }

    /// frames are the cards on screen in `rect` of the text view.
    func frames(in rect: NSRect) -> [NSRect] {
        cards.values.filter { !$0.host.view.isHidden }.map(\.host.view.frame).filter { $0.intersects(rect) }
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
