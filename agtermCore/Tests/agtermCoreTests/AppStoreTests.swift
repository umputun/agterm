import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreTests {
    @Test(arguments: [false, true])
    func ownerRemovalRetainsCancelledAsksWithoutAffectingOtherSessions(removeWorkspace: Bool) throws {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "closing")
        let other = store.addWorkspace(name: "staying")
        let first = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/one"))
        let second = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/two"))
        let third = try #require(store.addSession(toWorkspace: other.id, cwd: "/three"))
        let sessions = [first, second, third]
        let windowID = UUID()
        let registry = AskRegistry.shared
        let asks = sessions.map { session in
            let ask = PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
            #expect(session.openAsk(ask))
            #expect(registry.register(id: ask.id, owner: .session(session.id, window: windowID)))
            return ask
        }
        defer { for (session, ask) in zip(sessions, asks) { session.cancelAsk(id: ask.id) } }

        if removeWorkspace { store.removeWorkspace(workspace.id) } else { store.closeSession(first.id) }

        for index in sessions.indices {
            let removed = index == 0 || (removeWorkspace && index == 1)
            let session = sessions[index], ask = asks[index]
            if removed {
                #expect(store.session(withID: session.id) == nil)
                #expect(session.askPending == nil)
                #expect(registry.owner(for: ask.id) == nil)
                #expect(registry.result(for: ask.id)?.result == ControlAskResult(result: .cancelled))
                #expect(registry.result(for: ask.id)?.windowID == windowID)
            } else {
                #expect(store.session(withID: session.id) === session)
                #expect(session.askPending == ask)
                #expect(registry.owner(for: ask.id) == .session(session.id, window: windowID))
            }
        }
    }

    @Test func softCloseSessionHidesWithoutTearingDownAndUndoRestoresSameSession() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let first = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a", name: "alpha"))
        let second = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b", name: "beta"))
        let surface = SpySurface()
        first.surface = surface
        store.selectSession(first.id)

        #expect(store.softCloseSession(first.id, grace: 60))

        #expect(store.workspaces[0].sessions.map(\.id) == [second.id])
        #expect(store.selectedSessionID == second.id)
        #expect(surface.teardownCount == 0)
        let summary = try #require(store.pendingCloseSummary)
        #expect(summary.kind == .session)
        #expect(summary.title == "alpha")

        #expect(store.undoPendingClose(summary.id))

        #expect(store.workspaces[0].sessions.map(\.id) == [first.id, second.id])
        #expect(store.selectedSessionID == first.id)
        #expect(store.workspaces[0].sessions[0] === first)
        #expect(surface.teardownCount == 0)
        #expect(store.pendingCloseSummary == nil)
    }

    @Test func softCloseSessionsGroupsUndoAndRestoresEverySession() throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let first = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a", name: "alpha"))
        let second = try #require(store.addSession(toWorkspace: ws.id, cwd: "/b", name: "beta"))
        let third = try #require(store.addSession(toWorkspace: ws.id, cwd: "/c", name: "gamma"))
        let firstSurface = SpySurface(); first.surface = firstSurface
        let secondSurface = SpySurface(); second.surface = secondSurface
        store.selectSession(second.id)

        #expect(store.softCloseSessions([first.id, second.id], grace: 60))

        #expect(store.workspaces[0].sessions.map(\.id) == [third.id])
        #expect(store.selectedSessionID == third.id)
        #expect(firstSurface.teardownCount == 0)
        #expect(secondSurface.teardownCount == 0)
        let summary = try #require(store.pendingCloseSummary)
        #expect(summary.kind == .sessions)
        #expect(summary.title == "2 sessions")

        #expect(store.undoPendingClose(summary.id))

        #expect(store.workspaces[0].sessions.map(\.id) == [first.id, second.id, third.id])
        #expect(store.selectedSessionID == second.id)
        #expect(store.workspaces[0].sessions[0] === first)
        #expect(store.workspaces[0].sessions[1] === second)
        #expect(firstSurface.teardownCount == 0)
        #expect(secondSurface.teardownCount == 0)
        #expect(store.pendingCloseSummary == nil)
    }

    @Test func undoBeforeScheduledFinalizeMakesTimerFireNoOp() async throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let surface = SpySurface()
        session.surface = surface

        #expect(store.softCloseSession(session.id, grace: 0.01))
        let summary = try #require(store.pendingCloseSummary)
        #expect(store.undoPendingClose(summary.id))
        try await Task.sleep(nanoseconds: 30_000_000)

        #expect(store.session(withID: session.id) === session)
        #expect(surface.teardownCount == 0)
        #expect(store.pendingCloseSummary == nil)
    }

    @Test func scheduledFinalizeTearsDownAfterGrace() async throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let surface = SpySurface()
        session.surface = surface

        #expect(store.softCloseSession(session.id, grace: 0.01))
        // the suites run in parallel, so the 10 ms grace timer can land well past a flat 30 ms sleep
        // (reproduced: ~1 run in 6). poll the TEARDOWN, not `session(withID:)`: the session is removed
        // synchronously and only the teardown deferred, so a lookup poll exits at once and proves nothing.
        for _ in 0..<200 {
            if surface.teardownCount == 1 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }

        #expect(store.session(withID: session.id) == nil)
        #expect(surface.teardownCount == 1)
        #expect(store.pendingCloseSummary == nil)
    }

    @Test func softRemoveWorkspaceHidesWithoutTearingDownAndUndoRestores() throws {
        let store = makeStore()
        let keep = store.addWorkspace(name: "keep")
        let doomed = store.addWorkspace(name: "doomed")
        let session = try #require(store.addSession(toWorkspace: doomed.id, cwd: "/a"))
        let surface = SpySurface()
        session.surface = surface
        _ = store.addSession(toWorkspace: keep.id, cwd: "/b")

        #expect(store.softRemoveWorkspace(doomed.id, grace: 60))

        #expect(store.workspaces.map(\.id) == [keep.id])
        #expect(surface.teardownCount == 0)
        let summary = try #require(store.pendingCloseSummary)
        #expect(summary.kind == .workspace)
        #expect(summary.title == "doomed")

        #expect(store.undoPendingClose(summary.id))

        #expect(store.workspaces.map(\.id) == [keep.id, doomed.id])
        #expect(store.workspaces[1].sessions[0] === session)
        #expect(store.selectedSessionID == session.id)
        #expect(surface.teardownCount == 0)
    }

    @Test func undoingPendingSessionCloseThenWorkspaceCloseKeepsOneWorkspace() throws {
        let store = makeStore()
        let doomed = store.addWorkspace(name: "doomed")
        _ = store.addWorkspace(name: "keep")
        let first = try #require(store.addSession(toWorkspace: doomed.id, cwd: "/a"))
        let second = try #require(store.addSession(toWorkspace: doomed.id, cwd: "/b"))
        let firstSurface = SpySurface()
        let secondSurface = SpySurface()
        first.surface = firstSurface
        second.surface = secondSurface

        #expect(store.softCloseSession(first.id, grace: 60))
        let sessionClose = try #require(store.pendingCloseSummary?.id)
        #expect(store.softRemoveWorkspace(doomed.id, grace: 60))
        let workspaceClose = try #require(store.pendingCloseSummary?.id)

        // undoing the session first recreates the workspace shell; the workspace undo must merge into it
        #expect(store.undoPendingClose(sessionClose))
        #expect(store.undoPendingClose(workspaceClose))

        #expect(store.workspaces.count(where: { $0.id == doomed.id }) == 1)
        let restored = try #require(store.workspaces.first { $0.id == doomed.id })
        #expect(restored.sessions.map(\.id) == [first.id, second.id])
        #expect(restored.sessions[0] === first)
        #expect(restored.sessions[1] === second)
        #expect(store.selectedSessionID == second.id)
        #expect(firstSurface.teardownCount == 0)
        #expect(secondSurface.teardownCount == 0)
    }

    @Test func reopeningRecentWorkspaceNeverRebuildsASessionAForeignPendingCloseHolds() throws {
        let store = makeStore()
        let wsW = store.addWorkspace(name: "W")
        let wsV = store.addWorkspace(name: "V")
        _ = store.addWorkspace(name: "keep")
        _ = store.addSession(toWorkspace: wsV.id, cwd: "/anchor")
        let moved = try #require(store.addSession(toWorkspace: wsW.id, cwd: "/moved"))
        let staleSnapshot = store.workspaceSnapshot(try #require(store.workspaces.first { $0.id == wsW.id }))

        store.moveSession(moved.id, toWorkspace: wsV.id)
        // W is gone for good, so reopening it rebuilds the workspace wholesale
        #expect(store.softRemoveWorkspace(wsW.id, grace: 60))
        store.finalizePendingClose(try #require(store.pendingCloseSummary?.id))
        #expect(store.softRemoveWorkspace(wsV.id, grace: 60))
        let vClose = try #require(store.pendingCloseSummary?.id)

        let recentW = RecentClosedItem(kind: .workspace, title: "W", subtitle: "1 session",
                                       workspace: RecentClosedWorkspace(snapshot: staleSnapshot, selectedSessionID: moved.id))
        _ = store.restoreRecentClosed(recentW)
        #expect(store.pendingCloseRecords[vClose] != nil)

        #expect(store.undoPendingClose(vClose))
        #expect(store.workspaces.flatMap(\.sessions).count { $0.id == moved.id } == 1)
        #expect(store.workspaces.flatMap(\.sessions).contains { $0 === moved })
    }

    @Test func restoreDropsASessionRepeatedAcrossWorkspacesWithDifferentIDs() {
        let store = makeStore()
        let repeated = UUID()
        store.restore(from: Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "one", sessions: [SessionSnapshot(id: repeated, customName: "a", cwd: "/a")]),
            WorkspaceSnapshot(id: UUID(), name: "two", sessions: [SessionSnapshot(id: repeated, customName: "a-again", cwd: "/b")]),
        ]))

        #expect(store.workspaces.count == 2)
        #expect(store.workspaces.flatMap(\.sessions).count { $0.id == repeated } == 1)
        #expect(store.workspaces[1].sessions.isEmpty)
    }

    @Test func restoreFoldsWorkspacesSharingAnIDIntoOne() throws {
        let store = makeStore()
        let shared = UUID()
        let firstID = UUID()
        let secondID = UUID()
        let snapshot = Snapshot(workspaces: [
            WorkspaceSnapshot(id: shared, name: "one", sessions: [SessionSnapshot(id: firstID, customName: "a", cwd: "/a")]),
            WorkspaceSnapshot(id: shared, name: "dupe", sessions: [SessionSnapshot(id: secondID, customName: "b", cwd: "/b")]),
        ])

        store.restore(from: snapshot)

        #expect(store.workspaces.count == 1)
        #expect(store.workspaces[0].name == "one")
        #expect(store.workspaces[0].sessions.map(\.id) == [firstID, secondID])
        #expect(store.session(withID: secondID) != nil)
    }

    @Test func removeWorkspaceTearsDownSessionsAndPrunesRecency() {
        let store = makeStore()
        let keep = store.addWorkspace(name: "keep")
        let doomed = store.addWorkspace(name: "doomed")
        let session = store.addSession(toWorkspace: doomed.id, cwd: "/a")!
        let surface = SpySurface(); session.surface = surface
        session.createSplitTerminal()
        let split = SpySurface(); session.splitSurface = split
        store.removeWorkspace(doomed.id)
        #expect(store.workspaces.map(\.id) == [keep.id])
        #expect(surface.teardownCount == 1)
        #expect(split.teardownCount == 1)
        #expect(!store.sessionRecency.items.contains(session.id))
    }
}

// MARK: - Sidebar multi-selection (the transient selection model)

extension AppStoreTests {
    @Test func contextTargetsUseFullSelectionOnlyWhenClickedRowIsSelected() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let a = try! #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let b = try! #require(store.addSession(toWorkspace: ws.id, cwd: "/b"))
        let c = try! #require(store.addSession(toWorkspace: ws.id, cwd: "/c"))
        store.selectSession(a.id)
        store.setSidebarSelection([b.id, a.id])

        #expect(store.sidebarSelectionIDs == [a.id, b.id])
        #expect(store.sidebarSelectionTargets(forContextSession: a.id) == [a.id, b.id])
        #expect(store.sidebarSelectionTargets(forContextSession: c.id) == [c.id])
        #expect(store.sidebarSelectionTargets(forContextSession: nil) == [a.id, b.id])
    }

    @Test func sidebarTargetsDropRowsHiddenByModeOrFocus() {
        let store = makeStore()
        let ws1 = store.addWorkspace(name: "one")
        let ws2 = store.addWorkspace(name: "two")
        let a = try! #require(store.addSession(toWorkspace: ws1.id, cwd: "/a"))
        let b = try! #require(store.addSession(toWorkspace: ws1.id, cwd: "/b"))
        let c = try! #require(store.addSession(toWorkspace: ws2.id, cwd: "/c"))
        store.setFlag(true, forSession: a.id)

        store.selectSession(a.id)
        store.setSidebarSelection([a.id, b.id, c.id])
        store.setSidebarMode(.flagged)

        #expect(store.sidebarSelectionIDs == [a.id])
        #expect(store.sidebarSelectionTargets(forContextSession: a.id) == [a.id])

        store.setSidebarMode(.tree)
        store.selectSession(a.id)
        store.setSidebarSelection([a.id, c.id])
        store.setFocusedWorkspace(ws1.id)

        #expect(store.sidebarSelectionIDs == [a.id])
        #expect(store.sidebarSelectionTargets(forContextSession: a.id) == [a.id])
    }

    enum Departure: CaseIterable { case select, newSession, reopen, undo, reopenWorkspace }

    // a new session, an undo or a reopen took the selection without clearing the left session's completed flash
    @Test(arguments: Departure.allCases)
    func leavingASessionClearsItsAutoResetCompletion(_ departure: Departure) throws {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let left = try #require(store.addSession(toWorkspace: ws.id, cwd: "/left"))
        let other = try #require(store.addSession(toWorkspace: ws.id, cwd: "/other", select: false))
        let gone = store.addWorkspace(name: "gone")
        _ = try #require(store.addSession(toWorkspace: gone.id, cwd: "/gone", select: false))
        let goneSnapshot = store.workspaceSnapshot(try #require(store.workspaces.first { $0.id == gone.id }))
        #expect(store.softRemoveWorkspace(gone.id, grace: 60))
        store.finalizePendingClose(try #require(store.pendingCloseSummary?.id))
        #expect(store.softCloseSession(other.id, grace: 60))
        let otherClose = try #require(store.pendingCloseSummary?.id)
        store.setAgentIndicator(AgentIndicator(status: .completed, autoReset: true), forSession: left.id)
        #expect(store.selectedSessionID == left.id)

        switch departure {
        case .select:
            store.selectSession(try #require(store.addSession(toWorkspace: ws.id, cwd: "/b", select: false)).id)
        case .newSession:
            _ = store.addSession(toWorkspace: ws.id, cwd: "/new")
        case .reopen:
            let entry = RecentClosedSession(workspaceID: ws.id, workspaceName: ws.name, workspaceIndex: 0, sessionIndex: 1,
                                            snapshot: SessionSnapshot(id: UUID(), customName: nil, cwd: "/closed"))
            #expect(store.restoreRecentClosed(RecentClosedItem(kind: .session, title: "closed", subtitle: nil, session: entry)))
        case .undo:
            #expect(store.undoPendingClose(otherClose))
        case .reopenWorkspace:
            let entry = RecentClosedWorkspace(snapshot: goneSnapshot, selectedSessionID: goneSnapshot.sessions.first?.id)
            #expect(store.restoreRecentClosed(RecentClosedItem(kind: .workspace, title: "gone", subtitle: nil, workspace: entry)))
        }

        #expect(store.selectedSessionID != left.id)
        #expect(left.agentIndicator == AgentIndicator())
    }

    @Test(arguments: [(false, false), (false, true), (true, false), (true, true)])
    func aSelectionNobodyHereMovedKeepsTheLeftSessionsCompletion(headless: Bool, reusesLiveSession: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let store = AppStore(persistence: PersistenceStore(directory: dir), paneFinalizer: nil, headless: headless)
        let ws = store.addWorkspace(name: "work")
        let shown = try #require(store.addSession(toWorkspace: ws.id, cwd: "/shown"))
        let live = try #require(store.addSession(toWorkspace: ws.id, cwd: "/live", select: false))
        let completed = AgentIndicator(status: .completed, autoReset: true)
        store.setAgentIndicator(completed, forSession: shown.id)
        let entry = RecentClosedSession(workspaceID: ws.id, workspaceName: ws.name, workspaceIndex: 0, sessionIndex: 2,
                                        snapshot: SessionSnapshot(id: reusesLiveSession ? live.id : UUID(), customName: nil,
                                                                  cwd: "/closed"))
        let reopen = { store.restoreRecentClosed(RecentClosedItem(kind: .session, title: "closed", subtitle: nil, session: entry)) }

        if headless {
            #expect(reopen())
        } else {
            #expect(await store.preservingSelection(reopen))
            #expect(store.selectedSessionID == shown.id)
        }

        #expect(shown.agentIndicator == completed)
    }
}
