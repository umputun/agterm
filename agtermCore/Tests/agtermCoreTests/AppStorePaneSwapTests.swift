import Foundation
import Observation
import Testing
@testable import agtermCore

@MainActor
struct AppStorePaneSwapTests {
    private struct Fixture {
        let store: AppStore
        let session: Session
        let primary: SpySurface
        let split: SpySurface
        let leftOverlay: SpySurface
        let rightOverlay: SpySurface
    }

    private func makeSeededSession() -> Fixture {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: workspace.id, cwd: "/initial-left")!
        let primary = SpySurface(paneToken: "primary")
        let split = SpySurface(paneToken: "split")
        let leftOverlay = SpySurface(paneToken: "overlay-left")
        let rightOverlay = SpySurface(paneToken: "overlay-right")
        session.createSplitTerminal()
        session.surface = primary
        session.splitSurface = split
        session.isSplit = false
        session.hasSplit = true
        session.splitAxis = .topBottom
        session.splitRatio = 0.3
        session.splitFocused = false
        session.currentCwd = "/live-left"
        session.splitCwd = "/live-right"
        session.initialSplitCwd = "/live-right"
        session.oscTitle = "left-title"
        session.splitTitle = "right-title"
        _ = session.recordForegroundSample(["left", "foreground"], pane: .left)
        _ = session.recordForegroundSample(["right", "foreground"], pane: .right)
        session.restoreCommand = nil
        session.splitRestoreCommand = "right restore"
        session.pendingRestoreCommand = "left pending restore"
        session.pendingSplitRestoreCommand = nil
        session.pendingForegroundCommand = ["left", "pending"]
        session.pendingSplitForegroundCommand = ["right", "pending"]
        session.initialCommand = "left command"
        session.splitInitialCommand = "right command"
        session.commandWait = false
        session.splitCommandWait = true
        session.setPaneOverlay(PaneOverlay(command: "left overlay", cwd: "/left"), pane: .left)
        session.setPaneOverlay(PaneOverlay(command: "right overlay", cwd: "/right"), pane: .right)
        session.setPaneOverlaySurface(leftOverlay, pane: .left)
        session.setPaneOverlaySurface(rightOverlay, pane: .right)
        session.setPaneOverlayExitCode(7, pane: .left)
        session.setPaneOverlayExitCode(9, pane: .right)
        session.agentIndicator = AgentIndicator(status: .blocked, statusPane: .left)
        session.statusChangedAt = Date(timeIntervalSince1970: 123)
        session.paneBackgrounds = PaneBackgrounds(left: BackgroundWatermark(kind: .text, text: "DRIVER"),
                                                  right: BackgroundWatermark(kind: .color, colorHex: "#201414"),
                                                  scratch: BackgroundWatermark(kind: .text, text: "SCRATCH"))
        return Fixture(store: store, session: session, primary: primary, split: split,
                       leftOverlay: leftOverlay, rightOverlay: rightOverlay)
    }

    @Test func swapExchangesEveryPaneFieldAndKeepsLayout() {
        let fixture = makeSeededSession()
        let session = fixture.session
        let (left, right) = (session.paneIdentity, session.splitPaneIdentity)

        #expect(fixture.store.swapPanes(session.id) == nil)

        #expect(session.surface === fixture.split)
        #expect(session.splitSurface === fixture.primary)
        #expect(session.paneIdentity == right)
        #expect(session.splitPaneIdentity == left)
        #expect(session.currentCwd == "/live-right")
        #expect(session.splitCwd == "/live-left")
        #expect(session.initialSplitCwd == "/live-left")
        #expect(session.oscTitle == "right-title")
        #expect(session.splitTitle == "left-title")
        #expect(session.savedForegroundCommand(of: .left) == ["right", "foreground"])
        #expect(session.savedForegroundCommand(of: .right) == ["left", "foreground"])
        #expect(session.restoreCommand == "right restore")
        #expect(session.splitRestoreCommand == nil)
        #expect(session.pendingRestoreCommand == nil)
        #expect(session.pendingSplitRestoreCommand == "left pending restore")
        #expect(session.pendingForegroundCommand == ["right", "pending"])
        #expect(session.pendingSplitForegroundCommand == ["left", "pending"])
        #expect(session.initialCommand == "right command")
        #expect(session.splitInitialCommand == "left command")
        #expect(session.commandWait)
        #expect(!session.splitCommandWait)
        #expect(session.leftOverlay?.command == "right overlay")
        #expect(session.rightOverlay?.command == "left overlay")
        #expect(session.leftOverlaySurface === fixture.rightOverlay)
        #expect(session.rightOverlaySurface === fixture.leftOverlay)
        #expect(session.leftOverlayExitCode == 9)
        #expect(session.rightOverlayExitCode == 7)
        #expect(session.agentIndicator.statusPane == .right)
        #expect(session.statusChangedAt == Date(timeIntervalSince1970: 123))
        #expect(!session.isSplit)
        #expect(session.hasSplit)
        #expect(session.splitAxis == .topBottom)
        #expect(session.splitRatio == 0.3)
        #expect(session.splitFocused)
        #expect(session.paneBackgrounds == PaneBackgrounds(left: BackgroundWatermark(kind: .color, colorHex: "#201414"),
                                                           right: BackgroundWatermark(kind: .text, text: "DRIVER"),
                                                           scratch: BackgroundWatermark(kind: .text, text: "SCRATCH")))

        (session.currentCwd, session.splitCwd) = ("/moved", "/moved")
        #expect(session.savedForegroundCommand(of: .left) == nil)
        #expect(session.savedForegroundCommand(of: .right) == nil)
    }

    @Test func swappedPaneIdentitiesStayPairedThroughHiddenSplitRestore() throws {
        let fixture = makeSeededSession()
        let (left, right) = (fixture.session.paneIdentity, fixture.session.splitPaneIdentity)

        #expect(fixture.store.swapPanes(fixture.session.id) == nil)
        let persisted = fixture.store.snapshot().workspaces[0].sessions[0]
        let restoredStore = makeStore()
        restoredStore.restore(from: Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "work", sessions: [persisted]),
        ]))
        let restored = try #require(restoredStore.workspaces[0].sessions.first)

        #expect(!restored.isSplit)
        #expect(restored.hasSplit)
        #expect(restored.paneIdentity == right)
        #expect(restored.splitPaneIdentity == left)
        #expect(restored.initialCommand == "right command")
        #expect(restored.commandWait)
        #expect(restored.splitInitialCommand == "left command")
        #expect(!restored.splitCommandWait)
    }

    @Test func aHeadlessSwapExchangesThePanesWithNoSurfaces() {
        let (store, session) = makeHeadlessSession(split: true)
        let primary = session.paneIdentity
        let split = session.splitPaneIdentity!
        session.currentCwd = "/left"
        session.splitCwd = "/right"

        #expect(store.swapPanes(session.id) == nil)
        #expect(session.paneIdentity == split)
        #expect(session.splitPaneIdentity == primary)
        #expect(session.currentCwd == "/right")
        #expect(session.splitCwd == "/left")
        #expect(session.paneRole(forToken: split.uuidString) == .left)
        #expect(store.swapPanes(session.id) == nil)
        #expect(session.paneIdentity == primary)
    }

    @Test func swappingTwiceReturnsBothTerminalsWithTheirState() throws {
        let fixture = makeSeededSession()
        let session = fixture.session
        let primary = session.terminal
        let split = try #require(session.splitTerminal)
        let revision = session.primarySurfaceHostRevision

        #expect(fixture.store.swapPanes(session.id) == nil)
        #expect(session.terminal === split)
        #expect(session.splitTerminal === primary)
        #expect(session.initialCwd == "/initial-left")

        #expect(fixture.store.swapPanes(session.id) == nil)
        #expect(session.terminal === primary)
        #expect(session.splitTerminal === split)
        #expect(session.surface === fixture.primary)
        #expect(session.splitSurface === fixture.split)
        #expect(session.currentCwd == "/live-left")
        #expect(session.splitCwd == "/live-right")
        #expect(session.pendingRestoreCommand == "left pending restore")
        #expect(session.savedForegroundCommand(of: .right) == ["right", "foreground"])
        #expect(session.primarySurfaceHostRevision == revision + 2)
        #expect(fixture.primary.assignedRoles == [.split, .primary])
    }

    @Test func closingThePrimaryAfterASwapKeepsExactlyTheOtherTerminal() {
        let fixture = makeSeededSession()
        let session = fixture.session
        let survivor = session.terminal
        let identity = session.paneIdentity
        #expect(fixture.store.swapPanes(session.id) == nil)

        #expect(fixture.store.closePrimaryPane(session.id) == .promoted)

        #expect(session.terminal === survivor)
        #expect(session.splitTerminal == nil)
        #expect(session.paneIdentity == identity)
        #expect(session.surface === fixture.primary)
        #expect(fixture.primary.teardownCount == 0)
        #expect(fixture.primary.promotedCount == 1)
        #expect(fixture.split.teardownCount == 1)
        #expect(session.currentCwd == "/live-left")
        #expect(session.initialCwd == "/initial-left")
    }

    @Test func aSplitOpenedAfterACloseInheritsNothing() throws {
        let fixture = makeSeededSession()
        let session = fixture.session
        let primary = session.terminal
        let closedIdentity = session.splitPaneIdentity
        weak let closed = session.splitTerminal

        fixture.store.closeSplit(session.id)
        #expect(closed == nil)
        #expect(session.splitPaneIdentity == nil)
        fixture.store.toggleSplit(session.id)

        #expect(session.terminal === primary)
        #expect(session.surface === fixture.primary)
        let identity = try #require(session.splitPaneIdentity)
        #expect(identity != closedIdentity)
        #expect(session.splitSurface == nil)
        #expect(session.splitCwd == nil)
        #expect(session.initialSplitCwd == nil)
    }

    @Test func aRefusedSwapLeavesBothTerminalsInPlace() throws {
        final class FixedSurface: TerminalSurface {
            let isRealized = true
            let paneToken = "fixed"
            func teardown() {}
            func promoteToPrimaryPane() {}
        }
        let fixture = makeSeededSession()
        let session = fixture.session
        let primary = session.terminal
        let split = try #require(session.splitTerminal)

        for (surface, refusal) in [(nil, SwapRefusal.slotNotRealized), (FixedSurface(), .roleNotMutable)] as [(FixedSurface?, SwapRefusal)] {
            session.splitSurface = surface
            #expect(fixture.store.swapPanes(session.id) == refusal)
            #expect(session.terminal === primary)
            #expect(session.splitTerminal === split)
            #expect(session.currentCwd == "/live-left")
            #expect(session.splitCwd == "/live-right")
            #expect(!session.splitFocused)
        }
        #expect(fixture.primary.assignedRoles.isEmpty)
    }

    @Test func aTerminalCreatedBeforeItsSplitShowsKeepsItsIDAndLaunchToPromotion() throws {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/a"))
        let (primary, split) = (session.paneIdentity, UUID())
        session.createSplitTerminal(id: split, initialCwd: "/split", initialCommand: "lazygit", commandWait: true)
        let block = try #require(session.splitTerminal)
        #expect(block.id == split)
        #expect(!session.hasSplit)
        #expect(store.swapPanes(session.id) == .noSplit)

        store.setSplitVisibility(session.id, shown: true)
        #expect(session.splitPaneIdentity == split)
        @MainActor final class Seen { var identity: UUID? }
        let seen = Seen()
        withObservationTracking { _ = session.splitTitle } onChange: {
            MainActor.assumeIsolated { seen.identity = session.paneIdentity }
        }
        #expect(store.swapPanes(session.id, allowingUnrealized: true) == nil)
        #expect(seen.identity == split)
        #expect(session.terminal === block)
        #expect(session.paneIdentity == split)
        #expect(session.currentCwd == "/split")
        #expect(session.initialCommand == "lazygit")
        #expect(session.commandWait)
        #expect(session.splitPaneIdentity == primary)

        store.promoteSplit(session)
        #expect(session.paneIdentity == primary)
        #expect(session.initialCommand == nil)
        #expect(session.splitTerminal == nil)
    }

    @Test func aLaunchCommandSetBeforeTheSplitShowsReachesItsTerminal() throws {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/a"))

        session.splitInitialCommand = "ssh split-host"
        session.splitCommandWait = true
        let identity = try #require(session.splitPaneIdentity)
        #expect(!session.hasSplit)
        #expect(!session.isSplit)

        store.setSplitVisibility(session.id, shown: true)

        #expect(session.splitPaneIdentity == identity)
        #expect(session.splitInitialCommand == "ssh split-host")
        #expect(session.splitCommandWait)
    }

    @Test(arguments: [true, false]) func theRootOutlivesASplitWhoseChildrenKeepTheirTerminals(closesPrimary: Bool) throws {
        final class Events: @unchecked Sendable { var visibility: [String?] = [] }
        let events = Events()
        let store = makeStore { if $0.kind == .paneSplit { events.visibility.append($0.payload.status) } }
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/a"))
        let (root, primary) = (session.root, session.terminal)
        let primarySurface = SpySurface(paneToken: primary.id.uuidString)
        session.surface = primarySurface
        func panes() -> [String?] {
            let node = store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
            return ["left", "right"].map { kind in node?.surfaces?.first { $0.kind == kind }?.paneID }
        }
        store.setSplitVisibility(session.id, shown: true, axis: .topBottom)
        let split = try #require(session.splitTerminal)
        let splitSurface = SpySurface(paneToken: split.id.uuidString)
        session.splitSurface = splitSurface
        let children = try #require(root.split)
        let (first, second) = (children.first, children.second)
        #expect(session.splitAxis == .topBottom)
        #expect(session.splitFocused)

        store.setSplitVisibility(session.id, shown: false)
        #expect(root.split === children)
        #expect(panes() == [primary.id.uuidString, split.id.uuidString])
        #expect(session.paneRole(forToken: split.id.uuidString) == .right)
        store.setSplitVisibility(session.id, shown: true)
        #expect(store.swapPanes(session.id) == nil)
        #expect(children.first === second)
        #expect(children.second === first)
        #expect(first.terminal === primary)
        #expect(second.terminal === split)
        #expect(panes() == [split.id.uuidString, primary.id.uuidString])
        #expect(session.paneRole(forToken: split.id.uuidString) == .left)
        #expect(session.paneRole(forToken: primary.id.uuidString) == .right)
        #expect([session.id, first.id, second.id].allSatisfy { session.paneRole(forToken: $0.uuidString) == nil })

        #expect(store.closePane(session.id, identity: closesPrimary ? split.id : primary.id))
        #expect(session.root === root)
        #expect(root.id == session.id)
        #expect(root.split == nil)
        let (survivor, closed) = closesPrimary ? (primary, split) : (split, primary)
        #expect(session.terminal === survivor)
        #expect(session.surface === (closesPrimary ? primarySurface : splitSurface))
        #expect(panes() == [survivor.id.uuidString, nil])
        #expect(session.paneRole(forToken: survivor.id.uuidString) == .left)
        #expect(session.paneAddress(token: closed.id.uuidString, pane: nil) == .unknownToken(closed.id.uuidString))
        #expect([primarySurface, splitSurface].map(\.teardownCount) == (closesPrimary ? [0, 1] : [1, 0]))
        #expect(events.visibility == ["shown", "hidden", "shown", "hidden"])
        let node = store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
        #expect(node?.hasSplit == nil)
        #expect(node?.split == false)
    }

    @Test func aPreparedSplitIsNoPaneUntilShown() throws {
        let store = makeStore()
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/a"))
        session.createSplitTerminal(initialCwd: "/staged", initialCommand: "lazygit", commandWait: true)
        session.splitRestoreCommand = "vim"
        let prepared = try #require(session.splitPaneIdentity)

        let saved = store.snapshot().workspaces.flatMap(\.sessions).first { $0.id == session.id }
        #expect(saved?.splitPaneIdentity == nil)
        #expect(saved?.splitCwd == nil)
        #expect(saved?.splitInitialCommand == nil)
        #expect(saved?.splitCommandWait == nil)
        #expect(saved?.splitRestoreCommand == nil)
        let node = store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }
        #expect(node?.splitCommandWait == nil)
        #expect(node?.splitRestoreCommand == nil)
        #expect(session.paneRole(forToken: prepared.uuidString) == nil)
        #expect(session.paneRole(forIdentity: prepared) == nil)
        #expect(store.forwardedClickPane(session.id, pane: prepared) == nil)
        #expect(!store.setRestoreCommand("top", pane: .right, forSession: session.id))
        #expect(!store.closePane(session.id, identity: prepared))
        #expect(session.locallyManagedPaneIdentities.contains(prepared))

        session.splitInitialCommand = nil
        #expect(session.splitPaneIdentity == prepared)
        store.closeSplit(session.id)
        #expect(session.splitPaneIdentity == nil)
        store.setSplitVisibility(session.id, shown: true)
        #expect(session.splitPaneIdentity != prepared)
        #expect(session.splitRestoreCommand == nil)
    }

    @Test func aLateReportOrAClearedValueCreatesNoSplit() {
        let session = Session(initialCwd: "/a")

        session.splitCwd = "/gone"
        session.splitTitle = "gone"
        session.splitInitialCommand = nil
        session.splitCommandWait = false

        #expect(session.splitTerminal == nil)
        #expect(session.splitCwd == nil)
    }

    @Test func declaringASplitGivesItOneLastingID() throws {
        let session = Session(initialCwd: "/a")
        session.hasSplit = true
        let id = try #require(session.splitPaneIdentity)
        session.hasSplit = true
        #expect(session.splitPaneIdentity == id)
        #expect(id != session.paneIdentity)
    }

    // ownership was once a value comparison, which a swap's rewrite of the pane tag defeated
    @Test func aSwapOnTheViewerDoesNotStrandAMirroredStatusAtDisconnect() throws {
        let fixture = makeSeededSession()
        let session = fixture.session
        let remoteRight = UUID()
        let split = try #require(session.splitPaneIdentity)
        fixture.store.bindRemote(RemoteBinding(remoteSessionID: "s1",
                                               daemonsByLocalPane: [split: ZmxSupport.daemonName(for: remoteRight)],
                                               presentationVersion: 1), forSession: session.id)
        fixture.store.setRemoteConnection(.connected, forSession: session.id)
        fixture.store.applyRemoteStatus(PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil,
                                                           pane: .identity(remoteRight), changedAt: nil),
                                        forSession: session.id)

        #expect(fixture.store.swapPanes(session.id) == nil)
        fixture.store.setRemoteConnection(.connecting, forSession: session.id)

        #expect(session.agentIndicator.status == .idle)
    }
}
