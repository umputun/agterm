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
}
