import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreRecencyTests {
    // regression: a recent page session took one of the nine MRU pull slots and left the grid a cell short
    @Test func mruDashboardSkipsPageSessionsWithoutLosingACell() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let terminals = try (0..<9).map { try #require(store.addSession(toWorkspace: work.id, cwd: "/t\($0)")) }
        let page = try #require(store.addSession(toWorkspace: work.id, cwd: "/page", content: .page))
        store.selectSession(page.id)

        let members = store.dashboardMRUMembers(limit: DashboardLayout.maxCells)
        #expect(members.map(\.session) == terminals.reversed().map(\.id))
    }

    @Test func mruDashboardFollowsTheFocusFilter() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let personal = store.addWorkspace(name: "personal")
        let inSet = try #require(store.addSession(toWorkspace: work.id, cwd: "/a"))
        let hidden = try #require(store.addSession(toWorkspace: personal.id, cwd: "/b"))
        store.selectSession(hidden.id)
        store.setFocusMembership(work.id, member: true)
        store.setFocusEnabled(true)

        #expect(store.recentSessions(limit: DashboardLayout.maxCells) == [inSet.id])
    }
}
