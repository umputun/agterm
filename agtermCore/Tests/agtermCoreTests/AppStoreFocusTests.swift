import Foundation
import Testing
@testable import agtermCore

// the sidebar focus filter: the focus mutators, the `visibleWorkspaces` projection they drive, the
// sidebar-selection prune that follows it, and the `controlTree` focus read-back.
@MainActor
struct AppStoreFocusTests {
    @Test func selectingOutsideTheSetDisablesTheFilterButKeepsEveryMember() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let personal = store.addWorkspace(name: "personal")
        let outside = store.addWorkspace(name: "outside")
        _ = store.addSession(toWorkspace: work.id, cwd: "/a")
        store.setFocusMembership(work.id, member: true)
        store.setFocusMembership(personal.id, member: true)
        store.setFocusEnabled(true)
        let stray = try #require(store.addSession(toWorkspace: outside.id, cwd: "/b", select: false))
        store.selectSession(stray.id)
        #expect(store.focusedWorkspaceIDs == [work.id, personal.id] && !store.focusEnabled)
        store.setFocusEnabled(true)
        #expect(store.visibleWorkspaces.map(\.id) == [work.id, personal.id])
    }

    @Test func applyingTheFilterMovesTheSelectionIntoTheVisibleSet() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let personal = store.addWorkspace(name: "personal")
        let inSet = try #require(store.addSession(toWorkspace: work.id, cwd: "/a"))
        let outside = try #require(store.addSession(toWorkspace: personal.id, cwd: "/b"))
        store.selectSession(inSet.id)
        store.selectSession(outside.id)
        store.setFocusMembership(work.id, member: true)
        #expect(store.selectedSessionID == outside.id)

        store.setFocusEnabled(true)
        #expect(store.selectedSessionID == inSet.id)
        #expect(store.focusedWorkspaceIDs == [work.id] && store.focusEnabled)
    }

    @Test func unflaggingTheActiveSessionInFlaggedModeMovesTheSelection() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let survivor = try #require(store.addSession(toWorkspace: work.id, cwd: "/a"))
        let active = try #require(store.addSession(toWorkspace: work.id, cwd: "/b"))
        store.setFlag(true, forSession: survivor.id)
        store.setFlag(true, forSession: active.id)
        store.selectSession(active.id)
        store.setSidebarMode(.flagged)
        #expect(store.selectedSessionID == active.id)

        store.setFlag(false, forSession: active.id)
        #expect(store.selectedSessionID == survivor.id)
    }

    @Test func restorePrunesAnAllStaleSetToEmptyAndDisabled() {
        let store = makeStore()
        let survivor = WorkspaceSnapshot(id: UUID(), name: "survivor", sessions: [])
        store.restore(from: Snapshot(workspaces: [survivor], focusedWorkspaceIDs: [UUID(), UUID()],
                                     focusEnabled: true))
        #expect(store.focusedWorkspaceIDs.isEmpty && !store.focusEnabled)
        #expect(store.visibleWorkspaces.map(\.id) == [survivor.id])
    }
}
