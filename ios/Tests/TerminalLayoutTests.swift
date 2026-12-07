import CoreGraphics
import Foundation
import Testing
@testable import agterm

struct TerminalLayoutTests {
    @Test(arguments: [(CGSize(width: 393, height: 600), 72, 50), (CGSize(width: 54, height: 36), 10, 3), (CGSize(width: 1, height: 1), 2, 2)])
    func theGridIsWhatFitsTheLaidOutPane(size: CGSize, cols: Int, rows: Int) {
        let fit = TerminalGrid.fit(size, cell: CGSize(width: 5.4, height: 12))

        #expect(fit.cols == cols)
        #expect(fit.rows == rows)
    }

    @Test(arguments: [(Int?.some(10), CGFloat(600), CGFloat(0)), (40, 300, 192), (49, 300, 300), (nil, 100, 0)])
    func theKeyboardMovesTheCursorRowIntoViewAndLeavesTheGrid(cursor: Int?, visible: CGFloat, shift: CGFloat) {
        #expect(TerminalGrid.shift(cursorRow: cursor, cell: CGSize(width: 5.4, height: 12), visible: visible) == shift)
    }

    @Test func aSelectionReadsAcrossASoftWrapAsOneLineAndKeepsHardBreaks() {
        let terminal = VTerminal(cols: 5, rows: 4)
        terminal.feed(Data("abcdefg\r\nxy  \r\nz".utf8))
        let frame = terminal.frame()

        let selection = TerminalSelection(anchor: .init(x: 4, y: 3), end: .init(x: 1, y: 0))

        #expect(selection.text(in: frame) == "bcdefg\nxy\nz")
    }

    @Test func aSelectionTheGridShrankAwayFromSelectsNothingAndAPartOneIsClipped() {
        let terminal = VTerminal(cols: 10, rows: 3)
        terminal.feed(Data("abc".utf8))
        let gone = TerminalSelection(anchor: .init(x: 2, y: 20), end: .init(x: 8, y: 22))
        let part = TerminalSelection(anchor: .init(x: 7, y: 2), end: .init(x: 30, y: 9))

        #expect(gone.spans(cols: 10, rows: 3).isEmpty)
        #expect(gone.text(in: terminal.frame()).isEmpty)
        #expect(part.spans(cols: 10, rows: 3) == [.init(y: 2, from: 7, to: 9)])
    }

    @Test func aSelectionPastANarrowerGridsLastColumnSelectsNothingOnThatRow() {
        let terminal = VTerminal(cols: 10, rows: 3)
        terminal.feed(Data("0123456789".utf8))
        let past = TerminalSelection(anchor: .init(x: 20, y: 0), end: .init(x: 22, y: 0))

        #expect(past.spans(cols: 10, rows: 3).isEmpty)
        #expect(past.text(in: terminal.frame()).isEmpty)
    }

    @Test func aSelectionInsideOneRowTakesOnlyItsCells() {
        let terminal = VTerminal(cols: 10, rows: 2)
        terminal.feed(Data("hello wide 日本".utf8))

        let selection = TerminalSelection(anchor: .init(x: 6, y: 0), end: .init(x: 9, y: 0))

        #expect(selection.text(in: terminal.frame()) == "wide")
        #expect(selection.contains(x: 7, y: 0))
        #expect(!selection.contains(x: 5, y: 0))
    }
}
