import Foundation
import Testing
import UIKit
@testable import agterm

@MainActor
struct TerminalCanvasTests {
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
}
