import Foundation
import Testing
@testable import agtermCore

/// `AppStore.setRestoreCommand` — the store half of the control channel's `session.restore`. The contract
/// under test: per-pane tri-state writes that never arm a pending slot, an eager save so a hook's write
/// survives a SIGKILL, and no re-save when nothing changed. Split out of AppStoreTests to keep that file
/// within the line budget.
@MainActor
final class AppStoreRestoreTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-restore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func setRestoreCommandNeverPopulatesThePendingSlots() {
        // a write during this run must not execute in the session it was made for — only a rebuild
        // (launch, Recent Closed) arms the pending slots the surface factories consume.
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!

        store.setRestoreCommand("claude --resume abc", pane: .left, forSession: session.id)
        store.setRestoreCommand("tail -f /var/log/x", pane: .right, forSession: session.id)

        #expect(session.pendingRestoreCommand == nil)
        #expect(session.pendingSplitRestoreCommand == nil)
        #expect(session.takePendingRestoreOverride(pane: .left) == nil)
        #expect(session.takePendingRestoreOverride(pane: .right) == nil)
    }

    @Test func softClosedSessionUndoneWithinGraceHasNothingPending() throws {
        // undo reinserts the SAME object, so an unconsumed payload would otherwise survive the round trip
        // and fire when the restored session's surface is built.
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        session.restoreCommand = "claude --resume abc"
        session.splitRestoreCommand = "tail -f /var/log/x"
        session.pendingRestoreCommand = "claude --resume abc"
        session.pendingSplitRestoreCommand = "tail -f /var/log/x"

        #expect(store.softCloseSession(session.id, grace: 60))
        let closeID = try #require(store.pendingCloseSummary?.id)
        #expect(store.undoPendingClose(closeID))

        let restored = try #require(store.session(withID: session.id))
        #expect(restored === session)
        #expect(restored.pendingRestoreCommand == nil)
        #expect(restored.pendingSplitRestoreCommand == nil)
        #expect(restored.restoreCommand == "claude --resume abc")
        #expect(restored.splitRestoreCommand == "tail -f /var/log/x")
    }
}
