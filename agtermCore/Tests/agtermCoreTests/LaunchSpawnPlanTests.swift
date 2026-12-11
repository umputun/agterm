import Foundation
import Testing
@testable import agtermCore

@MainActor
struct LaunchSpawnPlanTests {
    @Test func hiddenSplitsAndUnrestoredSessionsAreNeverExpected() {
        let hidden = restored()
        hidden.splitPaneIdentity = UUID()
        hidden.hasSplit = true
        let fresh = Session(initialCwd: "/tmp")

        let plan = LaunchSpawnPlan.make(windows: [
            LaunchSpawnWindow(selectedSessionID: fresh.id, sessions: [hidden, fresh]),
        ])

        #expect(plan.order == [hidden.paneIdentity])
        #expect(plan.burst.isEmpty)
    }

    private func restored(split: Bool = false) -> Session {
        let session = Session(initialCwd: "/tmp")
        session.wasRestored = true
        if split {
            session.hasSplit = true
            session.isSplit = true
            session.splitPaneIdentity = UUID()
        }
        return session
    }
}
