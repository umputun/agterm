import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AppStoreCompanionsTests {
    private func refusal(_ result: Result<Session, CompanionRefusal>) -> CompanionRefusal? {
        if case .failure(let refusal) = result { return refusal }
        return nil
    }

    @Test func aPageCompanionIsSavedOnCreationAndArchivedWithItsParent() throws {
        let (store, recent, persistence) = makeStoreWithRecentClosed()
        let workspace = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/parent"))
        let page = try store.addPageCompanion(to: parent.id, overlay: HtmlOverlay(source: .file(path: "/tmp/p.html", grantRoot: nil))).get()
        let descriptor = PageSnapshot(source: .file(path: "/tmp/p.html", grantRoot: nil))

        #expect(persistence.load().workspaces.flatMap(\.sessions).first { $0.id == page.id }?.page == descriptor)
        store.closeSession(parent.id)
        #expect(recent.load().first?.session?.companions?.map(\.id) == [page.id])
        #expect(recent.load().first?.session?.companions?.first?.page == descriptor)
    }

    // a row attached from another host waits without its page, when no occupied slot refuses for it
    @Test(arguments: [false, true])
    func aPageRowTakesNoTerminalAndNoCover(filled: Bool) throws {
        let store = makeStore()
        let row = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/page", content: .page))
        let page = HtmlOverlay(source: .file(path: "/tmp/p.html", grantRoot: nil))
        if filled { #expect(store.openHtmlOverlay(row.id, pane: nil, overlay: page, sizePercent: nil) == nil) }

        #expect(!store.openOverlay(row.id, command: "top"))
        #expect(!store.openHeadlessHud(row.id, spec: HudSpec(message: "hi")))
        store.setSplitVisibility(row.id, shown: true)
        store.toggleScratch(row.id)
        store.recordLiveScratch(row.id, identity: UUID())
        row.splitInitialCommand = "top"
        row.hasSplit = true
        row.isSplit = true

        #expect(!row.hasSplit && row.splitPaneIdentity == nil)
        #expect(!row.scratchActive && row.scratchDaemon == nil)
        #expect(row.htmlOverlay?.id == (filled ? page.id : nil))
        #expect(row.overlayActive == filled)
        for identity in [row.id, row.paneIdentity] {
            #expect(row.paneRole(forToken: identity.uuidString) == nil)
            #expect(row.paneRole(forIdentity: identity) == nil)
        }
        #expect(store.livePanes(of: row).isEmpty)
        store.selectSession(row.id)
        #expect(store.activeSession === row)
        #expect(TerminalZoomController.resolveTarget(store: store) == nil)
        #expect(!TerminalZoomController.isTargetValid(.session(row.id, .primary), in: store))
        if filled {
            let second = HtmlOverlay(source: .file(path: "/tmp/q.html", grantRoot: nil))
            #expect(store.openHtmlOverlay(row.id, pane: nil, overlay: second, sizePercent: nil) == .alreadyOpen)
            #expect(store.htmlPagePlace(page.id)?.placement == .base)
        }
    }

    // a copied codex kept its parent's session id in argv and sent its replies into the parent's pane
    @Test func duplicateAsCompanionRebindsTheSourcesIdentitiesInBothPanes() throws {
        let g = try CompanionGroup()
        g.store.setSplitVisibility(g.first.id, shown: true)
        let source = g.first
        let sourceSplit = try #require(source.splitPaneIdentity)
        let unrelated = UUID().uuidString
        let mixed = source.id.uuidString.prefix(8).lowercased() + source.id.uuidString.dropFirst(8)

        let copy = try g.store.duplicateAsCompanion(
            of: source.id,
            left: .program(argv: ["codex", "-c", "set.AGTERM_SESSION_ID=\"\(source.id.uuidString)\"",
                                  "--peer", sourceSplit.uuidString.lowercased(), "--window", unrelated],
                           workingDirectory: "/srv"),
            right: .program(argv: ["tool", ZmxSupport.daemonName(for: source.paneIdentity),
                                   "--pane=\(source.paneIdentity.uuidString)", "--session=\(mixed)"],
                            workingDirectory: "/var/log")).get()
        let copySplit = try #require(copy.splitPaneIdentity)

        #expect(copy.initialCommand == CommandRestore.shellQuotedLine(
            ["codex", "-c", "set.AGTERM_SESSION_ID=\"\(copy.id.uuidString)\"",
             "--peer", copySplit.uuidString.lowercased(), "--window", unrelated]))
        #expect(copy.splitInitialCommand == CommandRestore.shellQuotedLine(
            ["tool", ZmxSupport.daemonName(for: copy.paneIdentity),
             "--pane=\(copy.paneIdentity.uuidString)", "--session=\(copy.id.uuidString)"]))
        #expect(copy.initialCwd == "/srv")
        #expect(copy.initialSplitCwd == "/var/log")
    }

    @Test func closingAParentClosesItsCompanionsAndRecordsOneGroupEntry() throws {
        let (store, recent, _) = makeStoreWithRecentClosed()
        let workspace = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/parent"))
        let other = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/other"))
        let first = try store.addCompanion(to: parent.id).get()
        let second = try store.addCompanion(to: parent.id).get()
        store.selectSession(second.id)

        store.closeSession(parent.id)

        #expect(store.workspaces[0].sessions.map(\.id) == [other.id])
        #expect(store.selectedSessionID == other.id)
        let items = recent.load()
        #expect(items.count == 1)
        #expect(items.first?.session?.snapshot.id == parent.id)
        #expect(items.first?.session?.companions?.map(\.id) == [first.id, second.id])
    }

    @Test func softClosingAParentIsOneUndoForTheWholeGroup() throws {
        let (store, recent, _) = makeStoreWithRecentClosed()
        let workspace = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/parent"))
        let after = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/after"))
        let first = try store.addCompanion(to: parent.id).get()
        let second = try store.addCompanion(to: parent.id).get()

        #expect(store.softCloseSession(parent.id, grace: 60))
        #expect(store.workspaces[0].sessions.map(\.id) == [after.id])
        #expect(recent.load().count == 1)
        #expect(recent.load().first?.session?.companions?.map(\.id) == [first.id, second.id])

        #expect(store.undoPendingClose())
        #expect(store.workspaces[0].sessions.map(\.id) == ([parent.id, first.id, second.id, after.id] as [UUID]))
        #expect(first.parentID == parent.id)
        #expect(second.parentID == parent.id)
        #expect(recent.load().isEmpty)
    }

    @Test func anUndoneCompanionCloseFollowsAParentThatMovedAway() throws {
        let store = makeStore()
        let home = store.addWorkspace(name: "home")
        let away = store.addWorkspace(name: "away")
        let parent = try #require(store.addSession(toWorkspace: home.id, cwd: "/parent"))
        let companion = try store.addCompanion(to: parent.id).get()
        #expect(store.softCloseSession(companion.id, grace: 60))
        #expect(store.moveSession(parent.id, toWorkspace: away.id))

        #expect(store.undoPendingClose())

        #expect(companion.parentID == parent.id)
        #expect(store.workspaces.first { $0.id == away.id }?.sessions.map(\.id) == [parent.id, companion.id])
        #expect(store.workspaces.first { $0.id == home.id }?.sessions.isEmpty == true)
    }

    @Test func checkedCloseIncludesCollapsedPageCompanionsAndIgnoresListOrder() throws {
        let g = try CompanionGroup()
        let page = try g.store.addPageCompanion(to: g.parent.id, overlay: HtmlOverlay(source: .file(path: "/tmp/p.html", grantRoot: nil))).get()
        #expect(g.store.setSessionExpanded(g.parent.id, expanded: false))

        let result = try g.store.closeSessionChecked(g.parent.id, expectCompanions: [page.id, g.second.id, g.first.id]).get()

        #expect(result.closed == ([g.parent.id, g.first.id, g.second.id, page.id] as [UUID]))
        #expect(g.order == [g.after.id])
        #expect(try g.store.closeSessionChecked(g.after.id, expectCompanions: []).get().closed == [g.after.id])
    }

    @Test(arguments: [false, true])
    func checkedCloseRejectsMissingOrReplacedCompanions(replace: Bool) throws {
        let g = try CompanionGroup()
        g.store.closeSession(g.first.id)
        if replace { _ = try g.store.addCompanion(to: g.parent.id).get() }
        let before = g.store.controlTree()

        let result = g.store.closeSessionChecked(g.parent.id, expectCompanions: [g.first.id, g.second.id])

        guard case .failure(.companionsChanged) = result else { Issue.record("expected changed companions"); return }
        #expect(g.store.controlTree() == before)
    }

    @Test func checkedCloseRefusesADuplicateCompanionUUIDInTheSelectedWindow() throws {
        let g = try CompanionGroup()
        let otherCopy = Session(id: g.first.id, initialCwd: "/tmp")
        let index = try #require(g.store.workspaces.firstIndex { $0.sessions.contains { $0.id == g.parent.id } })
        g.store.workspaces[index].sessions.insert(otherCopy, at: 0)
        let before = g.order
        #expect(g.store.session(withID: g.first.id) === otherCopy)

        let result = g.store.closeSessionChecked(g.parent.id, expectCompanions: [g.first.id, g.second.id])

        guard case .failure(.ambiguousSession) = result else { Issue.record("expected ambiguous session"); return }
        #expect(g.order == before)
    }

    private func reopenWorkspace(id: UUID = UUID(), _ sessions: [SessionSnapshot], in store: AppStore) -> Bool {
        let workspace = WorkspaceSnapshot(id: id, name: "reopened", sessions: sessions)
        return store.restoreRecentClosed(RecentClosedItem(kind: .workspace, title: workspace.name, subtitle: nil,
                                                          workspace: RecentClosedWorkspace(snapshot: workspace, selectedSessionID: nil)))
    }

    // a reopened workspace left a companion after an unrelated row, so closing that row ended the companion too
    @Test(arguments: zip([false, false, true], [true, false, true]))
    func closingARowOfAReopenedWorkspaceLeavesAnotherRowsCompanionOpen(intoExistingWorkspace: Bool, savedWithParent: Bool) throws {
        let store = makeStore()
        let home = store.addWorkspace(name: "home")
        let parent = try #require(store.addSession(toWorkspace: home.id, cwd: "/parent"))
        let neighbor = try #require(store.addSession(toWorkspace: home.id, cwd: "/neighbor"))
        let companion = SessionSnapshot(id: UUID(), customName: nil, cwd: "/companion", parentID: parent.id)
        let snapshots = [store.sessionSnapshot(neighbor)] + (savedWithParent ? [store.sessionSnapshot(parent)] : []) + [companion]
        if !intoExistingWorkspace { store.closeSession(neighbor.id) }
        #expect(reopenWorkspace(id: intoExistingWorkspace ? home.id : UUID(), snapshots, in: store))

        store.closeSession(neighbor.id)

        #expect(store.companions(of: parent.id).map(\.id) == [companion.id])
    }

    @Test func reopeningASessionEntryLeavesAnotherRowsSavedCompanionWithItsParent() throws {
        let store = makeStore()
        let home = store.addWorkspace(name: "home")
        let parent = try #require(store.addSession(toWorkspace: home.id, cwd: "/parent"))
        let neighbor = SessionSnapshot(id: UUID(), customName: nil, cwd: "/neighbor")
        let companion = SessionSnapshot(id: UUID(), customName: nil, cwd: "/companion", parentID: parent.id)
        let entry = RecentClosedSession(workspaceID: home.id, workspaceName: home.name, workspaceIndex: 0, sessionIndex: 1,
                                        snapshot: neighbor, companions: [companion])
        #expect(store.restoreRecentClosed(RecentClosedItem(kind: .session, title: "neighbor", subtitle: nil, session: entry)))

        store.closeSession(neighbor.id)

        #expect(store.companions(of: parent.id).map(\.id) == [companion.id])
    }

    @Test func checkedCloseLeavesAnUndoableCompanionOfAConvertedParentParked() throws {
        let g = try CompanionGroup()
        #expect(g.store.softCloseSession(g.first.id, grace: 60))
        let newParent = try g.store.convertToCompanion(g.parent.id).get()
        let before = g.store.controlTree()

        let result = g.store.closeSessionChecked(newParent.id, expectCompanions: [g.parent.id, g.second.id])

        guard case .failure(.parkedCompanions) = result else { Issue.record("expected parked companions"); return }
        #expect(g.store.controlTree() == before)
        #expect(g.store.pendingCloseSession(withID: g.first.id) === g.first)
        #expect(g.store.undoPendingClose())
    }

    // a companion parked by a soft close came back top-level after its parent closed for good
    @Test func aParentsHardCloseEndsTheUndoOfItsParkedCompanions() throws {
        let store = makeStore()
        let home = store.addWorkspace(name: "home")
        let parent = try #require(store.addSession(toWorkspace: home.id, cwd: "/parent"))
        let other = try #require(store.addSession(toWorkspace: home.id, cwd: "/other"))
        let parked = try store.addCompanion(to: parent.id).get()
        let mate = try store.addCompanion(to: other.id).get()
        #expect(store.softCloseSessions([parked.id, mate.id], grace: 60))

        store.closeSession(parent.id)

        #expect(store.pendingCloseSession(withID: parked.id) == nil)
        #expect(store.undoPendingClose())
        #expect(store.session(withID: parked.id) == nil)
        #expect(mate.parentID == other.id && store.session(withID: mate.id) != nil)
    }

    @Test func aParentsLastPaneExitStartsAFreshShellInItsLastCwd() throws {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/start", command: "lazygit", wait: true))
        _ = try store.addCompanion(to: parent.id).get()
        let surface = SpySurface()
        parent.surface = surface
        parent.currentCwd = "/moved"
        parent.pendingForegroundCommand = ["htop"]
        let identity = parent.paneIdentity

        #expect(store.closePrimaryPane(parent.id) == .respawned)

        #expect(store.session(withID: parent.id) != nil)
        #expect(surface.teardownCount == 1)
        #expect(parent.surface == nil)
        #expect(parent.paneIdentity == identity)
        #expect(parent.initialCwd == "/moved")
        #expect(parent.initialCommand == nil)
        #expect(!parent.commandWait)
        #expect(parent.pendingForegroundCommand == nil)
        #expect(parent.primaryRespawns == 1)
    }

    @Test func aRespawnReportsItsShownSplitGone() throws {
        final class Events: @unchecked Sendable { var visibility: [String?] = [] }
        let events = Events()
        let store = makeStore { if $0.kind == .paneSplit { events.visibility.append($0.payload.status) } }
        let parent = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/start"))
        _ = try store.addCompanion(to: parent.id).get()
        store.setSplitVisibility(parent.id, shown: true)

        #expect(store.closePrimaryPane(parent.id) == .respawned)

        #expect(!parent.hasSplit)
        #expect(events.visibility == ["shown", "hidden"])
    }

    // a new split ran the command, in the folder, of the never-shown split the respawn had discarded
    @Test func aRespawnForgetsAHiddenSplit() throws {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/start"))
        _ = try store.addCompanion(to: parent.id).get()
        parent.surface = SpySurface()
        parent.hasSplit = true
        parent.splitInitialCommand = "lazygit"
        parent.splitCommandWait = true
        parent.splitForegroundCommand = ["htop"]
        parent.initialSplitCwd = "/old"
        parent.splitAxis = .topBottom
        parent.splitRatio = 0.8
        parent.paneBackgrounds[.right] = BackgroundWatermark(kind: .color, colorHex: "#112233")
        store.setRestoreCommand("claude --resume abc", pane: .right, forSession: parent.id)
        store.openHud(parent.id, spec: HudSpec(message: "split"),
                      size: HudPanelSize(widthPercent: 30, heightPercent: 8), paneIdentity: parent.splitPaneIdentity)
        #expect(parent.openAsk(PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                               paneIdentity: parent.splitPaneIdentity))

        #expect(store.closePrimaryPane(parent.id) == .respawned)
        #expect(!parent.hudActive)
        #expect(parent.askPending == nil)
        store.toggleSplit(parent.id)

        #expect(parent.splitRestoreCommand == nil)
        #expect(parent.splitInitialCommand == nil)
        #expect(!parent.splitCommandWait)
        #expect(parent.splitForegroundCommand == nil)
        #expect(parent.cwd(for: .right) == "/start")
        #expect(parent.splitAxis == .leftRight)
        #expect(parent.splitRatio == nil)
        #expect(parent.paneBackgrounds[.right] == nil)
    }

    // a shell exiting as soon as it started respawned forever, saving the store on every turn
    @Test func aParentWhoseRespawnedShellExitsAtOnceClosesWithItsGroup() throws {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/start"))
        let companion = try store.addCompanion(to: parent.id).get()
        let start = Date(timeIntervalSince1970: 1_000)

        parent.surface = SpySurface()
        #expect(store.closePrimaryPane(parent.id, now: start) == .respawned)
        parent.surface = SpySurface()
        #expect(store.closePrimaryPane(parent.id, now: start.addingTimeInterval(1)) == .closed)

        #expect(store.session(withID: parent.id) == nil)
        #expect(store.session(withID: companion.id) == nil)
    }

    @Test func aPrimaryExitPromotesALiveSplitBeforeAnyRespawn() throws {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/start"))
        _ = try store.addCompanion(to: parent.id).get()
        store.toggleSplit(parent.id)
        parent.surface = SpySurface()
        parent.splitSurface = SpySurface()

        #expect(store.closePrimaryPane(parent.id) == .promoted)
        #expect(parent.primaryRespawns == 0)

        #expect(store.closePrimaryPane(parent.id) == .respawned)
        #expect(store.session(withID: parent.id) != nil)
        #expect(parent.primaryRespawns == 1)
    }

    @Test func convertNestsTheSameSessionUnderAFreshSessionInItsSlot() throws {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        let before = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/before"))
        let task = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/start", name: "task"))
        let after = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/after"))
        task.currentCwd = "/work/task"
        store.setFlag(true, forSession: task.id)
        let surface = SpySurface()
        task.surface = surface
        let pane = task.paneIdentity
        store.selectSession(before.id)

        let fresh = try store.convertToCompanion(task.id).get()

        #expect(store.workspaces[0].sessions.map(\.id) == ([before.id, fresh.id, task.id, after.id] as [UUID]))
        #expect(fresh.parentID == nil)
        #expect(fresh.initialCwd == "/work/task")
        #expect(fresh.customName == nil)
        #expect(!fresh.flagged)
        #expect(fresh.isExpanded)
        #expect(store.session(withID: task.id) === task)
        #expect(task.parentID == fresh.id)
        #expect(task.surface === surface)
        #expect(task.paneIdentity == pane)
        #expect(task.displayName == "task")
        #expect(task.flagged)
        #expect(store.selectedSessionID == task.id)
    }

    @Test func closeExactlyLiftsACompanionItWasNotGivenToTheTopLevel() throws {
        let g = try CompanionGroup()

        let closed = g.store.closeExactly([g.parent.id, g.first.id])

        #expect(Set(closed) == [g.parent.id, g.first.id])
        #expect(g.store.session(withID: g.parent.id) == nil)
        #expect(g.store.session(withID: g.first.id) == nil)
        #expect(g.store.session(withID: g.second.id) === g.second)
        #expect(g.second.parentID == nil)
        #expect(g.store.session(withID: g.after.id) === g.after)
    }
}

@MainActor
extension AppStoreCompanionsTests {
    private func moveRefusal(_ result: Result<Void, CompanionMoveRefusal>) -> CompanionMoveRefusal? {
        if case .failure(let refusal) = result { return refusal }
        return nil
    }

    @Test func aRefusedMoveLeavesTheTreeAndAgreesWithCanMove() throws {
        let g = try CompanionGroup()
        let remote = try #require(g.store.addSession(toWorkspace: g.work.id, cwd: "/r", remoteHost: "buildbox"))
        let before = g.order
        let cases: [(UUID, UUID, CompanionMoveRefusal)] = [
            (g.after.id, g.after.id, .ownParent),
            (g.parent.id, g.first.id, .parentIsCompanion),
            (g.first.id, g.second.id, .parentIsCompanion),
            (g.first.id, g.first.id, .parentIsCompanion),
            (g.first.id, UUID(), .noSuchSession),
            (UUID(), g.after.id, .noSuchSession),
            (g.first.id, remote.id, .otherHost),
        ]

        for (id, parent, expected) in cases {
            #expect(moveRefusal(g.store.canMoveCompanion(id, under: parent)) == expected)
            #expect(moveRefusal(g.store.moveCompanion(id, under: parent, at: 0)) == expected)
        }
        #expect(g.order == before)
        #expect(g.first.parentID == g.parent.id)
        #expect(moveRefusal(g.store.canMoveCompanion(g.first.id, under: g.after.id)) == nil)
    }

    @Test func movingSeveralSessionsUnderAParentKeepsTheirOrderAndGroupsAheadOfItsCompanions() throws {
        let g = try CompanionGroup()
        let other = try #require(g.store.addSession(toWorkspace: g.work.id, cwd: "/other"))
        let otherChild = try g.store.addCompanion(to: other.id, options: CompanionOptions(cwd: "/other-child")).get()
        let existing = try g.store.addCompanion(to: g.after.id, options: CompanionOptions(cwd: "/existing")).get()

        try g.store.moveCompanions([g.parent.id, other.id], under: g.after.id).get()

        #expect(g.order == ([g.after.id, g.parent.id, g.first.id, g.second.id, other.id, otherChild.id, existing.id] as [UUID]))
        #expect([g.parent, g.first, g.second, other, otherChild].allSatisfy { $0.parentID == g.after.id })
    }

    @Test func promotingSeveralCompanionsAtASlotKeepsTheirOrder() throws {
        let g = try CompanionGroup()
        let other = try #require(g.store.addSession(toWorkspace: g.work.id, cwd: "/other"))
        let otherChild = try g.store.addCompanion(to: other.id, options: CompanionOptions(cwd: "/other-child")).get()

        try g.store.promoteCompanions([g.first.id, otherChild.id], inWorkspace: g.work.id, slot: 1).get()

        #expect(g.order == ([g.parent.id, g.second.id, g.first.id, otherChild.id, g.after.id, other.id] as [UUID]))
        #expect(g.first.parentID == nil && otherChild.parentID == nil)
    }
}
