import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreTintTests {
    @Test func creationTintIsSetBeforeTheFirstSave() throws {
        let (store, _, persistence) = makeStoreWithRecentClosed()
        let work = store.addWorkspace(name: "work", tint: SidebarTint(color: .orange, parts: [.name]))
        let session = try #require(store.addSession(toWorkspace: work.id, cwd: "/a", tint: SidebarTint(color: .red)))

        let saved = persistence.load()
        let workspace = try #require(saved.workspaces.first { $0.id == work.id })
        #expect(workspace.tint == SidebarTint(color: .orange, parts: [.name]))
        #expect(workspace.sessions.first { $0.id == session.id }?.tint == SidebarTint(color: .red))
    }
}
