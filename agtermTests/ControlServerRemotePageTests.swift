import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerRemotePageTests: XCTestCase {
    @MainActor
    private final class Transport: RemotePresentationTransport {
        final class Link: RemotePresentationLink {
            var sent: [PresentationFrame.Body] = []
            func send(_ line: Data) {
                if let frame = try? PresentationCodec.decode(line.dropLast()) { sent.append(frame.body) }
            }
            func stop() {}
        }

        var links: [Link] = []
        var deliver: [(Data) -> Void] = []
        private var rev = 0

        func open(_: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose _: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            deliver.append(onLine)
            let link = Link()
            links.append(link)
            return link
        }

        func feed(_ body: PresentationFrame.Body) throws {
            rev += 1
            let line = try PresentationCodec.encode(PresentationFrame(gen: 3, rev: rev, body: body)).dropLast()
            deliver.last?(Data(line))
        }

        var sent: [PresentationFrame.Body] { links.last?.sent ?? [] }
    }

    private struct Fixture {
        let server: ControlServer
        let store: AppStore
        let session: Session
        let transport: Transport
        let launcher: FakePageLauncher
        let forwards: FakeForwardLauncher
    }

    private static let origin = UUID(uuidString: "BBBBBBBB-0000-0000-0000-000000000002")!
    private var stateDir: URL!
    private var servers: [ControlServer] = []
    private var launchers: [FakePageLauncher] = []
    private var forwardLaunchers: [FakeForwardLauncher] = []
    private var windows: [NSWindow] = []
    private var savedBrowser: (any HtmlBrowser)?

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-remote-page-\(UUID().uuidString)", isDirectory: true)
        savedBrowser = HtmlOverlayRegistry.shared.browser
    }

    override func tearDown() async throws {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        for server in servers {
            for store in server.library.openIDs().compactMap({ server.library.store(for: $0) }) {
                for session in store.workspaces.flatMap(\.sessions) { store.closeSession(session.id) }
            }
            server.stop()
        }
        servers.removeAll()
        for launcher in launchers { launcher.closeAll() }
        launchers.removeAll()
        for forwards in forwardLaunchers { forwards.processes.forEach { $0.terminate() } }
        forwardLaunchers.removeAll()
        if let savedBrowser { HtmlOverlayRegistry.shared.browser = savedBrowser }
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private func fixture(files: [String: (String, Data)] = [:], reply: String? = #"{"ok":true,"result":{}}"#) throws -> Fixture {
        let library = WindowLibrary(directory: stateDir)
        let server = ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
            identity: AppIdentity(version: "9.9.9"),
            socketPath: "/tmp/agterm-rpg-\(UUID().uuidString.prefix(8)).sock"
        )
        servers.append(server)
        server.attachPresentationHub()
        let launcher = FakePageLauncher(files: files)
        launcher.reply = reply
        launchers.append(launcher)
        server.pageLauncher = launcher
        let forwards = FakeForwardLauncher()
        forwardLaunchers.append(forwards)
        server.forwardLauncher = forwards
        let transport = Transport()
        server.remoteTransport = transport
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(), remoteHost: "buildbox"))
        store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [:], presentationVersion: 1),
                         forSession: session.id)
        server.startRemotePresentation(for: session)
        try transport.feed(.hello(PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .presenter)))
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)))
        return Fixture(server: server, store: store, session: session, transport: transport, launcher: launcher, forwards: forwards)
    }

    private func page(_ source: PresentationPageSource, javascript: Bool = true) -> PresentationPage {
        PresentationPage(page: Self.origin.uuidString, token: "tok-1", source: source, identity: "index.html",
                         chromeless: false, javascript: javascript, navigation: true, browse: false, persistent: false,
                         backgroundColor: nil, pane: nil, sizePercent: nil, follow: false)
    }

    private func html(_ text: String) -> (String, Data) { ("text/html", Data(text.utf8)) }

    private func present(_ fix: Fixture, _ page: PresentationPage) throws -> HtmlOverlayPage {
        try fix.transport.feed(.pageRequest(page))
        let local = try XCTUnwrap(fix.session.htmlOverlay?.id)
        return try XCTUnwrap(HtmlOverlayRegistry.shared.existingWeb(local))
    }

    private func closedNotices(_ fix: Fixture) -> Int {
        fix.transport.sent.filter { $0 == .pageClosed(PresentationPageChange(page: Self.origin.uuidString)) }.count
    }

    func testThePageScriptsBridgeRelaysToTheOriginAndKeepsUnknownFields() async throws {
        let fix = try fixture(files: [
            "/docs/index.html": html("<title>R</title><script>agterm.request('tree').then(r => document.title = r.extra.nested)</script>"),
        ], reply: #"{"ok":true,"result":{"extra":{"nested":"kept"}}}"#)

        let shown = try present(fix, page(.file(path: "/docs/index.html", grantRoot: nil)))

        try await waitFor("the reply reached the page") { shown.webView.title == "kept" }
        let bridged = fix.launcher.origins[0].received.compactMap { if case .bridge(_, let request) = $0 { request } else { nil } }
        XCTAssertEqual(bridged.count, 1)
        XCTAssertTrue(bridged[0].contains(#""cmd":"tree""#))
    }

    func testReplicaForwardsOnlyEmitAndWaitsForTheOrigin() async throws {
        let fix = try fixture(files: [
            "/docs/index.html": html("""
                <title>Loading</title><script type=module>
                const remove = await agterm.expose('comments', {reply: () => true});
                await remove();
                await remove();
                await agterm.emit('comments.changed', {revision: 1});
                document.title = 'Initialized';
                </script>
                """),
        ])
        let shown = try present(fix, page(.file(path: "/docs/index.html", grantRoot: nil)))
        try await waitFor("initialization after expose") { shown.webView.title == "Initialized" }
        XCTAssertNil(shown.calls)
        let messages = fix.launcher.origins[0].received.compactMap { if case .bridge(_, let request) = $0 { request } else { nil } }
        XCTAssertEqual(messages.count, 1)
        let request = try XCTUnwrap(messages.first)
        let body = try JSONSerialization.jsonObject(with: Data(request.utf8)) as? NSDictionary
        XCTAssertEqual(body, ["cmd": "page.emit", "args": ["event": "comments.changed", "data": #"{"revision":1}"#]])
    }

    func testReplicaCanEmitAgainWhenAnInterruptedNavigationKeepsTheDocument() async throws {
        let fix = try fixture(files: ["/docs/index.html": html("<title>Original</title>")])
        let shown = try present(fix, page(.file(path: "/docs/index.html", grantRoot: nil)))
        try await waitFor("initial load") { fix.session.htmlOverlay?.loadState == .loaded }
        let view = shown.webView
        let send = "agterm.emit('task.done').then(() => document.title += 'Sent', () => document.title += 'Refused'); void 0"
        shown.webView(view, didStartProvisionalNavigation: nil)
        _ = try await view.evaluateJavaScript(send)
        try await waitFor("emit refused during navigation") { view.title == "OriginalRefused" }

        shown.webView(view, didFailProvisionalNavigation: nil, withError: NSError(domain: "WebKitErrorDomain", code: 102))
        XCTAssertEqual(fix.session.htmlOverlay?.loadState, .loaded)
        _ = try await view.evaluateJavaScript(send)
        try await waitFor("emit settled after interruption") { view.title != "OriginalRefused" }
        XCTAssertEqual(view.title, "OriginalRefusedSent")
    }

    func testReplicaRejectsEmitWhenTheOriginRefusesIt() async throws {
        let fix = try fixture(files: [
            "/docs/index.html": html("""
                <script>agterm.emit('task.done').then(() => document.title = 'Sent', () => document.title = 'Refused')</script>
                """),
        ], reply: #"{"ok":false,"error":"unknown command"}"#)
        let shown = try present(fix, page(.file(path: "/docs/index.html", grantRoot: nil)))
        try await waitFor("emit refused") { shown.webView.title == "Refused" }
    }

    func testALocalhostNameSentAsAPlainUrlIsRefused() throws {
        let fix = try fixture()

        try fix.transport.feed(.pageRequest(page(.url("http://app.localhost:3000/"))))

        XCTAssertNil(fix.session.htmlOverlay)
        XCTAssertTrue(fix.forwards.launches.isEmpty)
        XCTAssertEqual(fix.transport.sent.compactMap { if case .pageRejected(let change) = $0 { change.page } else { nil } },
                       [Self.origin.uuidString])
    }

    func testAPageSentWithoutAForwardNeverTakesFileDrops() throws {
        let fix = try fixture()
        var request = page(.url("http://127.0.0.1:3000/"))
        request.javascript = true
        request.chromeless = true
        request.fileDrops = true

        try fix.transport.feed(.pageRequest(request))

        XCTAssertEqual(try XCTUnwrap(fix.session.htmlOverlay).fileDrops, false)
    }

    func testEachTeardownTriggerEndsThePageOnce() throws {
        let fix = try fixture(files: ["/docs/index.html": html("<p>x</p>")])
        let file = PresentationPageSource.file(path: "/docs/index.html", grantRoot: nil)

        _ = try present(fix, page(file))
        try fix.transport.feed(.pageClose(PresentationPageChange(page: Self.origin.uuidString)))
        XCTAssertFalse(fix.session.overlayActive)
        XCTAssertEqual(closedNotices(fix), 1)
        XCTAssertTrue(fix.launcher.helpers[0].terminated)

        _ = try present(fix, page(file))
        fix.launcher.helpers[1].exit()
        XCTAssertFalse(fix.session.overlayActive)
        XCTAssertEqual(fix.transport.sent.last, .pageClosed(PresentationPageChange(page: Self.origin.uuidString,
                                                                                   reason: PresentationPageChange.channelLost)))
        XCTAssertEqual(closedNotices(fix), 1)

        _ = try present(fix, page(file))
        fix.store.closeOverlay(fix.session.id)
        XCTAssertEqual(closedNotices(fix), 2)
        XCTAssertTrue(fix.launcher.helpers[2].terminated)

        _ = try present(fix, page(file))
        fix.store.setRemoteConnection(.failed("gone"), forSession: fix.session.id)
        XCTAssertFalse(fix.session.overlayActive)
        XCTAssertTrue(fix.launcher.helpers[3].terminated)
        XCTAssertTrue(fix.server.replicaPages.isEmpty)
    }

    // regression: the reply to an origin's withdrawal read as a dismissal, which ended a page the origin still held
    func testAPageTheOriginWithdrewIsReportedAsALostChannel() throws {
        let fix = try fixture(files: ["/docs/index.html": html("<p>x</p>")])
        _ = try present(fix, page(.file(path: "/docs/index.html", grantRoot: nil)))

        try fix.transport.feed(.pageClose(PresentationPageChange(page: Self.origin.uuidString, reason: PresentationPageChange.channelLost)))

        XCTAssertFalse(fix.session.overlayActive)
        XCTAssertEqual(fix.transport.sent.last, .pageClosed(PresentationPageChange(page: Self.origin.uuidString,
                                                                                   reason: PresentationPageChange.channelLost)))
    }

    private func waitFor(_ what: String, timeout: TimeInterval = 10, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { return XCTFail("\(what) not reached within \(timeout)s") }
            try await Task.sleep(for: .milliseconds(50))
        }
    }
}
