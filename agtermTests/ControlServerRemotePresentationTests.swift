import AppKit
import WebKit
import XCTest
@testable import agterm
@testable import agtermCore

@MainActor
final class ControlServerRemotePresentationTests: XCTestCase {
    private var stateDir: URL!
    private var servers: [ControlServer] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-remote-presentation-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        for server in servers { server.stop() }
        servers.removeAll()
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private func fixture(player: StatusSoundPlayer = .shared, headless: Bool = false) throws
        -> (server: ControlServer, store: AppStore, session: Session) {
        let library = WindowLibrary(directory: stateDir)
        let server = ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
            identity: AppIdentity(version: "9.9.9"),
            statusSoundPlayer: player,
            socketPath: "/tmp/agterm-rp-\(UUID().uuidString.prefix(8)).sock"
        )
        servers.append(server)
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(),
                                                     remoteHost: "buildbox"))
        store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [:], presentationVersion: 1,
                                       originHeadless: headless),
                         forSession: session.id)
        return (server, store, session)
    }

    private func hud(_ message: String, remaining: Double? = nil, generation: Int = 1) -> PresentationHud {
        PresentationHud(spec: HudSpec(message: message, hideAfter: 600), pane: nil, generation: generation,
                        remaining: remaining)
    }

    private func body(of session: Session) -> String {
        (try? String(contentsOfFile: ControlServer.bodyFile(for: session.id), encoding: .utf8)) ?? ""
    }

    func testZmxPresentThroughTheDispatcherAcceptsOnlyALiveBackedSession() async throws {
        let fix = try fixture()
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let session = try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory()))
        let request = ControlRequest(cmd: .zmxPresent, target: session.id.uuidString)

        session.daemonBackedPanes.insert(session.paneIdentity)
        let backed = await ControlDispatcher(actions: fix.server).dispatch(request)
        session.daemonBackedPanes.removeAll()
        let plain = await ControlDispatcher(actions: fix.server).dispatch(request)

        XCTAssertEqual(backed, ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString)))
        XCTAssertEqual(plain, ControlResponse(ok: false, error: "session is not live-backed, so nothing can be attached to it"))
    }

    func testAMirroredHudIsWrittenToThePanelAndMarkedAsTheBridges() throws {
        let fix = try fixture()

        fix.server.showRemoteHud(hud("deploying"), forSession: fix.session.id)

        XCTAssertTrue(fix.session.hudActive)
        XCTAssertTrue(body(of: fix.session).contains("deploying"), "the panel's body is on disk, not only in the model")
        XCTAssertEqual(fix.session.remotePresentation?.hudBridged, true)
    }

    func testAMirroredHudKeepsMarkdownAndFontSizeOnOpenAndUpdate() throws {
        let fix = try fixture()
        let spec = HudSpec(message: "**deploying**", hideAfter: 600, markdown: true, fontSize: 18)

        fix.server.showRemoteHud(PresentationHud(spec: spec, pane: nil, generation: 1, remaining: nil),
                                 forSession: fix.session.id)

        XCTAssertEqual(fix.session.hudSpec?.markdown, true)
        XCTAssertEqual(fix.session.hudSpec?.fontSize, 18)
        XCTAssertEqual(fix.session.hudFontSize, 18)
        XCTAssertTrue(body(of: fix.session).contains("\u{1B}[1mdeploying\u{1B}[22m"))

        let update = HudSpec(message: "**done**", hideAfter: 600, markdown: true, fontSize: 18)
        fix.server.showRemoteHud(PresentationHud(spec: update, pane: nil, generation: 2, remaining: nil),
                                 forSession: fix.session.id)

        XCTAssertEqual(fix.session.hudSpec?.markdown, true)
        XCTAssertEqual(fix.session.hudFontSize, 18)
        XCTAssertTrue(body(of: fix.session).contains("\u{1B}[1mdone\u{1B}[22m"))
    }

    func testAMirroredHudKeepsStickyAndNoFrameOnOpenAndUpdate() throws {
        let fix = try fixture()
        let spec = HudSpec(message: "caption", sizePercent: 100, position: .topCenter, sticky: true, frame: false)

        fix.server.showRemoteHud(PresentationHud(spec: spec, pane: nil, generation: 1, remaining: nil),
                                 forSession: fix.session.id)

        XCTAssertEqual(fix.session.hudSpec?.sticky, true)
        XCTAssertEqual(fix.session.hudSpec?.frame, false)
        XCTAssertEqual(fix.session.overlaySizePercent, 100)

        let update = HudSpec(message: "next", sizePercent: 100, position: .topCenter, sticky: true, frame: false)
        fix.server.showRemoteHud(PresentationHud(spec: update, pane: nil, generation: 2, remaining: nil),
                                 forSession: fix.session.id)

        XCTAssertEqual(fix.session.hudSpec?.message, "next")
        XCTAssertEqual(fix.session.hudSpec?.sticky, true)
        XCTAssertEqual(fix.session.hudSpec?.frame, false)
    }

    func testAnOriginReopenAtAnotherFontRecreatesTheReplicaAtIt() throws {
        let fix = try fixture()
        fix.server.showRemoteHud(PresentationHud(spec: HudSpec(message: "a", hideAfter: 600, fontSize: 12), pane: nil,
                                                 generation: 1, remaining: nil), forSession: fix.session.id)
        let generation = fix.session.overlaySlotGeneration

        fix.server.showRemoteHud(nil, forSession: fix.session.id)
        fix.server.showRemoteHud(PresentationHud(spec: HudSpec(message: "b", hideAfter: 600, fontSize: 30), pane: nil,
                                                 generation: 3, remaining: nil), forSession: fix.session.id)

        XCTAssertGreaterThan(fix.session.overlaySlotGeneration, generation, "the replica is a new surface")
        XCTAssertEqual(fix.session.hudFontSize, 30)
    }

    func testTheViewerCountsDownWhatIsLeftNotTheConfiguredInterval() throws {
        let fix = try fixture()
        let start = Date(timeIntervalSince1970: 1_789_000_000)
        fix.server.hudClock = { start }

        fix.server.showRemoteHud(hud("deploying", remaining: 7), forSession: fix.session.id)

        XCTAssertEqual(fix.server.hudAutoHide[fix.session.id]?.deadline, start.addingTimeInterval(7))
    }

    func testAPersistentOriginPanelArmsNoTimerHere() throws {
        let fix = try fixture()

        fix.server.showRemoteHud(hud("waiting"), forSession: fix.session.id)

        XCTAssertNil(fix.server.hudAutoHide[fix.session.id])
    }

    func testAnUpdateRepaintsInPlace() throws {
        let fix = try fixture()
        fix.server.showRemoteHud(hud("one"), forSession: fix.session.id)
        let slot = fix.session.overlaySlotGeneration

        fix.server.showRemoteHud(hud("two", generation: 2), forSession: fix.session.id)

        XCTAssertEqual(fix.session.overlaySlotGeneration, slot, "an update must not re-create the panel's surface")
        XCTAssertTrue(body(of: fix.session).contains("two"))
    }

    func testAPaneHiddenHereKeepsTheMirroredPanelSessionWideAcrossUpdates() throws {
        let fix = try fixture()
        let remoteRight = UUID()
        fix.store.toggleSplit(fix.session.id)
        let split = try XCTUnwrap(fix.session.splitPaneIdentity)
        fix.store.bindRemote(RemoteBinding(remoteSessionID: "s1",
                                           daemonsByLocalPane: [split: ZmxSupport.daemonName(for: remoteRight)],
                                           presentationVersion: 1), forSession: fix.session.id)
        fix.store.setSplitVisibility(fix.session.id, shown: false)
        let first = PresentationHud(spec: HudSpec(message: "one"), pane: .identity(remoteRight), generation: 1,
                                    remaining: nil)
        let second = PresentationHud(spec: HudSpec(message: "two"), pane: .identity(remoteRight), generation: 2,
                                     remaining: nil)

        fix.server.showRemoteHud(first, forSession: fix.session.id)
        XCTAssertNil(fix.session.hudPaneIdentity)
        fix.server.showRemoteHud(second, forSession: fix.session.id)

        XCTAssertTrue(fix.session.hudActive)
        XCTAssertNil(fix.session.hudPaneIdentity, "an update must not move the panel onto a pane the deck does not lay out")
        XCTAssertTrue(body(of: fix.session).contains("two"))
    }

    func testAbsenceTakesTheMirroredPanelDown() throws {
        let fix = try fixture()
        fix.server.showRemoteHud(hud("deploying"), forSession: fix.session.id)

        fix.server.showRemoteHud(nil, forSession: fix.session.id)

        XCTAssertFalse(fix.session.hudActive)
    }

    func testAPanelWithNothingLeftIsNotShown() throws {
        let fix = try fixture()

        fix.server.showRemoteHud(hud("late", remaining: 0), forSession: fix.session.id)

        XCTAssertFalse(fix.session.hudActive)
    }

    func testAPanelThisMacsOwnProgramOpenedIsNeitherReplacedNorClosed() throws {
        let fix = try fixture()
        XCTAssertTrue(fix.server.openHud(fix.session.id.uuidString, window: nil, spec: HudSpec(message: "local")).ok)

        fix.server.showRemoteHud(hud("mirrored"), forSession: fix.session.id)
        fix.server.showRemoteHud(nil, forSession: fix.session.id)

        XCTAssertTrue(fix.session.hudActive)
        XCTAssertTrue(body(of: fix.session).contains("local"))
        XCTAssertEqual(fix.session.remotePresentation?.hudBridged, false)
    }

    func testAMirroredPanelYieldsToAProgramOverlay() throws {
        let fix = try fixture()
        XCTAssertTrue(fix.store.openOverlay(fix.session.id, command: "htop"))

        fix.server.showRemoteHud(hud("mirrored"), forSession: fix.session.id)

        XCTAssertTrue(fix.session.programOverlayActive)
        XCTAssertFalse(fix.session.hudActive)
        XCTAssertEqual(fix.session.remotePresentation?.hudBridged, false)
    }

    func testASessionThatIsNotAttachedIgnoresAMirroredPanel() throws {
        let fix = try fixture()
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let local = try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory()))

        fix.server.showRemoteHud(hud("mirrored"), forSession: local.id)

        XCTAssertFalse(local.hudActive)
    }

    @MainActor
    private final class Transport: RemotePresentationTransport {
        final class Link: RemotePresentationLink {
            var stopped = false
            var sent: [PresentationFrame.Body] = []
            func send(_ line: Data) {
                if let frame = try? PresentationCodec.decode(line.dropLast()) { sent.append(frame.body) }
            }
            func stop() { stopped = true }
        }

        var launches: [[String]] = []
        var links: [Link] = []
        var deliver: [(Data) -> Void] = []

        func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            launches.append(argv)
            deliver.append(onLine)
            let link = Link()
            links.append(link)
            return link
        }

        func feed(_ body: PresentationFrame.Body, rev: Int) throws {
            let line = try PresentationCodec.encode(PresentationFrame(gen: 3, rev: rev, body: body)).dropLast()
            deliver.last?(Data(line))
        }
    }

    private func connected(player: StatusSoundPlayer = .shared, headless: Bool = false, kinds: [String] = ["status"],
                           remoteSplit: UUID? = nil) throws
        -> (fix: (server: ControlServer, store: AppStore, session: Session), transport: Transport) {
        let fix = try fixture(player: player, headless: headless)
        XCTAssertFalse(fix.store.catalogMirrored)
        if let remoteSplit {
            fix.store.toggleSplit(fix.session.id)
            let split = try XCTUnwrap(fix.session.splitPaneIdentity)
            fix.store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [split: ZmxSupport.daemonName(for: remoteSplit)],
                                               presentationVersion: 1), forSession: fix.session.id)
        }
        let transport = Transport()
        fix.server.remoteTransport = transport
        fix.server.startRemotePresentation(for: fix.session)
        try transport.feed(.hello(PresentationHello(version: 1, kinds: kinds, mode: .mirror)), rev: 0)
        return (fix, transport)
    }

    private static let offerKinds = ["status", PresentationHub.offerIdentityKind]

    private func heldExitRow(connect: Bool, kinds: [String] = ["status", PresentationHub.endedKind], realized: Bool = false) throws
        -> (fix: (server: ControlServer, store: AppStore, session: Session), view: GhosttySurfaceView, transport: Transport) {
        let fix = try fixture()
        let pane = fix.session.paneIdentity
        fix.store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [pane: ZmxSupport.daemonName(for: UUID())],
                                           presentationVersion: 1), forSession: fix.session.id)
        let services = agtermApp.SurfaceServices(library: fix.server.library, actions: AppActions(library: fix.server.library),
                                                 zmxForegroundResolver: nil, spawnRegistry: nil,
                                                 launchContext: agtermApp.LaunchSpawnContext())
        let view = agtermApp.makeSurface(for: fix.session, store: fix.store, env: [:], services: services)
        fix.session.surface = view
        if realized {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 320), styleMask: [],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            addTeardownBlock { window.orderOut(nil) }
            XCTAssertTrue(view.isRealized)
        }
        PaneLead.heldExit = { [weak server = fix.server] in server?.remotePaneHeld($0) }
        addTeardownBlock {
            PaneLead.heldExit = nil
            RemoteEndBook.shared.clear(session: fix.session.id)
        }
        let transport = Transport()
        fix.server.remoteTransport = transport
        if connect {
            fix.server.startRemotePresentation(for: fix.session)
            try transport.feed(.hello(PresentationHello(version: 1, kinds: kinds, mode: .mirror)), rev: 0)
            try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        }
        return (fix, view, transport)
    }

    private func attachEnded(_ fix: (server: ControlServer, store: AppStore, session: Session)) -> Bool? {
        fix.store.controlTree(paneForeground: { _ in nil }).workspaces.flatMap(\.sessions)
            .first { $0.id == fix.session.id.uuidString }?.surfaces?.first { $0.kind == "left" }?.attachEnded
    }

    func testAHeldExitWaitsForTheOriginAndAnEndedItQueuedFirstClosesTheRowUnseen() throws {
        let (fix, view, transport) = try heldExitRow(connect: true)
        let pane = fix.session.paneIdentity
        XCTAssertTrue(view.consumesHeldExit)

        try XCTUnwrap(view.onExitHeld)()

        XCTAssertTrue(RemoteEndBook.shared.settling(session: fix.session.id))
        XCTAssertNil(RemoteEndBook.shared.notice(pane: pane))
        XCTAssertNil(attachEnded(fix))
        XCTAssertEqual(transport.links.last?.sent.last, .ping)

        try transport.feed(.ended, rev: 2)

        XCTAssertNil(fix.store.session(withID: fix.session.id))
        XCTAssertNil(RemoteEndBook.shared.entries[pane])
    }

    func testAnAckAfterAHeldExitShowsTheEndedNoticeAndALateEndedStillClosesTheRow() throws {
        let (fix, view, transport) = try heldExitRow(connect: true)
        let pane = fix.session.paneIdentity
        try XCTUnwrap(view.onExitHeld)()

        try transport.feed(.ack, rev: 2)

        XCTAssertEqual(RemoteEndBook.shared.notice(pane: pane)?.host, "buildbox")
        XCTAssertEqual(RemoteEndBook.shared.notice(pane: pane)?.name, fix.session.displayName)
        XCTAssertEqual(attachEnded(fix), true)
        XCTAssertNil(fix.session.hudSpec, "the session HUD slot is untouched")

        try transport.feed(.ended, rev: 3)

        XCTAssertNil(fix.store.session(withID: fix.session.id))
        XCTAssertNil(RemoteEndBook.shared.entries[pane])
    }

    func testALinkThatFailsBeforeTheOriginAnswersShowsTheEndedNotice() throws {
        let (fix, view, transport) = try heldExitRow(connect: true)
        try XCTUnwrap(view.onExitHeld)()

        transport.deliver.last?(Data("not a frame".utf8))

        XCTAssertNotNil(RemoteEndBook.shared.notice(pane: fix.session.paneIdentity))
        XCTAssertNotNil(fix.store.session(withID: fix.session.id))
    }

    func testAHeldExitShowsTheNoticeAtOnceWithTheStreamDownOrAnOriginThatNeverSendsEnded() throws {
        for connect in [false, true] {
            let (fix, view, transport) = try heldExitRow(connect: connect, kinds: ["status"])

            try XCTUnwrap(view.onExitHeld)()

            XCTAssertNotNil(RemoteEndBook.shared.notice(pane: fix.session.paneIdentity), "connected: \(connect)")
            XCTAssertFalse(transport.links.last?.sent.contains(.ping) == true)
        }
    }

    func testAnEndedRowsHeldExitShowsNoNotice() throws {
        let (fix, view, transport) = try heldExitRow(connect: true, realized: true)
        try transport.feed(.ended, rev: 2)
        XCTAssertNotNil(fix.store.session(withID: fix.session.id), "the last replica waits for its exit")

        try XCTUnwrap(view.onExitHeld)()

        XCTAssertNil(fix.store.session(withID: fix.session.id))
        XCTAssertNil(RemoteEndBook.shared.entries[fix.session.paneIdentity])
    }

    func testAFreshAttachOnTheSamePaneDropsTheEndedNotice() throws {
        let (fix, view, _) = try heldExitRow(connect: false)
        try XCTUnwrap(view.onExitHeld)()
        XCTAssertEqual(attachEnded(fix), true)

        let services = agtermApp.SurfaceServices(library: fix.server.library, actions: AppActions(library: fix.server.library),
                                                 zmxForegroundResolver: nil, spawnRegistry: nil,
                                                 launchContext: agtermApp.LaunchSpawnContext())
        fix.session.surface = agtermApp.makeSurface(for: fix.session, store: fix.store, env: [:], services: services)

        XCTAssertNil(attachEnded(fix))
    }

    func testAClearOfABridgedStatusReachesOnlyAnOriginThatTakesIt() throws {
        for (kinds, expected) in [([PresentationHub.statusClearKind], true), (["status"], false)] {
            let fix = try fixture()
            let transport = Transport()
            fix.server.remoteTransport = transport
            fix.server.startRemotePresentation(for: fix.session)
            try transport.feed(.hello(PresentationHello(version: 1, kinds: kinds, mode: .presenter)), rev: 0)
            try transport.feed(.presenterGranted, rev: 1)
            try transport.feed(.status(PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: nil,
                                                          changedAt: nil)), rev: 2)

            fix.store.clearStatus(fix.session.id)

            XCTAssertEqual(fix.session.agentIndicator.status, .idle)
            let sent = transport.links.last?.sent.contains(.statusClear(PresentationStatusClear(reason: .manual))) == true
            XCTAssertEqual(sent, expected, "origin kinds \(kinds)")
        }
    }

    func testATerminalNotificationLetsTheNextTypingReachTheOriginsBadgeAgain() throws {
        let fix = try fixture()
        let transport = Transport()
        fix.server.remoteTransport = transport
        fix.server.startRemotePresentation(for: fix.session)
        try transport.feed(.hello(PresentationHello(version: 1, kinds: [PresentationHub.statusClearKind], mode: .presenter)),
                           rev: 0)
        try transport.feed(.presenterGranted, rev: 1)
        let manager = NotificationManager.shared
        let (library, banners) = (manager.library, manager.bannersEnabled)
        defer { (manager.library, manager.bannersEnabled) = (library, banners) }
        manager.library = fix.server.library
        manager.bannersEnabled = false
        let view = GhosttySurfaceView(workingDirectory: fix.session.initialCwd)
        view.session = fix.session
        let seen = { transport.links.last?.sent.filter { $0 == .statusSeen(PresentationSeen(reason: .key)) }.count ?? 0 }

        fix.store.forwardSeenKeystroke(.other, forSession: fix.session.id)
        fix.store.forwardSeenKeystroke(.other, forSession: fix.session.id)
        XCTAssertEqual(seen(), 1)
        manager.notify(surface: view, title: "done", body: "build finished")
        fix.store.forwardSeenKeystroke(.other, forSession: fix.session.id)

        XCTAssertEqual(seen(), 2)
    }

    func testStartingOpensTheBridgeForTheOriginsSession() throws {
        let (fix, transport) = try connected()

        XCTAssertEqual(transport.launches.count, 1)
        XCTAssertEqual(transport.launches[0].prefix(2), ["ssh", "-T"])
        XCTAssertTrue(try XCTUnwrap(transport.launches[0].last).contains("present"))
        XCTAssertNotNil(fix.server.remoteClients[fix.session.id])
    }

    func testTheSnapshotReachesTheRowAndMarksItConnected() throws {
        let (fix, transport) = try connected()
        let status = PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: nil,
                                        changedAt: nil)

        try transport.feed(.snapshot(PresentationSnapshot(status: status, hud: nil)), rev: 1)

        XCTAssertEqual(fix.session.agentIndicator.status, .blocked)
        XCTAssertEqual(fix.session.remotePresentation?.connection, .connected)
    }

    func testAnOriginMessageFrameEmitsTheMessageEventOnTheRow() async throws {
        let (fix, transport) = try connected()
        let dispatcher = ControlDispatcher(actions: fix.server)
        let anchor = await dispatcher.dispatch(ControlRequest(cmd: .eventsRead))
        let bootstrap = try XCTUnwrap(anchor?.result?.events)
        let message = PresentationMessage(pane: UUID(), from: "S:P", messageID: UUID())

        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        try transport.feed(.message(message), rev: 2)

        let read = await dispatcher.dispatch(ControlRequest(cmd: .eventsRead, args: ControlArgs(
            after: String(bootstrap.next), run: bootstrap.run.uuidString, kinds: ["message"])))
        let events = try XCTUnwrap(read?.result?.events?.items)
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.session, fix.session.id.uuidString)
        XCTAssertEqual(events.first?.workspace, fix.store.workspace(forSession: fix.session.id)?.id.uuidString)
        XCTAssertNotNil(events.first?.window)
        XCTAssertNotEqual(message.pane, fix.session.paneIdentity)
        XCTAssertEqual(events.first?.payload.paneID, message.pane.uuidString)
        XCTAssertEqual(events.first?.payload.from, "S:P")
        XCTAssertEqual(events.first?.payload.messageID, message.messageID.uuidString)
    }

    func testAMirroredInfoLineFollowsTheSnapshotAndItsFrames() throws {
        let (fix, transport) = try connected()

        try transport.feed(.snapshot(PresentationSnapshot(
            status: nil, hud: nil, info: PresentationInfo(source: "first", markdown: false, hideAfter: 30))), rev: 1)
        XCTAssertEqual(fix.session.effectiveInfo?.source, "first")

        try transport.feed(.info(PresentationInfo(source: "**second**", markdown: true, hideAfter: 0)), rev: 2)
        XCTAssertEqual(fix.session.effectiveInfo?.spans, [SessionInfoSpan(text: "second", bold: true)])

        try transport.feed(.info(nil), rev: 3)
        XCTAssertNil(fix.session.effectiveInfo)
    }

    func testAnAttachedRowsTreeReadsTheOriginsMailCounts() throws {
        let fix = try fixture()
        let origin = UUID()
        fix.store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [
            fix.session.paneIdentity: ZmxSupport.daemonName(for: origin),
        ], presentationVersion: 1), forSession: fix.session.id)
        let transport = Transport()
        fix.server.remoteTransport = transport
        fix.server.startRemotePresentation(for: fix.session)
        try transport.feed(.hello(PresentationHello(version: 1, kinds: ["mail"], mode: .mirror)), rev: 0)
        let count = { () -> Int? in
            let tree = fix.store.controlTree(paneForeground: { _ in nil })
            let node = tree.workspaces.flatMap(\.sessions).first { $0.id == fix.session.id.uuidString }
            return node?.surfaces?.first { $0.kind == "left" }?.pendingMessages
        }

        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil,
                                                          mail: PresentationMail(panes: [origin.uuidString: 2]))), rev: 1)
        XCTAssertEqual(count(), 2)

        try transport.feed(.mail(PresentationMail(panes: [:])), rev: 2)
        XCTAssertNil(count())
    }

    func testAMirroredHudFrameIsShownOnTheRow() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)

        try transport.feed(.hud(hud("deploying")), rev: 2)

        XCTAssertTrue(fix.session.hudActive)
        XCTAssertTrue(body(of: fix.session).contains("deploying"))
    }

    func testAHandedOverSoundPlaysHere() async throws {
        let probe = try soundProbe()
        let (_, transport) = try connected(player: probe.player)
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)

        try transport.feed(.sound(PresentationSound(name: "Glass")), rev: 2)

        await fulfillment(of: [probe.played.log.playCalled], timeout: 2)
        XCTAssertEqual(probe.resolved.names, ["Glass"])
    }

    func testTheBlockedMarkerPlaysThisMacsOwnBlockedSound() async throws {
        let probe = try soundProbe()
        let (fix, transport) = try connected(player: probe.player)
        fix.server.settingsModel.setBlockedStatusSoundName("Frog")
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)

        try transport.feed(.sound(PresentationSound(name: nil)), rev: 2)

        await fulfillment(of: [probe.played.log.playCalled], timeout: 2)
        XCTAssertEqual(probe.resolved.names, ["Frog"])
    }

    func testASoundThisMacLacksPlaysTheSystemAlert() async throws {
        for (name, blocked) in [("MyChime", nil), (nil, "Gone")] as [(String?, String?)] {
            let probe = try soundProbe(known: false)
            let (fix, transport) = try connected(player: probe.player)
            fix.server.settingsModel.setBlockedStatusSoundName(blocked)
            try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)

            try transport.feed(.sound(PresentationSound(name: name)), rev: 2)

            await fulfillment(of: [probe.alerted], timeout: 2)
            XCTAssertEqual(probe.resolved.names, [name ?? blocked ?? ""])
        }
    }

    func testTheBlockedMarkerWithNoBlockedSoundHereStaysSilent() async throws {
        let probe = try soundProbe()
        probe.alerted.isInverted = true
        let (_, transport) = try connected(player: probe.player)
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)

        try transport.feed(.sound(PresentationSound(name: nil)), rev: 2)

        await fulfillment(of: [probe.alerted], timeout: 0.5)
        XCTAssertTrue(probe.resolved.names.isEmpty)
    }

    private final class ResolvedNames: @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [String] = []
        var names: [String] { lock.withLock { recorded } }
        func add(_ name: String) { lock.withLock { recorded.append(name) } }
    }

    private struct SoundProbe {
        let player: StatusSoundPlayer
        let resolved: ResolvedNames
        let played: RecordingSound
        let alerted: XCTestExpectation
    }

    private func soundProbe(known: Bool = true) throws -> SoundProbe {
        let sound = try XCTUnwrap(RecordingSound(contentsOfFile: "/System/Library/Sounds/Tink.aiff", byReference: true))
        let resolved = ResolvedNames()
        let alerted = XCTestExpectation(description: "system alert played")
        let player = StatusSoundPlayer(resolve: { name in
            resolved.add(name)
            return known ? sound : nil
        }, alert: { alerted.fulfill() })
        return SoundProbe(player: player, resolved: resolved, played: sound, alerted: alerted)
    }

    func testAHandedOverAskIsShownOnTheRowAndItsAnswerGoesBack() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let ask = PresentationAsk(PendingAsk(id: "a1", title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                                  pane: nil, owner: 2)

        try transport.feed(.askRequest(ask), rev: 2)

        XCTAssertEqual(fix.session.askPending?.id, "a1")
        XCTAssertTrue(fix.session.askReplica)
        fix.session.resolveAsk(id: "a1", ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0))
        XCTAssertEqual(transport.links[0].sent.last, .askResolve(PresentationAskAnswer(id: "a1", owner: 2, button: "yes")))
    }

    func testAnAskTheRowCannotShowIsRefused() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        fix.session.openAsk(PendingAsk(id: "local", title: "local", buttons: [ControlAskButton(id: "ok", label: "OK")]))

        try transport.feed(.askRequest(PresentationAsk(PendingAsk(id: "a1", title: "deploy?",
                                                                  buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                                                       pane: nil, owner: 2)), rev: 2)

        XCTAssertEqual(transport.links[0].sent.last, .askRejected(PresentationAskRef(id: "a1", owner: 2)))
        XCTAssertEqual(fix.session.askPending?.id, "local")
    }

    func testAPendingBatchIsShownOnlyAtItsCommit() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let ask = PresentationAsk(PendingAsk(id: "a1", title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                                  pane: nil, owner: 2)

        let chunks = try PresentationPendingBatch.chunks([.askRequest(ask)])
        for (index, chunk) in chunks.enumerated() { try transport.feed(.pendingChunk(chunk), rev: 2 + index) }
        XCTAssertNil(fix.session.askPending)
        try transport.feed(.pendingCommit, rev: 2 + chunks.count)

        XCTAssertEqual(fix.session.askPending?.id, "a1")
        XCTAssertTrue(fix.session.askReplica)
    }

    func testAGuiAskForAHeadlessRowNotShownWaitsAndIsAnsweredOnceTheRowIsSelected() throws {
        let (fix, transport) = try connected(headless: true)
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let other = try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory()))
        fix.store.selectSession(other.id)
        let ask = PresentationAsk(PendingAsk(id: "g1", title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")], style: .gui),
                                  pane: nil, owner: 2)

        try transport.feed(.askRequest(ask), rev: 2)

        XCTAssertEqual(fix.session.askPending?.id, "g1")
        XCTAssertFalse(transport.links[0].sent.contains(.askRejected(PresentationAskRef(id: "g1", owner: 2))))
        fix.store.selectSession(fix.session.id)
        fix.session.resolveAsk(id: "g1", ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0))
        XCTAssertEqual(transport.links[0].sent.last, .askResolve(PresentationAskAnswer(id: "g1", owner: 2, button: "yes")))
    }

    func testADetachedRowsStreamStopsAndItsAskLeavesWithoutAnAnswer() throws {
        let (fix, transport) = try connected(headless: true)
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let ask = PresentationAsk(PendingAsk(id: "a1", title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                                  pane: nil, owner: 2)
        try transport.feed(.askRequest(ask), rev: 2)
        XCTAssertEqual(fix.session.askPending?.id, "a1")
        let sent = transport.links[0].sent

        let effects = RemoteCatalogWindow(window: try XCTUnwrap(fix.server.library.windowID(for: fix.store)), server: fix.server,
                                          pool: SshConnectionPool(host: "buildbox", root: "/tmp", key: UUID().uuidString) { _ in 0 })
        effects.catalogRowRemoved(fix.session.id)
        fix.store.closeSession(fix.session.id)

        XCTAssertTrue(transport.links[0].stopped)
        XCTAssertEqual(transport.links[0].sent, sent)
    }

    private func pickWindow(_ fix: (server: ControlServer, store: AppStore, session: Session)) throws -> PickController {
        let windowID = try XCTUnwrap(fix.server.library.windowID(for: fix.store))
        let controller = PickController()
        PickRegistry.shared.register(windowID, controller: controller)
        addTeardownBlock { @MainActor in PickRegistry.shared.unregister(windowID) }
        return controller
    }

    private func handedPick(owner: Int = 2, offer: Int? = nil) -> PresentationPick {
        PresentationPick(PendingPick(id: UUID().uuidString, items: [ControlPickItem(id: "a", label: "Alpha")]), owner: owner, offer: offer)
    }

    func testAHandedOverPickIsShownInTheRowsWindowAndItsAnswerGoesBack() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let controller = try pickWindow(fix)
        let pick = handedPick()

        try transport.feed(.pickRequest(pick), rev: 2)

        XCTAssertEqual(controller.pending, pick.pending)
        let node = fix.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == fix.session.id.uuidString }
        XCTAssertEqual(node?.pick, ControlSessionPick(id: pick.id, replica: true))
        controller.resolve(ControlPickResult(result: .picked, id: "a", label: "Alpha", index: 0))
        XCTAssertEqual(transport.links[0].sent.last, .pickResolve(PresentationPickAnswer(id: pick.id, owner: 2, item: "a")))
    }

    private func followedReplica(_ follow: Bool) throws -> (rowWindow: WindowInfo.ID, frontmost: WindowInfo.ID?) {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let controller = try pickWindow(fix)
        let rowWindow = try XCTUnwrap(fix.server.library.windowID(for: fix.store))
        _ = fix.server.library.newWindow(name: "front")
        XCTAssertNotEqual(fix.server.library.frontmostWindowID, rowWindow)
        let pick = PresentationPick(PendingPick(id: UUID().uuidString, items: [ControlPickItem(id: "a", label: "Alpha")]),
                                    owner: 2, follow: follow)

        try transport.feed(.pickRequest(pick), rev: 2)

        XCTAssertEqual(controller.pending?.id, pick.id)
        return (rowWindow, fix.server.library.frontmostWindowID)
    }

    func testAFollowedReplicaRaisesTheRowsBackgroundWindow() throws {
        let shown = try followedReplica(true)
        XCTAssertEqual(shown.frontmost, shown.rowWindow)
    }

    func testAnUnfollowedReplicaLeavesTheFrontmostWindow() throws {
        let shown = try followedReplica(false)
        XCTAssertNotEqual(shown.frontmost, shown.rowWindow)
    }

    func testAPickTheRowsWindowCannotShowIsRefused() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let controller = try pickWindow(fix)
        let local = PendingPick(id: "local", items: [ControlPickItem(id: "x", label: "X")])
        controller.open(local)
        let pick = handedPick()

        try transport.feed(.pickRequest(pick), rev: 2)

        XCTAssertEqual(transport.links[0].sent.last, .pickRejected(PresentationPickRef(id: pick.id, owner: 2)))
        XCTAssertEqual(controller.pending, local)
    }

    func testAClosingWindowDetachesItsShownAndQueuedPicksWithoutAnswering() throws {
        let (fix, transport) = try connected(headless: true)
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let controller = try pickWindow(fix)
        let windowID = try XCTUnwrap(fix.server.library.windowID(for: fix.store))
        let shown = handedPick(), waiting = handedPick()
        try transport.feed(.pickRequest(shown), rev: 2)
        try transport.feed(.pickRequest(waiting), rev: 3)
        XCTAssertEqual(controller.pending, shown.pending)
        let sent = transport.links[0].sent

        PickRegistry.shared.unregister(windowID)

        XCTAssertNil(controller.pending)
        XCTAssertEqual(transport.links[0].sent, sent)
    }

    func testAQueuedPickAnswersResultAndCancelOnThisMac() throws {
        let (fix, transport) = try connected(headless: true)
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let controller = try pickWindow(fix)
        let local = PendingPick(id: "local", items: [ControlPickItem(id: "x", label: "X")])
        controller.open(local)
        let pick = handedPick()
        try transport.feed(.pickRequest(pick), rev: 2)
        let window = try XCTUnwrap(fix.server.library.windowID(for: fix.store)).uuidString

        XCTAssertEqual(fix.server.pickResult(pick.id, window: nil).result?.pick, ControlPickResult(result: .pending))
        XCTAssertEqual(fix.server.pickResult(pick.id, window: window).result?.pick, ControlPickResult(result: .pending))
        XCTAssertTrue(fix.server.cancelPick(pick.id, window: window).ok)
        XCTAssertTrue(fix.server.cancelPick(pick.id, window: nil).ok)

        XCTAssertEqual(controller.pending, local)
        let cancelled = ControlPickResult(result: .cancelled)
        XCTAssertEqual(transport.links[0].sent.filter { $0 == .pickResolve(PresentationPickAnswer(id: pick.id, owner: 2)) }.count, 1)
        XCTAssertEqual(fix.server.pickResult(pick.id, window: nil).result?.pick, cancelled)
        controller.cancel()
        XCTAssertNil(controller.pending)
    }

    func testAPickForABusyHeadlessWindowWaitsAndIsShownWhenTheLocalPickEnds() throws {
        let (fix, transport) = try connected(headless: true)
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let controller = try pickWindow(fix)
        let local = PendingPick(id: "local", items: [ControlPickItem(id: "x", label: "X")])
        controller.open(local)
        let pick = handedPick()

        try transport.feed(.pickRequest(pick), rev: 2)

        XCTAssertFalse(transport.links[0].sent.contains(.pickRejected(PresentationPickRef(id: pick.id, owner: 2))))
        XCTAssertEqual(controller.pending, local)
        controller.cancel()
        XCTAssertEqual(controller.pending, pick.pending)
    }

    func testTheOriginsPickDismissalClosesTheReplicaWithoutAnswering() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let controller = try pickWindow(fix)
        let pick = handedPick()
        try transport.feed(.pickRequest(pick), rev: 2)
        let sent = transport.links[0].sent.count

        try transport.feed(.pickDismiss(PresentationPickRef(id: pick.id, owner: 2)), rev: 3)

        XCTAssertNil(controller.pending)
        XCTAssertEqual(transport.links[0].sent.count, sent)
    }

    private let handedOverlay = PresentationOverlay(job: "job-1", pane: nil, sizePercent: 50, backgroundColor: nil,
                                                    follow: false, wait: false)

    func testAHandedOverOverlayRunsTheJobsHelperOverSshAndItsCloseGoesBack() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)

        try transport.feed(.overlayRequest(handedOverlay), rev: 2)

        let host = try XCTUnwrap(fix.session.remoteHost)
        XCTAssertEqual(fix.session.overlayCommand,
                       CommandRestore.shellQuotedLine(try RemoteSession.runJobCommand(host: host, job: "job-1")))
        XCTAssertEqual(fix.session.overlaySizePercent, 50)
        fix.store.closeOverlay(fix.session.id)
        XCTAssertEqual(transport.links[0].sent.last, .overlayClosed(PresentationOverlayChange(job: "job-1")))
    }

    func testAnOverlayTheRowCannotShowIsRefused() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        fix.store.openOverlay(fix.session.id, command: "top")

        try transport.feed(.overlayRequest(handedOverlay), rev: 2)

        XCTAssertEqual(transport.links[0].sent.last, .overlayRejected(PresentationOverlayChange(job: "job-1")))
        XCTAssertEqual(fix.session.overlayCommand, "top")
    }

    func testTheOriginsResizeAndCloseReachTheOverlay() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        try transport.feed(.overlayRequest(handedOverlay), rev: 2)

        try transport.feed(.overlayResize(PresentationOverlayChange(job: "job-1", sizePercent: 70)), rev: 3)
        XCTAssertEqual(fix.session.overlaySizePercent, 70)
        try transport.feed(.overlayClose(PresentationOverlayChange(job: "job-1")), rev: 4)

        XCTAssertFalse(fix.session.overlayActive)
    }

    private func replica(_ style: ControlAskStyle, pane: UUID? = nil, offer: Int? = nil) -> PresentationAsk {
        PresentationAsk(PendingAsk(id: UUID().uuidString, title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")],
                                   style: style), pane: pane.map { .identity($0) }, owner: 2, offer: offer)
    }

    func testAnswersAndRefusalsForAnOfferIdOriginEchoTheirOffers() throws {
        let (fix, transport) = try connected(kinds: Self.offerKinds)
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let unplaced = handedPick(offer: 3)
        try transport.feed(.pickRequest(unplaced), rev: 2)
        let controller = try pickWindow(fix)
        let ask = replica(.terminal, offer: 4), pick = handedPick(offer: 5), refusedAsk = replica(.terminal, offer: 6)

        try transport.feed(.askRequest(ask), rev: 3)
        try transport.feed(.askRequest(refusedAsk), rev: 4)
        try transport.feed(.pickRequest(pick), rev: 5)
        fix.session.resolveAsk(id: ask.id, ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0))
        controller.resolve(ControlPickResult(result: .picked, id: "a", label: "Alpha", index: 0))

        let sent = transport.links[0].sent
        XCTAssertTrue(sent.contains(.pickRejected(PresentationPickRef(id: unplaced.id, owner: 2, offer: 3))))
        XCTAssertTrue(sent.contains(.askRejected(PresentationAskRef(id: refusedAsk.id, owner: 2, offer: 6))))
        XCTAssertTrue(sent.contains(.askResolve(PresentationAskAnswer(id: ask.id, owner: 2, button: "yes", offer: 4))))
        XCTAssertTrue(sent.contains(.pickResolve(PresentationPickAnswer(id: pick.id, owner: 2, item: "a", offer: 5))))
    }

    func testAPickForABusyWindowWaitsForAnOfferIdOriginAndIsRefusedForAnOlderOne() throws {
        for (kinds, held) in [(Self.offerKinds, true), (["status"], false)] {
            let (fix, transport) = try connected(kinds: kinds)
            try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
            let controller = try pickWindow(fix)
            let local = PendingPick(id: "local", items: [ControlPickItem(id: "x", label: "X")])
            controller.open(local)
            let pick = handedPick()

            try transport.feed(.pickRequest(pick), rev: 2)

            XCTAssertEqual(transport.links[0].sent.contains(.pickRejected(PresentationPickRef(id: pick.id, owner: 2))), !held, "kinds \(kinds)")
            controller.cancel()
            XCTAssertEqual(controller.pending?.id, held ? pick.id : nil, "kinds \(kinds)")
        }
    }

    func testAGuiAskForARowNotShownWaitsForAnOfferIdOriginAndIsAnsweredOnceTheRowIsSelected() throws {
        let (fix, transport) = try connected(kinds: Self.offerKinds)
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        try unselect(fix)
        let ask = replica(.gui, offer: 9)

        try transport.feed(.askRequest(ask), rev: 2)

        XCTAssertEqual(fix.session.askPending?.id, ask.id)
        XCTAssertFalse(transport.links[0].sent.contains { if case .askRejected = $0 { true } else { false } })
        fix.store.selectSession(fix.session.id)
        fix.session.resolveAsk(id: ask.id, ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0))
        XCTAssertEqual(transport.links[0].sent.last, .askResolve(PresentationAskAnswer(id: ask.id, owner: 2, button: "yes", offer: 9)))
    }

    func testAnAskForASplitHiddenHereWaitsForAnOfferIdOriginAndCoversThePaneOnceShown() throws {
        for (kinds, held) in [(Self.offerKinds, true), (["status"], false)] {
            let remoteRight = UUID()
            let (fix, transport) = try connected(kinds: kinds, remoteSplit: remoteRight)
            try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
            fix.store.setSplitVisibility(fix.session.id, shown: false)
            let ask = replica(.terminal, pane: remoteRight)

            try transport.feed(.askRequest(ask), rev: 2)

            XCTAssertEqual(fix.session.askPending?.id, held ? ask.id : nil, "kinds \(kinds)")
            XCTAssertEqual(transport.links[0].sent.contains(.askRejected(PresentationAskRef(id: ask.id, owner: 2))), !held, "kinds \(kinds)")
            XCTAssertFalse(fix.session.askCovers(.right))
            fix.store.setSplitVisibility(fix.session.id, shown: true)
            XCTAssertEqual(fix.session.askCovers(.right), held, "kinds \(kinds)")
        }
    }

    private func unselect(_ fix: (server: ControlServer, store: AppStore, session: Session)) throws {
        let other = try XCTUnwrap(fix.store.workspaces.flatMap(\.sessions).first { $0.id != fix.session.id })
        fix.store.selectSession(other.id)
    }

    func testAGuiReplicaForARowNotSelectedIsRefused() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        try unselect(fix)
        let ask = replica(.gui)

        try transport.feed(.askRequest(ask), rev: 2)

        XCTAssertEqual(transport.links[0].sent.last, .askRejected(PresentationAskRef(id: ask.id, owner: 2)))
        XCTAssertNil(fix.session.askPending)
    }

    func testAGuiReplicaUnderZoomIsRefused() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        fix.store.selectSession(fix.session.id)
        let windowID = try XCTUnwrap(fix.server.library.windowID(for: fix.store))
        let zoom = TerminalZoomController()
        TerminalZoomRegistry.shared.register(windowID, controller: zoom)
        defer { TerminalZoomRegistry.shared.unregister(windowID) }
        zoom.set(.on, target: .session(fix.session.id, .primary))
        let ask = replica(.gui)

        try transport.feed(.askRequest(ask), rev: 2)

        XCTAssertEqual(transport.links[0].sent.last, .askRejected(PresentationAskRef(id: ask.id, owner: 2)))
    }

    func testAGuiReplicaUnderTheDashboardIsRefused() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        fix.store.selectSession(fix.session.id)
        let windowID = try XCTUnwrap(fix.server.library.windowID(for: fix.store))
        let dashboard = DashboardController()
        DashboardControllerRegistry.shared.register(windowID, controller: dashboard)
        defer { DashboardControllerRegistry.shared.unregister(windowID) }
        dashboard.open(members: [DashboardMember(session: fix.session.id, surface: .primary)])
        let ask = replica(.gui)

        try transport.feed(.askRequest(ask), rev: 2)

        XCTAssertEqual(transport.links[0].sent.last, .askRejected(PresentationAskRef(id: ask.id, owner: 2)))
    }

    func testATerminalReplicaForARowNotSelectedWaitsHiddenLikeALocalOne() throws {
        let (fix, transport) = try connected()
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        try unselect(fix)
        let ask = replica(.terminal)

        try transport.feed(.askRequest(ask), rev: 2)

        XCTAssertEqual(fix.session.askPending?.id, ask.id)
        XCTAssertTrue(fix.session.askReplica)
        XCTAssertNotEqual(transport.links[0].sent.last, .askRejected(PresentationAskRef(id: ask.id, owner: 2)))
    }

    func testASoftCloseStopsTheClientAndUndoStartsAFreshOne() throws {
        let (fix, transport) = try connected()
        fix.server.refreshWindowCache()

        XCTAssertTrue(fix.store.softCloseSession(fix.session.id))
        XCTAssertTrue(transport.links[0].stopped)
        XCTAssertNil(fix.server.remoteClients[fix.session.id])

        XCTAssertTrue(fix.store.undoPendingClose())
        XCTAssertEqual(transport.launches.count, 2)
        XCTAssertNotNil(fix.server.remoteClients[fix.session.id])
    }

    func testStartingTwiceKeepsOneClient() throws {
        let (fix, transport) = try connected()

        fix.server.startRemotePresentation(for: fix.session)

        XCTAssertEqual(transport.launches.count, 1)
    }

    func testStoppingTheServerStopsEveryClient() throws {
        let (fix, transport) = try connected()

        fix.server.stop()

        XCTAssertTrue(transport.links[0].stopped)
        XCTAssertTrue(fix.server.remoteClients.isEmpty)
    }

    func testALocalSessionGetsNoClient() throws {
        let fix = try fixture()
        let transport = Transport()
        fix.server.remoteTransport = transport
        let workspace = try XCTUnwrap(fix.store.currentWorkspaceID)
        let local = try XCTUnwrap(fix.store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory()))

        fix.server.startRemotePresentation(for: local)

        XCTAssertTrue(transport.launches.isEmpty)
    }

    @MainActor
    private final class BridgeTransport: RemotePresentationTransport {
        let argv: [String]
        private let dropKind: (@Sendable (String) -> Bool)?
        private let process = RemotePresentationProcess()

        init(argv: [String], dropKind: (@Sendable (String) -> Bool)? = nil) {
            self.argv = argv
            self.dropKind = dropKind
        }

        func open(_ ignored: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            let link = process.open(argv, onLine: onLine, onClose: onClose)
            return dropKind.map { OlderPresenterLink(inner: link, dropKind: $0) } ?? link
        }
    }

    @MainActor
    private final class OlderPresenterLink: RemotePresentationLink {
        private let inner: RemotePresentationLink
        private let dropKind: @Sendable (String) -> Bool

        init(inner: RemotePresentationLink, dropKind: @escaping @Sendable (String) -> Bool) {
            self.inner = inner
            self.dropKind = dropKind
        }

        func send(_ line: Data) {
            guard let frame = try? PresentationCodec.decode(line.dropLast()), case .hello(let hello) = frame.body,
                  let older = try? PresentationCodec.encode(PresentationFrame(gen: frame.gen, rev: frame.rev, body: .hello(
                      PresentationHello(version: hello.version, kinds: hello.kinds.filter { !dropKind($0) },
                                        mode: hello.mode)))) else { return inner.send(line) }
            inner.send(older)
        }

        func stop() { inner.stop() }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        private var joins = 0
        var all: [String] { lock.withLock { lines } }
        var frames: [PageServeFrame] { all.compactMap { try? PageServeCodec.decode(Data($0.utf8)) } }
        var joinsClosed: Int { lock.withLock { joins } }
        func append(_ line: String) { lock.withLock { lines.append(line) } }
        func joinClosed() { lock.withLock { joins += 1 } }
    }

    @MainActor
    private final class RelayLauncher: RemotePageLauncher {
        final class Helper: RemotePageHelper {
            let descriptor: Int32
            private let real: RemotePageHelper

            init(descriptor: Int32, real: RemotePageHelper) {
                self.descriptor = descriptor
                self.real = real
            }

            func terminate() { real.terminate() }
        }

        let toOrigin = Lines()
        private(set) var helpers: [RemotePageHelper] = []
        private let cli: String
        private let socketPath: String

        init(cli: String, socketPath: String) {
            self.cli = cli
            self.socketPath = socketPath
        }

        func launch(_ argv: [String], onExit: @escaping @MainActor () -> Void) throws -> RemotePageHelper {
            let pattern = /[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}/.ignoresCase()
            guard let token = argv.last?.firstMatch(of: pattern).map({ String($0.output) }) else { throw POSIXError(.EINVAL) }
            let real = try RemotePageProcess().launch([cli, "session", "overlay", "page-serve", token, "--socket", socketPath],
                                                      onExit: onExit)
            var pair: [Int32] = [0, 0]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw POSIXError(.EIO) }
            Self.join(pair[1], real.descriptor, record: toOrigin)
            helpers.append(real)
            return Helper(descriptor: pair[0], real: real)
        }

        // nonisolated, or the notify block inherits the main actor and traps on the global queue
        private nonisolated static func join(_ local: Int32, _ remote: Int32, record: Lines) {
            let done = DispatchGroup()
            relay(from: local, to: remote, record: record, done: done)
            relay(from: remote, to: local, record: nil, done: done)
            done.notify(queue: .global()) {
                close(local)
                close(remote)
                record.joinClosed()
            }
        }

        private nonisolated static func relay(from source: Int32, to destination: Int32, record: Lines?, done: DispatchGroup) {
            done.enter()
            Thread {
                var pending = Data()
                var chunk = [UInt8](repeating: 0, count: 16 * 1024)
                while true {
                    let count = read(source, &chunk, chunk.count)
                    guard count > 0 else { break }
                    if let record {
                        pending.append(contentsOf: chunk[0..<count])
                        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                            record.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
                            pending.removeSubrange(pending.startIndex...newline)
                        }
                    }
                    var offset = 0
                    while offset < count {
                        let written = chunk[offset..<count].withUnsafeBytes { Darwin.write(destination, $0.baseAddress, $0.count) }
                        guard written > 0 else { break }
                        offset += written
                    }
                }
                Darwin.shutdown(destination, SHUT_WR)
                done.leave()
            }.start()
        }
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

    private struct BridgedPair {
        let server: ControlServer
        let store: AppStore
        let origin: Session
        let viewer: Session
        let socketPath: String
        let cli: String
    }

    private func bridgedPair(dropKind: (@Sendable (String) -> Bool)? = nil) throws -> BridgedPair {
        let library = WindowLibrary(directory: stateDir)
        let socketPath = "/tmp/agterm-e2e-\(UUID().uuidString.prefix(8)).sock"
        let server = ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
            identity: AppIdentity(version: "9.9.9"),
            socketPath: socketPath
        )
        servers.append(server)
        addTeardownBlock {
            unlink(socketPath)
            unlink(socketPath + ".lock")
        }
        server.start()
        XCTAssertNotNil(server.boundSocketPath)
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let origin = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory()))
        origin.surface = GhosttySurfaceView(workingDirectory: NSHomeDirectory(), backedByZmx: true)
        let viewer = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(),
                                                    remoteHost: "buildbox"))
        store.bindRemote(RemoteBinding(remoteSessionID: origin.id.uuidString,
                                       daemonsByLocalPane: [viewer.paneIdentity: ZmxSupport.daemonName(for: origin.paneIdentity)],
                                       presentationVersion: PresentationCodec.version), forSession: viewer.id)
        let cli = try XCTUnwrap(Bundle.main.executableURL).deletingLastPathComponent()
            .appendingPathComponent("agtermctl").path
        server.remoteTransport = BridgeTransport(argv: [cli, "zmx", "present", origin.id.uuidString,
                                                        "--socket", socketPath], dropKind: dropKind)

        server.startRemotePresentation(for: viewer)
        waitUntil("the viewer's stream connects") { viewer.remotePresentation?.connection == .connected }
        waitUntil("the viewer is granted the presenter role") { viewer.remotePresentation?.mode == .presenter }
        return BridgedPair(server: server, store: store, origin: origin, viewer: viewer, socketPath: socketPath, cli: cli)
    }

    func testLayoutTravelsOverTheBridgeWithoutOpeningPanesAndClosesARemovedHeldReplica() throws {
        let pair = try bridgedPair()
        let services = agtermApp.SurfaceServices(library: pair.server.library, actions: AppActions(library: pair.server.library),
                                                 zmxForegroundResolver: nil, spawnRegistry: nil,
                                                 launchContext: agtermApp.LaunchSpawnContext())
        let replica = agtermApp.makeSurface(for: pair.viewer, store: pair.store, env: [:], services: services)
        pair.viewer.surface = replica
        pair.store.setSplitVisibility(pair.origin.id, shown: true, axis: .topBottom)
        pair.store.applyControlStatus(AgentIndicator(status: .blocked), forSession: pair.origin.id)
        waitUntil("the update after the layout arrives") { pair.viewer.agentIndicator.status == .blocked }
        XCTAssertFalse(pair.viewer.hasSplit)
        XCTAssertNil(pair.viewer.splitSurface)
        try XCTUnwrap(replica.onExitHeld)()
        XCTAssertNotNil(pair.store.session(withID: pair.viewer.id))

        pair.origin.splitSurface = GhosttySurfaceView(workingDirectory: "/tmp", backedByZmx: true)
        pair.store.closePrimaryPane(pair.origin.id)

        waitUntil("the layout removes the held replica") { pair.store.session(withID: pair.viewer.id) == nil }
        XCTAssertTrue(replica.isDestroyed)
        XCTAssertNil(pair.server.remoteClients[pair.viewer.id])
    }

    func testStatusAndHudTravelFromAnOriginSessionToItsViewerAndLeaveWithTheStream() throws {
        let pair = try bridgedPair()
        let (server, store, origin, viewer) = (pair.server, pair.store, pair.origin, pair.viewer)

        store.applyControlStatus(AgentIndicator(status: .blocked, blink: true), forSession: origin.id)
        waitUntil("the origin's status reaches the viewer row") { viewer.agentIndicator.status == .blocked }
        XCTAssertTrue(viewer.agentIndicator.blink)

        XCTAssertTrue(server.openHud(origin.id.uuidString, window: nil, spec: HudSpec(message: "deploying")).ok)
        waitUntil("the origin's HUD is painted on the viewer") {
            viewer.hudActive && self.body(of: viewer).contains("deploying")
        }
        XCTAssertFalse(DeckPaneGates.coverActive(viewer), "the deck mounts it as a passive panel")
        XCTAssertFalse(OverlayPanelStyle.resolve(viewer).interactive)
        XCTAssertEqual(viewer.hudSpec?.message, "deploying")
        XCTAssertEqual(store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == origin.id.uuidString }?
            .presenters, ControlPresentersNode(mirrors: 0, presenter: true, viewers: 1))

        server.shutdownPresentationStreams()
        waitUntil("the mirrored status and HUD leave with the stream") {
            viewer.agentIndicator.status == .idle && !viewer.hudActive
        }
        XCTAssertEqual(viewer.remotePresentation?.mode, .mirror)
        XCTAssertTrue(origin.hudActive, "the origin keeps drawing its own panel")
        XCTAssertEqual(origin.agentIndicator.status, .blocked)
    }

    func testInfoTravelsFromAnOriginSessionToItsViewerExpiresThereAndLeavesWithTheStream() throws {
        let pair = try bridgedPair()
        let (server, store, origin, viewer) = (pair.server, pair.store, pair.origin, pair.viewer)
        let timed = try SessionInfo.make(source: "3 agents", markdown: false, hideAfter: 30).get()

        XCTAssertTrue(server.setSessionInfo(origin.id.uuidString, window: nil, info: timed).ok)
        waitUntil("the origin's info line reaches the viewer row") { viewer.effectiveInfo?.source == "3 agents" }
        XCTAssertNil(viewer.info, "a mirrored line never lands in the local slot")
        XCTAssertEqual(store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == viewer.id.uuidString }?
            .infoHideAfter, 30)
        XCTAssertNil(server.infoAutoHide[viewer.id], "the viewer arms no timer of its own")

        let brief = try SessionInfo.make(source: "brief", markdown: false, hideAfter: 0.2).get()
        XCTAssertTrue(server.setSessionInfo(origin.id.uuidString, window: nil, info: brief).ok)
        waitUntil("the origin's expiry clears the viewer row") { viewer.effectiveInfo == nil && origin.info == nil }

        XCTAssertTrue(server.setSessionInfo(origin.id.uuidString, window: nil, info: timed).ok)
        waitUntil("the line is back on the viewer") { viewer.effectiveInfo != nil }
        server.shutdownPresentationStreams()
        waitUntil("the mirrored line leaves with the stream") { viewer.effectiveInfo == nil }
        XCTAssertEqual(origin.info?.source, "3 agents", "the origin keeps its own line")
    }

    func testAnAskAndAnOverlayJobHandedToTheViewerCompleteOnTheOrigin() throws {
        let pair = try bridgedPair()
        let (server, origin, viewer) = (pair.server, pair.origin, pair.viewer)
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: origin.paneIdentity)
        let notice = try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):follower:1"))
        _ = ZmxLeadBook.shared.apply(notice, pane: origin.paneIdentity)
        defer { ZmxLeadBook.shared.forget(pane: origin.paneIdentity) }
        let ask = PendingAsk(id: UUID().uuidString, title: "deploy?",
                             buttons: [ControlAskButton(id: "yes", label: "Yes"), ControlAskButton(id: "no", label: "No")])

        XCTAssertTrue(server.openAsk(ask, target: origin.id.uuidString, window: nil, placement: ControlAskPlacement(),
                                     follow: false).ok)
        waitUntil("the ask is drawn on the viewer") { viewer.askReplica && viewer.askPending?.id == ask.id }
        XCTAssertTrue(origin.askPresentedRemotely, "the origin's dialog is gated off")
        viewer.resolveAsk(id: ask.id, ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0))
        waitUntil("the viewer's answer completes the caller") {
            server.askResult(ask.id, window: nil).result?.ask?.result == .answered
        }
        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask?.id, "yes")

        let ranFile = "/tmp/agterm-e2e-ran-\(UUID().uuidString.prefix(8))"
        defer { unlink(ranFile) }
        let options = ControlSessionOverlayOpenOptions(command: "echo ran >> \(ranFile); exit 7", cwd: "/tmp", wait: false,
                                                       sizePercent: nil, backgroundColor: nil, follow: false, pane: nil)
        XCTAssertTrue(server.openSessionOverlay(origin.id.uuidString, window: nil, options: options).ok)
        waitUntil("the overlay is shown on the viewer") { viewer.overlayReplica != nil }
        XCTAssertTrue(DeckPaneGates.coverActive(viewer))
        XCTAssertFalse(DeckPaneGates.coverActive(origin), "the origin's session stays uncovered")
        let job = try XCTUnwrap(viewer.overlayReplica?.job)
        let handed = try XCTUnwrap(viewer.overlayCommand)
        let token = try XCTUnwrap(handed.firstMatch(of: /--token[^0-9A-F]*([0-9A-F-]{36})/)?.1, "the viewer hands its helper the offer token")

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        helper.arguments = ["-q", "/dev/null", "/bin/sh", "-c",
                            "'\(pair.cli)' session overlay run-job \(job) --token \(token) --socket '\(pair.socketPath)'; true"]
        helper.standardInput = Pipe()
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
        defer { if helper.isRunning { kill(helper.processIdentifier, SIGKILL) } }

        waitUntil("the program's status is the origin's result") {
            server.sessionOverlayResult(origin.id.uuidString, window: nil, pane: nil).result?.exitCode == 7
        }
        XCTAssertEqual(try String(contentsOfFile: ranFile, encoding: .utf8), "ran\n", "the program ran once")
    }

    private func follow(_ origin: Session) {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: origin.paneIdentity)
        if let notice = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):follower:1") {
            _ = ZmxLeadBook.shared.apply(notice, pane: origin.paneIdentity)
        }
        addTeardownBlock { @MainActor in ZmxLeadBook.shared.forget(pane: origin.paneIdentity) }
    }

    private func relay(_ pair: BridgedPair) -> RelayLauncher {
        let launcher = RelayLauncher(cli: pair.cli, socketPath: pair.socketPath)
        pair.server.pageLauncher = launcher
        addTeardownBlock { @MainActor in for helper in launcher.helpers { helper.terminate() } }
        return launcher
    }

    private func pageDir(_ files: [String: String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-e2e-page-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: dir.appendingPathComponent(name)) }
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func openPage(_ pair: BridgedPair, in dir: URL) throws -> ControlResponse {
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       page: .file(path: dir.appendingPathComponent("index.html").path,
                                                                   grantRoot: dir.path),
                                                       javascript: true)
        return pair.server.openSessionOverlay(pair.origin.id.uuidString, window: nil, options: options)
    }

    func testAFilePageHandedToTheViewerSubmitsThroughItsChannel() throws {
        let pair = try bridgedPair()
        follow(pair.origin)
        let launcher = relay(pair)
        var replicas: Set<UUID> = []
        let report = pair.store.onReplicaPageChanged
        pair.store.onReplicaPageChanged = { replicas.insert($0); report?($0) }
        let dir = try pageDir([
            "style.css": "#p { color: rgb(1, 2, 3); }",
            "index.html": """
                <title>E</title><link rel="stylesheet" href="style.css"><p id="p">x</p>
                <script>window.addEventListener('load', () => agterm.request('session.overlay.submit',
                  {args: {value: getComputedStyle(document.getElementById('p')).color}}))</script>
                """,
        ])

        let opened = try openPage(pair, in: dir)

        XCTAssertTrue(opened.ok, opened.error ?? "")
        let page = try XCTUnwrap(opened.result?.pageID.flatMap(UUID.init(uuidString:)))
        waitUntil("the viewer's submit reaches the origin's ledger") {
            pair.server.htmlPageResult(page).result?.pageOutcome?.outcome == .submitted
        }
        XCTAssertEqual(pair.server.htmlPageResult(page).result?.pageOutcome?.value, "rgb(1, 2, 3)")
        let sent = launcher.toOrigin.frames
        XCTAssertTrue(sent.contains { if case .resource(_, let path) = $0 { path == dir.appendingPathComponent("style.css").path } else { false } })
        XCTAssertTrue(sent.contains { if case .bridge(_, let request) = $0 { request.contains("session.overlay.submit") } else { false } })
        XCTAssertFalse(replicas.isEmpty)
        for local in replicas { XCTAssertNil(HtmlPageOutcomes.shared.outcome(for: local)) }
        XCTAssertTrue(pair.origin.remoteOverlays.slots.isEmpty)
    }

    func testTheOriginReadsTheViewersPageStateAndPresenterLossBringsItHere() throws {
        let pair = try bridgedPair()
        follow(pair.origin)
        let launcher = relay(pair)
        let dir = try pageDir(["index.html": "<title>S</title><p>still</p>"])
        let index = dir.appendingPathComponent("index.html").path

        let opened = try openPage(pair, in: dir)

        let page = try XCTUnwrap(opened.result?.pageID.flatMap(UUID.init(uuidString:)))
        let node: () -> ControlHtmlOverlayNode? = {
            pair.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == pair.origin.id.uuidString }?.htmlOverlays?.first
        }
        waitUntil("the viewer's page state reaches the origin") { node()?.title == "S" && node()?.page == index }
        XCTAssertEqual(node()?.remote, true)
        XCTAssertEqual(node()?.id, page.uuidString)

        pair.server.shutdownPresentationStreams()

        waitUntil("presenter loss brings the page here") { pair.origin.htmlOverlay?.id == page }
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page)?.outcome, .pending)
        XCTAssertTrue(pair.origin.remoteOverlays.slots.isEmpty)
        waitUntil("the viewer's replica is gone") { pair.viewer.htmlOverlay == nil && pair.server.replicaPages.isEmpty }
        waitUntil("the channel's helper is gone") { launcher.toOrigin.joinsClosed == 1 }
    }

    func testAnOlderPresenterKeepsTheRefusal() throws {
        let pair = try bridgedPair(dropKind: { $0.hasPrefix("page.") })
        follow(pair.origin)
        let dir = try pageDir(["index.html": "<p>x</p>"])

        XCTAssertEqual(try openPage(pair, in: dir).error, OverlayHtmlError.presenter)
        XCTAssertTrue(pair.origin.remoteOverlays.slots.isEmpty)
    }

    func testAMarkdownPageHandedToTheViewerRendersAndReloadsOverItsOneChannel() throws {
        let pair = try bridgedPair()
        follow(pair.origin)
        let launcher = relay(pair)
        let dir = try pageDir(["README.md": "# One\n\n![s](shot.png)\n"])
        let readme = dir.appendingPathComponent("README.md").path, shot = dir.appendingPathComponent("shot.png")
        try png(width: 30, height: 10).write(to: shot)

        let opened = openContent(pair, .markdown(path: readme))

        XCTAssertTrue(opened.ok, opened.error ?? "")
        waitUntil("the viewer renders the page") { pair.viewer.htmlOverlay?.loadState == .loaded }
        let web = try XCTUnwrap(HtmlOverlayRegistry.shared.existing(try XCTUnwrap(pair.viewer.htmlOverlay?.id))?.webView)
        waitForScript("document.querySelector('h1')?.textContent ?? ''", in: web, "One")
        waitForScript("document.images[0] ? document.images[0].naturalWidth : 0", in: web, "30")
        let node = viewerNode(pair)
        XCTAssertEqual(node?.markdown, readme)
        XCTAssertEqual(node?.replica, true)

        try Data("# Two\n\n![s](shot.png)\n".utf8).write(to: URL(fileURLWithPath: readme))
        try png(width: 40, height: 10).write(to: shot)
        XCTAssertTrue(pair.server.reloadSessionOverlay(pair.origin.id.uuidString, window: nil, pane: nil, current: false).ok)
        waitForScript("document.querySelector('h1')?.textContent ?? ''", in: web, "Two")
        waitForScript("document.images[0] ? document.images[0].naturalWidth : 0", in: web, "40")
        try Data("# Three\n".utf8).write(to: URL(fileURLWithPath: readme))
        XCTAssertTrue(pair.server.reloadSessionOverlay(pair.origin.id.uuidString, window: nil, pane: nil, current: true).ok)
        waitForScript("document.querySelector('h1')?.textContent ?? ''", in: web, "Three")

        XCTAssertEqual(launcher.helpers.count, 1)
        let asked = launcher.toOrigin.frames.compactMap { if case .resource(_, let path) = $0 { path } else { nil } }
        XCTAssertEqual(asked.filter { $0 == readme }.count, 3)
        XCTAssertEqual(asked.filter { $0 == shot.path }.count, 2)
    }

    func testAnUnsizedImageHandedToTheViewerIsSizedThereAndReportedAsAnImage() throws {
        let pair = try bridgedPair()
        follow(pair.origin)
        _ = relay(pair)
        let shot = try pageDir([:]).appendingPathComponent("shot.png")
        try png(width: 300, height: 200).write(to: shot)

        let opened = openContent(pair, .image(path: shot.path))

        XCTAssertTrue(opened.ok, opened.error ?? "")
        waitUntil("the viewer shows the picture") { pair.viewer.htmlOverlay?.loadState == .loaded }
        let web = try XCTUnwrap(HtmlOverlayRegistry.shared.existing(try XCTUnwrap(pair.viewer.htmlOverlay?.id))?.webView)
        waitForScript("document.images[0] ? document.images[0].naturalWidth : 0", in: web, "300")
        XCTAssertEqual(pair.viewer.overlaySizePercent, ImagePage.basePercent)
        XCTAssertFalse(pair.viewer.overlayPoints.isEmpty)
        XCTAssertEqual(viewerNode(pair)?.image, shot.path)
        XCTAssertFalse(pair.origin.overlayActive)
        let fitted = pair.viewer.overlayPoints

        let resized = pair.server.resizeSessionOverlay(pair.origin.id.uuidString, window: nil, sizePercent: nil,
                                                       points: OverlayPointSize(width: 600))

        XCTAssertTrue(resized.ok, resized.error ?? "")
        waitUntil("the viewer takes the width") { pair.viewer.overlayPoints.width == 600 }
        XCTAssertEqual(pair.viewer.overlayPoints.height, fitted.height)
        XCTAssertNotNil(fitted.height)
    }

    func testATextPageHandedToTheViewerKeepsItsLineAndFailsOnceItsFileOutgrowsTheCap() throws {
        let pair = try bridgedPair()
        follow(pair.origin)
        _ = relay(pair)
        let dir = try pageDir(["main.go": "package main\n\nfunc main() {}\n"])
        let main = dir.appendingPathComponent("main.go")

        XCTAssertTrue(openContent(pair, .text(path: main.path, line: 3)).ok)

        waitUntil("the viewer shows the text") { pair.viewer.htmlOverlay?.loadState == .loaded }
        XCTAssertEqual(viewerNode(pair)?.text?.line, 3)
        try Data(count: TextPage.maxBytes + 1).write(to: main)
        XCTAssertTrue(pair.server.reloadSessionOverlay(pair.origin.id.uuidString, window: nil, pane: nil, current: false).ok)
        waitUntil("the oversized file fails the page") { pair.viewer.htmlOverlay?.loadState == .failed }
        XCTAssertEqual(pair.viewer.htmlOverlay?.loadError, "file is too large for the page: \(main.path)")
    }

    func testAPresenterWithoutContentPagesRefusesThemAndStillTakesAFilePage() throws {
        let content = PresentationHub.pageContentKind
        let pair = try bridgedPair(dropKind: { $0 == content })
        follow(pair.origin)
        _ = relay(pair)
        let dir = try pageDir(["index.html": "<p>x</p>", "README.md": "# x\n"])

        XCTAssertEqual(openContent(pair, .markdown(path: dir.appendingPathComponent("README.md").path)).error,
                       OverlayHtmlError.presenter)
        XCTAssertTrue(pair.origin.remoteOverlays.slots.isEmpty)
        XCTAssertTrue(try openPage(pair, in: dir).ok)
    }

    func testAnOriginClickOnAnImageInAFollowedSessionOpensOnThePresenter() throws {
        let pair = try bridgedPair()
        follow(pair.origin)
        _ = relay(pair)
        let shot = try pageDir([:]).appendingPathComponent("shot.png")
        try png(width: 20, height: 20).write(to: shot)
        var shown: Bool?

        pair.server.openImageLink(shot, session: pair.origin.id) { shown = $0 }

        waitUntil("the click resolves") { shown != nil }
        XCTAssertEqual(shown, true)
        waitUntil("the viewer shows the picture") { pair.viewer.htmlOverlay?.loadState == .loaded }
        XCTAssertFalse(pair.origin.overlayActive)
    }

    private func openContent(_ pair: BridgedPair, _ page: HtmlSource) -> ControlResponse {
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil,
                                                       backgroundColor: nil, page: page)
        return pair.server.openSessionOverlay(pair.origin.id.uuidString, window: nil, options: options)
    }

    private func viewerNode(_ pair: BridgedPair) -> ControlHtmlOverlayNode? {
        pair.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == pair.viewer.id.uuidString }?.htmlOverlays?.first
    }

    private func png(width: Int, height: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func waitForScript(_ script: String, in view: WKWebView, _ expected: String) {
        let met = expectation(description: script)
        var last = ""
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(8)
            while Date() < deadline {
                last = (try? await view.evaluateJavaScript("String(\(script))") as? String) ?? ""
                if last == expected { break }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            met.fulfill()
        }
        wait(for: [met], timeout: 10)
        XCTAssertEqual(last, expected, script)
    }

    private struct NamedOrigin {
        let server: ControlServer
        let store: AppStore
        let session: Session
        let transport: FakePresentationTransport
    }

    private func namedOrigin(presenter: Bool) throws -> NamedOrigin {
        let fix = try fixture()
        let endpoint = ControlZmxEndpoint(executable: "/zmx", socketDirectory: "/tmp/zmx")
        fix.store.bindRemote(RemoteBinding(remoteSessionID: "s1",
                                           daemonsByLocalPane: [fix.session.paneIdentity: ZmxSupport.daemonName(for: UUID())],
                                           presentationVersion: 1,
                                           origin: RemoteBinding.Origin(host: "buildbox", endpoint: endpoint, sessionName: "s1")),
                             forSession: fix.session.id)
        fix.session.customName = "mine"
        let transport = FakePresentationTransport()
        fix.server.remoteTransport = transport
        fix.server.startRemotePresentation(for: fix.session)
        try transport.feed(.hello(PresentationHello(version: 1, kinds: ["status", PresentationHub.nameKind],
                                                    mode: presenter ? .presenter : .mirror)))
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil, name: "")))
        if presenter { try transport.feed(.presenterGranted) }
        return NamedOrigin(server: fix.server, store: fix.store, session: fix.session, transport: transport)
    }

    private func sentRenames(_ transport: FakePresentationTransport) -> [PresentationRename] {
        transport.links.last?.sent.compactMap { if case .rename(let rename) = $0 { rename } else { nil } } ?? []
    }

    func testSessionRenameWaitsForTheOriginWhileTheSocketServesOthersAndReadsBackItsName() async throws {
        let fix = try namedOrigin(presenter: true)
        fix.server.start()
        let path = try XCTUnwrap(fix.server.boundSocketPath)
        let id = fix.session.id.uuidString

        let reply = ControlSocketTestClient.offThread {
            ControlSocketTestClient.roundTrip(ControlRequest(cmd: .sessionRename, target: id, args: ControlArgs(name: "api")), at: path)
        }
        let deadline = Date().addingTimeInterval(5)
        while sentRenames(fix.transport).isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        let sent = try XCTUnwrap(sentRenames(fix.transport).last)
        let probe = await ControlSocketTestClient.offThread { ControlSocketTestClient.roundTrip(ControlRequest(cmd: .windowList), at: path) }.value
        try fix.transport.feed(.renameResult(PresentationRenameResult(id: sent.id, name: "api")))
        let answer = await reply.value

        XCTAssertEqual(probe?.ok, true, "a second command is answered while the rename waits")
        XCTAssertEqual(answer?.ok, true, answer?.error ?? "no reply")
        XCTAssertNil(fix.session.customName)
        XCTAssertEqual(fix.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == id }?.name, "api")
    }

    func testSessionRenameFromAMirrorIsRefusedAndKeepsTheLocalName() async throws {
        let fix = try namedOrigin(presenter: false)

        let reply = await fix.server.renameSession(fix.session.id.uuidString, window: nil, name: "api")

        XCTAssertEqual(reply.ok, false)
        XCTAssertEqual(reply.error, RenameError.notPresenter)
        XCTAssertEqual(fix.session.customName, "mine")
        XCTAssertTrue(sentRenames(fix.transport).isEmpty)
    }
}
