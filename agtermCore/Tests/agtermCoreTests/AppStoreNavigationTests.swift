import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreNavigationTests {
    // MARK: - attentionSessions

    @Test func attentionSessionsSpanAllWorkspacesIgnoringFocusAndFlagged() {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let other = store.addWorkspace(name: "other")
        let here = store.addSession(toWorkspace: work.id, cwd: "/here")!
        let away = store.addSession(toWorkspace: other.id, cwd: "/away")!
        store.setAgentIndicator(AgentIndicator(status: .active), forSession: here.id)
        store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: away.id)
        store.setFocusedWorkspace(work.id)
        #expect(store.attentionSessions.map(\.id) == [away.id, here.id])
        // nothing is flagged, so a flagged-aware list would come back empty here
        store.setSidebarMode(.flagged)
        #expect(store.attentionSessions.map(\.id) == [away.id, here.id])
    }

    private final class Events { var kinds: [ControlEventKind] = [] }

    private func projectedStore() throws -> (AppStore, Events, [Session]) {
        let events = Events()
        let store = AppStore(persistence: makeStore().persistence, controlEventSink: { events.kinds.append($0.kind) })
        let work = store.addWorkspace(name: "work")
        let other = store.addWorkspace(name: "other")
        let a = try #require(store.addSession(toWorkspace: work.id, cwd: "/a"))
        let b = try #require(store.addSession(toWorkspace: work.id, cwd: "/b"))
        let c = try #require(store.addSession(toWorkspace: work.id, cwd: "/c"))
        let d = try #require(store.addSession(toWorkspace: other.id, cwd: "/d"))
        return (store, events, [a, b, c, d])
    }

    @Test func visibleStepsRespectFoldsWithoutAMountedSidebar() throws {
        let (store, _, rows) = try projectedStore()
        let work = try #require(store.workspace(forSession: rows[0].id))
        let child = try store.addCompanion(to: rows[0].id).get()
        store.setSidebarVisible(false)
        store.setWorkspaceExpanded(work.id, expanded: false)
        store.setSessionExpanded(rows[0].id, expanded: false)
        store.selectSession(rows[3].id)
        store.navigateSession(.previousVisible)
        #expect(store.selectedSessionID == rows[3].id)

        store.setFocusedWorkspace(work.id)
        store.selectSession(nil)
        store.navigateSession(.previousVisible)
        #expect(store.selectedSessionID == rows[0].id)
        store.navigateSession(.nextVisible)
        #expect(store.selectedSessionID == rows[1].id)
        store.setSessionExpanded(rows[0].id, expanded: true)
        store.navigateSession(.previousVisible)
        #expect(store.selectedSessionID == child.id)

        store.clearFocus()
        store.setWorkspaceExpanded(work.id, expanded: false)
        store.navigateSession(.nextVisible)
        #expect(store.selectedSessionID == rows[3].id)
    }

    @Test(arguments: [false, true])
    func checkingTheWorkspaceMenuDoesNotChangeFocusSteps(readMenu: Bool) throws {
        let (store, _, rows) = try projectedStore()
        let work = try #require(store.workspace(forSession: rows[0].id))
        store.setSidebarVisible(false)
        store.selectSession(rows[0].id)
        store.setFocusedWorkspace(work.id)
        if readMenu { _ = store.isCurrentWorkspaceCollapsed }
        store.setWorkspaceExpanded(work.id, expanded: false)
        #expect(store.isCurrentWorkspaceCollapsed)
        store.navigateSession(.nextVisible)
        #expect(store.selectedSessionID == rows[0].id)

        store.setWorkspaceExpanded(work.id, expanded: false)
        store.clearFocus()
        if readMenu { _ = store.isCurrentWorkspaceCollapsed }
        store.setFocusedWorkspace(work.id)
        #expect(!store.isCurrentWorkspaceCollapsed)
        store.navigateSession(.nextVisible)
        #expect(store.selectedSessionID == rows[1].id)
    }

    @Test(arguments: [false, true])
    func checkingTheWorkspaceMenuDoesNotChangeFoldsAfterUndo(readMenu: Bool) throws {
        let (store, _, rows) = try projectedStore()
        let work = try #require(store.workspace(forSession: rows[0].id))
        store.setSidebarVisible(false)
        store.setWorkspaceExpanded(work.id, expanded: false)
        store.setWorkspaceExpanded(work.id, expanded: true, persist: false)
        store.selectSession(rows[3].id)
        #expect(store.softRemoveWorkspace(work.id))
        if readMenu { _ = store.isCurrentWorkspaceCollapsed }
        #expect(store.undoPendingClose())
        store.navigateSession(.nextVisible)
        #expect(store.selectedSessionID == rows[3].id)
    }

    @Test func remoteUndoInAnotherWorkspacePreservesTheFocusedWorkspaceFold() async throws {
        let (store, _, rows) = try projectedStore()
        let work = try #require(store.workspace(forSession: rows[0].id))
        store.selectSession(rows[0].id)
        try #require(store.softCloseSession(rows[3].id))
        store.setFocusedWorkspace(work.id)
        store.setWorkspaceExpanded(work.id, expanded: false)

        let restored = await store.preservingSelection { store.undoPendingClose(wakes: false) }
        try #require(restored)
        #expect(store.soleFocusedWorkspaceID == work.id)
        #expect(store.isCurrentWorkspaceCollapsed)
        store.navigateSession(.nextVisible)
        #expect(store.selectedSessionID == rows[0].id)
    }

    @Test func aProjectionScopesNavigationToItsMembersInTreeOrderIgnoringFocus() throws {
        let (store, _, rows) = try projectedStore()
        store.setFocusedWorkspace(store.workspace(forSession: rows[3].id)!.id)
        try store.setProjection("mine", sessions: [rows[3].id, rows[0].id, rows[2].id])
        try store.showProjection("mine")

        #expect(store.navigableSessions.map(\.id) == [rows[0].id, rows[2].id, rows[3].id])
        store.selectSession(rows[3].id)
        _ = store.navigateSession(.next)
        #expect(store.selectedSessionID == rows[0].id)
        #expect(!store.canStepWorkspaces)
        _ = store.navigateSession(.next)
        #expect(store.selectedSessionID == rows[2].id)
        store.selectSession(rows[1].id)
        #expect(store.navigableRecentSessions(limit: 5) == [rows[2].id, rows[0].id, rows[3].id])
    }

    @Test func aListedCompanionBringsItsParentUnlessASnoozeHidesTheCompanion() throws {
        let (store, _, rows) = try projectedStore()
        let first = try store.addCompanion(to: rows[1].id).get()
        let second = try store.addCompanion(to: rows[1].id).get()
        try store.setProjection("mine", sessions: [rows[0].id, first.id, second.id])
        try store.showProjection("mine")
        store.selectSession(rows[0].id)

        #expect(store.navigableSessions.map(\.id) == ([rows[0].id, rows[1].id, first.id, second.id] as [UUID]))
        #expect(store.liveMembers(ofProjection: "mine") == [rows[0].id, first.id, second.id])
        #expect(store.snooze([first.id, second.id], until: Date().addingTimeInterval(3600)))
        #expect(store.navigableSessions.map(\.id) == [rows[0].id])
    }

    @Test func republishingTheShownProjectionOrFlaggingKeepsTheSelectionAndRevivesNoHiddenTarget() throws {
        let (store, _, rows) = try projectedStore()
        try store.setProjection("mine", sessions: [rows[0].id, rows[1].id, rows[3].id])
        try store.showProjection("mine")
        store.selectSession(rows[1].id)
        store.setSidebarSelection([rows[1].id, rows[3].id])

        try store.setProjection("mine", sessions: [rows[0].id, rows[1].id])
        #expect(store.selectedSessionID == rows[1].id)
        try store.setProjection("mine", sessions: [rows[0].id, rows[1].id, rows[3].id])
        #expect(store.sidebarSelectionIDs == [rows[1].id])

        try store.setProjection("mine", sessions: [rows[0].id])
        store.setFlag(true, forSession: rows[2].id)
        store.setFlag(true, forSessions: [rows[0].id, rows[3].id])
        #expect(store.selectedSessionID == rows[1].id)
    }

    @Test func closingAShownMemberWithNoRecencySelectsAMemberNotTheHiddenNeighbor() throws {
        let (store, _, rows) = try projectedStore()
        try store.setProjection("mine", sessions: [rows[0].id, rows[2].id])
        try store.showProjection("mine")
        store.selectSession(rows[0].id)
        store.sessionRecency = RecencyStack()

        store.closeSession(rows[0].id)

        #expect(store.selectedSessionID == rows[2].id)
    }

    @Test func membersOutliveTheirSessionsAndAnEqualSetChangesNothing() throws {
        let (store, events, rows) = try projectedStore()
        try store.setProjection("mine", sessions: [rows[0].id, rows[1].id])
        try store.showProjection("mine")
        events.kinds.removeAll()

        #expect(try !store.setProjection("mine", sessions: [rows[1].id, rows[0].id]))
        #expect(!events.kinds.contains(.treeChanged))

        #expect(store.softCloseSession(rows[1].id))
        #expect(store.liveMembers(ofProjection: "mine") == [rows[0].id])
        store.undoPendingClose()
        #expect(store.navigableSessions.map(\.id) == [rows[0].id, rows[1].id])
        let stranger = UUID()
        #expect(throws: ProjectionError.unknownSessions([stranger])) {
            try store.setProjection("mine", sessions: [rows[0].id, stranger])
        }
        #expect(store.liveMembers(ofProjection: "mine") == [rows[0].id, rows[1].id])
    }

    @Test func everyToggleLeavesAProjectionForTheWorkspaceTreeEvenWithNothingFlagged() throws {
        let (store, _, rows) = try projectedStore()
        try store.setProjection("mine", sessions: [rows[0].id])
        try store.showProjection("mine")

        store.applySidebarViewMode(.toggle)

        #expect(store.showsOrdinaryTree)
        store.applySidebarViewMode(.toggle)
        #expect(store.sidebarMode == .flagged)
    }

    @Test func aSetResolvesSessionTargetsAndStoresNothingWhenOneIsUnknown() throws {
        let (store, _, rows) = try projectedStore()
        store.selectSession(rows[2].id)

        let refused = store.setProjection("mine", targets: [rows[0].id.uuidString, "nope"])
        #expect(!refused.ok)
        #expect(store.sidebarProjections["mine"] == nil)

        let prefix = String(rows[1].id.uuidString.prefix(8)).lowercased()
        #expect(store.setProjection("mine", targets: [prefix, "active"]).ok)
        #expect(store.liveMembers(ofProjection: "mine") == [rows[1].id, rows[2].id])
    }
}
