import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreNavigationHistoryTests {
    private func makeTree(store: AppStore = makeStore()) -> (store: AppStore, ids: [UUID], workspace: UUID) {
        let workspace = store.addWorkspace(name: "work")
        let ids = (0..<4).map { store.addSession(toWorkspace: workspace.id, cwd: "/s\($0)", select: false)!.id }
        store.selectSession(ids[0], recordsHistory: false)
        return (store, ids, workspace.id)
    }

    @Test func userSelectRecordsAndAutomaticSelectDoesNot() {
        let (store, ids, _) = makeTree()
        store.selectSession(ids[1], recordsHistory: false)
        #expect(store.navigationHistory.entries.isEmpty)
        store.selectSession(ids[2])
        #expect(store.navigationHistory.entries == [ids[1], ids[2]])
    }

    @Test func severalSessionsAddedInOneVisitTakeOneBackStep() {
        let (store, ids, workspace) = makeTree()
        let added = store.recordingVisit(true) {
            (0..<3).compactMap { store.addSession(toWorkspace: workspace, cwd: "/n\($0)", recordsHistory: false)?.id }
        }
        #expect(store.navigationHistory.entries == [ids[0], added[2]])
        store.navigateSession(.back)
        #expect(store.selectedSessionID == ids[0])
    }

    @Test func backFromFirstUserMoveReturnsToRestoredSelection() {
        let (store, ids, _) = makeTree()
        store.selectSession(ids[1])
        store.navigateSession(.back)
        #expect(store.selectedSessionID == ids[0])
        #expect(!store.canNavigateHistory(.back))
        store.navigateSession(.forward)
        #expect(store.selectedSessionID == ids[1])
    }

    @Test func backReturnsThroughAnAgentMove() {
        let (store, ids, _) = makeTree()
        store.selectSession(ids[1], recordsHistory: false)
        store.selectSession(ids[2])
        store.navigateSession(.back)
        #expect(store.selectedSessionID == ids[1])
        #expect(!store.canNavigateHistory(.back))
    }

    @Test func backAfterAgentMoveGoesToCursorThenEarlier() {
        let (store, ids, _) = makeTree()
        store.selectSession(ids[1])
        store.selectSession(ids[3], recordsHistory: false)
        store.selectSession(ids[2])
        store.navigateSession(.back)
        #expect(store.selectedSessionID == ids[3])
        store.navigateSession(.back)
        #expect(store.selectedSessionID == ids[1])
        store.navigateSession(.back)
        #expect(store.selectedSessionID == ids[0])
    }

    @Test func closingTheOnlyEarlierEntryLeavesForwardOnly() {
        let (store, ids, _) = makeTree()
        store.selectSession(ids[1])
        store.selectSession(ids[2])
        store.navigateSession(.back)
        store.navigateSession(.back)
        store.selectSession(ids[3], recordsHistory: false)
        store.closeSession(ids[0])
        #expect(!store.canNavigateHistory(.back))
        store.navigateSession(.forward)
        #expect(store.selectedSessionID == ids[1])
    }

    @Test func backgroundCloseKeepsCursorOnCurrentEntry() {
        let (store, ids, workspace) = makeTree()
        let x = store.addSession(toWorkspace: workspace, cwd: "/x", select: false)!.id
        store.selectSession(ids[1])
        store.selectSession(ids[2])
        store.selectSession(ids[3])
        store.closeSession(ids[1])
        store.selectSession(x, recordsHistory: false)
        store.navigateSession(.back)
        #expect(store.selectedSessionID == ids[3])
    }

    @Test func firstSelectionOfANewWindowRecordsNothing() {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        _ = store.addSession(toWorkspace: workspace.id, cwd: "/first")
        #expect(store.navigationHistory.entries.isEmpty)
    }

    @Test func forwardSkipsTheCurrentSession() {
        let (store, ids, _) = makeTree()
        store.selectSession(ids[1])
        store.selectSession(ids[2])
        store.navigateSession(.back)
        store.selectSession(ids[2], recordsHistory: false)
        #expect(!store.canNavigateHistory(.forward))
        #expect(store.navigateSession(.forward) == nil)
        #expect(store.selectedSessionID == ids[2])
    }

    @Test func newSessionAfterBackDropsForwardEntries() {
        let (store, ids, workspace) = makeTree()
        store.selectSession(ids[1])
        store.selectSession(ids[2])
        store.navigateSession(.back)
        let created = store.addSession(toWorkspace: workspace, cwd: "/new")!
        #expect(store.navigationHistory.entries == [ids[0], ids[1], created.id])
        #expect(!store.canNavigateHistory(.forward))
    }

    @Test func hiddenSelectionRepairRecordsNothing() {
        let (store, ids, _) = makeTree()
        store.setFlag(true, forSession: ids[1])
        store.setSidebarMode(.flagged)
        store.reselectIfSelectionHidden()
        #expect(store.selectedSessionID == ids[1])
        #expect(store.navigationHistory.entries.isEmpty)
    }

    @Test func backSkipsHiddenSessionsAndForwardSurvivesNarrowing() {
        let (store, ids, _) = makeTree()
        store.setFlag(true, forSessions: [ids[0], ids[2]])
        store.selectSession(ids[1])
        store.selectSession(ids[2])
        store.setSidebarMode(.flagged)
        store.navigateSession(.back)
        #expect(store.selectedSessionID == ids[0])
        #expect(store.sidebarMode == .flagged)
        store.setFlag(false, forSession: ids[2])
        #expect(!store.canNavigateHistory(.forward))
        store.setSidebarMode(.tree)
        store.navigateSession(.forward)
        #expect(store.selectedSessionID == ids[1])
    }

    @Test func backSkipsAClosedSession() {
        let (store, ids, _) = makeTree()
        store.selectSession(ids[1])
        store.selectSession(ids[2])
        store.closeSession(ids[1])
        store.navigateSession(.back)
        #expect(store.selectedSessionID == ids[0])
    }

    @Test func undoneSoftCloseGetsAFreshEntryOnly() {
        let (store, ids, _) = makeTree()
        store.selectSession(ids[1])
        store.selectSession(ids[2])
        #expect(store.softCloseSession(ids[1], grace: 3600))
        #expect(store.navigationHistory.entries == [ids[0], ids[2]])
        #expect(store.undoPendingClose())
        #expect(store.selectedSessionID == ids[1])
        #expect(store.navigationHistory.entries == [ids[0], ids[2], ids[1]])
    }

    @Test func controlUndoRecordsNothing() {
        let (store, ids, _) = makeTree()
        #expect(store.softCloseSession(ids[1], grace: 3600))
        #expect(store.undoPendingClose(recordsHistory: false))
        #expect(store.selectedSessionID == ids[1])
        #expect(store.navigationHistory.entries.isEmpty)
    }

    @Test func reopenRecordsOnceForRebuiltAndLiveSessions() throws {
        let (base, recentClosed, _) = makeStoreWithRecentClosed()
        let (store, ids, _) = makeTree(store: base)
        store.selectSession(ids[1])
        store.closeSession(ids[1])
        #expect(store.selectedSessionID != ids[1])
        let origin = try #require(store.selectedSessionID)
        let rebuilt = try #require(recentClosed.load().first { $0.session?.snapshot.id == ids[1] })
        #expect(store.restoreRecentClosed(rebuilt))
        #expect(store.navigationHistory.entries.suffix(2) == [origin, ids[1]])

        #expect(store.softCloseSession(ids[3], grace: 3600))
        let live = try #require(recentClosed.load().first { $0.session?.snapshot.id == ids[3] })
        let before = store.navigationHistory.entries
        #expect(store.restoreRecentClosed(live))
        #expect(store.navigationHistory.entries == before + [ids[3]])
    }

    @Test func controlReopenRecordsNothing() throws {
        let (base, recentClosed, _) = makeStoreWithRecentClosed()
        let (store, ids, _) = makeTree(store: base)
        store.closeSession(ids[2])
        let item = try #require(recentClosed.load().first)
        #expect(store.restoreRecentClosed(item, recordsHistory: false))
        #expect(store.navigationHistory.entries.isEmpty)
    }

    @Test func backAndForwardPushRecency() {
        let (store, ids, _) = makeTree()
        store.selectSession(ids[1])
        store.navigateSession(.back)
        #expect(store.sessionRecency.items.first == ids[0])
        store.navigateSession(.forward)
        #expect(store.sessionRecency.items.first == ids[1])
    }

    @Test func historyStepWithoutTargetNamesItsDirection() {
        let (store, ids, _) = makeTree()
        #expect(store.navigationError(.back) == "no session to go back to")
        #expect(store.navigationError(.forward) == "no session to go forward to")
        store.selectSession(ids[1])
        #expect(store.navigationError(.back) == nil)
    }

    @Test func treeReportsHistoryReachabilityRightAfterAUserSelection() {
        let (store, ids, _) = makeTree()
        #expect(store.controlTree().canGoBack == false)
        #expect(store.controlTree().canGoForward == false)
        store.selectSession(ids[1])
        #expect(store.controlTree().canGoBack == true)
        #expect(store.controlTree().canGoForward == false)
        store.navigateSession(.back)
        #expect(store.controlTree().canGoBack == false)
        #expect(store.controlTree().canGoForward == true)
    }

    @Test func headlessTreeOmitsHistoryReachability() {
        let (store, _) = makeHeadlessSession(split: false)
        #expect(store.controlTree().canGoBack == nil)
        #expect(store.controlTree().canGoForward == nil)
    }

    @Test func historyWireValues() {
        #expect(SessionNavigation(wire: "back") == .back)
        #expect(SessionNavigation(wire: "forward") == .forward)
    }
}
