import Foundation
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
        session.surface = primary
        session.splitSurface = split
        session.paneIdentity = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        session.splitPaneIdentity = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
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

        #expect(fixture.store.swapPanes(session.id) == nil)

        #expect(session.surface === fixture.split)
        #expect(session.splitSurface === fixture.primary)
        #expect(session.paneIdentity == UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        #expect(session.splitPaneIdentity == UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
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

        #expect(fixture.store.swapPanes(fixture.session.id) == nil)
        let persisted = fixture.store.snapshot().workspaces[0].sessions[0]
        let restoredStore = makeStore()
        restoredStore.restore(from: Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "work", sessions: [persisted]),
        ]))
        let restored = try #require(restoredStore.workspaces[0].sessions.first)

        #expect(!restored.isSplit)
        #expect(restored.hasSplit)
        #expect(restored.paneIdentity == UUID(uuidString: "22222222-2222-2222-2222-222222222222"))
        #expect(restored.splitPaneIdentity == UUID(uuidString: "11111111-1111-1111-1111-111111111111"))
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
