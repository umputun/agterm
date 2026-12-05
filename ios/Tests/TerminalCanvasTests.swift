import Foundation
import Testing
import UIKit
@testable import agterm

@MainActor
struct TerminalCanvasTests {
    @Test func onlyRowsWhoseCellsChangedAreBuiltAgain() {
        let terminal = VTerminal(cols: 20, rows: 4)
        terminal.feed(Data("one\r\ntwo\r\nthree".utf8))
        let canvas = TerminalCanvas()

        canvas.prepare(terminal.frame())
        #expect(canvas.rowBuilds == 4)
        canvas.prepare(terminal.frame())
        #expect(canvas.rowBuilds == 4)

        terminal.feed(Data(" more".utf8))
        canvas.prepare(terminal.frame())
        #expect(canvas.rowBuilds == 5)
    }

    @Test func theSameTerminalAgainKeepsTheCacheAndANewOneDropsItAndTheSelection() {
        let terminal = VTerminal(cols: 20, rows: 3)
        let canvas = TerminalCanvas()
        canvas.terminal = terminal
        canvas.prepare(terminal.frame())
        canvas.selection = TerminalSelection(anchor: .init(x: 0, y: 0), end: .init(x: 3, y: 0))

        canvas.terminal = terminal
        canvas.prepare(terminal.frame())
        #expect(canvas.rowBuilds == 3)
        #expect(canvas.selection != nil)

        let fresh = VTerminal(cols: 20, rows: 3)
        canvas.terminal = fresh
        canvas.prepare(fresh.frame())
        #expect(canvas.rowBuilds == 6)
        #expect(canvas.selection == nil)
    }

    @Test func aSelectionOutsideAShrunkGridDrawsWithoutTrapping() {
        let terminal = VTerminal(cols: 10, rows: 20)
        let canvas = TerminalCanvas()
        canvas.terminal = terminal
        canvas.selection = TerminalSelection(anchor: .init(x: 1, y: 18), end: .init(x: 5, y: 19))
        terminal.resize(cols: 10, rows: 4)
        canvas.frame = CGRect(x: 0, y: 0, width: 100, height: 60)

        _ = UIGraphicsImageRenderer(size: canvas.bounds.size).image { _ in canvas.draw(canvas.bounds) }

        #expect(canvas.selection?.spans(cols: 10, rows: 4).isEmpty == true)
    }

    @Test func aNewSizeWidensTheCellAndRebuildsEveryRow() {
        let terminal = VTerminal(cols: 20, rows: 3)
        let canvas = TerminalCanvas()
        canvas.prepare(terminal.frame())
        let cell = canvas.cell

        canvas.size = 14
        canvas.prepare(terminal.frame())

        #expect(canvas.cell.width > cell.width)
        #expect(canvas.rowBuilds == 6)
    }

    @Test(arguments: [(nil, 11), (14.4, 14), (3, 8), (40, 20)] as [(Double?, CGFloat)])
    func theStoredSizeDefaultsTo11AndStaysInRange(stored: Double?, size: CGFloat) throws {
        let defaults = try #require(UserDefaults(suiteName: "canvas-\(UUID().uuidString)"))
        if let stored { defaults.set(stored, forKey: "terminalFontSize") }
        #expect(TerminalFontSize.stored(in: defaults) == size)
    }

    @Test func aCellLocationMapsToItsViewportCellWithinTheGrid() {
        let canvas = TerminalCanvas()
        canvas.terminal = VTerminal(cols: 10, rows: 4)
        let cell = canvas.cell

        #expect(canvas.point(at: CGPoint(x: cell.width * 2.5, y: cell.height * 1.5)) == .init(x: 2, y: 1))
        #expect(canvas.point(at: CGPoint(x: -5, y: 10_000)) == .init(x: 0, y: 3))
    }
}
