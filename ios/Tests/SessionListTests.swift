import agtermCore
import Foundation
import Testing
@testable import agterm

struct SessionListTests {
    typealias Make = CatalogFixture

    @Test func needsYouListsOnlyBlockedSessionsInCatalogOrder() {
        let snapshot = Make.snapshot([
            Make.workspace("a", [Make.session("done-1", status: .completed), Make.session("busy", status: .active), Make.session("ask-1", status: .blocked)]),
            Make.workspace("b", [Make.session("done-2", status: .completed), Make.session("ask-2", status: .blocked), Make.session("quiet", status: .idle)]),
            Make.workspace("c", [Make.session("gone", status: .blocked, ended: true)]),
        ])

        let list = SessionList.build(snapshot)

        #expect(list.needsYou.map(\.name) == ["ask-1", "ask-2"])
        #expect(list.workspaces[2].rows.map(\.name) == ["gone"])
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

    @Test func everyRowCarriesTheWindowItWasBuiltFor() {
        let window = UUID()
        let parent = Make.session("main", status: .blocked)
        let snapshot = Make.snapshot([Make.workspace("w", [parent, Make.session("companion", parent: parent.id)])])

        let list = SessionList.build(snapshot, window: window)

        #expect(list.needsYou.map(\.window) == [window])
        #expect(list.workspaces[0].rows.map(\.window) == [window, window])
    }

    private func session(_ name: String, at seconds: Double?, parent: UUID? = nil, status: AgentStatus? = nil,
                         ended: Bool = false) -> CatalogSession {
        var session = Make.session(name, parent: parent, status: status, ended: ended)
        session.fields.statusSince = seconds
        return session
    }

    @Test func theFilterKeepsIdleRowsChangedSinceTheCutoffAParentForARecentCompanionAndDropsQuietWorkspaces() {
        let cutoff = Date(timeIntervalSince1970: 1_000)
        let parent = session("parent", at: 500)
        let snapshot = Make.snapshot([
            Make.workspace("a", [parent, session("companion", at: 1_200, parent: parent.id), session("old", at: 999), session("edge", at: 1_000)]),
            Make.workspace("b", [session("quiet", at: 10), session("unknown", at: nil)]),
            Make.workspace("c", [session("recent", at: 2_000)]),
        ])
        let list = SessionList.build(snapshot)

        let kept = list.keeping(SessionList.Narrowing(cutoff: cutoff, query: "").keeps)

        #expect(kept.workspaces.map(\.name) == ["a", "c"])
        #expect(kept.workspaces[0].rows.map(\.name) == ["parent", "companion", "edge"])
        #expect(kept.workspaces[0].rows.map { $0.changed(since: cutoff) } == [false, true, true])
        #expect(kept.workspaces[0].rows[1].statusSince == Date(timeIntervalSince1970: 1_200))
    }

    @Test func theFilterKeepsEveryBusyRowHoweverLongAgoItsStatusChanged() {
        let cutoff = Date(timeIntervalSince1970: 1_000)
        let snapshot = Make.snapshot([
            Make.workspace("w", [session("working", at: 10, status: .active), session("waiting", at: 10, status: .blocked),
                                 session("done", at: nil, status: .completed), session("gone", at: 10, status: .completed, ended: true),
                                 session("quiet", at: 10)]),
            Make.workspace("idle", [session("asleep", at: 10)]),
        ])
        let list = SessionList.build(snapshot)

        let kept = list.keeping(SessionList.Narrowing(cutoff: cutoff, query: "").keeps)

        #expect(kept.workspaces.map(\.name) == ["w"])
        #expect(kept.workspaces[0].rows.map(\.name) == ["working", "waiting", "done", "gone"])
        #expect(kept.workspaces[0].rows.allSatisfy { !$0.changed(since: cutoff) })
        #expect(kept.needsYou.map(\.name) == ["waiting"])
        #expect(kept.needsYou == list.needsYou)
    }

    @Test func rowsAndWorkspacesCarryTheirTintAsTheSidebarReadsItAndAFlag() {
        var session = Make.session("tinted")
        session.fields.tint = "orange"
        session.fields.flagged = true
        var workspace = Make.workspace("w", [session, Make.session("plain")])
        workspace.tint = "blue"
        workspace.tintOn = ["icon", "name"]

        let list = SessionList.build(Make.snapshot([workspace]))

        #expect(list.workspaces[0].tint == SidebarTint(color: .blue, parts: [.icon, .name]))
        #expect(list.workspaces[0].rows.map(\.tint) == [SidebarTint(color: .orange), nil])
        #expect(list.workspaces[0].rows.map(\.flagged) == [true, false])
    }

    @Test(arguments: [("deploy", true), ("DEPLOY", true), ("rollout", true), ("Rôllout", true), ("logs", false)])
    func aRowMatchesItsNameOrContextIgnoringCaseAndDiacritics(query: String, matches: Bool) {
        let list = SessionList.build(Make.snapshot([Make.workspace("w", [Make.session("deploy agent", context: "waiting on rollout")])]))

        #expect(list.workspaces[0].rows[0].matches(query) == matches)
    }

    @Test func keepingAMatchedCompanionKeepsItsParentAndDropsAWorkspaceWithNoMatch() {
        let parent = Make.session("api")
        let quiet = Make.workspace("quiet", [Make.session("other")])
        let list = SessionList.build(Make.snapshot([
            Make.workspace("w", [parent, Make.session("tests", parent: parent.id), Make.session("lint")]), quiet,
        ]))

        let kept = list.keeping { $0.matches("tests") }

        #expect(kept.workspaces.map(\.name) == ["w"])
        #expect(kept.workspaces[0].rows.map(\.name) == ["api", "tests"])
        #expect(kept.needsYou == list.needsYou)
    }

    @Test func aNarrowingKeepsOnlyRowsPassingBothTheSearchAndTheCutoff() {
        let now = Date()
        func changed(_ session: CatalogSession, _ ago: TimeInterval) -> CatalogSession {
            var session = session
            session.fields.statusSince = now.addingTimeInterval(-ago).timeIntervalSince1970
            return session
        }
        let parent = changed(Make.session("api"), 3600)
        let list = SessionList.build(Make.snapshot([Make.workspace("w", [
            parent, changed(Make.session("deploy tests", parent: parent.id), 60),
            changed(Make.session("deploy old"), 3600), changed(Make.session("build"), 60),
        ])]))

        let kept = list.keeping(SessionList.Narrowing(cutoff: now.addingTimeInterval(-300), query: "deploy").keeps)

        #expect(kept.workspaces[0].rows.map(\.name) == ["api", "deploy tests"])
    }

    @Test func rowsCarryContextAndEndedAndDropEmptyText() {
        let snapshot = Make.snapshot([Make.workspace("w", [Make.session("a", context: "fixing tests", ended: true), Make.session("b", context: "")])])

        let rows = SessionList.build(snapshot).workspaces[0].rows

        #expect(rows.map(\.context) == ["fixing tests", nil])
        #expect(rows.map(\.ended) == [true, false])
    }

    @MainActor @Test func aLiveSessionCarriesItsHeldQuestionAndAnEndedOneDropsIt() throws {
        let book = HeldQuestions()
        let live = Make.session("live")
        let ended = Make.session("ended", ended: true)
        let ask = PendingAsk(id: "q1", title: "Pick", buttons: [ControlAskButton(id: "send", label: "Send")])
        book.hold(ask, session: live.id, pane: UUID(), window: UUID())
        book.hold(PendingAsk(id: "q2", title: "Pick", buttons: [ControlAskButton(id: "send", label: "Send")]),
                  session: ended.id, pane: UUID(), window: UUID())
        var withQuestion = [live, ended]
        for index in withQuestion.indices {
            withQuestion[index].fields.question = book.catalogQuestion(forSession: withQuestion[index].id)
        }

        let list = SessionList.build(Make.snapshot([Make.workspace("w", withQuestion)]))

        #expect(list.needsYou.map(\.name) == ["live"])
        #expect(list.needsYou.first?.question?.ask.id == "q1")
        #expect(list.workspaces[0].rows.map { $0.question?.ask.id } == ["q1", nil])
    }

    @MainActor @Test func aHeldQuestionKeepsItsSessionInNeedsYouWhateverItsStatus() {
        let book = HeldQuestions()
        var session = Make.session("asking", status: .active)
        book.hold(PendingAsk(id: "q1", title: "Pick", buttons: [ControlAskButton(id: "send", label: "Send")]),
                  session: session.id, pane: UUID(), window: UUID())
        session.fields.question = book.catalogQuestion(forSession: session.id)
        let snapshot = Make.snapshot([Make.workspace("w", [Make.session("done", status: .completed), session])])

        #expect(SessionList.build(snapshot).needsYou.map(\.name) == ["asking"])
    }
}
