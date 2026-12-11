import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreFlaggedOrderTests {
    private func sessions(_ store: AppStore, _ names: [String], in name: String = "work") throws -> [Session] {
        let ws = store.addWorkspace(name: name)
        return try names.map { try #require(store.addSession(toWorkspace: ws.id, cwd: "/\($0)")) }
    }

    private func order(_ store: AppStore) -> [UUID] { store.orderedFlaggedSessions.map(\.id) }

    private func flagged(_ names: [String], order flagOrder: [Int]) throws -> (AppStore, [Session]) {
        let store = makeStore()
        let all = try sessions(store, names)
        for index in flagOrder { store.setFlag(true, forSession: all[index].id) }
        return (store, all)
    }

    @Test func restoreDropsUnknownUnflaggedAndRepeatedIdsAndAppendsMissingFlaggedOnes() throws {
        let (store, s) = try flagged(["a", "b", "c", "d"], order: [3, 0, 2])
        var snapshot = store.snapshot()
        snapshot.flaggedOrder = [s[2].id, UUID(), s[1].id, s[2].id, s[3].id]

        let restored = makeStore()
        restored.restore(from: snapshot)

        #expect(restored.flaggedOrder == [s[2].id, s[3].id, s[0].id])
    }
}
