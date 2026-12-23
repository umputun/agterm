import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreOrganizationTests {
    @Test func moveSessionDoesNotTearDownSurface() {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let personal = store.addWorkspace(name: "personal")
        let session = store.addSession(toWorkspace: work.id, cwd: "/a")!
        let surface = SpySurface()
        session.surface = surface
        store.moveSession(session.id, toWorkspace: personal.id)
        #expect(surface.teardownCount == 0)
        #expect(store.workspaces[1].sessions[0].surface === surface)
    }

    @Test func aBatchCarriesCompanionsOnceAndLeavesALoneCompanion() throws {
        let g = try CompanionGroup()
        let (store, _, personal, parent, first, second, after) = (g.store, g.work, g.personal, g.parent, g.first, g.second, g.after)

        let moved = store.moveSessions([first.id, parent.id, second.id], toWorkspace: personal.id)

        #expect(moved == 3)
        #expect(store.workspaces[1].sessions.map(\.id) == [parent.id, first.id, second.id])
        #expect(store.moveSessions([first.id, after.id], toWorkspace: personal.id) == 1)
        #expect(store.workspaces[0].sessions.isEmpty)
        #expect(store.workspaces[1].sessions.map(\.id) == ([parent.id, first.id, second.id, after.id] as [UUID]))
    }
}
