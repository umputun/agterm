import agtermCore
import Foundation
import Testing
@testable import agterm

struct SessionListTests {
    typealias Make = CatalogFixture

    @Test func needsYouListsBlockedBeforeCompletedEachInCatalogOrder() {
        let snapshot = Make.snapshot([
            Make.workspace("a", [Make.session("done-1", status: .completed), Make.session("busy", status: .active), Make.session("ask-1", status: .blocked)]),
            Make.workspace("b", [Make.session("done-2", status: .completed), Make.session("ask-2", status: .blocked), Make.session("quiet", status: .idle)]),
        ])

        let list = SessionList.build(snapshot)

        #expect(list.needsYou.map(\.name) == ["ask-1", "ask-2", "done-1", "done-2"])
        #expect(SessionList.worst(snapshot) == .blocked)
    }

    @Test func companionsSitUnderTheirParentAndAnOrphanAtTheTop() {
        let parent = Make.session("main")
        let snapshot = Make.snapshot([Make.workspace("w", [
            Make.session("companion", parent: parent.id), parent, Make.session("orphan", parent: UUID()), Make.session("other"),
        ])])

        let rows = SessionList.build(snapshot).workspaces[0].rows

        #expect(rows.map(\.name) == ["main", "companion", "orphan", "other"])
        #expect(rows.map(\.depth) == [0, 1, 0, 0])
    }

    @Test func aStatusChangeMovesASessionInAndOutOfNeedsYou() {
        let session = Make.session("one", status: .active)
        var snapshot = Make.snapshot([Make.workspace("w", [session])])
        #expect(SessionList.build(snapshot).needsYou.isEmpty)

        var fields = session.fields
        fields.status = CatalogStatus(state: .blocked, pane: .identity(UUID()))
        snapshot.apply(.sessionChanged(fields))
        #expect(SessionList.build(snapshot).needsYou.map(\.name) == ["one"])

        fields.status = nil
        snapshot.apply(.sessionChanged(fields))
        #expect(SessionList.build(snapshot).needsYou.isEmpty)
        #expect(SessionList.worst(snapshot) == nil)
    }

    @Test func aRemovedSessionLeavesBothLists() {
        let session = Make.session("gone", status: .blocked)
        var snapshot = Make.snapshot([Make.workspace("w", [session, Make.session("stays")])])

        snapshot.apply(.sessionRemoved(session.id))

        let list = SessionList.build(snapshot)
        #expect(list.needsYou.isEmpty)
        #expect(list.workspaces[0].rows.map(\.name) == ["stays"])
    }

    @Test func rowsCarryContextAndEndedAndDropEmptyText() {
        let snapshot = Make.snapshot([Make.workspace("w", [Make.session("a", context: "fixing tests", ended: true), Make.session("b", context: "")])])

        let rows = SessionList.build(snapshot).workspaces[0].rows

        #expect(rows.map(\.context) == ["fixing tests", nil])
        #expect(rows.map(\.ended) == [true, false])
    }
}
