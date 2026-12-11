import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreRootTests {
    private func rooted(_ names: String...) -> AppStore {
        let store = makeStore()
        for name in names { store.addWorkspace(name: name, revealNewWorkspace: false) }
        store.ensureRoot()
        return store
    }

    @Test func restoreFoldsASecondRootBeforeRepairingTheSelection() throws {
        let rootID = UUID()
        let first = SessionSnapshot(id: UUID(), customName: nil, cwd: "/a")
        let second = SessionSnapshot(id: UUID(), customName: nil, cwd: "/b")
        let snapshot = Snapshot(selectedSessionID: first.id, workspaces: [
            WorkspaceSnapshot(id: rootID, name: "", sessions: [first], root: true),
            WorkspaceSnapshot(id: UUID(), name: "one", sessions: []),
            WorkspaceSnapshot(id: UUID(), name: "", sessions: [second], root: true),
        ], focusedWorkspaceIDs: [rootID], focusEnabled: true)
        let store = makeStore()

        store.restore(from: snapshot)
        store.ensureRoot()

        #expect(store.workspaces.map(\.isRoot) == [false, true])
        #expect(store.rootWorkspace?.id == rootID)
        #expect(store.rootWorkspace?.sessions.map(\.id) == [first.id, second.id])
        #expect(store.selectedSessionID == first.id)
        #expect(store.focusEnabled)
    }

    @Test func theRootRefusesNamedOperations() throws {
        let store = rooted("one", "two")
        let root = try #require(store.rootWorkspace)
        let before = store.workspaces.map(\.id)
        store.moveWorkspace(root.id, at: 0)
        store.reorderWorkspace(root.id, .top)
        store.renameWorkspace(root.id, to: "renamed")
        store.setWorkspaceExpanded(root.id, expanded: false)
        store.setWorkspacesExpanded([])
        store.removeWorkspace(root.id)
        #expect(!store.softRemoveWorkspace(root.id, grace: 60))
        #expect(!store.setTint(SidebarTint(color: TintColor.red), forWorkspace: root.id))
        #expect(store.selectWorkspace(root.id) == nil)
        #expect(store.workspaces.map(\.id) == before)
        let after = try #require(store.rootWorkspace)
        #expect(after.name.isEmpty)
        #expect(after.isExpanded)
        #expect(after.tint == nil)
    }
}
