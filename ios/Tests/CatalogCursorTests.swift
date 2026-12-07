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

    @Test func aSnapshotThenItsNextRevisionsAreTaken() {
        let session = Make.session("one")
        var cursor = cursor(with: Make.snapshot([Make.workspace("w", [session])]))
        var fields = session.fields
        fields.name = "renamed"

        #expect(cursor.take(Make.line(.delta(epoch: "e1", rev: 2, change: .sessionChanged(fields))), host: "h") == .changed)
        #expect(cursor.snapshot?.rev == 2)
        #expect(cursor.snapshot?.workspaces[0].sessions[0].fields.name == "renamed")
    }

    @Test func aChunkedSnapshotIsTakenOnlyAtItsCommit() throws {
        let snapshot = Make.snapshot([Make.workspace("w", [Make.session("one")])])
        let data = try JSONEncoder().encode(snapshot).base64EncodedString()
        var cursor = CatalogCursor()
        _ = cursor.take(Make.line(Make.hello()), host: "h")

        #expect(cursor.take(Make.line(.chunk(index: 0, data: data)), host: "h") == .none)
        #expect(cursor.snapshot == nil)
        #expect(cursor.take(Make.line(.commit(epoch: "e1", rev: 1, chunks: 1)), host: "h") == .snapshot)
        #expect(cursor.snapshot == snapshot)
    }

    @Test func chunksPastTheCapAskForAFreshSubscription() {
        var cursor = CatalogCursor()
        let slice = String(repeating: "A", count: 200_000)
        let fitting = CatalogCursor.maxChunkBytes / slice.count

        for index in 0..<fitting {
            #expect(cursor.take(Make.line(.chunk(index: index, data: slice)), host: "h") == .none)
        }
        #expect(cursor.take(Make.line(.chunk(index: fitting, data: slice)), host: "h") == .resubscribe)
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

    @Test func aRevisionAlreadySeenIsDropped() {
        var cursor = cursor(with: Make.snapshot(rev: 5, [Make.workspace("w", [Make.session("one")])]))

        #expect(cursor.take(Make.line(.delta(epoch: "e1", rev: 5, change: .workspaceOrder([]))), host: "h") == .none)
        #expect(cursor.snapshot?.rev == 5)
    }

    @Test func aReplacementSnapshotMidstreamReplacesTheCatalog() {
        var cursor = cursor(with: Make.snapshot([Make.workspace("old", [])]))
        let replacement = Make.snapshot(rev: 9, [Make.workspace("new", [])])

        #expect(cursor.take(Make.line(.snapshot(replacement)), host: "h") == .snapshot)
        #expect(cursor.snapshot == replacement)
        #expect(cursor.take(Make.line(.delta(epoch: "e1", rev: 10, change: .workspaceOrder([]))), host: "h") == .changed)
    }

    @Test func aSnapshotOfAnotherEpochThanTheHelloAsksForAFreshSubscription() {
        var cursor = CatalogCursor()
        _ = cursor.take(Make.line(Make.hello(epoch: "e1")), host: "h")

        #expect(cursor.take(Make.line(.snapshot(Make.snapshot(epoch: "e2", []))), host: "h") == .resubscribe)
        #expect(cursor.snapshot == nil)
    }

    @Test func pingIsAnsweredAndAnUnreadableLineResubscribes() {
        var cursor = CatalogCursor()

        #expect(cursor.take(Make.line(.ping), host: "h") == .reply(.ack))
        #expect(cursor.take(Data("not json\n".utf8), host: "h") == .resubscribe)
    }

    @Test func refusalsKeepWhetherTheyAreFinal() {
        var cursor = CatalogCursor()

        #expect(cursor.take(Make.line(.refused(reason: "closed", final: false)), host: "h") == .refused("closed", final: false))
        #expect(cursor.take(Make.line(.refused(reason: "no", final: true)), host: "h") == .refused("no", final: true))
    }

    @Test func aHelloSpeakingANewerCatalogIsRefused() {
        var cursor = CatalogCursor()
        let newer = CatalogVersions(server: "9", protocolVersion: 1, catalog: CatalogCodec.version + 1)

        let outcome = cursor.take(Make.line(.hello(CatalogHello(version: CatalogCodec.version + 1, epoch: "e", versions: newer))), host: "studio")

        #expect(outcome == .refused("studio speaks catalog \(CatalogCodec.version + 1), this iPhone speaks catalog \(CatalogCodec.version)",
                                    final: true))
    }
}
