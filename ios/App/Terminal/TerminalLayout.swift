import CoreGraphics

/// TerminalGrid sizes the pane from its laid-out area, which the keyboard and the key row shrink.
enum TerminalGrid {
    static func fit(_ size: CGSize, cell: CGSize) -> (cols: Int, rows: Int) {
        guard cell.width > 0, cell.height > 0 else { return (2, 2) }
        return (max(2, Int(size.width / cell.width)), max(2, Int(size.height / cell.height)))
    }

    /// shift is how far the terminal moves up so the cursor row stays within `visible` points from the top.
    static func shift(cursorRow: Int?, cell: CGSize, visible: CGFloat) -> CGFloat {
        guard let cursorRow else { return 0 }
        return max(0, CGFloat(cursorRow + 1) * cell.height - visible)
    }

    /// fitSize is the largest font size in `range` at which a `cols` by `rows` grid fits `size`, else the smallest.
    static func fitSize(cols: Int, rows: Int, in size: CGSize, range: ClosedRange<CGFloat>, cell: (CGFloat) -> CGSize) -> CGFloat {
        let fits = stride(from: range.upperBound, to: range.lowerBound, by: -0.5).first { candidate in
            let box = cell(candidate)
            return CGFloat(cols) * box.width <= size.width && CGFloat(rows) * box.height <= size.height
        }
        return fits ?? range.lowerBound
    }

    /// following moves `origin` the least that shows `cell` within `visible`, then keeps it within `content`.
    static func following(_ origin: CGPoint, cell: CGRect?, content: CGSize, visible: CGSize) -> CGPoint {
        var next = origin
        if let cell {
            next.x = min(max(next.x, cell.maxX - visible.width), cell.minX)
            next.y = min(max(next.y, cell.maxY - visible.height), cell.minY)
        }
        return CGPoint(x: min(max(0, next.x), max(0, content.width - visible.width)),
                       y: min(max(0, next.y), max(0, content.height - visible.height)))
    }
}

/// TerminalSelection is a range of viewport cells between two points, in reading order whichever way it was dragged.
struct TerminalSelection: Equatable {
    struct Point: Equatable, Comparable {
        let x: Int
        let y: Int

        static func < (lhs: Point, rhs: Point) -> Bool { (lhs.y, lhs.x) < (rhs.y, rhs.x) }
    }

    var anchor: Point
    var end: Point

    var first: Point { min(anchor, end) }
    var last: Point { max(anchor, end) }

    func joined(with other: TerminalSelection) -> TerminalSelection {
        TerminalSelection(anchor: min(first, other.first), end: max(last, other.last))
    }

    func moved(rows: Int) -> TerminalSelection {
        TerminalSelection(anchor: .init(x: anchor.x, y: anchor.y + rows), end: .init(x: end.x, y: end.y + rows))
    }

    /// widened takes the whole of a wide character that either end cuts in half.
    func widened(in frame: VTFrame) -> TerminalSelection {
        func cell(_ point: Point) -> VTCell? {
            guard frame.cells.indices.contains(point.y), frame.cells[point.y].indices.contains(point.x) else { return nil }
            return frame.cells[point.y][point.x]
        }
        let from = cell(first)?.spacer == true ? Point(x: first.x - 1, y: first.y) : first
        let to = cell(last)?.wide == true ? Point(x: last.x + 1, y: last.y) : last
        return anchor <= end ? TerminalSelection(anchor: from, end: to) : TerminalSelection(anchor: to, end: from)
    }

    /// Span is the selected columns of one row.
    struct Span: Equatable {
        let y: Int
        let from: Int
        let to: Int
    }

    /// spans are the selected columns of each row, clipped to a grid; a selection the grid shrank away from has none.
    func spans(cols: Int, rows: Int) -> [Span] {
        let top = max(0, first.y)
        let bottom = min(rows - 1, last.y)
        guard cols > 0, top <= bottom else { return [] }
        return (top...bottom).compactMap { y in
            let from = y == first.y ? max(0, first.x) : 0
            let to = y == last.y ? min(last.x, cols - 1) : cols - 1
            return from <= to ? Span(y: y, from: from, to: to) : nil
        }
    }

    /// text is the selected cells as the user reads them: a soft-wrapped row runs on into the next with no line break,
    /// and each line loses its trailing blanks.
    func text(in frame: VTFrame) -> String {
        let spans = spans(cols: frame.cols, rows: frame.cells.count)
        var lines: [String] = []
        var line = ""
        for span in spans {
            let row = frame.cells[span.y]
            if span.to < row.count {
                line += row[span.from...span.to].map { $0.spacer || $0.filler ? "" : ($0.text.isEmpty ? " " : $0.text) }.joined()
            }
            if span != spans.last, span.y < frame.wraps.count, frame.wraps[span.y] { continue }
            lines.append(Self.trimmed(line))
            line = ""
        }
        return lines.joined(separator: "\n")
    }

    /// paragraphs joins the neighboring lines of a selection's `text`, without their indents, nil when it has none to join.
    static func paragraphs(from text: String) -> String? {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var joined: [String] = []
        for line in lines {
            let body = String(line.drop(while: \.isWhitespace))
            if !body.isEmpty, joined.last?.isEmpty == false {
                joined[joined.count - 1] += " " + body
            } else {
                joined.append(body)
            }
        }
        return joined.count < lines.count ? joined.joined(separator: "\n") : nil
    }

    private static func trimmed(_ line: String) -> String {
        String(line.reversed().drop { $0 == " " }.reversed())
    }
}
