import Foundation

/// TerminalLink finds the one address a selection lies in: the one a program attached with OSC 8, else an http or https
/// address printed as text.
enum TerminalLink {
    private static let schemes: Set<String> = ["http", "https", "mailto"]

    static func url(in selection: TerminalSelection, of terminal: VTerminal) -> URL? {
        let frame = terminal.frame()
        var points: [TerminalSelection.Point] = []
        var addresses: Set<String?> = []
        for span in selection.spans(cols: frame.cols, rows: frame.cells.count) {
            for x in span.from...span.to {
                let point = TerminalSelection.Point(x: x, y: span.y), cell = frame.cells[span.y][x]
                let address = terminal.hyperlink(at: point)
                // blanks around a link select nothing, a blank in its label is part of it
                if address == nil, !cell.spacer, cell.text.isEmpty || cell.text == " " { continue }
                points.append(point)
                addresses.insert(address)
            }
        }
        guard addresses.count == 1 else { return nil }
        return (addresses.first.flatMap { $0 } ?? printed(around: points, in: terminal)?.address).flatMap(allowed)
    }

    private static func allowed(_ address: String) -> URL? {
        guard let url = URL(string: address), let scheme = url.scheme?.lowercased(), schemes.contains(scheme), portFits(address) else { return nil }
        return url
    }

    /// selection is the link at a cell through soft wraps, less any part outside the viewport.
    static func selection(at point: TerminalSelection.Point, of terminal: VTerminal) -> TerminalSelection? {
        let attached = terminal.hyperlink(at: point).map { (address: $0, cells: labeled($0, at: point, in: terminal)) }
        guard let (address, cells) = attached ?? printed(around: [point], in: terminal), allowed(address) != nil else { return nil }
        guard let first = cells.first(where: { $0.point.y >= 0 }), let last = cells.last(where: { $0.point.y < terminal.rows }) else { return nil }
        return TerminalSelection(anchor: first.point, end: .init(x: last.point.x + (last.wide ? 1 : 0), y: last.point.y))
    }

    private static func labeled(_ address: String, at point: TerminalSelection.Point, in terminal: VTerminal) -> [VTerminal.WrappedLine.Cell] {
        let cells = terminal.wrappedLine(through: point.y).cells.filter { (0..<terminal.rows).contains($0.point.y) }
        let split = cells.firstIndex { $0.point > point } ?? cells.endIndex
        let same = { (cell: VTerminal.WrappedLine.Cell) in terminal.hyperlink(at: cell.point) == address }
        return cells[..<split].reversed().prefix(while: same).reversed() + cells[split...].prefix(while: same)
    }

    // read from the text: a URL has no port at all for a number too long for an Int
    private static func portFits(_ address: String) -> Bool {
        guard let port = address.firstMatch(of: /^https?:\/\/[^\/?#]*:(\d+)(?:[\/?#]|$)/.ignoresCase())?.1 else { return true }
        return UInt16(port) != nil
    }

    /// printed reads the address through soft wraps, without the punctuation of the sentence around it. One that goes on
    /// past what the terminal holds, or that the program shortened with an ellipsis, is not offered, since the part left can
    /// name another site.
    private static func printed(around points: [TerminalSelection.Point],
                                in terminal: VTerminal) -> (address: String, cells: [VTerminal.WrappedLine.Cell])? {
        guard let first = points.first else { return nil }
        let line = terminal.wrappedLine(through: first.y)
        var text = ""
        var starts: [Int] = []
        var picked: [Int] = []
        for cell in line.cells {
            if points.contains(where: { $0.y == cell.point.y && ($0.x == cell.point.x || cell.wide && $0.x == cell.point.x + 1) }) { picked.append(text.utf16.count) }
            starts.append(text.utf16.count)
            text += cell.text
        }
        guard !picked.isEmpty, points.allSatisfy({ point in line.cells.contains { $0.point.y == point.y } }) else { return nil }
        // an address ends at what programs print right after one: a quote, a backslash, a table's bar or box line, CJK
        // punctuation, an ellipsis, or a comma with the next address
        let address = /https?:\/\/(?:(?!,'?https?:\/\/)[^\s<>"`\\|…─-╿、-〃〈-】〔-〟！-／：-＠［-｀｛-､])+/
        for match in text.matches(of: address.ignoresCase()) {
            let found = trimmed(text[match.range])
            let range = found.startIndex.utf16Offset(in: text)..<found.endIndex.utf16Offset(in: text)
            guard picked.allSatisfy(range.contains) else { continue }
            let rest = text[match.range.upperBound...]
            if rest.isEmpty && line.cut || rest.first == "…" { return nil }
            return (String(found), zip(line.cells, starts).filter { range.contains($1) }.map(\.0))
        }
        return nil
    }

    private static func trimmed(_ match: Substring) -> Substring {
        var address = match
        while let last = address.last {
            let opening: Character? = switch last {
            case ")": "("
            case "]": "["
            case "}": "{"
            default: nil
            }
            if let opening {
                // a bracket the address opened itself belongs to it, as in a Wikipedia title
                guard address.count(where: { $0 == last }) > address.count(where: { $0 == opening }) else { break }
            } else if !".,;:!?'*»”’".contains(last) {
                break
            }
            address.removeLast()
        }
        return address
    }
}
