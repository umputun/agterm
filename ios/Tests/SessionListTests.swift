import agtermCore
import Foundation
import Testing
@testable import agterm

struct SessionListTests {
    typealias Make = CatalogFixture

    // the host sends the top-level group last, which once listed it under every workspace
    @Test func topLevelSessionsComeBeforeTheWorkspaces() {
        let root = CatalogWorkspace(id: UUID(), name: "", root: true, sessions: [Make.session("top", status: .blocked)])
        let list = SessionList.build(Make.snapshot([
            Make.workspace("a", [Make.session("in a", status: .blocked)]), Make.workspace("b", [Make.session("in b", status: .blocked)]), root
        ]), now: .now)
        #expect(list.workspaces.flatMap(\.rows).map(\.name) == ["top", "in a", "in b"])
        #expect(list.needsYou.map(\.name) == ["top", "in a", "in b"])
    }

    @Test func aQuietSnoozeHoldsTheSessionOutOfNeedsYouItsWorkspaceAndWorstUntilItReturns() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let quiet = SnoozeWire(until: now.timeIntervalSince1970 + 3600, mode: SnoozeWakeMode.quiet.rawValue)
        let snapshot = Make.snapshot([Make.workspace("w", [Make.session("held", status: .blocked, snooze: quiet),
                                                            Make.session("free", status: .active)])])
        let list = SessionList.build(snapshot, now: now)
        #expect(list.needsYou.isEmpty)
        #expect(list.workspaces.flatMap(\.rows).map(\.name) == ["free"])
        #expect(list.snoozed.map(\.name) == ["held"])
        #expect(SessionList.worst(snapshot, now: now)?.state == .active)
        let returned = SessionList.build(snapshot, now: now.addingTimeInterval(7200))
        #expect(returned.needsYou.map(\.name) == ["held"])
        #expect(returned.snoozed.isEmpty)
    }

    @Test func aShowingCompanionStaysNestedUnderItsSnoozedParentWithoutItsSiblings() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let parent = UUID()
        let snooze = SnoozeWire(until: now.timeIntervalSince1970 + 3600, mode: SnoozeWakeMode.whileBlocked.rawValue)
        let snapshot = Make.snapshot([Make.workspace("w", [
            Make.session("main", id: parent, snooze: snooze),
            Make.session("asking", parent: parent, status: .blocked, snooze: SnoozeWire(showing: true)),
            Make.session("quiet", parent: parent),
        ])])
        let list = SessionList.build(snapshot, now: now)
        let rows = list.workspaces.flatMap(\.rows)
        #expect(rows.map(\.name) == ["main", "asking"])
        #expect(rows.map(\.depth) == [0, 1])
        #expect(list.needsYou.map(\.name) == ["asking"])
        #expect(rows.first?.snooze?.held == true)
    }
}
