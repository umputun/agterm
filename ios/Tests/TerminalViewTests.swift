import Testing
import UIKit
@testable import agterm

@MainActor
struct TerminalViewTests {
    @Test func theHostReportsAGridOnlyForARealSizeAndOnlyWhenItChanges() {
        let host = TerminalHost()
        var grids: [String] = []
        host.grid = { grids.append("\($0)x\($1)") }

        host.frame = CGRect(x: 0, y: 0, width: 393, height: 0)
        host.layoutIfNeeded()
        host.frame = CGRect(x: 0, y: 0, width: 393, height: 600)
        host.layoutIfNeeded()
        host.setNeedsLayout()
        host.layoutIfNeeded()

        let fit = TerminalGrid.fit(CGSize(width: 393, height: 600), cell: host.canvas.cell)
        #expect(grids == ["\(fit.cols)x\(fit.rows)"])
    }

    @Test func aTapAsksForTheKeyboardUnlessItClearsASelection() {
        let host = TerminalHost()
        var asked = 0
        host.tapped = { asked += 1 }

        host.canvas.selection = TerminalSelection(anchor: .init(x: 0, y: 0), end: .init(x: 2, y: 0))
        host.tap()
        #expect(asked == 0)
        #expect(host.canvas.selection == nil)

        host.tap()
        #expect(asked == 1)
    }

    @Test func copyTakesTheSelectionAsTheMenuOpenedWhenOutputScrollsItAway() {
        let host = TerminalHost()
        let terminal = VTerminal(cols: 20, rows: 3)
        terminal.feed(Data("first\r\nsecond\r\nthird".utf8))
        host.canvas.terminal = terminal
        host.canvas.selection = TerminalSelection(anchor: .init(x: 0, y: 0), end: .init(x: 4, y: 0))
        _ = host.editMenuInteraction(UIEditMenuInteraction(delegate: host), menuFor: UIEditMenuConfiguration(identifier: nil, sourcePoint: .zero),
                                     suggestedActions: [])

        terminal.feed(Data("\r\nfourth".utf8))
        host.copySelection()

        #expect(UIPasteboard.general.string == "first")
        #expect(host.canvas.selection == nil)
    }
}
