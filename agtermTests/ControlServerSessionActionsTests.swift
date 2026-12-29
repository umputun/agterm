import AppKit
import SwiftUI
import XCTest
@testable import agterm
import agtermCore

/// Hosted coverage for `ControlServer`'s session actions, which need the real app target for window
/// resolution and the store registry.
@MainActor
final class ControlServerSessionActionsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var actions: AppActions!
    private var server: ControlServer!

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-control-session-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            actions = AppActions(library: library)
            server = ControlServer(
                library: library,
                actions: actions,
                settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                socketPath: stateDir.appendingPathComponent("control.sock").path
            )
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            HtmlOverlayRegistry.shared.setZoom(1, viewers: 1)
            server = nil
            actions = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
            stateDir = nil
        }
        try await super.tearDown()
    }

    func testAPageOpensWithItsIdAndASubmitIsReadBackByThatId() throws {
        let (_, session) = try addSession()
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil,
                                                       backgroundColor: nil, follow: false, pane: nil,
                                                       page: .file(path: "/tmp/pick.html", grantRoot: nil))
        let opened = server.openSessionOverlay(session.id.uuidString, window: nil, options: options)
        XCTAssertTrue(opened.ok, opened.error ?? "")
        XCTAssertEqual(opened.result?.id, session.id.uuidString)
        let pageID = try XCTUnwrap(opened.result?.pageID.flatMap(UUID.init(uuidString:)))
        XCTAssertEqual(server.htmlPageResult(pageID).result?.pageOutcome?.outcome, .pending)

        let submitted = server.submitSessionOverlay(session.id.uuidString, window: nil, pane: nil, value: "feature-x")
        XCTAssertTrue(submitted.ok, submitted.error ?? "")
        XCTAssertFalse(session.overlayActive)
        XCTAssertEqual(server.htmlPageResult(pageID).result?.pageOutcome,
                       ControlHtmlPageOutcome(pageID: pageID.uuidString, outcome: .submitted, value: "feature-x"))
        let again = server.submitSessionOverlay(session.id.uuidString, window: nil, pane: nil, value: "x")
        XCTAssertEqual(again.error, OverlayHtmlError.noOverlay)
    }

    @MainActor private final class Replies {
        var values: [(Any?, String?)] = []
    }

    @MainActor private final class Gate {
        private var continuation: CheckedContinuation<Void, Never>?
        var held = false
        var dispatched = 0

        func wait() async {
            held = true
            await withCheckedContinuation { continuation = $0 }
        }

        func open() {
            continuation?.resume()
            continuation = nil
        }
    }

    private func openPage(in store: AppStore, _ session: Session) throws -> HtmlOverlayPage {
        let file = stateDir.appendingPathComponent("page-\(UUID().uuidString).html")
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        try "<title>P</title>".write(to: file, atomically: true, encoding: .utf8)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil,
                                                       backgroundColor: nil, follow: false, pane: nil,
                                                       page: .file(path: file.path, grantRoot: nil))
        XCTAssertTrue(server.openSessionOverlay(session.id.uuidString, window: nil, options: options).ok)
        return try HtmlOverlayRegistry.shared.webPage(for: try XCTUnwrap(session.htmlOverlay), store: store)
    }

    private func send(_ body: [String: Any], from page: HtmlOverlayPage) -> Replies {
        let replies = Replies()
        page.handleBridgeRequest(body, mainFrame: true) { replies.values.append(($0, $1)) }
        return replies
    }

    private func settle(_ replies: Replies) async throws {
        let deadline = Date().addingTimeInterval(5)
        while replies.values.isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(replies.values.count, 1, "a request is answered exactly once")
    }

    func testARequestHeldAcrossAnAppSessionCloseStillAnswersOnceAndThePageGoesSilent() async throws {
        let (store, session) = try addSession()
        let page = try openPage(in: store, session)
        let real = try XCTUnwrap(HtmlOverlayRegistry.shared.dispatch)
        let gate = Gate()
        HtmlOverlayRegistry.shared.dispatch = { request in
            gate.dispatched += 1
            await gate.wait()
            return await real(request)
        }
        defer { HtmlOverlayRegistry.shared.dispatch = real }

        let held = send(["cmd": "session.rename", "args": ["name": "late"]], from: page)
        let deadline = Date().addingTimeInterval(5)
        while !gate.held, Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(server.closeSession(session.id.uuidString, window: nil).ok)
        gate.open()
        try await settle(held)
        XCTAssertNotNil(held.values.first?.1, "the rename reaches a session that is gone")

        let later = send(["cmd": "session.rename", "args": ["name": "again"]], from: page)
        try await settle(later)
        XCTAssertEqual(later.values.first?.1, "page closed")
        XCTAssertEqual(gate.dispatched, 1)
    }

    private func persistentOptions() throws -> ControlSessionOverlayOpenOptions {
        ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                         page: .url(try XCTUnwrap(URL(string: "http://127.0.0.1:1/"))), persistent: true)
    }

    private func overlayOptions(follow: Bool, pane: OverlayPane? = nil) -> ControlSessionOverlayOpenOptions {
        ControlSessionOverlayOpenOptions(command: "true", cwd: nil, wait: false, sizePercent: nil,
                                         backgroundColor: nil, follow: follow, pane: pane)
    }

    private func addSession() throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        return (store, try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory())))
    }

    // regression: one zoom for every page, so a review's text size changed the web pages too
    func testTheTextSizeOfAViewerAndTheZoomOfAWebPageAreApart() throws {
        let (store, web) = try addSession(), (_, viewer) = try addSession(), registry = HtmlOverlayRegistry.shared
        XCTAssertNil(store.openHtmlOverlay(web.id, pane: nil, overlay: HtmlOverlay(source: .file(path: "/tmp/p.html", grantRoot: nil)), sizePercent: nil))
        XCTAssertNil(store.openHtmlOverlay(viewer.id, pane: nil, overlay: HtmlOverlay(source: .markdown(path: "/tmp/p.md")), sizePercent: nil))
        let page = try registry.webPage(for: try XCTUnwrap(web.htmlOverlay), store: store)
        let text = try XCTUnwrap(registry.page(for: try XCTUnwrap(viewer.htmlOverlay), store: store) as? NativeTextPage)
        defer { [page.id, text.id].forEach(registry.release) }

        XCTAssertTrue(server.font(viewer.id.uuidString, window: nil, pane: nil, action: "increase_font_size:1").ok)
        XCTAssertEqual([text.theme.zoom, page.webView.pageZoom], [1.15, 1])
        XCTAssertTrue(server.font(web.id.uuidString, window: nil, pane: nil, action: "decrease_font_size:1").ok)
        XCTAssertEqual([text.theme.zoom, page.webView.pageZoom], [1.15, 0.85])

        let saved = SettingsStore(directory: stateDir).load()
        XCTAssertEqual([saved.viewerZoom, saved.htmlOverlayZoom], [1.15, 0.85])

        // a covered right pane whose terminal had not started was refused, though the page over it can zoom
        let right = { self.server.font(viewer.id.uuidString, window: nil, pane: .right, action: "reset_font_size") }
        XCTAssertEqual(right().error, "session has no split pane")
        store.toggleSplit(viewer.id)
        XCTAssertNil(viewer.splitSurface)
        XCTAssertTrue(right().ok)
        XCTAssertEqual(text.theme.zoom, 1)
    }

    func testASplitAnotherMacAttachesLeavesTheFocusedPaneAndTheKeyboardAlone() async throws {
        let (store, session) = try addSession()
        store.selectSession(session.id)
        let id = try XCTUnwrap(library.activeWindowID)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        WindowRegistry.shared.register(id, window: window)
        defer { WindowRegistry.shared.unregister(id) }
        let (pane, other) = (FocusableView(), FocusableView())
        window.contentView?.addSubview(pane)
        window.contentView?.addSubview(other)
        XCTAssertTrue(window.makeFirstResponder(pane))
        var args = ControlArgs(mode: "on")
        args.attachPending = true

        let response = await server.dispatch(ControlRequest(cmd: .sessionSplit, target: session.id.uuidString, args: args))

        XCTAssertTrue(response.ok, response.error ?? "")
        XCTAssertTrue(session.isSplit)
        XCTAssertFalse(session.splitFocused)

        pane.removeFromSuperview()
        XCTAssertTrue(window.firstResponder === window)
        window.contentView?.addSubview(pane)
        for _ in 0..<30 where window.firstResponder !== pane { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(window.firstResponder === pane)

        XCTAssertTrue(window.makeFirstResponder(other))
        actions.keepKeyboard(on: pane, of: session)
        XCTAssertTrue(window.firstResponder === other)
    }

    func testAHideFromTheOriginGivesTheKeyboardBackToItsPane() async throws {
        let (store, session) = try addSession()
        store.selectSession(session.id)
        store.toggleSplit(session.id)
        session.surface = SessionRestoreTestSurface(paneToken: "left")
        session.splitSurface = SessionRestoreTestSurface(paneToken: "right")
        let (left, right) = (UUID(), UUID())
        store.bindRemote(RemoteBinding(remoteSessionID: "origin", daemonsByLocalPane: [
            session.paneIdentity: ZmxSupport.daemonName(for: left),
            try XCTUnwrap(session.splitPaneIdentity): ZmxSupport.daemonName(for: right),
        ], presentationVersion: 1), forSession: session.id)
        let id = try XCTUnwrap(library.activeWindowID)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        WindowRegistry.shared.register(id, window: window)
        defer { WindowRegistry.shared.unregister(id) }
        let pane = FocusableView()
        window.contentView?.addSubview(pane)
        XCTAssertTrue(window.makeFirstResponder(pane))
        server.attachPresentationHub()

        store.applyRemoteLayout(PresentationLayout(panes: [left, right], primary: left, axis: "vertical", shown: false),
                                forSession: session.id, attach: NoAttachLines())
        XCTAssertFalse(session.isSplit)
        pane.removeFromSuperview()
        window.contentView?.addSubview(pane)

        for _ in 0..<30 where window.firstResponder !== pane { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(window.firstResponder === pane)
    }

    func testClosingTheSplitLeavesTheKeyboardInTheSurvivorsFindField() throws {
        let (store, session) = try addSession()
        store.selectSession(session.id)
        store.toggleSplit(session.id)
        let left = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        defer { left.teardown(); left.removeFromSuperview() }
        let id = try XCTUnwrap(library.activeWindowID)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        WindowRegistry.shared.register(id, window: window)
        defer { WindowRegistry.shared.unregister(id) }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 24))
        window.contentView?.addSubview(left)
        window.contentView?.addSubview(field)
        session.surface = left
        session.searchActive = true
        session.searchSurface = left
        XCTAssertTrue(window.makeFirstResponder(field))
        let editor = try XCTUnwrap(window.firstResponder as? NSText)

        XCTAssertTrue(server.closeSessionSplit(session.id.uuidString, window: nil).ok)

        XCTAssertFalse(session.hasSplit)
        XCTAssertTrue(window.firstResponder === editor)
    }

    func testSwapImmediatelyAfterSplitOnWaitsForBothSlots() async throws {
        let (_, session) = try addSession()
        XCTAssertTrue(server.splitSession(session.id.uuidString, window: nil, mode: "on").ok)
        let primary = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        let split = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        split.setPaneRole(.split)
        let realize = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 60_000_000)
            session.surface = primary
            session.splitSurface = split
        }

        let response = await server.swapSessionPanes(session.id.uuidString, window: nil)
        await realize.value

        XCTAssertTrue(response.ok, response.error ?? "")
        XCTAssertTrue(session.surface === split)
        XCTAssertTrue(session.splitSurface === primary)
    }

    // an accepted page no view had shown yet did not block a clear, which then failed that page for good
    func testAnAcceptedPersistentPageBlocksAClearBeforeAnyViewShowsIt() async throws {
        let (store, session) = try addSession()
        let registry = HtmlOverlayRegistry.shared
        let before = registry.profile
        let profile = BrowserProfile(directory: stateDir)
        registry.profile = profile

        let response = server.openSessionOverlay(session.id.uuidString, window: nil, options: try persistentOptions())
        XCTAssertTrue(response.ok, response.error ?? "")
        let overlay = try XCTUnwrap(session.htmlOverlay)

        let refused = await server.clearBrowser()

        XCTAssertEqual(refused, ControlResponse(ok: false, error: "browser.clear: \(BrowserClearError.pagesOpen(1))"))
        XCTAssertEqual(registry.existing(overlay.id)?.usesSavedStore, true)
        XCTAssertTrue(try registry.webPage(for: overlay, store: store).usesSavedStore)
        store.closeOverlay(session.id)
        let cleared = await server.clearBrowser()
        XCTAssertEqual(cleared, ControlResponse(ok: true))
        try await TestBrowserStore.remove(profile)
        registry.profile = before
    }

    // pins #349. A store-only session never gets a view, so its surface stays nil and the poll always runs
    // to exhaustion — which is what makes this deterministic where the e2e version is not. The pre-#349 code
    // returned "session not realized; use select" immediately; both the wire string and the elapsed time
    // discriminate, so restoring the `guard select` fails on the string and dropping the sleep fails on time.
    // The target is created unselected and a SECOND session holds the selection, so making the select
    // unconditional fails the last assertion; the companion below pins the other side of that branch.
    func testTypeWithoutSelectPollsInsteadOfDemandingSelect() async throws {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let target = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory(), select: false))
        let other = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        store.selectSession(other.id)

        let started = Date()
        let response = await server.injectText("ls\n", into: target.id, store: store, select: false, pane: nil)
        let elapsed = Date().timeIntervalSince(started)

        XCTAssertFalse(response.ok, "a surface that never comes up must not report a false ok")
        XCTAssertEqual(response.error, "session not realized", "the no-select path no longer tells callers to select")
        XCTAssertGreaterThan(elapsed, 0.3, "it should ride out the full 12 x 30ms realize poll, not fast-fail")
        XCTAssertEqual(store.selectedSessionID, other.id, "typing without select must leave the selection where it was")
    }

    // MARK: - launch queue preemption

    /// A pane parked in the launch queue: registered with an armed pacer behind a head that never asks, and
    /// already denied once. Only an expedite can grant it, so a granted key proves the command promoted it.
    /// The host never realizes a surface, so every command still answers `session not realized`; what is
    /// under test is whether the pane's turn was spent before that answer.
    @MainActor private struct QueuedPane {
        let view: GhosttySurfaceView
        let registry: SpawnRegistry
        let key: UUID
        var granted: Bool { registry.view(for: key) == nil }
    }

    private func queuePane(in session: Session, split: Bool = false) -> QueuedPane {
        let registry = SpawnRegistry(pacer: SpawnPacer())
        let key = UUID()
        registry.pacer.arm(order: [UUID(), key], burst: [])
        let view = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory())
        registry.enqueue(view, key: key, provider: LaunchSeedProvider(shouldPace: true) { _ in
            LaunchSeed(command: nil, initialInput: nil, waitAfterCommand: false)
        })
        XCTAssertFalse(view.requestSpawnPermit(), "the fixture must start queued")
        if split { session.splitSurface = view } else { session.surface = view }
        return QueuedPane(view: view, registry: registry, key: key)
    }

    func testTypeOnAQueuedShownSplitExpeditesItAndAnAbsentSplitFailsFast() async throws {
        let (store, target) = try addSession()
        store.setSplitVisibility(target.id, shown: true)
        let queued = queuePane(in: target, split: true)
        let (_, bare) = try addSession()

        let shown = await server.injectText("ls\n", into: target.id, store: store, select: false, pane: .right)
        let started = Date()
        let absent = await server.injectText("ls\n", into: bare.id, store: store, select: false, pane: .right)

        XCTAssertEqual(shown.error, "session not realized")
        XCTAssertTrue(queued.granted)
        XCTAssertEqual(absent.error, "session has no split pane")
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.1, "an absent split has nothing to wait for")
    }

    func testTextPaneIDFollowsItsSurfaceAfterSwap() throws {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        session.createSplitTerminal()
        session.surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                             env: ["AGTERM_PANE_ID": "moving-token"])
        session.splitSurface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                                  env: ["AGTERM_PANE_ID": "other-token"])
        session.hasSplit = true

        XCTAssertNil(store.swapPanes(session.id))

        XCTAssertEqual(session.paneAddress(token: "moving-token", pane: .left), .pane(.right))
    }

    // pins an unknown id given alone reading the on-screen pane and answering ok
    func testAnUnknownPaneIDWithoutAPaneIsRefusedByTextTypeAndCursor() async throws {
        let (store, session) = try addSession()
        session.surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                             env: ["AGTERM_PANE_ID": "left-token"])
        let id = session.id.uuidString

        let text = server.readSessionText(id, window: nil,
                                          options: ControlSessionTextOptions(pane: nil, paneID: "gone", all: false, lines: nil))
        let typed = await server.typeSession(id, window: nil,
                                             options: ControlSessionTypeOptions(text: "x", select: false, pane: nil, paneID: "gone"))
        let cursor = server.readSurfaceCursor(id, window: nil, paneID: "gone")

        XCTAssertEqual(text.error, "unknown pane id: gone")
        XCTAssertEqual(typed.error, "unknown pane id: gone")
        XCTAssertEqual(cursor.error, "unknown pane id: gone")
        XCTAssertEqual(store.selectedSessionID, session.id)
    }

    // pins a pane replaced during the realize wait taking the keystrokes meant for the id's terminal
    func testTypeByPaneIDFollowsTheIDThroughTheRealizeWait() async throws {
        let (_, session) = try addSession()
        session.surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                             env: ["AGTERM_PANE_ID": "left-token"])
        let server = try XCTUnwrap(self.server)
        let id = session.id.uuidString

        let typing = Task { @MainActor in
            await server.typeSession(id, window: nil,
                                     options: ControlSessionTypeOptions(text: "x", select: false, pane: nil, paneID: "left-token"))
        }
        try await Task.sleep(nanoseconds: 60_000_000)
        session.surface = GhosttySurfaceView(workingDirectory: NSTemporaryDirectory(),
                                             env: ["AGTERM_PANE_ID": "other-token"])
        let typed = await typing.value

        XCTAssertEqual(typed.error, "unknown pane id: left-token")
    }

    // the pane arm of session.overlay.result: both failure branches, which the hosted e2e only covers on the
    // success path, and the session-wide slot staying untouched by either.
    func testPaneOverlayResultReportsRunningThenMissingThenTheCode() throws {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))

        let never = server.sessionOverlayResult(session.id.uuidString, window: nil, pane: .left)
        XCTAssertFalse(never.ok)
        XCTAssertEqual(never.error, "no overlay result", "a pane that never ran one has no result")

        XCTAssertNil(store.openPaneOverlay(session.id, pane: .left, command: "true"))
        let running = server.sessionOverlayResult(session.id.uuidString, window: nil, pane: .left)
        XCTAssertFalse(running.ok)
        XCTAssertEqual(running.error, "overlay still running")

        store.recordPaneOverlayExit(session.id, pane: .left, code: 3)
        XCTAssertTrue(store.closePaneOverlay(session.id, pane: .left))
        let done = server.sessionOverlayResult(session.id.uuidString, window: nil, pane: .left)
        XCTAssertTrue(done.ok, done.error ?? "")
        XCTAssertEqual(done.result?.exitCode, 3)

        let sessionWide = server.sessionOverlayResult(session.id.uuidString, window: nil, pane: nil)
        XCTAssertFalse(sessionWide.ok)
        XCTAssertEqual(sessionWide.error, "no overlay result", "a pane overlay must not fill the session slot")
    }

    // MARK: - session.hud.*

    private func makeHudSession() throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        return (store, session)
    }

    private final class PresenterSink: PresentationSink {
        var bodies: [PresentationFrame.Body] = []
        var generation = 0

        func offer(_ frame: PresentationFrame) -> Bool {
            if bodies.isEmpty { generation = frame.gen }
            bodies.append(frame.body)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}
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
        server.presentationHub.receive(PresentationFrame(gen: sink.generation, rev: 0, body: .presenterAcquire), from: id)
        return (sink, id)
    }

    private func remoteJob(_ session: Session) throws -> String {
        try XCTUnwrap(session.remoteOverlays.slot(nil)?.job)
    }

    func testAnOverlayForAPresentedSessionGoesToTheViewerAndCoversNothingHere() throws {
        let (_, session) = try addSession()
        let (sink, _) = try present(session)

        let response = server.openSessionOverlay(session.id.uuidString, window: nil, options: overlayOptions(follow: false))

        XCTAssertEqual(response, ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString)))
        let job = try remoteJob(session)
        guard case .overlayRequest(let request)? = sink.bodies.last else { return XCTFail("no overlay.request sent") }
        XCTAssertEqual(request.job, job)
        XCTAssertFalse(session.overlayActive)
        let context = try XCTUnwrap(server.overlayJobs.job(job)?.context)
        XCTAssertEqual(context.command, "true")
        XCTAssertEqual(context.environment["AGTERM_SESSION_ID"], session.id.uuidString)
        XCTAssertEqual(context.environment["AGTERM_SOCKET"], server.resolvedSocketPath)
    }

    func testLosingThePresenterCancelsAnOverlayItNeverStarted() throws {
        let (_, session) = try addSession()
        let (_, id) = try present(session)
        XCTAssertTrue(server.openSessionOverlay(session.id.uuidString, window: nil, options: overlayOptions(follow: false)).ok)
        let job = try remoteJob(session)

        server.presentationHub.unsubscribe(id)

        XCTAssertEqual(server.overlayJobs.job(job)?.state, .finished(.canceled))
        XCTAssertEqual(server.sessionOverlayResult(session.id.uuidString, window: nil, pane: nil).error,
                       "overlay ended: canceled")
    }

    func testAHeldWaitSurfaceKeepsItsSlotUntilClosedWithItsResultReadable() async throws {
        let (store, session) = try addSession()
        try present(session)
        let options = ControlSessionOverlayOpenOptions(command: "true", cwd: nil, wait: true, sizePercent: nil,
                                                       backgroundColor: nil, follow: false, pane: nil)
        XCTAssertTrue(server.openSessionOverlay(session.id.uuidString, window: nil, options: options).ok)
        server.overlayJobs.finish(try remoteJob(session), .exited(3))

        XCTAssertEqual(server.sessionOverlayResult(session.id.uuidString, window: nil, pane: nil).result?.exitCode, 3)
        XCTAssertNotNil(store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == session.id.uuidString }?.remoteOverlays)
        let closed = await server.closeSessionOverlay(session.id.uuidString, window: nil, pane: nil)
        XCTAssertTrue(closed.ok)

        XCTAssertTrue(session.remoteOverlays.slots.isEmpty)
        XCTAssertEqual(server.sessionOverlayResult(session.id.uuidString, window: nil, pane: nil).result?.exitCode, 3)
    }

    func testHudOverALiveProgramOverlayIsRefused() throws {
        let (store, session) = try makeHudSession()
        XCTAssertTrue(store.openOverlay(session.id, command: "true"))

        let response = server.openHud(session.id.uuidString, window: nil, spec: HudSpec(message: "working"))

        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error, "overlay already open")
        XCTAssertEqual(session.overlayCommand, "true")
    }

    func testNativeHudLinkUsesCommandClickAndLeavesFocusAlone() async throws {
        func panel(_ suffix: String, path: String = "pr", prefix: String = "") -> DesktopHudPanel {
            let spec = HudSpec(message: prefix + "[Review](https://example.com/\(path))" + suffix, spinner: .bar,
                               markdown: true, alignLeading: true)
            return DesktopHudPanel(spec: spec, appearance: HudAppearance(), foreground: .white,
                                   background: .black, visible: true)
        }
        let host = NSHostingView(rootView: panel(" changes in progress"))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 100),
                              styleMask: [], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        host.layoutSubtreeIfNeeded()
        func marker(in view: NSView) -> HudLinkMarker.Marker? {
            if let link = view as? HudLinkMarker.Marker, link.target != nil { return link }
            for child in view.subviews {
                if let result = marker(in: child) { return result }
            }
            return nil
        }
        let initialX = try XCTUnwrap(marker(in: host)).convert(.zero as NSPoint, to: host).x
        host.rootView = panel("")
        host.layoutSubtreeIfNeeded()
        let link = try XCTUnwrap(marker(in: host))
        XCTAssertEqual(link.convert(.zero as NSPoint, to: host).x, initialX, accuracy: 1)
        let point = link.convert(NSPoint(x: link.bounds.midX, y: link.bounds.midY), to: nil)
        func mouse(_ type: NSEvent.EventType, _ flags: NSEvent.ModifierFlags, at location: NSPoint? = nil) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: location ?? point, modifierFlags: flags, timestamp: 0,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let old = LinkOpener.shared
        defer { LinkOpener.shared = old }
        LinkOpener.shared = LinkOpener()
        var opened: URL?
        LinkOpener.shared.open = { opened = $0 }
        let responder = window.firstResponder
        let padding = NSPoint(x: 2, y: 2)
        XCTAssertTrue(HudLinkClick.consumes(mouse(.leftMouseDown, .command, at: padding)))
        XCTAssertTrue(HudLinkClick.consumes(mouse(.leftMouseUp, .command)))
        XCTAssertNil(opened)
        HudLinkClick.hover(mouse(.mouseMoved, .command))
        XCTAssertEqual(link.model?.label, "https://example.com/pr")
        host.rootView = panel("", path: "updated")
        host.layoutSubtreeIfNeeded()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertEqual(link.model?.label, "https://example.com/updated")
        XCTAssertFalse(HudLinkClick.consumes(mouse(.leftMouseDown, [])))
        XCTAssertTrue(HudLinkClick.consumes(mouse(.leftMouseDown, .command)))
        XCTAssertTrue(HudLinkClick.consumes(mouse(.leftMouseUp, .command)))
        XCTAssertEqual(opened?.absoluteString, "https://example.com/updated")
        XCTAssertTrue(window.firstResponder === responder)

        // Move the link away from the stationary pointer. The HUD still covers the pane underneath.
        host.rootView = panel("", prefix: "Some plain text ")
        host.layoutSubtreeIfNeeded()
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertNotNil(HudLinkClick.hovered)
        XCTAssertNil(HudLinkClick.hovered?.target)
        XCTAssertNil(HudLinkClick.hovered?.model?.label)
        opened = nil
        XCTAssertTrue(HudLinkClick.consumes(mouse(.leftMouseDown, .command)))
        XCTAssertTrue(HudLinkClick.consumes(mouse(.leftMouseUp, .command)))
        XCTAssertNil(opened)
    }

    func testHudLinksRespectSourceAndPreviewSettings() throws {
        let spec = HudSpec(message: "[Link](https://one.example)", detail: "https://two.example", markdown: true)
        let pane = PaneMetrics(cellWidth: 8, cellHeight: 16, paneWidth: 900, paneHeight: 600)
        let runs = HudLayout.nativeLayout(for: spec, pane: pane).rows.joined()
        let explicit = try XCTUnwrap(runs.first { $0.link == "https://one.example" })
        let detected = try XCTUnwrap(runs.first { $0.link == "https://two.example" })
        XCTAssertNil(HudLinkClick.Settings(explicit: false).target(for: explicit))
        XCTAssertNil(HudLinkClick.Settings(detected: false).target(for: detected))
        let settings = HudLinkClick.Settings(previews: "osc8")
        XCTAssertTrue(try XCTUnwrap(settings.target(for: explicit)).preview)
        XCTAssertFalse(try XCTUnwrap(settings.target(for: detected)).preview)
        XCTAssertFalse(try XCTUnwrap(HudLinkClick.Settings(previews: "false").target(for: explicit)).preview)
    }

    func testReloadRemeasuresOpenHudWithoutReplacingIt() async throws {
        let (_, session) = try makeHudSession()
        session.hudPaneFrames.detail = HudPaneFrame(x: 0, y: 0, width: 900, height: 600)
        let id = session.id.uuidString
        let spec = HudSpec(message: "Attaching", fontSize: 17)
        XCTAssertTrue(server.openHud(id, window: nil, spec: spec).ok)
        let generation = session.overlaySlotGeneration
        let height = try XCTUnwrap(session.hudHeightPoints)
        // Simulate cached measurements from a different face without changing the app's config files.
        session.hudHeightPoints = height * 2
        server.settingsModel.reloadGhosttyConfig()
        for _ in 0..<100 where server.hudGeometryPending.contains(session.id) { await Task.yield() }
        XCTAssertEqual(session.hudHeightPoints, height)
        XCTAssertEqual(session.hudFontSize, 17)
        XCTAssertEqual(session.overlaySlotGeneration, generation)
        XCTAssertTrue(server.closeHud(id, window: nil).ok)
    }

    // MARK: - session.overlay.* against a hud

    private func splitSession() throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        store.toggleSplit(session.id)
        return (store, session)
    }

    func testRestoreReportsThePaneItActuallyWrote() throws {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory()))
        session.hasSplit = true
        let splitSurface = SessionRestoreTestSurface(paneToken: "split-token")
        session.splitSurface = splitSurface

        let toSplit = server.setSessionRestore(
            session.id.uuidString, window: nil,
            update: ControlSessionRestoreUpdate(pin: .pin("echo split"), pane: nil,
                                                paneID: splitSurface.paneToken))
        XCTAssertTrue(toSplit.ok, toSplit.error ?? "")
        XCTAssertEqual(toSplit.result?.pane, "right")
        XCTAssertEqual(session.splitRestoreCommand, "echo split")

        let toMain = server.setSessionRestore(
            session.id.uuidString, window: nil,
            update: ControlSessionRestoreUpdate(pin: .pin("echo main"), pane: nil, paneID: nil))
        XCTAssertTrue(toMain.ok, toMain.error ?? "")
        XCTAssertEqual(toMain.result?.pane, "left")
        XCTAssertEqual(session.restoreCommand, "echo main")
    }
}

@MainActor
private final class FocusableView: NSView {
    override var acceptsFirstResponder: Bool { true }
}

private final class NoAttachLines: RemoteAttachLines {
    func paneAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID) -> String { "" }
    func scratchAttach(_ origin: RemoteBinding.Origin, daemon: String, local: UUID) -> String { "" }
}

@MainActor
private final class SessionRestoreTestSurface: TerminalSurface {
    let paneToken: String
    let isRealized = true

    init(paneToken: String) {
        self.paneToken = paneToken
    }

    func teardown() {}
    func promoteToPrimaryPane() {}
}
