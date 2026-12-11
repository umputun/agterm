import AppKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerAskTests: XCTestCase {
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

    func testOnlyAnAttachedMacReportingThePaneInViewSilencesThePhone() throws {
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
        server.phonePaired = { true }
        server.originLiveActive = { true }
        let push = server.wired(PhonePush(book: book, phones: phones, hostName: "studio", send: { sent.add($0) }))
        let wiredQuiet = push.paneQuiet
        var judged = 0
        push.paneQuiet = { session, pane in
            let quiet = await wiredQuiet(session, pane)
            judged += 1
            return quiet
        }
        server.phonePush = push
        server.attachPresentationHub()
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
        server.refreshWindowCache()

        waitUntil("both panes were judged") { judged == 2 }
        waitUntil("one alert sent") { !sent.alerts.isEmpty }
        drainMainQueue()
        XCTAssertEqual(sent.alerts.map(\.session), [idle.id.uuidString.lowercased()])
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

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { DispatchQueue.main.async { drained.fulfill() } }
        wait(for: [drained], timeout: 5)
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
