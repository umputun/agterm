import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerAskTests: XCTestCase {
    func testTargetedTerminalAskOpensOnBackgroundSessionWithoutSelectingIt() throws {
        let store = try XCTUnwrap(library.activeStore)
        let selectedID = try XCTUnwrap(store.selectedSessionID)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let background = try XCTUnwrap(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        configureSplit(background)
        store.selectSession(selectedID)
        for pane: OverlayPane? in [nil, .right] {
            let ask = makeTerminalAsk()
            XCTAssertEqual(open(ask, target: background.id.uuidString, placement: ControlAskPlacement(pane: pane)),
                           ControlResponse(ok: true, result: ControlResult(id: ask.id, pane: pane?.rawValue)))
            XCTAssertEqual(store.selectedSessionID, selectedID)
            XCTAssertEqual(background.askPending, ask)
            XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask?.result, .pending)
            let tree = try XCTUnwrap(server.controlTree(window: nil).result?.tree)
            XCTAssertNil(tree.askPending)
            XCTAssertEqual(tree.workspaces.flatMap(\.sessions).first { $0.id == background.id.uuidString }?.ask,
                           ControlSessionAsk(id: ask.id, pane: pane?.rawValue))
            let input = SessionAskInput(session: background, store: store, actions: actions, windowID: windowID,
                                        askID: ask.id, frame: CGRect(x: 0, y: 0, width: 300, height: 200))
            XCTAssertFalse(input.visible)
            XCTAssertTrue(server.cancelAsk(ask.id, window: nil).ok)
        }
        background.isSplit = false
        background.splitFocused = false
        XCTAssertEqual(open(makeTerminalAsk(), target: background.id.uuidString, placement: ControlAskPlacement(pane: .right)),
                       ControlResponse(ok: false, error: PaneOverlayError.paneNotVisible))
    }

    func testTerminalOpenUsesSelectedSessionAndPaneWithoutWindowController() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let windowID = try XCTUnwrap(library.activeWindowID)
        configureSplit(session)
        let ask = makeTerminalAsk()
        XCTAssertEqual(open(ask, placement: ControlAskPlacement(pane: .right)),
                       ControlResponse(ok: true, result: ControlResult(id: ask.id, pane: "right")))
        XCTAssertEqual(session.askPending, ask)
        XCTAssertEqual(session.askPaneIdentity, session.splitPaneIdentity)
        XCTAssertEqual(AskRegistry.shared.owner(for: ask.id), .session(session.id, window: windowID))
        let tree = try XCTUnwrap(server.controlTree(window: nil).result?.tree)
        XCTAssertNil(tree.askPending)
        XCTAssertEqual(tree.workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }?.ask,
                       ControlSessionAsk(id: ask.id, pane: "right"))
        XCTAssertEqual(open(makeTerminalAsk()), ControlResponse(ok: false, error: "ask already pending"))
    }

    func testTerminalAskCoexistsWithGUIAskAndPickWithoutClosingPalette() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let controller = register(windowID)
        let gui = makeAsk()
        XCTAssertTrue(open(gui).ok)
        let terminal = makeTerminalAsk()
        XCTAssertTrue(open(terminal).ok)
        XCTAssertEqual(controller.pendingAsk?.id, gui.id)
        XCTAssertEqual(session.askPending?.id, terminal.id)
        XCTAssertTrue(server.cancelAsk(gui.id, window: nil).ok)
        XCTAssertTrue(controller.open(PendingPick(id: "picker", items: [ControlPickItem(id: "one", label: "One")])))
        XCTAssertTrue(server.cancelAsk(terminal.id, window: nil).ok)
        let palette = PaletteController()
        actions.palette = palette
        palette.open(.actions)
        XCTAssertTrue(open(makeTerminalAsk()).ok)
        XCTAssertEqual(palette.mode, .actions)
        XCTAssertNotNil(controller.pending)
        XCTAssertNotNil(session.askPending)
    }

    func testTerminalResultsKeepWindowScopeAcrossSelectionAndWindowClose() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let store = try XCTUnwrap(library.activeStore)
        let first = makeTerminalAsk()
        XCTAssertTrue(open(first).ok)
        let secondSession = try XCTUnwrap(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        store.selectSession(secondSession.id)
        let second = makeTerminalAsk()
        XCTAssertTrue(open(second).ok)
        let otherID = library.newWindow(name: "other").id
        for ask in [first, second] {
            XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask?.result, .pending)
            XCTAssertFalse(server.askResult(ask.id, window: otherID.uuidString).ok)
            XCTAssertFalse(server.cancelAsk(ask.id, window: otherID.uuidString).ok)
        }
        XCTAssertTrue(server.cancelAsk(first.id, window: windowID.uuidString).ok)
        library.closeWindow(windowID)
        for ask in [first, second] {
            XCTAssertEqual(server.askResult(ask.id, window: windowID.uuidString).result?.ask?.result, .cancelled)
            XCTAssertFalse(server.askResult(ask.id, window: otherID.uuidString).ok)
            XCTAssertFalse(server.cancelAsk(ask.id, window: otherID.uuidString).ok)
            XCTAssertTrue(server.cancelAsk(ask.id, window: windowID.uuidString).ok)
        }
        library.removeWindow(windowID)
        XCTAssertEqual(server.askResult(second.id, window: nil).result?.ask?.result, .cancelled)
    }

    func testTerminalOpenUnderZoomAndDashboardKeepsPendingSessionState() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        _ = register(windowID)
        let zoom = TerminalZoomController()
        TerminalZoomRegistry.shared.register(windowID, controller: zoom)
        zoom.set(.on, target: .session(session.id, .primary))
        let first = makeTerminalAsk()
        XCTAssertTrue(open(first, target: session.id.uuidString).ok)
        XCTAssertEqual(server.askResult(first.id, window: nil).result?.ask?.result, .pending)
        XCTAssertTrue(server.cancelAsk(first.id, window: nil).ok)
        zoom.clear()
        let dashboard = DashboardController()
        DashboardControllerRegistry.shared.register(windowID, controller: dashboard)
        dashboard.open(members: [DashboardMember(session: session.id, surface: .primary)])
        let second = makeTerminalAsk()
        XCTAssertTrue(open(second, target: session.id.uuidString).ok)
        XCTAssertEqual(session.askPending?.id, second.id)
        XCTAssertTrue(dashboard.isOpen)
    }

    func testTerminationCancelsTerminalAskWithoutARegisteredWindowController() {
        let ask = makeTerminalAsk()
        XCTAssertTrue(open(ask).ok)
        library.isTerminating = true
        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)
        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask?.result, .cancelled)
        XCTAssertNil(library.activeStore?.activeSession?.askPending)
    }

    private func makeTerminalAsk() -> PendingAsk {
        PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
    }

    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var server: ControlServer!
    private var registeredIDs: Set<UUID> = []
    private var windows: [UUID: NSWindow] = [:]

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-ask-\(UUID().uuidString)")
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
            let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
            server = ControlServer(library: library, actions: actions, settingsModel: settings,
                                   identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                                   socketPath: stateDir.appendingPathComponent("control.sock").path)
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            actions.cancelAllPendingModals()
            for id in registeredIDs {
                PickRegistry.shared.unregister(id)
                TerminalZoomRegistry.shared.unregister(id)
                DashboardControllerRegistry.shared.unregister(id)
            }
            for (id, window) in windows {
                WindowRegistry.shared.unregister(id)
                window.close()
            }
            registeredIDs.removeAll()
            windows.removeAll()
            server = nil
            actions = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testOpenWithoutRegisteredControllerFails() {
        XCTAssertEqual(open(makeAsk()), ControlResponse(ok: false, error: "no ask surface"))
    }

    func testUnanchoredOpenReservesTheWindowAndClosesItsPalette() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let palette = PaletteController()
        palette.open(.actions)
        actions.palette = palette
        let ask = makeAsk()

        XCTAssertEqual(open(ask), ControlResponse(ok: true, result: ControlResult(id: ask.id)))
        XCTAssertEqual(controller.pendingAsk, ask)
        XCTAssertNil(controller.pendingAsk?.anchor)
        XCTAssertNil(palette.mode)
        XCTAssertEqual(server.controlTree(window: nil).result?.tree?.askPending, ask.id)
        XCTAssertNil(server.controlTree(window: nil).result?.tree?.pickPending)
    }

    func testSessionTargetPinsOwnerAcrossFrontmostWindowChange() throws {
        let ownerID = try XCTUnwrap(library.activeWindowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let controller = register(ownerID)
        let frontmostID = library.newWindow(name: "frontmost").id
        let palette = PaletteController()
        palette.open(.actions)
        actions.palette = palette
        let ask = makeAsk()

        XCTAssertEqual(open(ask, target: session.id.uuidString), ControlResponse(ok: true, result: ControlResult(id: ask.id)))
        XCTAssertEqual(controller.pendingAsk?.anchor, AskAnchor(sessionID: session.id))
        XCTAssertEqual(library.activeWindowID, frontmostID)
        XCTAssertEqual(palette.mode, .actions)
        XCTAssertEqual(server.controlTree(window: ownerID.uuidString).result?.tree?.askPending, ask.id)
        XCTAssertNil(server.controlTree(window: frontmostID.uuidString).result?.tree?.askPending)
    }

    func testFollowRaisesOwnerAndClosesPalette() throws {
        let ownerID = try XCTUnwrap(library.activeWindowID)
        _ = register(ownerID)
        _ = library.newWindow(name: "frontmost")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows[ownerID] = window
        WindowRegistry.shared.register(ownerID, window: window)
        let palette = PaletteController()
        palette.open(.sessions)
        actions.palette = palette

        XCTAssertTrue(open(makeAsk(), window: ownerID.uuidString, follow: true).ok)
        XCTAssertEqual(library.frontmostWindowID, ownerID)
        XCTAssertTrue(window.isVisible)
        XCTAssertNil(palette.mode)
    }

    func testHiddenSessionRejectsWithoutSelectingIt() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let store = try XCTUnwrap(library.activeStore)
        let hidden = try XCTUnwrap(store.activeSession)
        let workspace = try XCTUnwrap(store.workspaces.first)
        let selected = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        let controller = register(windowID)

        XCTAssertEqual(open(makeAsk(), target: hidden.id.uuidString),
                       ControlResponse(ok: false, error: "session not visible"))
        XCTAssertEqual(store.selectedSessionID, selected.id)
        XCTAssertNil(controller.pendingAsk)
    }

    func testPaneTokenOverridesRoleAndCapturesStableIdentity() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        configureSplit(session)
        let ask = makeAsk()
        let response = open(ask, target: session.id.uuidString,
                            placement: ControlAskPlacement(pane: .left, paneID: "right-token"))

        XCTAssertEqual(response, ControlResponse(ok: true, result: ControlResult(id: ask.id, pane: "right")))
        XCTAssertEqual(controller.pendingAsk?.anchor,
                       AskAnchor(sessionID: session.id, pane: .right, paneIdentity: session.splitPaneIdentity))
        XCTAssertEqual(controller.pendingAsk?.title, ask.title)
        XCTAssertEqual(controller.pendingAsk?.message, ask.message)
        XCTAssertEqual(controller.pendingAsk?.buttons, ask.buttons)
        XCTAssertEqual(controller.pendingAsk?.defaultID, ask.defaultID)
        XCTAssertEqual(controller.pendingAsk?.style, .gui)
        XCTAssertEqual(controller.pendingAsk?.align, .left)
        XCTAssertEqual(controller.pendingAsk?.width, 50)
        XCTAssertEqual(controller.pendingAsk?.destructiveID, ask.destructiveID)
    }

    func testHiddenPaneRejectsButVisibleMaximizedPaneOpens() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        configureSplit(session)
        session.isSplit = false
        session.splitFocused = false
        let placement = ControlAskPlacement(pane: .right)

        XCTAssertEqual(open(makeAsk(), target: session.id.uuidString, placement: placement),
                       ControlResponse(ok: false, error: "pane not visible"))
        XCTAssertNil(controller.pendingAsk)
        session.splitFocused = true
        XCTAssertTrue(open(makeAsk(), target: session.id.uuidString, placement: placement).ok)
        XCTAssertEqual(controller.pendingAsk?.anchor?.paneIdentity, session.splitPaneIdentity)
    }

    func testUnknownAndScratchTokensRejectWithoutTakingSlot() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        session.scratchSurface = AskTestSurface(token: "scratch-token")

        XCTAssertEqual(open(makeAsk(), target: session.id.uuidString, placement: ControlAskPlacement(paneID: "missing")),
                       ControlResponse(ok: false, error: "unknown pane id: missing"))
        XCTAssertEqual(open(makeAsk(), target: session.id.uuidString, placement: ControlAskPlacement(paneID: "scratch-token")),
                       ControlResponse(ok: false, error: "ask pane must be left or right"))
        XCTAssertNil(controller.pendingAsk)
    }

    func testUnresolvedTokenUsesExplicitRoleFallback() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let ask = makeAsk()

        XCTAssertEqual(open(ask, target: session.id.uuidString, placement: ControlAskPlacement(pane: .left, paneID: "old")),
                       ControlResponse(ok: true, result: ControlResult(id: ask.id, pane: "left")))
        XCTAssertEqual(controller.pendingAsk?.anchor?.paneIdentity, session.paneIdentity)
    }

    func testAnchoredOpenRejectsZoomWhileUnanchoredOpenRemainsAvailable() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        _ = register(windowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let zoom = TerminalZoomController()
        TerminalZoomRegistry.shared.register(windowID, controller: zoom)
        zoom.set(.on, target: .session(session.id, .primary))

        XCTAssertEqual(open(makeAsk(), target: session.id.uuidString),
                       ControlResponse(ok: false, error: "session not visible"))
        XCTAssertTrue(open(makeAsk()).ok)
        XCTAssertEqual(zoom.target, .session(session.id, .primary))
    }

    func testAnchoredOpenRejectsDashboardWhileUnanchoredOpenRemainsAvailable() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        _ = register(windowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let dashboard = DashboardController()
        DashboardControllerRegistry.shared.register(windowID, controller: dashboard)
        dashboard.open(members: [DashboardMember(session: session.id, surface: .primary)])

        XCTAssertEqual(open(makeAsk(), target: session.id.uuidString),
                       ControlResponse(ok: false, error: "session not visible"))
        XCTAssertTrue(open(makeAsk()).ok)
        XCTAssertTrue(dashboard.isOpen)
    }

    func testOpenRejectsEitherExistingModalOwner() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let pick = PendingPick(id: "pick", items: [ControlPickItem(id: "one", label: "One")])
        XCTAssertTrue(controller.open(pick))
        XCTAssertEqual(open(makeAsk()), ControlResponse(ok: false, error: "pick already pending"))
        XCTAssertEqual(controller.pending, pick)
        controller.cancel()
        let ask = makeAsk()
        XCTAssertTrue(open(ask).ok)
        XCTAssertEqual(open(makeAsk()), ControlResponse(ok: false, error: "ask already pending"))
        XCTAssertEqual(controller.pendingAsk?.id, ask.id)
    }

    func testResultsAndCancellationFollowIDAndRejectWindowMismatch() throws {
        let ownerID = try XCTUnwrap(library.activeWindowID)
        let owner = register(ownerID)
        let ask = makeAsk()
        XCTAssertTrue(open(ask).ok)
        let otherID = library.newWindow(name: "other").id
        _ = register(otherID)

        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask, ControlAskResult(result: .pending))
        XCTAssertEqual(server.askResult(ask.id, window: otherID.uuidString),
                       ControlResponse(ok: false, error: "unknown ask: \(ask.id)"))
        XCTAssertFalse(server.cancelAsk(ask.id, window: otherID.uuidString).ok)
        XCTAssertEqual(owner.pendingAsk?.id, ask.id)
        XCTAssertTrue(server.cancelAsk(ask.id, window: nil).ok)
        XCTAssertEqual(server.askResult(ask.id, window: ownerID.uuidString).result?.ask, ControlAskResult(result: .cancelled))
        XCTAssertTrue(server.cancelAsk(ask.id, window: ownerID.uuidString).ok)
        XCTAssertNil(server.controlTree(window: ownerID.uuidString).result?.tree?.askPending)
        XCTAssertFalse(server.askResult("unknown", window: nil).ok)
        XCTAssertFalse(server.cancelAsk("unknown", window: nil).ok)
    }

    func testRetainedResultSurvivesClosingAllWindows() throws {
        let ownerID = try XCTUnwrap(library.activeWindowID)
        _ = register(ownerID)
        let ask = makeAsk()
        XCTAssertTrue(open(ask).ok)
        PickRegistry.shared.unregister(ownerID)
        library.closeWindow(ownerID)

        XCTAssertNil(library.activeStore)
        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask, ControlAskResult(result: .cancelled))
        XCTAssertEqual(server.askResult(ask.id, window: ownerID.uuidString).result?.ask, ControlAskResult(result: .cancelled))
        XCTAssertTrue(server.cancelAsk(ask.id, window: nil).ok)
        XCTAssertTrue(server.cancelAsk(ask.id, window: ownerID.uuidString).ok)
        let otherID = library.newWindow(name: "other").id
        XCTAssertFalse(server.askResult(ask.id, window: otherID.uuidString).ok)
        XCTAssertFalse(server.cancelAsk(ask.id, window: otherID.uuidString).ok)
    }

    func testCancellingAnAnsweredAskLeavesTheNextPendingAskAlone() throws {
        let ownerID = try XCTUnwrap(library.activeWindowID)
        let controller = register(ownerID)
        let first = makeAsk()
        XCTAssertTrue(open(first).ok)
        let answer = ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0)
        controller.resolveAsk(answer)
        let next = makeAsk()
        XCTAssertTrue(open(next).ok)

        XCTAssertTrue(server.cancelAsk(first.id, window: nil).ok)
        XCTAssertEqual(server.askResult(first.id, window: nil).result?.ask, answer)
        XCTAssertEqual(controller.pendingAsk?.id, next.id)
    }

    func testAskBlocksControlCoversAndSearchButAllowsDismissals() async throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        configureSplit(session)
        let controller = register(windowID)
        TerminalZoomRegistry.shared.register(windowID, controller: TerminalZoomController())
        DashboardControllerRegistry.shared.register(windowID, controller: DashboardController())
        let ask = makeAsk()
        XCTAssertTrue(open(ask).ok)
        let blocked = ControlResponse(ok: false, error: "ask pending")

        XCTAssertEqual(server.setQuickTerminal(mode: "show"), blocked)
        XCTAssertEqual(server.setSurfaceZoom(nil, window: windowID.uuidString, mode: .on), blocked)
        XCTAssertEqual(server.setSurfaceZoom(TerminalZoomTarget.session(session.id, .primary).controlID,
                                             window: windowID.uuidString, mode: .on), blocked)
        XCTAssertEqual(server.setDashboard(targets: [session.id.uuidString], window: windowID.uuidString,
                                           close: false, fontMode: .untouched, mru: false), blocked)
        let searchOpen = await server.searchSession(session.id, store: store, text: "needle", to: nil)
        XCTAssertEqual(searchOpen, blocked)
        let searchNext = await server.searchSession(session.id, store: store, text: nil, to: "next")
        XCTAssertEqual(searchNext, blocked)
        let searchClose = await server.searchSession(session.id, store: store, text: nil, to: "close")
        XCTAssertTrue(searchClose.ok)
        XCTAssertTrue(server.setQuickTerminal(mode: "hide").ok)
        XCTAssertTrue(server.setSurfaceZoom(nil, window: windowID.uuidString, mode: .off).ok)
        XCTAssertTrue(server.setDashboard(targets: [], window: windowID.uuidString,
                                          close: true, fontMode: .untouched, mru: false).ok)
        XCTAssertEqual(controller.pendingAsk?.id, ask.id)
    }

    func testCommandWEscapesWithoutClosingSessionOrZoom() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let zoom = TerminalZoomController()
        TerminalZoomRegistry.shared.register(windowID, controller: zoom)
        zoom.set(.on, target: .session(session.id, .primary))
        let ask = makeAsk()
        XCTAssertTrue(open(ask).ok)

        XCTAssertTrue(actions.closeActiveSession())

        XCTAssertEqual(controller.askResult(for: ask.id),
                       ControlAskResult(result: .escaped))
        XCTAssertEqual(zoom.target, .session(session.id, .primary))
        XCTAssertEqual(library.activeStore?.activeSession?.id, session.id)
    }

    func testUnmountedTerminalAskDoesNotInterceptCommandW() throws {
        let sessionID = try XCTUnwrap(library.activeStore?.activeSession?.id)
        let ask = PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
        XCTAssertTrue(open(ask).ok)
        XCTAssertTrue(actions.closeActiveSession())
        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask, ControlAskResult(result: .cancelled))
        XCTAssertNil(library.activeStore?.session(withID: sessionID))
    }

    func testEscapeReleasesTheModalSlot() throws {
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let ask = makeAsk()
        XCTAssertTrue(open(ask).ok)
        XCTAssertTrue(actions.escapePendingAsk(for: windowID))
        XCTAssertEqual(controller.askResult(for: ask.id), ControlAskResult(result: .escaped))
    }

    func testTerminationCancelsBothFamiliesAcrossWindows() throws {
        let ownerID = try XCTUnwrap(library.activeWindowID)
        let controller = register(ownerID)
        let ask = makeAsk()
        XCTAssertTrue(open(ask).ok)
        let otherID = library.newWindow(name: "other").id
        let pick = register(otherID)
        XCTAssertTrue(pick.open(PendingPick(id: "termination-pick", items: [ControlPickItem(id: "one", label: "One")])))
        let counts = library.openCounts()

        NotificationCenter.default.post(name: NSApplication.willTerminateNotification, object: NSApp)

        XCTAssertEqual(controller.askResult(for: ask.id), ControlAskResult(result: .cancelled))
        XCTAssertEqual(pick.result(for: "termination-pick"), ControlPickResult(result: .cancelled))
        XCTAssertEqual(library.openCounts().windows, counts.windows)
        XCTAssertEqual(library.openCounts().sessions, counts.sessions)
    }

    func testAskUsesSharedMenuAndWindowFocusGates() throws {
        let ownerID = try XCTUnwrap(library.activeWindowID)
        _ = register(ownerID)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows[ownerID] = window
        WindowRegistry.shared.register(ownerID, window: window)
        let ask = makeAsk()
        XCTAssertTrue(open(ask).ok)

        XCTAssertFalse(actions.uiActionsEnabled)
        XCTAssertTrue(actions.paletteContext.modalActive)
        XCTAssertTrue(actions.pickActive(for: ownerID))
        XCTAssertTrue(GhosttySurfaceView.pickOwnsFocus(in: window))
        XCTAssertFalse(actions.pickActive(for: UUID()))
        XCTAssertTrue(server.cancelAsk(ask.id, window: nil).ok)
        XCTAssertTrue(actions.uiActionsEnabled)
        XCTAssertFalse(actions.paletteContext.modalActive)
        XCTAssertFalse(GhosttySurfaceView.pickOwnsFocus(in: window))
    }

    func testATerminalAskWithAPresenterIsHandedToItAndNotDrawnHere() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let (sink, _) = try present(session)
        let ask = makeTerminalAsk()

        XCTAssertEqual(open(ask), ControlResponse(ok: true, result: ControlResult(id: ask.id)))

        XCTAssertTrue(session.askPresentedRemotely)
        guard case .askRequest(let request)? = sink.bodies.last else { return XCTFail("no ask.request sent") }
        XCTAssertEqual(request.id, ask.id)
        let input = SessionAskInput(session: session, store: store, actions: actions, windowID: windowID,
                                    askID: ask.id, frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        XCTAssertFalse(input.visible)
        let tree = try XCTUnwrap(server.controlTree(window: nil).result?.tree)
        XCTAssertEqual(tree.workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }?.ask,
                       ControlSessionAsk(id: ask.id, remote: true))
    }

    func testATerminalAskReachesALeadingViewerWhenNobodyHoldsThePresenterRole() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: session.paneIdentity)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:follower:1")), pane: session.paneIdentity)
        server.attachPresentationHub()
        let sink = PresenterSink()
        let id = try server.presentationHub.subscribe(
            session: session.id, hello: PresentationHello(version: 1, kinds: [PresentationHub.leadReportKind], mode: .mirror),
            sink: sink
        ) { PresentationSnapshot(status: nil, hud: nil) }
        server.presentationHub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .leadReport(
            PresentationLeadReport(leaders: [session.paneIdentity]))), from: id)
        let ask = makeTerminalAsk()

        XCTAssertTrue(open(ask).ok)

        XCTAssertTrue(session.askPresentedRemotely)
        XCTAssertTrue(sink.bodies.contains { if case .askRequest = $0 { true } else { false } })
    }

    func testAnAgentAskOnThePaneAPhoneLeadsIsHeldAndNeverDrawn() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        configureSplit(session)
        let right = try XCTUnwrap(session.splitPaneIdentity)
        let (sink, _) = try phone(on: session, leading: [right])
        library.activeStore?.mayHoldQuestion = { _, _ in true }
        let ask = makeTerminalAsk()

        let reply = openAgent(ask, in: session, pane: right)

        XCTAssertEqual(reply.result?.id, ask.id)
        XCTAssertNotNil(reply.result?.token)
        XCTAssertEqual(server.heldQuestions?.held.map(\.ask.id), [ask.id])
        XCTAssertNil(session.askPending)
        XCTAssertFalse(session.askPresentedRemotely)
        XCTAssertFalse(sink.bodies.contains { if case .askRequest = $0 { true } else { false } })
        XCTAssertEqual(openAgent(makeTerminalAsk(), in: session, pane: right, token: "forged"),
                       ControlResponse(ok: false, error: "not presented"))
    }

    func testTheHoldSweepRunsOnlyWhileAQuestionIsHeld() async throws {
        server.attachPresentationHub()
        XCTAssertNil(server.heldQuestionSweep)

        for round in 0..<2 {
            let ask = makeTerminalAsk()
            server.heldBook.hold(ask, session: UUID(), pane: UUID(), window: UUID())
            let sweep = try XCTUnwrap(server.heldQuestionSweep, "round \(round)")
            server.heldBook.cancel(ask.id)
            await sweep.value
            XCTAssertNil(server.heldQuestionSweep, "round \(round)")
        }
    }

    func testAViewerLearnsTheHeldPaneAndItsHandBackReturnsTheQuestion() throws {
        server.attachPresentationHub()
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let sink = PresenterSink()
        let hello = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror)
        let viewer = try server.presentationHub.subscribe(session: session.id, hello: hello, sink: sink) {
            PresentationSnapshot(status: nil, hud: nil)
        }
        defer { server.presentationHub.unsubscribe(viewer) }
        let ask = makeTerminalAsk()

        server.heldBook.hold(ask, session: session.id, pane: session.paneIdentity, window: UUID())
        XCTAssertEqual(sink.bodies.last, .heldPanes(PresentationHeldPanes([session.paneIdentity])))
        server.presentationHub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .handBack(
            PresentationHandBack(pane: session.paneIdentity))), from: viewer)

        XCTAssertTrue(server.heldBook.held.isEmpty)
        XCTAssertEqual(server.heldBook.result(ask.id)?.result.result, .cancelled)
        XCTAssertEqual(sink.bodies.last, .heldPanes(PresentationHeldPanes([])))
    }

    func testAHoldNeedsAPairedPhoneAndAWindowThePhoneListServes() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        server.macActivity = { MacActivity(displayAsleep: false, screenLocked: true, idleSeconds: 0) }
        server.phonePaired = { true }
        server.originLiveActive = { true }
        XCTAssertTrue(server.mayHoldQuestion(session, pane: session.paneIdentity))

        server.originLiveActive = { false }
        XCTAssertFalse(server.mayHoldQuestion(session, pane: session.paneIdentity))
        server.originLiveActive = { true }
        server.phonePaired = { false }
        XCTAssertFalse(server.mayHoldQuestion(session, pane: session.paneIdentity))
    }

    func testNoHoldWhileAnyMacIsInUseWhicheverSessionItShows() throws {
        server.attachPresentationHub()
        let store = try XCTUnwrap(library.activeStore)
        let hidden = try XCTUnwrap(store.addSession(toWorkspace: store.addWorkspace(name: "hold").id, cwd: "/tmp"))
        var activity = MacActivity(displayAsleep: false, screenLocked: false, idleSeconds: 0)
        server.macActivity = { activity }
        server.phonePaired = { true }
        server.originLiveActive = { true }
        XCTAssertFalse(server.mayHoldQuestion(hidden, pane: hidden.paneIdentity))

        activity = MacActivity(displayAsleep: true, screenLocked: false, idleSeconds: 0)
        XCTAssertTrue(server.mayHoldQuestion(hidden, pane: hidden.paneIdentity))

        let sink = PresenterSink()
        let hello = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror)
        let viewer = try server.presentationHub.subscribe(session: hidden.id, hello: hello, sink: sink) {
            PresentationSnapshot(status: nil, hud: nil)
        }
        defer { server.presentationHub.unsubscribe(viewer) }
        let report = PresentationViewReport(panes: [], inUse: true)
        server.presentationHub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .viewReport(report)), from: viewer)
        XCTAssertFalse(server.mayHoldQuestion(hidden, pane: hidden.paneIdentity))
    }

    func testTheSweepHandsBackAHoldOnceTheMacIsInUse() throws {
        let store = try XCTUnwrap(library.activeStore)
        let hidden = try XCTUnwrap(store.addSession(toWorkspace: store.addWorkspace(name: "hold").id, cwd: "/tmp"))
        let windowID = try XCTUnwrap(library.activeWindowID)
        var locked = true
        server.macActivity = { MacActivity(displayAsleep: false, screenLocked: locked, idleSeconds: 0) }
        server.phonePaired = { true }
        server.originLiveActive = { true }
        let ask = makeTerminalAsk()
        server.heldBook.hold(ask, session: hidden.id, pane: hidden.paneIdentity, window: windowID)
        defer { server.heldBook.held.forEach { server.heldBook.cancel($0.ask.id) } }

        server.sweepHeldQuestions()
        XCTAssertEqual(server.heldBook.held.map(\.ask.id), [ask.id])
        locked = false
        server.sweepHeldQuestions()
        XCTAssertTrue(server.heldBook.held.isEmpty)
        XCTAssertEqual(server.heldBook.result(ask.id)?.result.result, .cancelled)
    }

    func testTheSweepHandsBackAHoldOnceItsSessionItsWindowOrEveryPhoneIsGone() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let windowID = try XCTUnwrap(library.activeWindowID)
        server.macActivity = { MacActivity(displayAsleep: false, screenLocked: true, idleSeconds: 0) }
        server.phonePaired = { true }
        server.originLiveActive = { true }
        let kept = makeTerminalAsk()
        let orphan = makeTerminalAsk()
        server.heldBook.hold(kept, session: session.id, pane: session.paneIdentity, window: windowID)
        server.heldBook.hold(orphan, session: UUID(), pane: UUID(), window: windowID)
        defer { server.heldBook.held.forEach { server.heldBook.cancel($0.ask.id) } }

        server.sweepHeldQuestions()
        XCTAssertEqual(server.heldBook.held.map(\.ask.id), [kept.id])
        XCTAssertEqual(server.heldBook.result(orphan.id)?.result.result, .cancelled)

        server.originLiveActive = { false }
        server.sweepHeldQuestions()
        XCTAssertTrue(server.heldBook.held.isEmpty)
        XCTAssertEqual(server.heldBook.result(kept.id)?.result.result, .cancelled)

        server.originLiveActive = { true }
        let next = makeTerminalAsk()
        server.heldBook.hold(next, session: session.id, pane: session.paneIdentity, window: windowID)
        server.sweepHeldQuestions()
        XCTAssertEqual(server.heldBook.held.map(\.ask.id), [next.id])
        server.phonePaired = { false }
        server.sweepHeldQuestions()
        XCTAssertTrue(server.heldBook.held.isEmpty)
        XCTAssertEqual(server.heldBook.result(next.id)?.result.result, .cancelled)
    }

    func testTheQuestionHooksSequenceAlertsAPaneNobodyViewsOnceAndAViewedPaneNever() throws {
        server.attachPresentationHub()
        let store = try XCTUnwrap(library.activeStore)
        let viewed = try XCTUnwrap(store.activeSession)
        let hidden = try XCTUnwrap(store.addSession(toWorkspace: store.addWorkspace(name: "push").id, cwd: "/tmp"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mac-push-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let key = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI="
        let phones = AuthorizedPhones(file: dir.appendingPathComponent("authorized_keys"))
        try Data("restrict,pty \(key) agterm-phone:\(UUID().uuidString.lowercased()):2026-12-05:Pocket\n".utf8).write(to: phones.file)
        let book = PhonePushBook(stateDirectory: dir.path)
        try book.set("reg_1", for: try PhoneKey.parse(key), phones: phones)
        let sent = SentAlerts()
        server.macActivity = { MacActivity(displayAsleep: false, screenLocked: true, idleSeconds: 0) }
        store.phonePush = server.wired(PhonePush(book: book, phones: phones, hostName: "studio", send: { sent.add($0) }))
        store.mayHoldQuestion = { session, _ in session.id == hidden.id }

        store.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: viewed.id)
        let ask = makeTerminalAsk()
        XCTAssertNotNil(openAgent(ask, in: hidden, pane: hidden.paneIdentity).result?.token)
        store.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: hidden.id)

        waitUntil("one alert sent") { !sent.alerts.isEmpty }
        drainMainQueue()
        let alerts = sent.alerts
        XCTAssertEqual(alerts.map(\.session), [hidden.id.uuidString.lowercased()])
        XCTAssertEqual(alerts.first?.question, ask.id)
        XCTAssertEqual(alerts.first?.window, library.windowID(forSession: hidden.id)?.uuidString.lowercased())
    }

    func testOnlyAnAttachedMacReportingThePaneInViewSilencesThePhone() throws {
        server.attachPresentationHub()
        let store = try XCTUnwrap(library.activeStore)
        let workspace = store.addWorkspace(name: "push").id
        let watched = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        let idle = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: "/tmp"))
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mac-push-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let key = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI="
        let phones = AuthorizedPhones(file: dir.appendingPathComponent("authorized_keys"))
        try Data("restrict,pty \(key) agterm-phone:\(UUID().uuidString.lowercased()):2026-12-05:Pocket\n".utf8).write(to: phones.file)
        let book = PhonePushBook(stateDirectory: dir.path)
        try book.set("reg_1", for: try PhoneKey.parse(key), phones: phones)
        let sent = SentAlerts()
        server.macActivity = { MacActivity(displayAsleep: false, screenLocked: true, idleSeconds: 0) }
        let push = server.wired(PhonePush(book: book, phones: phones, hostName: "studio", send: { sent.add($0) }))
        let wiredQuiet = push.paneQuiet
        var judged = 0
        push.paneQuiet = { session, pane in
            let quiet = await wiredQuiet(session, pane)
            judged += 1
            return quiet
        }
        store.phonePush = push
        store.mayHoldQuestion = { _, _ in true }
        let hello = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror)
        var viewers: [PresentationHub.SubscriberID] = []
        for session in [watched, idle] {
            let sink = PresenterSink()
            let viewer = try server.presentationHub.subscribe(session: session.id, hello: hello, sink: sink) {
                PresentationSnapshot(status: nil, hud: nil)
            }
            viewers.append(viewer)
            guard session === watched else { continue }
            let report = PresentationViewReport(panes: [watched.paneIdentity])
            server.presentationHub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .viewReport(report)), from: viewer)
        }
        defer { viewers.forEach { server.presentationHub.unsubscribe($0) } }

        store.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: watched.id)
        store.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: idle.id)

        waitUntil("both panes were judged") { judged == 2 }
        waitUntil("one alert sent") { !sent.alerts.isEmpty }
        drainMainQueue()
        XCTAssertEqual(sent.alerts.map(\.session), [idle.id.uuidString.lowercased()])
    }

    func testTheWiredPushWaitsWhileThisMacOrAnAttachedOneIsInUse() throws {
        server.attachPresentationHub()
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mac-push-\(UUID().uuidString)")
        let push = server.wired(PhonePush(book: PhonePushBook(stateDirectory: dir.path),
                                          phones: AuthorizedPhones(file: dir.appendingPathComponent("authorized_keys")),
                                          hostName: "studio", send: { _ in .sent }))
        var inUse = false
        server.macActivity = { MacActivity(displayAsleep: false, screenLocked: !inUse, idleSeconds: 0) }
        XCTAssertTrue(push.away())
        inUse = true
        XCTAssertFalse(push.away())

        inUse = false
        let sink = PresenterSink()
        let hello = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .mirror)
        let viewer = try server.presentationHub.subscribe(session: session.id, hello: hello, sink: sink) {
            PresentationSnapshot(status: nil, hud: nil)
        }
        defer { server.presentationHub.unsubscribe(viewer) }
        let report = PresentationViewReport(panes: [], inUse: true)
        server.presentationHub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .viewReport(report)), from: viewer)
        XCTAssertFalse(push.away())
    }

    func testAPaneUnderAnotherDevicesLeadCoverIsNotShown() throws {
        let session = Session(initialCwd: "/tmp")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        window.orderFront(nil)
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        window.contentView?.addSubview(view)
        session.surface = view
        defer {
            session.surface = nil
            window.orderOut(nil)
        }
        dispatchEventsUntil("the window is on screen") { window.occlusionState.contains(.visible) }
        XCTAssertTrue(server.paneShown(session, pane: session.paneIdentity))
        let attachment = ZmxLeadAttachment(nonce: "cover", claim: true)
        ZmxLeadBook.shared.begin(attachment, pane: session.paneIdentity)
        defer { ZmxLeadBook.shared.forget(pane: session.paneIdentity) }

        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;cover:follower:1")), pane: session.paneIdentity)

        XCTAssertTrue(ZmxLeadBook.shared.covered(pane: session.paneIdentity))
        XCTAssertFalse(server.paneShown(session, pane: session.paneIdentity))
    }

    func testThePhoneInactivityTimerDecidesWhetherAShownPaneIsInView() {
        let session = Session(initialCwd: "/tmp")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        window.orderFront(nil)
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        window.contentView?.addSubview(view)
        session.surface = view
        defer {
            session.surface = nil
            window.orderOut(nil)
        }
        dispatchEventsUntil("the window is on screen") { window.occlusionState.contains(.visible) }
        var activity = MacActivity(displayAsleep: false, screenLocked: false, idleSeconds: 600)
        server.macActivity = { activity }

        XCTAssertTrue(server.paneViewed(session, pane: session.paneIdentity))
        server.settingsModel.setMacIdleMinutes(5)
        XCTAssertFalse(server.paneViewed(session, pane: session.paneIdentity))
        activity.idleSeconds = 10
        XCTAssertTrue(server.paneViewed(session, pane: session.paneIdentity))
        server.settingsModel.setMacIdleMinutes(nil)
        activity.screenLocked = true
        XCTAssertFalse(server.paneViewed(session, pane: session.paneIdentity))
    }

    func testAPaneInAWindowUnderAnotherWindowIsNotShown() {
        let session = Session(initialCwd: "/tmp")
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 320, height: 200), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        window.orderFront(nil)
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        window.contentView?.addSubview(view)
        session.surface = view
        let cover = NSWindow(contentRect: window.frame.insetBy(dx: -40, dy: -40), styleMask: [.borderless],
                             backing: .buffered, defer: false)
        cover.isReleasedWhenClosed = false
        cover.level = .floating
        cover.backgroundColor = .black
        cover.alphaValue = 1
        defer {
            session.surface = nil
            cover.orderOut(nil)
            window.orderOut(nil)
        }
        dispatchEventsUntil("the window is on screen") { window.occlusionState.contains(.visible) }
        XCTAssertTrue(server.paneShown(session, pane: session.paneIdentity))

        cover.orderFront(nil)
        dispatchEventsUntil("the window is covered") { !window.occlusionState.contains(.visible) }

        XCTAssertTrue(view.showsOnScreen)
        XCTAssertFalse(server.paneShown(session, pane: session.paneIdentity))
        cover.orderOut(nil)
        dispatchEventsUntil("the window is uncovered") { window.occlusionState.contains(.visible) }
        XCTAssertTrue(server.paneShown(session, pane: session.paneIdentity))
    }

    private func follow(_ pane: UUID) throws {
        ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: false), pane: pane)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:follower:1")), pane: pane)
    }

    private func phone(on session: Session, leading panes: [UUID]) throws -> (PresenterSink, PresentationHub.SubscriberID) {
        for pane in [session.paneIdentity] + [session.splitPaneIdentity].compactMap({ $0 }) { try follow(pane) }
        server.attachPresentationHub()
        let sink = PresenterSink()
        let hello = PresentationHello(version: 1, kinds: PresentationHub.phoneKinds, mode: .mirror, device: "iphone")
        let id = try server.presentationHub.subscribe(session: session.id, hello: hello, sink: sink) {
            PresentationSnapshot(status: nil, hud: nil)
        }
        server.presentationHub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .leadReport(
            PresentationLeadReport(leaders: panes))), from: id)
        return (sink, id)
    }

    private func openAgent(_ ask: PendingAsk, in session: Session, pane: UUID, token: String? = nil) -> ControlResponse {
        let role: OverlayPane = pane == session.paneIdentity ? .left : .right
        return server.openAgentAsk(ask, target: session.id.uuidString, window: nil, placement: ControlAskPlacement(pane: role), token: token)
    }

    func testATerminalAskStaysHereWhileThisMacLeadsAPresentedSession() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let (sink, _) = try present(session)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:leader:2")), pane: session.paneIdentity)
        let ask = makeTerminalAsk()

        XCTAssertTrue(open(ask).ok)

        XCTAssertEqual(session.askPending, ask)
        XCTAssertFalse(session.askPresentedRemotely)
        XCTAssertFalse(sink.bodies.contains { if case .askRequest = $0 { true } else { false } })
    }

    func testATargetedGuiAskStaysHereWhileThisMacLeadsAPresentedSession() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let controller = register(try XCTUnwrap(library.activeWindowID))
        let (sink, _) = try present(session)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:leader:2")), pane: session.paneIdentity)
        let ask = makeAsk()

        XCTAssertTrue(open(ask, target: session.id.uuidString).ok)

        XCTAssertEqual(controller.pendingAsk?.id, ask.id)
        XCTAssertFalse(session.askPresentedRemotely)
        XCTAssertFalse(sink.bodies.contains { if case .askRequest = $0 { true } else { false } })
    }

    func testATargetedGuiAskWithAPresenterLeavesTheWindowSlotFree() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let controller = register(try XCTUnwrap(library.activeWindowID))
        try present(session)
        let ask = makeAsk()

        XCTAssertTrue(open(ask, target: session.id.uuidString).ok)

        XCTAssertNil(controller.pendingAsk)
        XCTAssertEqual(session.askPending?.id, ask.id)
        XCTAssertTrue(session.askPresentedRemotely)
    }

    func testAnAnswerFromThePresenterCompletesTheCaller() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let (sink, id) = try present(session)
        let ask = makeTerminalAsk()
        XCTAssertTrue(open(ask).ok)
        guard case .askRequest(let request)? = sink.bodies.last else { return XCTFail("no ask.request sent") }

        server.presentationHub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 1, body: .askResolve(
            PresentationAskAnswer(id: ask.id, owner: request.owner, button: "yes"))), from: id)

        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask,
                       ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0))
    }

    func testACommandClickOnAnAskDrawnOverAHudPanelIsLeftToTheAsk() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let frame = NSRect(x: 0, y: 0, width: 200, height: 120)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.orderOut(nil) }
        let panel = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        panel.frame = frame
        panel.viewOnly = true
        panel.hudBodyFile = NSTemporaryDirectory() + "agterm-hud-\(UUID().uuidString)"
        window.contentView?.addSubview(panel)
        defer { panel.hudBodyFile = nil }
        func click(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 50, y: 50), modifierFlags: .command,
                                             timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                             eventNumber: 0, clickCount: 1, pressure: 1))
        }
        XCTAssertTrue(HudLinkClick.consumes(try click(.leftMouseDown)), "with no ask the panel claims the click")
        XCTAssertTrue(HudLinkClick.consumes(try click(.leftMouseUp)))

        let ask = makeTerminalAsk()
        XCTAssertTrue(open(ask).ok)
        let catcher = AskKeyCatcher.KeyCatcherView(frame: frame)
        catcher.sessionInput = SessionAskInput(session: session, store: store, actions: actions, windowID: windowID,
                                               askID: ask.id, frame: frame)
        window.contentView?.addSubview(catcher)
        defer { catcher.removeFromSuperview() }
        XCTAssertEqual(catcher.sessionInput?.visible, true)

        XCTAssertFalse(HudLinkClick.consumes(try click(.leftMouseDown)))
    }

    func testLosingThePresenterDrawsATerminalAskHere() throws {
        let store = try XCTUnwrap(library.activeStore)
        let session = try XCTUnwrap(store.activeSession)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let (_, id) = try present(session)
        let ask = makeTerminalAsk()
        XCTAssertTrue(open(ask).ok)

        server.presentationHub.unsubscribe(id)
        waitUntil("the ask comes back") { !session.askPresentedRemotely }

        XCTAssertFalse(session.askPresentedRemotely)
        let input = SessionAskInput(session: session, store: store, actions: actions, windowID: windowID,
                                    askID: ask.id, frame: CGRect(x: 0, y: 0, width: 300, height: 200))
        XCTAssertTrue(input.visible)
        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask?.result, .pending)
    }

    func testARefusalFromThePresenterTakesTheAskBack() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let (sink, id) = try present(session)
        let ask = makeTerminalAsk()
        XCTAssertTrue(open(ask).ok)
        guard case .askRequest(let request)? = sink.bodies.last else { return XCTFail("no ask.request sent") }

        server.presentationHub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 1, body: .askRejected(
            PresentationAskRef(id: ask.id, owner: request.owner))), from: id)

        XCTAssertFalse(session.askPresentedRemotely)
        XCTAssertEqual(session.askPending?.id, ask.id)
    }

    func testLosingThePresenterMovesAGuiAskIntoItsVisibleWindowSlot() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let (_, id) = try present(session)
        let ask = makeAsk()
        XCTAssertTrue(open(ask, target: session.id.uuidString).ok)

        server.presentationHub.unsubscribe(id)
        waitUntil("the ask comes back") { controller.pendingAsk != nil }

        XCTAssertEqual(controller.pendingAsk?.id, ask.id)
        XCTAssertEqual(controller.pendingAsk?.anchor, AskAnchor(sessionID: session.id))
        XCTAssertNil(session.askPending)
        XCTAssertEqual(AskRegistry.shared.owner(for: ask.id), .window(windowID))
        XCTAssertTrue(server.cancelAsk(ask.id, window: nil).ok)
        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask, ControlAskResult(result: .cancelled))
    }

    func testAGuiAskWhoseTargetIsHiddenHereEndsPresentationLost() throws {
        let store = try XCTUnwrap(library.activeStore)
        let selectedID = try XCTUnwrap(store.selectedSessionID)
        _ = register(try XCTUnwrap(library.activeWindowID))
        let background = try XCTUnwrap(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        store.selectSession(selectedID)
        let (_, id) = try present(background)
        let ask = makeAsk()
        XCTAssertTrue(open(ask, target: background.id.uuidString).ok)

        server.presentationHub.unsubscribe(id)
        waitUntil("the ask ends") { background.askPending == nil }

        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask,
                       ControlAskResult(result: .cancelled, reason: ControlAskResult.presentationLost))
        XCTAssertNil(background.askPending)
    }

    func testAGuiAskMeetingAnUnrelatedPickEndsPresentationLostAndLeavesThePick() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let controller = register(try XCTUnwrap(library.activeWindowID))
        let (_, id) = try present(session)
        let ask = makeAsk()
        XCTAssertTrue(open(ask, target: session.id.uuidString).ok)
        XCTAssertTrue(controller.open(PendingPick(id: "picker", items: [ControlPickItem(id: "one", label: "One")])))

        server.presentationHub.unsubscribe(id)
        waitUntil("the ask ends") { session.askPending == nil }

        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask,
                       ControlAskResult(result: .cancelled, reason: ControlAskResult.presentationLost))
        XCTAssertEqual(controller.pending?.id, "picker")
    }

    func testTheOriginTakingTheLeadBringsAViewersGuiAskHomeOnceTheModalFrees() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let (sink, _) = try present(session)
        let ask = makeAsk()
        XCTAssertTrue(open(ask, target: session.id.uuidString).ok)
        XCTAssertTrue(controller.open(PendingPick(id: "picker", items: [ControlPickItem(id: "one", label: "One")])))

        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:leader:2")), pane: session.paneIdentity)
        drainMainQueue()

        XCTAssertTrue(session.askPresentedRemotely)
        XCTAssertEqual(controller.pending?.id, "picker")
        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask?.result, .pending)

        controller.cancel()

        waitUntil("the ask comes home") { controller.pendingAsk?.id == ask.id }
        XCTAssertFalse(session.askPresentedRemotely)
        XCTAssertTrue(sink.bodies.contains(.askDismiss(PresentationAskRef(id: ask.id, owner: sink.frames[0].gen))))
        XCTAssertEqual(AskRegistry.shared.owner(for: ask.id), .window(windowID))
        controller.answerAsk(id: ask.id, buttonAt: 0)
        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask?.result, .answered)
    }

    func testAViewersGuiAskTheOriginLeadsComesHomeOnceItsSessionIsSelected() throws {
        let store = try XCTUnwrap(library.activeStore)
        let selectedID = try XCTUnwrap(store.selectedSessionID)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let background = try XCTUnwrap(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        store.selectSession(selectedID)
        let (_, _) = try present(background)
        let ask = makeAsk()
        XCTAssertTrue(open(ask, target: background.id.uuidString).ok)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:leader:2")), pane: background.paneIdentity)
        drainMainQueue()
        XCTAssertTrue(background.askPresentedRemotely)

        store.selectSession(background.id)

        waitUntil("the ask comes home") { controller.pendingAsk?.id == ask.id }
        XCTAssertFalse(background.askPresentedRemotely)
        XCTAssertEqual(ZmxLeadBook.shared.role(pane: background.paneIdentity), .leader)
    }

    func testASessionsAdmissionChangeIsKeptWhenAnotherSessionsPassRunsFirst() throws {
        let store = try XCTUnwrap(library.activeStore)
        let selectedID = try XCTUnwrap(store.selectedSessionID)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let background = try XCTUnwrap(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        store.selectSession(selectedID)
        let (_, _) = try present(background)
        let ask = makeAsk()
        XCTAssertTrue(open(ask, target: background.id.uuidString).ok)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:leader:2")), pane: background.paneIdentity)
        drainMainQueue()
        XCTAssertTrue(background.askPresentedRemotely)

        store.selectSession(background.id)
        server.reconcileOpenWork(forSession: selectedID)

        waitUntil("the ask comes home") { controller.pendingAsk?.id == ask.id }
        XCTAssertFalse(background.askPresentedRemotely)
    }

    func testAViewersGuiAskTheOriginLeadsComesHomeOnceTheDashboardCloses() throws {
        let session = try XCTUnwrap(library.activeStore?.activeSession)
        let windowID = try XCTUnwrap(library.activeWindowID)
        let controller = register(windowID)
        let dashboard = DashboardController()
        DashboardControllerRegistry.shared.register(windowID, controller: dashboard)
        let (_, _) = try present(session)
        let ask = makeAsk()
        XCTAssertTrue(open(ask, target: session.id.uuidString).ok)
        dashboard.open(members: [DashboardMember(session: session.id, surface: .primary)])
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:leader:2")), pane: session.paneIdentity)
        drainMainQueue()
        XCTAssertTrue(session.askPresentedRemotely)

        dashboard.close()

        waitUntil("the ask comes home") { controller.pendingAsk?.id == ask.id }
        XCTAssertFalse(session.askPresentedRemotely)
        XCTAssertEqual(ZmxLeadBook.shared.role(pane: session.paneIdentity), .leader)
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { DispatchQueue.main.async { drained.fulfill() } }
        wait(for: [drained], timeout: 5)
    }

    private func dispatchEventsUntil(_ what: String, _ condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(8)
        while !condition(), Date() < deadline {
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
        }
        XCTAssertTrue(condition(), what)
    }

    private func waitUntil(_ what: String, _ condition: @escaping @MainActor () -> Bool) {
        let met = expectation(description: what)
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(8)
            while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
            met.fulfill()
        }
        wait(for: [met], timeout: 10)
        XCTAssertTrue(condition(), what)
    }

    @discardableResult
    private func present(_ session: Session) throws -> (PresenterSink, PresentationHub.SubscriberID) {
        for pane in [session.paneIdentity] + [session.splitPaneIdentity].compactMap({ $0 }) {
            ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: pane)
            _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:follower:1")), pane: pane)
        }
        server.attachPresentationHub()
        let sink = PresenterSink()
        let id = try server.presentationHub.subscribe(
            session: session.id, hello: PresentationHello(version: 1, kinds: [], mode: .presenter), sink: sink
        ) { PresentationSnapshot(status: nil, hud: nil) }
        server.presentationHub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .presenterAcquire),
                                       from: id)
        XCTAssertEqual(sink.bodies.last, .presenterGranted)
        return (sink, id)
    }

    private func register(_ windowID: UUID) -> PickController {
        let controller = PickController()
        PickRegistry.shared.register(windowID, controller: controller)
        registeredIDs.insert(windowID)
        return controller
    }

    private func configureSplit(_ session: Session) {
        session.hasSplit = true
        session.isSplit = true
        session.splitPaneIdentity = UUID()
        session.surface = AskTestSurface(token: "left-token")
        session.splitSurface = AskTestSurface(token: "right-token")
    }

    private func makeAsk() -> PendingAsk {
        PendingAsk(id: UUID().uuidString, title: "Continue?", message: "Choose an action.", buttons: [
            ControlAskButton(id: "yes", label: "Yes"), ControlAskButton(id: "no", label: "No"),
            ControlAskButton(id: "delete", label: "Delete"),
        ], defaultID: "yes", destructiveID: "delete", style: .gui, align: .left, width: 50)
    }

    private func open(_ ask: PendingAsk, target: String? = nil, window: String? = nil,
                      placement: ControlAskPlacement = ControlAskPlacement(), follow: Bool = false) -> ControlResponse {
        server.openAsk(ask, target: target, window: window, placement: placement, follow: follow)
    }
}

@MainActor
private final class PresenterSink: PresentationSink {
    var frames: [PresentationFrame] = []

    func offer(_ frame: PresentationFrame) -> Bool {
        frames.append(frame)
        return true
    }

    func close(_: PresentationHub.CloseReason) {}

    var bodies: [PresentationFrame.Body] { frames.map(\.body) }
}

@MainActor
private final class AskTestSurface: TerminalSurface {
    let paneToken: String
    let isRealized = true

    init(token: String) { paneToken = token }
    func teardown() {}
    func promoteToPrimaryPane() {}
}

private final class SentAlerts: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [PhonePush.Alert] = []

    func add(_ alert: PhonePush.Alert) -> PhonePush.Answer {
        lock.withLock { stored.append(alert) }
        return .sent
    }

    var alerts: [PhonePush.Alert] { lock.withLock { stored } }
}
