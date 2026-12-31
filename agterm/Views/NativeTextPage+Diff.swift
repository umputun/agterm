import AppKit
import SwiftUI
import agtermCore

// MARK: - a picked file's changes

extension NativeTextPage {
    /// number gives the gutter the old and the new line numbers of `changes`.
    func number(_ changes: ReviewDiff, _ document: NativeTextDocument) {
        textView.largestNumber = document.places?.largestLine
        textView.sides = { line in
            guard changes.layout.rows.indices.contains(line) else { return nil }
            let numbers = changes.numbers(of: line)
            return (numbers.old, numbers.new, changes.layout.rows[line].kind)
        }
    }

    /// resume reports again what the page holds, once it is back from behind another one with its id.
    func resume() {
        if !query.isEmpty, let revision = sink?.setTextSearch(id, query: query) {
            searchRevision = revision
            reportSearch()
        }
        if let expanded = bar.expanded { sink?.setTextExpand(id, expanded: expanded) }
        if document?.isDiff == true { reportChanges() }
        showFile()
    }
}

// MARK: - reviewed diff

/// A reviewed diff shows one file at a time. The document holds every file's lines, and the view the ones of the open file
/// without the gaps between its changes, so Find, notes and jumps count lines over the whole diff and open what they need.
extension NativeTextPage {
    var diff: ReviewDiff? { shown?.document.review }

    /// showDiff puts the open file of `document` in the view.
    func showDiff(_ document: NativeTextDocument, _ diff: ReviewDiff, rendered: NSAttributedString, place: NativeTextView.Place) {
        guard let review else { return }
        let top = textView.topLine, topLine = painted === rendered && textView.lines.lineCount > 0 ? review.full(top, self, textView) : nil
        if painted !== rendered {
            painted = NSMutableAttributedString(attributedString: rendered)
            review.colored = []
        }
        review.take(document)
        file = min(file, max(0, diff.files.count - 1))
        review.gaps = diff.files.isEmpty ? [] : diff.gaps(in: file, whole: review.whole, around: review.anchors, opened: review.opened)
        let starts = document.lines.starts, end = (document.plain as NSString).length
        let own = diff.files.isEmpty ? 0..<0 : diff.files[file].lines
        let range = starts[own.lowerBound]..<(own.isEmpty ? starts[own.lowerBound] : starts[own.upperBound])
        folds = MarkdownFolds(hiding: [0..<range.lowerBound] + review.gaps.map { starts[$0.lines.lowerBound]..<starts[$0.lines.upperBound] }
            + [range.upperBound..<end])
        let small = range.count <= Self.colorsAtOnce
        if small { keepColors(document.marks(of: file, theme), of: file) }
        var place = place
        if let kept = review.kept, let line = document.places?.lines(of: kept.anchor).flatMap({ review.shown($0.lowerBound, document.lines) }) {
            place = .line(max(0, line - kept.above))
        } else if case .keep = place, let topLine, let line = review.shown(review.nearest(topLine), document.lines) {
            place = .moved(line - top)
        }
        review.kept = nil
        folding = true
        let text = visible(range)
        // the changes and the gaps are in order, and a gap holds no change
        var gaps = review.gaps[...], before = own.lowerBound
        let bands = document.bands(theme).filter { own.contains($0.rows.lowerBound) }.map { rows, color in
            while let gap = gaps.first, gap.lines.upperBound <= rows.lowerBound {
                before += gap.lines.count
                gaps.removeFirst()
            }
            return (rows.lowerBound - before...rows.upperBound - before, color)
        }
        textView.show(.init(text: text, lines: TextLineIndex(text.string as NSString), records: nil, bands: bands, target: nil, isTable: false),
                      place: place)
        folding = false
        if !small { colorLater(document, file) }
    }

    // a file this long is highlighted before the next frame
    private static let colorsAtOnce = 16_000

    private func visible(_ range: Range<Int>) -> NSAttributedString {
        let text = NSMutableAttributedString()
        guard let painted else { return text }
        var from = range.lowerBound
        for hidden in folds.hidden where hidden.upperBound > range.lowerBound && hidden.lowerBound < range.upperBound {
            text.append(painted.attributedSubstring(from: NSRange(location: from, length: hidden.lowerBound - from)))
            from = hidden.upperBound
        }
        if from < range.upperBound { text.append(painted.attributedSubstring(from: NSRange(location: from, length: range.upperBound - from))) }
        return text
    }

    private func keepColors(_ marks: [NativeTextDocument.Mark], of file: Int) {
        guard let review, let painted = painted as? NSMutableAttributedString, review.colored.insert(file).inserted else { return }
        painted.beginEditing()
        for mark in marks { painted.addAttributes(mark.attributes, range: mark.range) }
        painted.endEditing()
    }

    private func colorLater(_ document: NativeTextDocument, _ file: Int) {
        guard let review, !review.colored.contains(file) else { return }
        let theme = theme, load = load, source = painted
        Task { [weak self] in
            let marks = await Task.detached(priority: .userInitiated) { document.marks(of: file, theme) }.value
            guard let self, load == self.load, painted === source, !closed else { return }
            keepColors(marks, of: file)
            guard file == self.file, let storage = textView.body.textStorage else { return }
            textView.keepingPlace {
                storage.beginEditing()
                for mark in marks {
                    guard let range = folds.shown(mark.range.lowerBound..<NSMaxRange(mark.range)) else { continue }
                    storage.addAttributes(mark.attributes, range: NSRange(location: range.lowerBound, length: range.count))
                }
                storage.endEditing()
            }
        }
    }

    /// redrawDiff shows the open file again after what it leaves out changed.
    func redrawDiff(place: NativeTextView.Place = .keep) {
        guard let shown, let painted, let diff else { return }
        showDiff(shown.document, diff, rendered: painted, place: place)
        paintMatches()
    }

    /// openFile shows file `index`, at its first change unless the caller goes somewhere in it.
    func openFile(_ index: Int, atChange: Bool = true) {
        guard let diff, let review, diff.files.indices.contains(index), review.leave() else { return }
        if index != file || !atChange {
            file = index
            review.stop = nil
            redrawDiff(place: .initial)
        }
        let own = diff.files[index].lines
        change = blocks.firstIndex { own.contains($0.lowerBound) }
        if atChange {
            if let change { review.center(on: blocks[change].lowerBound) } else { textView.scrollToTop() }
        }
        showFile()
        paintBar()
        reportChanges()
    }

    /// openLines shows the file with `lines` of the whole diff, and what is left out of them.
    func openLines(_ lines: ClosedRange<Int>) {
        guard let diff, let review else { return }
        let index = diff.file(at: lines.lowerBound)
        if index != file { openFile(index, atChange: false) }
        guard index == file else { return }
        let gaps = review.gaps.filter { $0.lines.overlaps(lines) }
        if !gaps.isEmpty { review.open(gaps) }
    }

    /// matches are Find's in `document`. One that goes over lines no view shows together is none.
    func matches(in document: NativeTextDocument) -> TextMatches {
        let plain = document.plain as NSString, lines = document.lines
        guard let diff = document.review, query.contains("\n") else { return TextMatches(query: query, in: plain) }
        return TextMatches(query: query, in: plain) { diff.isRun(lines.line(at: $0.lowerBound)...lines.line(at: $0.upperBound - 1)) }
    }

    /// stepDiffChange goes to the next or previous change, on into the next file: from the current line while it is in view,
    /// from the view's top otherwise.
    func stepDiffChange(forward: Bool) {
        guard let diff, let review, !blocks.isEmpty, review.leave() else { return }
        let own = diff.files[file].lines
        var at = forward ? own.lowerBound - 1 : own.upperBound
        if !own.isEmpty {
            let top = review.full(textView.topLine, self, textView)
            // a change that starts at the view's top is the next one there
            at = (review.stopIsInView ? review.currentLine : nil) ?? (forward ? top - 1 : top)
        }
        let next = forward ? blocks.firstIndex { $0.lowerBound > at } ?? 0 : blocks.lastIndex { $0.lowerBound < at } ?? blocks.count - 1
        openLines(blocks[next].lowerBound...blocks[next].lowerBound)
        change = next
        review.center(on: blocks[next].lowerBound)
        paintBar()
        reportChanges()
    }

    /// toggleWhole switches a diff between whole files and its changes alone, the current line, or the closest one still shown,
    /// staying in view.
    func toggleWhole() {
        guard let review, bar.wholeFits, bar.whole != nil, !busy, review.leave() else { return }
        review.settleStop()
        let line = review.currentLine
        review.whole.toggle()
        bar.whole = review.whole
        review.opened = IndexSet()
        redrawDiff()
        if let line { review.center(on: review.nearest(line)) }
        if review.whole, !review.holdsWhole { rebuildReview(reading: true) }
    }

    /// listDiff keeps the file list as the notes are.
    func listDiff() {
        guard let diff, let review else { return }
        var counts: [Int: Int] = [:]
        for note in review.draft.notes { diff.file(of: note.anchor).map { counts[$0, default: 0] += 1 } }
        let rows = diff.files.enumerated().map { NativeReviewFiles.Row(index: $0, status: $1.status, path: $1.path, facts: $1.facts, notes: counts[$0] ?? 0) }
        if bar.files != rows { bar.files = rows }
        if bar.openFile != file { bar.openFile = file }
        guard textView.panel == nil else { return }
        let host = NSHostingView(rootView: NativeReviewFiles(model: bar))
        host.sizingOptions = []
        textView.panel = host
    }
}

extension NativeReview {
    /// currentLine is the current line's place in the whole diff.
    var currentLine: Int? {
        guard let page, let view, let line = stopLine else { return nil }
        return full(line, page, view)
    }

    /// center makes line `line` of the whole diff, or the first one below it a note can go on, current in the middle of the view.
    func center(on line: Int) {
        guard let view, let line = shown(line) else { return }
        stop = firstLine(from: line)
        fill()
        guard let rows = view.cursor else { return }
        view.settle(rows.lowerBound)
        view.scroll(toY: (view.rowTop(rows.lowerBound) + view.rowBottom(rows.upperBound) - view.visibleArea.height) / 2)
        fill()
    }

    /// nearest is `line` of the whole diff, or the closest one shown while a gap holds it.
    func nearest(_ line: Int) -> Int {
        guard let diff, let page, let gap = gaps.first(where: { $0.lines.contains(line) }) else { return line }
        let below = gap.lines.upperBound
        guard let above = gap.after else { return below }
        return below < diff.files[page.file].lines.upperBound && below - line < line - above ? below : above
    }

    func shown(_ line: Int, _ lines: TextLineIndex) -> Int? {
        page.flatMap { page in page.folds.shown(lines.starts[line]).map { _ in
            // the lines left out are whole ones, so counting them is enough
            line - gaps.reduce(diff.map { $0.files[page.file].lines.lowerBound } ?? 0) { $1.lines.upperBound <= line ? $0 + $1.lines.count : $0 }
        } }
    }

    /// strips are the rows in place of the open file's gaps.
    var strips: [NativeReviewLayout.Strip] {
        gaps.compactMap { gap in
            let line = gap.after.flatMap { shown($0) }
            guard gap.after == nil || line != nil else { return nil }
            return .init(line: line ?? -1, title: "⋯ \(gap.count) unchanged \(gap.count == 1 ? "line" : "lines")", opens: !gap.lines.isEmpty)
        }
    }

    /// openStrip shows the lines left out below shown line `line`.
    func openStrip(_ line: Int) {
        guard leave(), let gap = gaps.first(where: { ($0.after.flatMap { shown($0) } ?? -1) == line }) else { return }
        open([gap])
        stop = shown(gap.lines.lowerBound).flatMap { firstLine(from: $0) } ?? stop
        fill()
    }

    func open(_ gaps: [ReviewDiff.Gap]) {
        for gap in gaps { opened.insert(integersIn: gap.lines) }
        page?.redrawDiff()
    }

    /// listKey takes the keys of the file list while it has them.
    func listKey(_ event: NSEvent) -> (() -> Void)? {
        guard let page, page.bar.filesFocused else { return nil }
        let count = page.bar.files.count
        let index: Int? = switch (event.specialKey, event.characters) {
        case (.downArrow?, _), (_, "j"): page.file + 1
        case (.upArrow?, _), (_, "k"): page.file - 1
        case (.home?, _): 0
        case (.end?, _): count - 1
        default: nil
        }
        if let index { return { if (0..<count).contains(index) { page.openFile(index) } } }
        switch event.specialKey {
        case .carriageReturn?, .enter?, .rightArrow?, .tab?, .backTab?: return { page.bar.filesFocused = false }
        default: break
        }
        if event.characters == "l" { return { page.bar.filesFocused = false } }
        return nil
    }

    /// moveToFiles gives the keys to the file list, or opens it as a menu in a narrow view.
    func moveToFiles() {
        guard let page else { return }
        if view?.panelShown == true { page.bar.filesFocused = true } else { page.toggleList(.parts) }
    }
}

extension NativeTextBody {
    /// strip is the one at `point` that a click opens.
    func strip(at point: NSPoint) -> NativeReviewLayout.Strip? {
        guard onStrip != nil else { return nil }
        return page?.cards?.strips(in: NSRect(x: page?.visibleArea.minX ?? 0, y: point.y, width: 1, height: 1)).first { $0.strip.opens }?.strip
    }

    func pointsAtStrip(_ event: NSEvent, covered: Bool) -> Bool {
        hotStrip = covered ? nil : strip(at: convert(event.locationInWindow, from: nil))
        if hotStrip != nil { NSCursor.pointingHand.set() }
        return covered || hotStrip != nil
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        hotStrip = nil
    }

    func drawStrips(in rect: NSRect) {
        guard let page, let cards = page.cards else { return }
        let theme = page.theme
        func draw(_ text: String, _ frame: NSRect, _ font: NSFont, _ color: NSColor) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingMiddle
            let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .paragraphStyle: style]
            let height = (text as NSString).size(withAttributes: attributes).height, inset = textContainerInset.width
            (text as NSString).draw(in: NSRect(x: frame.minX + inset, y: frame.midY - height / 2, width: max(0, frame.width - inset), height: height),
                                    withAttributes: attributes)
        }
        if let (text, frame) = cards.headingRow {
            draw(text, frame, NSFontManager.shared.convert(theme.gutterFont, toHaveTrait: .italicFontMask), theme.mutedColor)
        }
        for (strip, frame) in cards.strips(in: rect) {
            theme.tintColor.setFill()
            frame.fill()
            draw(strip.title, frame, theme.gutterFont, strip == hotStrip ? theme.textColor : theme.mutedColor)
        }
    }

    func paintWords(in chars: NSRange, layout: NSLayoutManager, container: NSTextContainer) {
        guard let page, let sides = page.sides, let storage = textStorage else { return }
        let origin = textContainerOrigin
        storage.enumerateAttribute(.reviewWord, in: chars) { value, range, _ in
            guard value != nil else { return }
            (sides(page.lines.line(at: range.location))?.kind == .removed ? page.theme.removedWord : page.theme.addedWord).setFill()
            layout.enumerateEnclosingRects(forGlyphRange: layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil),
                                           withinSelectedGlyphRange: NSRange(location: NSNotFound, length: 0), in: container) { [self] rect, _ in
                trimmed(rect.offsetBy(dx: origin.x, dy: origin.y), of: range).fill()
            }
        }
    }
}

/// NativeReviewFiles is a reviewed diff's file list, with the keys under it when asked for.
struct NativeReviewFiles: View {
    struct Row: Equatable, Identifiable {
        let index: Int
        let status: ReviewDiff.Status
        let path: String
        let facts: [String]
        let notes: Int

        var id: Int { index }
        var name: String { (path as NSString).lastPathComponent }
        /// folder is the closest one, which tells files of the same name apart.
        var folder: String {
            let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            return folder.isEmpty ? "" : folder + "/"
        }
    }

    let model: NativeTextBarModel
    @State private var hovered: Int?
    private let rows = ListRows.shared

    private static let keys = [("tab", "files or text"), ("J K", "next, previous file"), ("] [", "next, previous change"), ("v", "changes only"),
                               ("a", "note on the line"), ("c", "note on the change"), ("A", "note on the file"), ("n p", "next, previous note"),
                               ("m", "all notes"), ("s", "hide or show notes")]

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.files) { line($0).id($0.index) }
                    }
                    .padding(.vertical, 6)
                }
                .onChange(of: model.openFile) { proxy.scrollTo(model.openFile) }
            }
            if model.keysShown { keys }
        }
        .font(.system(size: rows.fontSize))
        .foregroundStyle(model.foreground)
        .background(model.foreground.opacity(0.04))
        .background(model.background)
        .overlay(alignment: .trailing) { Rectangle().fill(model.rule).frame(width: 1) }
        .accessibilityIdentifier("review.files")
    }

    private func line(_ row: Row) -> some View {
        let isOpen = row.index == model.openFile
        return Button {
            model.page?.taken?()
            model.page?.review?.focusPage()
            model.page?.openFile(row.index)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(row.status.rawValue).font(.system(size: rows.small, weight: .bold, design: .monospaced)).foregroundStyle(color(of: row.status))
                (Text(row.folder).foregroundStyle(model.foreground.opacity(0.5)) + Text(row.name)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                if row.notes > 0 {
                    HStack(spacing: 3) { Image(systemName: "text.bubble"); Text("\(row.notes)").monospacedDigit() }
                        .font(.system(size: rows.small)).foregroundStyle(model.warning)
                        .accessibilityLabel(row.notes == 1 ? "1 note" : "\(row.notes) notes")
                }
            }
            .padding(.horizontal, 10)
            .frame(height: rows.height)
            .background(isOpen ? (model.filesFocused ? model.accent.opacity(0.35) : model.foreground.opacity(0.16))
                : hovered == row.index ? model.foreground.opacity(0.07) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .pointer(.pointingHand)
        .onHover { hovered = $0 ? row.index : hovered == row.index ? nil : hovered }
        .toolTip(([row.path] + row.facts).joined(separator: "\n"), isShown: model.toolTipsShown)
        .accessibilityAddTraits(isOpen ? .isSelected : [])
    }

    private func color(of status: ReviewDiff.Status) -> Color {
        guard let theme = model.page?.theme else { return model.foreground }
        let color = switch status {
        case .added: theme.addedColor
        case .deleted: theme.removedColor
        case .modified: theme.color(of: .note)
        case .renamed: theme.linkColor
        }
        return Color(nsColor: color)
    }

    private var keys: some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 3) {
            ForEach(Self.keys, id: \.0) { key, text in
                GridRow {
                    Text(key).fontWeight(.semibold)
                    Text(text).foregroundStyle(model.foreground.opacity(0.6))
                }
            }
        }
        .font(.system(size: rows.small))
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { Rectangle().fill(model.rule).frame(height: 1) }
    }
}
