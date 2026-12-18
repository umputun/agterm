import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreSnoozeTests {
    @Test func aCompanionWhoseOwnSnoozeEndsFirstStaysHiddenWithItsParent() throws {
        let store = makeStore()
        let start = Date()
        store.snoozeNow = { start }
        let ws = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let companion = try store.addCompanion(to: parent.id).get()
        #expect(store.snooze([parent.id], until: start.addingTimeInterval(7200)))
        #expect(store.snooze([companion.id], until: start.addingTimeInterval(3600)))

        store.snoozeNow = { start.addingTimeInterval(5400) }
        store.sweepSnoozes()

        #expect(companion.snooze == nil)
        #expect(store.isSnoozeHidden(companion))
        #expect(!store.navigableSessions.contains { $0.id == companion.id })
    }
}
