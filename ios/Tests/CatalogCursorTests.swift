import agtermCore
import Foundation
import Testing
@testable import agterm

struct CatalogCursorTests {
    typealias Make = CatalogFixture

    private func cursor(with snapshot: CatalogSnapshot) -> CatalogCursor {
        var cursor = CatalogCursor()
        _ = cursor.take(Make.line(Make.hello(epoch: snapshot.epoch)), host: "h")
        _ = cursor.take(Make.line(.snapshot(snapshot)), host: "h")
        return cursor
    }

    @Test func aSkippedRevisionMovesTheCursorSoTheNextDeltaApplies() {
        let session = Make.session("one", status: .active)
        var cursor = cursor(with: Make.snapshot([Make.workspace("w", [session])]))
        var fields = session.fields
        fields.status = CatalogStatus(state: .blocked, pane: .identity(UUID()))

        #expect(cursor.take(Make.line(.unknown(kind: CatalogFrame.skipKind, epoch: "e1", rev: 2)), host: "h") == .none)
        #expect(cursor.take(Make.line(.delta(epoch: "e1", rev: 3, change: .sessionChanged(fields))), host: "h") == .changed)
        #expect(cursor.snapshot?.workspaces[0].sessions[0].fields.status?.state == .blocked)
    }

    @Test(arguments: [(epoch: "e1", rev: 4), (epoch: "e2", rev: 2)])
    func aGapOrAnotherEpochAsksForAFreshSubscription(epoch: String, rev: Int) {
        var cursor = cursor(with: Make.snapshot([Make.workspace("w", [])]))

        #expect(cursor.take(Make.line(.delta(epoch: epoch, rev: rev, change: .workspaceOrder([]))), host: "h") == .resubscribe)
    }
}
