import AppKit
import agtermCore

// MARK: - sections

/// A markdown page's `<details>` sections. The document is laid out once with every section open, and the view shows
/// that text without the closed bodies, so a click opens one with no second read, parse or picture. Going to anything
/// inside a closed section opens it, as a browser does.
extension NativeTextPage {
    /// show puts `rendered`, a document's whole text, in the view without its closed sections. A `.character` place is
    /// an offset in the whole text, and the sections around it open first.
    func show(_ document: NativeTextDocument, rendered: NSAttributedString, place: NativeTextView.Place) {
        if let diff = document.review { return showDiff(document, diff, rendered: rendered, place: place) }
        painted = folds.sections.isEmpty ? nil : rendered
        var place = place
        if case .character(let full) = place {
            folds.set(open: folds.open.union(folds.closed(over: full..<(full + 1))))
            place = .character(folds.cover(full))
        }
        let text = NativeMarkdown.shown(rendered, folds: folds)
        let lines = folds.hidden.isEmpty ? document.lines : TextLineIndex(text.string as NSString)
        folding = true
        review?.take(document)
        if let changes = document.changes { number(changes, document) }
        textView.show(.init(text: text, lines: lines, records: document.records, bands: document.bands(theme),
                            target: target(in: document), isTable: document.isTable), place: place)
        folding = false
    }

    func toggleSection(_ index: Int) {
        setOpen(folds.open.symmetricDifference([index]))
    }

    /// open opens every closed section holding any of `full`, a range in the whole text.
    func open(over full: Range<Int>) {
        if diff != nil, let lines = shown?.document.lines {
            return openLines(lines.line(at: full.lowerBound)...lines.line(at: max(full.lowerBound, full.upperBound - 1)))
        }
        setOpen(folds.open.union(folds.closed(over: full)))
    }

    /// setOpen shows exactly the sections in `open`, the text above the change staying where it is.
    func setOpen(_ open: Set<Int>) {
        guard open != folds.open, let shown, let painted else { return }
        folds.set(open: open)
        show(shown.document, rendered: painted, place: .keep)
        paintMatches()
        pin = nil
        trackFile()
    }

    func scroll(toFull full: Int) {
        open(over: full..<(full + 1))
        textView.scroll(toCharacter: folds.cover(full))
    }

    /// headingStart is where a markdown heading's line starts in the full text, nil for a patch's file
    func headingStart(_ index: Int) -> Int? {
        guard markdown, let sections else { return nil }
        return shown?.document.lines.starts[sections[index].line]
    }

    /// inClosedSection says whether a closed section hides a markdown page's heading.
    func inClosedSection(_ index: Int) -> Bool {
        headingStart(index).map { folds.shown($0) == nil } ?? false
    }

    /// paintMatches draws the matches the view shows; those in closed sections count but have nowhere to be drawn.
    func paintMatches() {
        var ranges: [NSRange] = [], current: Int?
        for (index, match) in found.matches.enumerated() {
            guard let range = folds.shown(match) else { continue }
            if index == currentMatch { current = ranges.count }
            ranges.append(NSRange(location: range.lowerBound, length: range.count))
        }
        textView.setMatches(ranges, current: current)
    }

    /// revealMatch brings the current match into view, opening the sections around it.
    func revealMatch() {
        guard let currentMatch else { return }
        let match = found.matches[currentMatch]
        open(over: match)
        guard let range = folds.shown(match) else { return }
        textView.reveal(NSRange(location: range.lowerBound, length: range.count))
        review?.follow(textView.line(at: range.lowerBound))
    }
}
