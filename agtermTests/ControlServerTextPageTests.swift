import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerTextPageTests: XCTestCase {
    private final class PresenterSink: PresentationSink {
        var generation = 0
        var opened = false
        var bodies: [PresentationFrame.Body] = []

        func offer(_ frame: PresentationFrame) -> Bool {
            if !opened { generation = frame.gen }
            opened = true
            bodies.append(frame.body)
            return true
        }

        var commands: [PresentationPageCommand] {
            bodies.compactMap { if case .pageCommand(let command) = $0 { command } else { nil } }
        }

        func close(_: PresentationHub.CloseReason) {}
    }

    private var stateDir: URL!
    private var library: WindowLibrary!
    private var server: ControlServer!
    private var log: URL!

    override func setUp() async throws {
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-control-text-tests-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: stateDir, withIntermediateDirectories: true)
        library = WindowLibrary(directory: stateDir)
        let actions = AppActions(library: library)
        server = ControlServer(library: library, actions: actions,
                               settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                               identity: AppIdentity(version: "9.9.9", commit: "testsha"),
                               socketPath: stateDir.appendingPathComponent("control.sock").path)
        log = stateDir.appendingPathComponent("app.log")
        try Data("one\ntwo\n".utf8).write(to: log)
    }

    override func tearDown() async throws {
        server = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
    }

    private func addSession() throws -> (AppStore, Session) {
        let store = try XCTUnwrap(library.activeStore)
        let owner = try XCTUnwrap(store.currentWorkspaceID)
        return (store, try XCTUnwrap(store.addSession(toWorkspace: owner, cwd: NSHomeDirectory())))
    }

    private func options(_ path: String, log textLog: TextLog?) -> ControlSessionOverlayOpenOptions {
        ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                         page: .text(path: path, line: nil), textLog: textLog)
    }

    @discardableResult
    private func present(_ session: Session, liveText: Bool = false,
                         accepting: Bool = false) throws -> (sink: PresenterSink, id: PresentationHub.SubscriberID) {
        for pane in [session.paneIdentity] + [session.splitPaneIdentity].compactMap({ $0 }) {
            ZmxLeadBook.shared.begin(ZmxLeadAttachment(nonce: "n", claim: true), pane: pane)
            _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;n:follower:1")), pane: pane)
        }
        server.attachPresentationHub()
        let sink = PresenterSink()
        let kinds = PresentationHub.pageKinds + [PresentationHub.pageContentKind] + (liveText ? [PresentationHub.pageTextKind] : [])
            + (accepting ? [PresentationHub.pageAcceptKind] : [])
        let id = try server.presentationHub.subscribe(
            session: session.id, hello: PresentationHello(version: 1, kinds: kinds, mode: .presenter), sink: sink
        ) { PresentationSnapshot(status: nil, hud: nil) }
        server.presentationHub.receive(PresentationFrame(gen: sink.generation, rev: 0, body: .presenterAcquire), from: id)
        return (sink, id)
    }

    func testAPresenterWithoutAcceptingPagesRefusesOneBeforeTheSlotIsTaken() throws {
        let (_, session) = try addSession()
        try present(session)
        let page = stateDir.appendingPathComponent("drop.html")
        try Data("<p>drop</p>".utf8).write(to: page)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       page: .file(path: page.path, grantRoot: nil), javascript: true, acceptFiles: true)

        let refused = server.openSessionOverlay(session.id.uuidString, window: nil, options: options)

        XCTAssertEqual(refused, ControlResponse(ok: false, error: OverlayHtmlError.acceptRemote))
        XCTAssertNil(session.htmlOverlay)
        XCTAssertTrue(session.remoteOverlays.slots.isEmpty)
    }

    func testAnOlderPresenterRefusesALogPageAndTakesAPlainTextPage() throws {
        let (_, session) = try addSession()
        try present(session)

        let refused = server.openSessionOverlay(session.id.uuidString, window: nil,
                                                options: options(log.path, log: TextLog(tail: 20, follow: true)))
        XCTAssertEqual(refused, ControlResponse(ok: false, error: OverlayHtmlError.logRemote))
        XCTAssertNil(session.htmlOverlay)
        XCTAssertTrue(session.remoteOverlays.slots.isEmpty)

        let plain = server.openSessionOverlay(session.id.uuidString, window: nil, options: options(log.path, log: nil))
        XCTAssertTrue(plain.ok, String(describing: plain.error))
    }

    private func waitFor(_ what: String, _ condition: @escaping () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition() {
            guard Date() < deadline else { return XCTFail("\(what) not reached within 5s") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testAnUnansweredActionEndsAtTheDeadlineAndAClosedPageEndsItsWait() async throws {
        let (store, session) = try addSession()
        let (sink, _) = try present(session, liveText: true)
        XCTAssertTrue(server.openSessionOverlay(session.id.uuidString, window: nil, options: options(log.path, log: nil)).ok)
        store.remoteTextDeadline = .milliseconds(50)

        let silent = await server.setSessionOverlayWrap(session.id.uuidString, window: nil, pane: nil, mode: .on)
        XCTAssertEqual(silent.error, OverlayResultError.presenterSilent)

        store.remoteTextDeadline = .seconds(60)
        let reply = Task { await self.server.setSessionOverlayWrap(session.id.uuidString, window: nil, pane: nil, mode: .on) }
        try await waitFor("the action reaches the presenter") { sink.commands.count == 2 }
        let closed = await server.closeSessionOverlay(session.id.uuidString, window: nil, pane: nil)
        XCTAssertTrue(closed.ok)
        let ended = await reply.value
        XCTAssertEqual(ended.error, OverlayResultError.viewerGone)
    }
}
