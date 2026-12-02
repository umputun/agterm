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
}
