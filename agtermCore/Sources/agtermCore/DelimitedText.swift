import Foundation

/// DelimitedText lays out a CSV or TSV file for reading: one row per record, its cells unquoted and padded to their
/// columns, the first record bold.
public enum DelimitedText {
    /// maxColumn is the widest a column gets. A longer cell shows whole and shifts the rest of its own row, so Find
    /// and copy never miss text.
    static let maxColumn = 80
    private static let gap = 2
    private static let comma: UInt8 = 0x2C, semicolon: UInt8 = 0x3B, tab: UInt8 = 0x09
    private static let quote: UInt8 = 0x22, lineFeed: UInt8 = 0x0A, space: UInt8 = 0x20
    private static let breakMark = Array("↵".utf8), leftToRightMark = Array("\u{200E}".utf8)
    private static let bold = Array("\u{1B}[1m".utf8), plain = Array("\u{1B}[0m".utf8)

    /// format lays out `text` within `budget` UTF-8 bytes; a record that would overrun it stays as written. Cells split
    /// at tabs with `tabs`, at commas or semicolons otherwise. A record over several lines, a quoted cell holding
    /// breaks, starts them all on its one row.
    public static func format(_ text: String, tabs: Bool, budget: Int) -> JSONLines.Formatted {
        let source = droppingDirectionControls(Array(TerminalText.strippingEscapes(TextPage.normalizingBreaks(text)).utf8))
        let table = Table(source, separator: tabs ? tab : separator(of: source))
        var out: [UInt8] = []
        out.reserveCapacity(min(budget, source.count * 2))
        var starts: [Int] = []
        var row = 0
        for (index, record) in table.records.enumerated() {
            let ended = record.source.upperBound < source.count
            let left = budget - out.count - (source.count - record.source.upperBound)
            if table.size(of: record) + (index == 0 ? bold.count + plain.count : 0) <= left {
                if index == 0 { out += bold }
                table.write(record, to: &out)
                if index == 0 { out += plain }
                starts += repeatElement(row, count: record.lines)
                row += 1
            } else {
                out += source[record.source]
                starts += row..<(row + record.lines)
                row += record.lines
            }
            if ended { out.append(lineFeed) }
        }
        starts.append(row)
        return JSONLines.Formatted(text: String(decoding: out, as: UTF8.self), starts: starts)
    }

    // U+202A...U+202E and U+2066...U+2069 reach past their own cell and would draw the columns after it in another order
    private static func droppingDirectionControls(_ source: [UInt8]) -> [UInt8] {
        var kept: [UInt8] = []
        kept.reserveCapacity(source.count)
        var at = 0
        while at < source.count {
            if source[at] == 0xE2, at + 2 < source.count {
                let last = source[at + 2]
                if source[at + 1] == 0x80 && (0xAA...0xAE).contains(last) || source[at + 1] == 0x81 && (0xA6...0xA9).contains(last) {
                    at += 3
                    continue
                }
            }
            kept.append(source[at])
            at += 1
        }
        return kept
    }

    // Excel writes semicolons where the comma is the decimal mark; the first record's more frequent one wins
    private static func separator(of source: [UInt8]) -> UInt8 {
        // one scan for both, so a quoted cell hides the separators inside it whichever one the file uses
        let either = [comma, semicolon]
        var at = contentStart(source), commas = 0, semicolons = 0
        while true {
            at = quotedEnd(source, from: at, separators: either) ?? at
            while at < source.count, !either.contains(source[at]), source[at] != lineFeed { at += 1 }
            guard at < source.count, source[at] != lineFeed else { return semicolons > commas ? semicolon : comma }
            if source[at] == comma { commas += 1 } else { semicolons += 1 }
            at += 1
        }
    }

    // the byte order mark Excel writes would hide a quote opening the first cell
    private static func contentStart(_ source: [UInt8]) -> Int { source.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0 }

    // where the quoted cell opening at `open` ends, past its closing quote; nil when no quote opens there or the next
    // lone quote does not end a cell, so an unclosed quote is text and never takes in the records after it
    private static func quotedEnd(_ source: [UInt8], from open: Int, separators: [UInt8]) -> Int? {
        guard open < source.count, source[open] == quote else { return nil }
        var at = open + 1
        while at < source.count {
            guard source[at] == quote else { at += 1; continue }
            at += 1
            guard at < source.count, source[at] == quote else {
                return at == source.count || separators.contains(source[at]) || source[at] == lineFeed ? at : nil
            }
            at += 1
        }
        return nil
    }

    private struct Record {
        /// source is the record as written, without the line feed that ends it.
        let source: Range<Int>
        let cells: Range<Int>
        let lines: Int
    }

    private struct Table {
        private(set) var records: [Record] = []
        // every cell's text end to end, and where each one ends in it
        private var text: [UInt8] = []
        private var ends: [Int] = []
        private var widths: [Int] = []
        private var columns: [Int] = []

        init(_ source: [UInt8], separator: UInt8) {
            text.reserveCapacity(source.count)
            var at = contentStart(source)
            while at < source.count {
                let start = at, firstCell = ends.count
                var lines = 1
                while true {
                    if let end = quotedEnd(source, from: at, separators: [separator]) {
                        lines += appendQuoted(source[(at + 1)..<(end - 1)])
                        at = end
                    }
                    while at < source.count, source[at] != separator, source[at] != lineFeed {
                        text.append(source[at] == tab ? space : source[at])
                        at += 1
                    }
                    endCell()
                    guard at < source.count, source[at] == separator else { break }
                    at += 1
                }
                records.append(Record(source: start..<at, cells: firstCell..<ends.count, lines: lines))
                at += 1
            }
            for record in records {
                // a row's last cell is never padded, so it needs no room: a comment line leaves the columns alone
                for (column, cell) in record.cells.dropLast().enumerated() {
                    if column == columns.count { columns.append(0) }
                    if widths[cell] <= maxColumn { columns[column] = max(columns[column], widths[cell]) }
                }
            }
        }

        // returns the line breaks in the cell, which is given without its outer quotes
        private mutating func appendQuoted(_ cell: ArraySlice<UInt8>) -> Int {
            var breaks = 0, at = cell.startIndex
            while at < cell.endIndex {
                switch cell[at] {
                case quote:
                    text.append(quote)
                    at += 1
                case lineFeed:
                    text += breakMark
                    breaks += 1
                case tab: text.append(space)
                default: text.append(cell[at])
                }
                at += 1
            }
            return breaks
        }

        private mutating func endCell() {
            let start = ends.last ?? 0
            widths.append(DelimitedText.width(text[start...]))
            // spaces between two right-to-left cells join them into one run, drawn with the cells swapped
            if DelimitedText.isRightToLeft(text[start...]) { text += leftToRightMark }
            ends.append(text.count)
        }

        private func bytes(_ cell: Int) -> ArraySlice<UInt8> { text[(cell == 0 ? 0 : ends[cell - 1])..<ends[cell]] }

        private func padding(_ record: Record, _ cell: Int) -> Int {
            cell == record.cells.upperBound - 1 ? 0 : max(0, columns[cell - record.cells.lowerBound] - widths[cell]) + gap
        }

        func size(of record: Record) -> Int {
            record.cells.reduce(0) { $0 + bytes($1).count + padding(record, $1) }
        }

        func write(_ record: Record, to out: inout [UInt8]) {
            for cell in record.cells {
                out += bytes(cell)
                out += repeatElement(space, count: padding(record, cell))
            }
        }
    }

    private static func width(_ cell: ArraySlice<UInt8>) -> Int {
        guard cell.contains(where: { $0 >= 0x80 }) else { return cell.count }
        return String(decoding: cell, as: UTF8.self).reduce(0) { $0 + width(of: $1) }
    }

    private static func isRightToLeft(_ cell: ArraySlice<UInt8>) -> Bool {
        guard cell.contains(where: { $0 >= 0x80 }) else { return false }
        return String(decoding: cell, as: UTF8.self).unicodeScalars.contains {
            switch $0.value {
            case 0x0590...0x08FF, 0x200F, 0xFB1D...0xFDFF, 0xFE70...0xFEFC, 0x10800...0x10FFF, 0x1E800...0x1EFFF: true
            default: false
            }
        }
    }

    /// width is the monospace columns the layout gives `character`: two for East Asian wide characters and emoji, none
    /// for a direction mark.
    public static func width(of character: Character) -> Int {
        if character == "\u{200E}" || character == "\u{200F}" { return 0 }
        // U+FE0F asks for a character's emoji form
        return character.unicodeScalars.contains { isWide($0) || $0.value == 0xFE0F } ? 2 : 1
    }

    private static func isWide(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x1100...0x115F, 0x2E80...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE30...0xFE6F, 0xFF00...0xFF60,
             0xFFE0...0xFFE6, 0x1F300...0x1FAFF, 0x20000...0x3FFFD: true
        default: scalar.properties.isEmojiPresentation
        }
    }
}
