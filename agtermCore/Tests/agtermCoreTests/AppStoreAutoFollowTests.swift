import Foundation
import Observation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreAutoFollowTests {
    /// Adds a session to `workspace`, marks it `blocked`, and pins its `statusChangedAt` to a fixed time so
    /// FIFO ordering is deterministic (setAgentIndicator stamps `Date()`, which is then overridden).
    private func addBlocked(_ store: AppStore, to workspace: UUID, cwd: String, at time: TimeInterval) -> Session {
        let session = store.addSession(toWorkspace: workspace, cwd: cwd)!
        store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: session.id)
        session.statusChangedAt = Date(timeIntervalSince1970: time)
        return session
    }

    // MARK: - mute a block already followed (autoFollowConsumed)

    @Test func autoFollowFireWalksEachBlockOnceThenStops() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "w")
        let idle = store.addSession(toWorkspace: ws.id, cwd: "/idle")!
        let x = addBlocked(store, to: ws.id, cwd: "/x", at: 100)
        let z = addBlocked(store, to: ws.id, cwd: "/z", at: 200)
        store.selectSession(idle.id)
        store.autoFollowFire()
        #expect(store.selectedSessionID == x.id)
        store.selectSession(idle.id)
        store.autoFollowFire()
        #expect(store.selectedSessionID == z.id)
        store.selectSession(idle.id)
        store.autoFollowFire()
        #expect(store.selectedSessionID == idle.id)
    }

    // MARK: - suppression (non-terminal editor / palette owns first responder)

    @Test func autoFollowFireSuppressedWhileEditorActive() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "w")
        let idle = store.addSession(toWorkspace: ws.id, cwd: "/idle")!
        let blocked = addBlocked(store, to: ws.id, cwd: "/b", at: 100)
        store.selectSession(idle.id)
        store.suppressAutoFollow() // a sidebar rename / command palette owns first responder
        store.autoFollowFire()
        #expect(store.selectedSessionID == idle.id)
        store.resumeAutoFollow()
        store.autoFollowFire()
        #expect(store.selectedSessionID == blocked.id)
    }

    // MARK: - setAutoFollow lifecycle + status-change arming

    @Test func statusChangeWhileEnabledArmsAutoFollow() async {
        let store = makeStore()
        let ws = store.addWorkspace(name: "w")
        let idle = store.addSession(toWorkspace: ws.id, cwd: "/idle")!
        let s = store.addSession(toWorkspace: ws.id, cwd: "/s")! // idle at enable, so the observer tracks it
        store.selectSession(idle.id)
        store.setAutoFollow(timeout: 100, stayOnActive: false)
        store.autoFollowDebouncer.flush() // consume the enable's arm; nothing is blocked yet
        #expect(store.selectedSessionID == idle.id)
        store.setAgentIndicator(AgentIndicator(status: .blocked), forSession: s.id)
        // the re-arm rides a coalesced, deferred chain (currently two main-queue hops), so drain-then-flush
        // in a bounded loop rather than a fixed drain count coupled to that depth.
        for _ in 0..<20 {
            await drainMainQueue()
            store.autoFollowDebouncer.flush()
            if store.selectedSessionID == s.id { break }
        }
        #expect(store.selectedSessionID == s.id)
    }

    // MARK: - Control tree projection (idleMs live, autoFollowMs config) + the focus-bridge notification

    /// Deterministically drains one round of `DispatchQueue.main.async` work by enqueuing a marker after
    /// the pending blocks and awaiting it (FIFO). No timed wait, so the drain stays flake-free.
    private func drainMainQueue() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }
}
