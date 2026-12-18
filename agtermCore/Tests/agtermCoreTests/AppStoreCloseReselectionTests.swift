import Foundation
import Testing
@testable import agtermCore

/// Closing the ACTIVE session returns to the most-recently-active SURVIVING session, scoped to the
/// closing session's workspace ∩ the VISIBLE set — the flagged list in `.flagged` mode, the marked
/// workspaces' sessions while the focus filter applies — widening through everything visible and then
/// the whole tree, with a positional walk as the last fallback (GitHub Discussion #147).
@MainActor
struct AppStoreCloseReselectionTests {
    @Test func closeActiveSessionPrefersTheRecentSurvivorOverThePositionalNeighbor() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let first = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let second = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        _ = try #require(store.addSession(toWorkspace: ws.id, cwd: "/c"))
        let fourth = try #require(store.addSession(toWorkspace: ws.id, cwd: "/d"))
        store.selectSession(first.id)
        store.selectSession(second.id)
        store.selectSession(fourth.id)

        store.closeSession(fourth.id)
        #expect(store.selectedSessionID == second.id)
    }

    @Test(arguments: [false, true])
    func closingTheLastShownSessionBesideSnoozedOnesLeavesNoSelection(softGroup: Bool) throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let snoozed = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let last = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        if softGroup { _ = try store.addCompanion(to: last.id, options: CompanionOptions(select: false)).get() }
        store.selectSession(snoozed.id)
        store.selectSession(last.id)
        store.snooze([snoozed.id], until: Date().addingTimeInterval(3600))

        if softGroup { #expect(store.softCloseSession(last.id)) } else { store.closeSession(last.id) }

        #expect(store.selectedSessionID == nil)
    }

    @Test func closeInAMarkedWorkspaceCrossesToTheOtherMemberNotAnUnmarkedSurvivor() throws {
        // `unmarked` is deliberately more recent than `otherMember`: an unscoped MRU takes it.
        let store = makeStore()
        let first = store.addWorkspace(name: "first")
        let second = store.addWorkspace(name: "second")
        let outside = store.addWorkspace(name: "outside")
        let closing = try #require(store.addSession(toWorkspace: first.id, cwd: "/only"))
        let otherMember = try #require(store.addSession(toWorkspace: second.id, cwd: "/member", select: false))
        let unmarked = try #require(store.addSession(toWorkspace: outside.id, cwd: "/stray", select: false))
        store.selectSession(otherMember.id)
        store.selectSession(unmarked.id)
        store.selectSession(closing.id)
        store.setFocusMembership(first.id, member: true)
        store.setFocusMembership(second.id, member: true)
        store.setFocusEnabled(true)

        store.closeSession(closing.id)
        #expect(store.workspaces[0].sessions.isEmpty)
        #expect(store.selectedSessionID == otherMember.id)
        #expect(store.focusedWorkspaceIDs == [first.id, second.id] && store.focusEnabled)
    }

    @Test func softCloseSessionsNeverPicksAMemberOfTheClosingGroup() throws {
        // the soft-close paths deliberately leave the closing sessions in `sessionRecency` (undo needs
        // them back), so the MRU pick must be kept off them by the TREE-derived scope alone.
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let oldest = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let survivor = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        let alsoClosing = try #require(store.addSession(toWorkspace: ws.id, cwd: "/c"))
        let closing = try #require(store.addSession(toWorkspace: ws.id, cwd: "/d"))
        store.selectSession(oldest.id)
        store.selectSession(survivor.id)
        store.selectSession(alsoClosing.id)
        store.selectSession(closing.id)

        #expect(store.softCloseSessions([alsoClosing.id, closing.id], grace: 60))
        #expect(store.selectedSessionID == survivor.id)
        #expect(store.sessionRecency.items.contains(closing.id))
        #expect(store.sessionRecency.items.contains(alsoClosing.id))
    }

    @Test func graceExpiryAfterASoftCloseLeavesTheSelectionAlone() async throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let survivor = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let closing = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        let surface = SpySurface()
        closing.surface = surface
        store.selectSession(survivor.id)
        store.selectSession(closing.id)

        #expect(store.softCloseSession(closing.id, grace: 0.01))
        #expect(store.selectedSessionID == survivor.id)
        // poll the teardown rather than a flat sleep: the grace timer can land late under parallel load
        for _ in 0..<200 {
            if surface.teardownCount == 1 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        #expect(surface.teardownCount == 1)
        #expect(store.selectedSessionID == survivor.id)
        #expect(!store.sessionRecency.items.contains(closing.id))
    }
}
