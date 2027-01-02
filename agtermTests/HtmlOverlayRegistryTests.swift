import Network
import SwiftUI
import WebKit
import XCTest
@testable import agterm
@testable import agtermCore

private final class LoopbackServer: @unchecked Sendable {
    struct Response {
        var status = 200
        var headers: [String: String] = [:]
        var body = ""
        var hold = false
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "agterm.test.loopback")
    private var routes: [String: Response]
    private var held: [NWConnection] = []
    private var asked: [String] = []
    private var accepted = 0

    init(_ host: NWEndpoint.Host, routes: [String: Response]) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: host, port: .any)
        listener = try NWListener(using: parameters)
        self.routes = routes
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            self?.accepted += 1
            self?.serve(connection)
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: continuation.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let error): continuation.resume(throwing: error)
                default: break
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }

    func set(_ path: String, _ response: Response) { queue.sync { routes[path] = response } }

    var requests: [String] { queue.sync { asked } }
    var connections: Int { queue.sync { accepted } }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            guard let self, let data, let line = String(decoding: data, as: UTF8.self).split(separator: "\r\n").first else {
                connection.cancel()
                return
            }
            let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
            asked.append(path)
            let response = routes[path] ?? Response(status: 404, body: "not found")
            if response.hold { return held.append(connection) }
            let headers = (["Content-Type": "text/html", "Content-Length": "\(response.body.utf8.count)",
                            "Connection": "close"].merging(response.headers) { $1 })
                .map { "\($0): \($1)\r\n" }.joined()
            let raw = "HTTP/1.1 \(response.status) X\r\n\(headers)\r\n\(response.body)"
            connection.send(content: Data(raw.utf8), completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

@MainActor
private final class KeyRecordingWindow: NSWindow {
    var reached: [String] = []

    override func cancelOperation(_ sender: Any?) {
        reached.append("cancelOperation")
        super.cancelOperation(sender)
    }

    override func keyDown(with event: NSEvent) {
        reached.append("keyDown")
        super.keyDown(with: event)
    }

    override func noResponder(for eventSelector: Selector) {
        reached.append("noResponder:\(NSStringFromSelector(eventSelector))")
        super.noResponder(for: eventSelector)
    }
}

@MainActor
final class HtmlOverlayRegistryTests: HtmlPageTestCase {
    private final class StubSurface: PaneRoleMutableSurface {
        let paneToken: String
        init(_ token: String) { paneToken = token }
        var isRealized: Bool { true }
        func teardown() {}
        func promoteToPrimaryPane() {}
        func setPaneRole(_: SwappablePaneRole) {}
    }

    private var servers: [LoopbackServer] = []
    private var profiles: [BrowserProfile] = []
    private var removal: (@MainActor (WKWebsiteDataStore) async -> Void)!

    override func setUp() async throws {
        try await super.setUp()
        removal = registry.removeWebsiteData
        useProfile("profile")
        try write("a.html", #"<title>A</title><script src="s.js"></script><a href="b.html">b</a>"#)
        try write("b.html", "<title>B</title>")
        try "document.title = 'script ran'".write(to: pages.appendingPathComponent("s.js"), atomically: true, encoding: .utf8)
    }

    override func tearDown() async throws {
        servers.forEach { $0.stop() }
        try await super.tearDown()
    }

    override func afterSessionClose() async throws {
        registry.removeWebsiteData = removal
        for profile in profiles { try await TestBrowserStore.remove(profile) }
        profiles = []
    }

    func testAPageIsCreatedOncePerIdentityAndReleasedByTheModel() throws {
        let page = try open()
        let first = try registry.webPage(for: page, store: store)
        XCTAssertTrue(try registry.webPage(for: page, store: store) === first)

        XCTAssertTrue(store.closeOverlay(session.id))
        XCTAssertNil(registry.existing(page.id))
        XCTAssertNil(first.webView.navigationDelegate)
    }

    func testOnlyAWebPageOffersLinkPreviewsSinceAPreviewSkipsTheBrowserPrompt() throws {
        let sources: [(HtmlSource, Bool)] = [
            (.file(path: pages.appendingPathComponent("a.html").path, grantRoot: nil), true),
            (.url(try XCTUnwrap(URL(string: "http://127.0.0.1:9/"))), true),
            (.pdf(path: pages.appendingPathComponent("a.pdf").path), false),
            (.document(path: pages.appendingPathComponent("b.html").path), false),
            (.replica(path: "/origin/a.md", content: .markdown), false),
            (.replica(path: "/origin/a.pdf", content: .pdf), false),
        ]
        for (source, previews) in sources {
            let origin: UUID? = if case .replica = source { UUID() } else { nil }
            let overlay = HtmlOverlay(source: source, replicaOf: origin)
            XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
            let page = source.kind == .markdown ? phoneWebPage(overlay) : try registry.webPage(for: overlay, store: store)
            XCTAssertEqual(page.webView.allowsLinkPreview, previews, "\(source)")
            XCTAssertTrue(store.closeOverlay(session.id))
        }
    }

    func testAnOffScreenPageLeavesTheDropToTheViewBeneathIt() throws {
        let (window, content, beneath) = try dropFixture()
        defer { window.orderOut(nil) }
        for make in [{ try self.open() }, { try self.openText("a.swift", "let x = 1\n") }] {
            let overlay = try make()
            let page = registry.page(for: overlay, store: store)
            page.view.frame = content.bounds
            content.addSubview(page.view)
            page.view.layoutSubtreeIfNeeded()
            let points = [NSPoint(x: content.frame.midX, y: content.frame.midY), NSPoint(x: 4, y: content.frame.midY)]
            for point in points { XCTAssertTrue(try dropTarget(in: content, at: point) === page.view, "\(overlay.source)") }

            page.setDropsEnabled(false)
            XCTAssertTrue(page.view.registeredDraggedTypes.isEmpty)
            XCTAssertFalse(page.view.isHidden)
            for point in points { XCTAssertTrue(try dropTarget(in: content, at: point) === beneath, "\(overlay.source)") }

            page.setDropsEnabled(true)
            for point in points { XCTAssertTrue(try dropTarget(in: content, at: point) === page.view, "\(overlay.source)") }
            page.setDropsEnabled(false)
            for point in points { XCTAssertTrue(try dropTarget(in: content, at: point) === beneath, "\(overlay.source)") }
            page.view.removeFromSuperview()
            XCTAssertTrue(store.closeHtmlOverlay(overlay.id))
        }
    }

    func testAFailedPageStaysTheDropTargetAndRefusesEveryDrop() async throws {
        let (window, content, _) = try dropFixture()
        defer { window.orderOut(nil) }
        let overlay = try open(file: "later.html")
        let view = try registry.webPage(for: overlay, store: store).webView
        view.frame = content.bounds
        content.addSubview(view)
        let text = testPasteboard { $0.setString("words", forType: .string) }
        try await waitFor("the missing file failed") { self.current?.loadState == .failed }
        XCTAssertTrue(try dropTarget(in: content) === view)
        XCTAssertEqual(view.draggingEntered(FakeDrag(text, over: view)), [])
        XCTAssertEqual(view.draggingUpdated(FakeDrag(text, over: view)), [])

        try write("later.html", "later")
        XCTAssertNil(registry.reload(overlay.id, target: .current, store: store))
        try await waitFor("the file loaded") { self.current?.loadState == .loaded }
        XCTAssertTrue(try dropTarget(in: content) === view)
        XCTAssertNotEqual(view.draggingEntered(FakeDrag(text, over: view)), [])
    }

    func testAPageFromAnotherMacRefusesDropsUntilItIsShown() async throws {
        let port = try await serve(.ipv4(.loopback), ["/": .init(body: """
            <!doctype html><title>R</title><body style="height:300px"><script>
            addEventListener('dragover', e => e.preventDefault());
            </script></body>
            """)])
        let overlay = HtmlOverlay(source: .url(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))), javascript: true,
                                  replicaOf: UUID())
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let view = try registry.webPage(for: overlay, store: store).webView
        let window = try host(view)
        defer { window.orderOut(nil) }
        let drag = FakeDrag(testPasteboard { $0.setString("words", forType: .string) }, over: view)
        XCTAssertEqual(view.draggingEntered(drag), [])
        XCTAssertFalse(view.performDragOperation(drag))

        try await waitFor("loaded") { self.current?.loadState == .loaded }
        try await waitFor("the page allowed the drop") { view.draggingUpdated(drag) != [] }
    }

    func testAThemeChangeHandsThePageNoUserActivation() async throws {
        try write("hostile.html", """
            <title>H</title><script>
            const report = m => webkit.messageHandlers.probe.postMessage(m + ':' + navigator.userActivation.isActive);
            const byID = document.getElementById.bind(document);
            document.getElementById = id => { report('hook'); return byID(id) };
            new MutationObserver(() => report('mutation'))
              .observe(document.documentElement, {subtree: true, childList: true, attributes: true, characterData: true});
            addEventListener('pagehide', () => report('pagehide'));
            report('ready');
            </script>
            """)
        for grant in [nil, pages.path] {
            let probe = PageProbe()
            let page = try registry.webPage(for: try open(file: "hostile.html", grant: grant, javascript: true), store: store)
            page.webView.configuration.userContentController.add(probe, name: "probe")
            try await waitFor("first load") { probe.messages.contains("ready:false") }
            page.applyTheme(HtmlOverlayTheme(background: "#000000", foreground: "#102030", dark: true))
            try await waitFor("reloaded") { probe.messages.filter { $0.hasPrefix("ready") }.count == 2 }
            XCTAssertEqual(probe.messages.filter { $0.hasSuffix(":true") }, [], "grant \(String(describing: grant))")
            XCTAssertFalse(probe.messages.contains { $0.hasPrefix("hook") }, "\(probe.messages)")
            XCTAssertTrue(store.closeOverlay(session.id))
        }
    }

    func testASidebarColorChangeKeepsWhatWasTypedAndReachesTheNextLoad() async throws {
        try write("form.html", "<title>F</title><input id=t>")
        let overlay = try open(file: "form.html", grant: pages.path)
        let page = try registry.webPage(for: overlay, store: store)
        try await waitFor("loaded") { self.current?.loadState == .loaded }
        _ = try await page.webView.evaluateJavaScript("document.getElementById('t').value = 'draft'")
        let theme = registry.theme(backgroundColor: nil)
        page.applyTheme(HtmlOverlayTheme(background: theme.background, foreground: theme.foreground, sidebarBackground: "#123456",
                                         dark: theme.dark, palette: theme.palette))
        XCTAssertFalse(page.webView.isLoading)
        let typed = try await page.webView.evaluateJavaScript("document.getElementById('t').value")
        XCTAssertEqual(typed as? String, "draft")
        XCTAssertNil(registry.reload(sessionID: session.id, pane: nil, target: .current, store: store))
        try await waitFor("reloaded") { !page.webView.isLoading && self.current?.loadState == .loaded }
        let color = try await page.webView.evaluateJavaScript(
            "getComputedStyle(document.documentElement).getPropertyValue('--agterm-sidebar-background')")
        XCTAssertEqual(color as? String, "#123456")
    }

    func testTheFileAloneGrantKeepsSiblingScriptsOut() async throws {
        let page = try open(javascript: true)
        _ = try registry.webPage(for: page, store: store)
        try await waitFor("loaded") { self.current?.loadState == .loaded && self.current?.current?.title != nil }
        XCTAssertEqual(current?.current?.title, "A")
    }

    func testAFolderGrantKeepsFilesOutsideItOut() async throws {
        try "document.title = 'outside ran'".write(to: directory.appendingPathComponent("outside.js"), atomically: true, encoding: .utf8)
        try write("c.html", #"<title>C</title><script src="../outside.js"></script>"#)
        let page = try open(file: "c.html", grant: pages.path, javascript: true)
        _ = try registry.webPage(for: page, store: store)
        try await waitFor("loaded") { self.current?.loadState == .loaded && self.current?.current?.title != nil }
        XCTAssertEqual(current?.current?.title, "C")
    }

    func testASameOriginRedirectLoadsAndACrossOriginOneFailsTheOpen() async throws {
        let port = try await serve(.ipv4(.loopback), [
            "/start": .init(status: 302, headers: ["Location": "/landed"]),
            "/landed": .init(body: "<title>landed</title>"),
            "/away": .init(status: 302, headers: ["Location": "http://example.invalid/"]),
        ])
        _ = try registry.webPage(for: try openURL("http://127.0.0.1:\(port)/start"), store: store)
        try await waitFor("redirect followed") { self.current?.current?.title == "landed" && self.current?.loadState == .loaded }
        XCTAssertTrue(store.closeOverlay(session.id))

        _ = try registry.webPage(for: try openURL("http://127.0.0.1:\(port)/away"), store: store)
        try await waitFor("blocked redirect failed") { self.current?.loadState == .failed }
        XCTAssertEqual(current?.loadError, "navigation blocked: http://example.invalid/")
    }

    func testABrowsingPageKeepsNamingTheShownSiteWhileAnotherSiteLoads() async throws {
        let first = try await serve(.ipv4(.loopback), ["/": .init(body: "<title>first</title>")])
        let slow = try await serve(.ipv4(.loopback), ["/": .init(hold: true)])
        let live = try registry.webPage(for: try openURL("http://127.0.0.1:\(first)/", browse: true), store: store)
        try await waitFor("first loaded") { self.current?.current?.title == "first" && self.current?.loadState == .loaded }

        _ = try await live.webView.evaluateJavaScript("location.href = 'http://127.0.0.1:\(slow)/'")
        try await waitFor("second site loading") { self.current?.loadState == .loading }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(current?.identity, "http://127.0.0.1:\(first)")
        XCTAssertEqual(current?.current?.page, "http://127.0.0.1:\(first)/")
    }

    func testAnInMemoryPageAndThePersistentStoreNeverSeeEachOther() async throws {
        let port = try await serve(.ipv4(.loopback), ["/": .init(body: "<title>store</title>")])
        let address = "http://127.0.0.1:\(port)/"
        let saved = try registry.webPage(for: try openURL(address, persistent: true), store: store)
        try await waitFor("saved loaded") { self.current?.loadState == .loaded }
        _ = try await saved.webView.evaluateJavaScript("localStorage.setItem('k', 'saved'); document.cookie = 'c=saved; max-age=3600'")
        XCTAssertTrue(store.closeOverlay(session.id))

        let memory = try registry.webPage(for: try openURL(address), store: store)
        try await waitFor("memory loaded") { self.current?.loadState == .loaded }
        let unseen = try await memory.webView.evaluateJavaScript("localStorage.getItem('k') + '|' + document.cookie")
        XCTAssertEqual(unseen as? String, "null|")
        _ = try await memory.webView.evaluateJavaScript("localStorage.setItem('k', 'memory'); document.cookie = 'c=memory; max-age=3600'")
        XCTAssertTrue(store.closeOverlay(session.id))

        let again = try registry.webPage(for: try openURL(address, persistent: true), store: store)
        try await waitFor("again loaded") { self.current?.loadState == .loaded }
        let kept = try await again.webView.evaluateJavaScript("localStorage.getItem('k') + '|' + document.cookie")
        XCTAssertEqual(kept as? String, "saved|c=saved")
    }

    func testClearEmptiesTheSavedStoreAndKeepsItsProfile() async throws {
        let port = try await serve(.ipv4(.loopback), ["/": .init(body: "<title>store</title>")])
        let address = "http://127.0.0.1:\(port)/"
        let first = try registry.webPage(for: try openURL(address, persistent: true), store: store)
        try await waitFor("loaded") { self.current?.loadState == .loaded }
        _ = try await first.webView.evaluateJavaScript("localStorage.setItem('k', 'v'); document.cookie = 'c=1; max-age=3600'")
        _ = try await first.webView.callAsyncJavaScript(Self.putRecord, contentWorld: .page)
        XCTAssertTrue(store.closeOverlay(session.id))
        let profile = try XCTUnwrap(registry.profile)
        let id = try profile.existingIdentifier()

        let failure = await registry.clearPersistentStore()

        XCTAssertNil(failure)
        XCTAssertEqual(try profile.existingIdentifier(), id)
        let next = try registry.webPage(for: try openURL(address, persistent: true), store: store)
        try await waitFor("next loaded") { self.current?.loadState == .loaded }
        let left = try await next.webView.evaluateJavaScript("localStorage.getItem('k') + '|' + document.cookie")
        XCTAssertEqual(left as? String, "null|")
        let record = try await next.webView.callAsyncJavaScript(Self.getRecord, contentWorld: .page)
        XCTAssertNil(record as? String)
    }

    func testClearIsRefusedWhileAPersistentPageIsOpenOrSoftClosed() async throws {
        let port = try await serve(.ipv4(.loopback), ["/": .init(body: "<title>store</title>")])
        let address = "http://127.0.0.1:\(port)/"
        let page = try registry.webPage(for: try openURL(address, persistent: true), store: store)
        try await waitFor("loaded") { self.current?.loadState == .loaded }
        _ = try await page.webView.evaluateJavaScript("localStorage.setItem('k', 'v')")

        let open = await registry.clearPersistentStore()
        XCTAssertEqual(open, BrowserClearError.pagesOpen(1))

        XCTAssertTrue(store.softCloseSession(session.id, grace: 60))
        let softClosed = await registry.clearPersistentStore()
        XCTAssertEqual(softClosed, BrowserClearError.pagesOpen(1))
        let kept = try await page.webView.evaluateJavaScript("localStorage.getItem('k')")
        XCTAssertEqual(kept as? String, "v")

        store.finalizeAllPendingCloses()
        let closed = await registry.clearPersistentStore()
        XCTAssertNil(closed)
    }

    func testAPageClickingLinksInALoopOpensOnlyWhatTheUserApproves() async throws {
        try write("loop.html", #"<title>L</title><a id="x" href="https://example.com/x">x</a>"#
            + "<script>setInterval(() => document.getElementById('x').click(), 20)</script>")
        let page = try registry.webPage(for: try open(file: "loop.html", javascript: true), store: store)
        let window = try host(page.webView)
        defer { window.orderOut(nil) }
        let target = try XCTUnwrap(URL(string: "https://example.com/x"))

        try await waitFor("first prompt") { self.browser.prompts.count == 1 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(browser.prompts.count, 1, "requests while a prompt is up are dropped")
        browser.answers[0](true)
        XCTAssertEqual(browser.opened, [target])

        try await waitFor("second prompt") { self.browser.prompts.count == 2 }
        browser.answers[1](false)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(browser.prompts.count, 2, "a declined page asks nothing more")

        page.webView.keyDown(with: try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0)))
        try await waitFor("asked again after real input") { self.browser.prompts.count == 3 }
        XCTAssertEqual(browser.prompts, [target, target, target])

        XCTAssertTrue(store.closeOverlay(session.id))
        XCTAssertEqual(browser.dismissals, 1)
        browser.answers[2](true)
        XCTAssertEqual(browser.opened, [target], "an answer after close opens nothing")
    }

    func testAPageOutOfSightAsksNothingAndLosesItsPrompt() async throws {
        try write("link.html", #"<title>L</title><a id="x" href="https://example.com/x">x</a>"#)
        let page = try registry.webPage(for: try open(file: "link.html"), store: store)
        try await waitFor("loaded") { self.current?.loadState == .loaded }
        _ = try await page.webView.evaluateJavaScript("document.getElementById('x').click()")
        try await waitFor("prompt") { self.browser.prompts.count == 1 }

        page.setOnScreen(false)
        XCTAssertEqual(browser.dismissals, 1)
        browser.answers[0](true)
        XCTAssertEqual(browser.opened, [])
        _ = try await page.webView.evaluateJavaScript("document.getElementById('x').click()")
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(browser.prompts.count, 1)
    }

    func testAPageRefusesDraggedFilesAndTakesDraggedText() throws {
        let view = try registry.webPage(for: try open(), store: store).webView
        let window = try host(view)
        defer { window.orderOut(nil) }
        let files = NSPasteboard(name: NSPasteboard.Name("agterm-test-\(UUID().uuidString)"))
        defer { files.releaseGlobally() }
        files.clearContents()
        files.writeObjects([pages.appendingPathComponent("b.html") as NSURL])
        let text = NSPasteboard(name: NSPasteboard.Name("agterm-test-\(UUID().uuidString)"))
        defer { text.releaseGlobally() }
        text.clearContents()
        text.setString("plain words", forType: .string)

        XCTAssertEqual(view.draggingEntered(FakeDrag(files, over: view)), [])
        XCTAssertEqual(view.draggingUpdated(FakeDrag(files, over: view)), [])
        XCTAssertFalse(view.performDragOperation(FakeDrag(files, over: view)))
        XCTAssertNotEqual(view.draggingEntered(FakeDrag(text, over: view)), [])
    }

    func testAPageRefusesAPastedFileAndTakesPastedText() async throws {
        try "PASTE-SECRET".write(to: pages.appendingPathComponent("secret.txt"), atomically: true, encoding: .utf8)
        try write("paste.html", """
            <title>P</title><textarea id="t"></textarea><script>
            document.addEventListener('paste', e => {
              const d = e.clipboardData;
              webkit.messageHandlers.probe.postMessage('paste:' + d.files.length + ':' + d.getData('text/plain'));
              for (const f of d.files) { f.text().then(t => webkit.messageHandlers.probe.postMessage('file:' + t)); }
            });
            </script>
            """)
        let probe = PageProbe()
        let page = try registry.webPage(for: try open(file: "paste.html", javascript: true), store: store)
        page.webView.configuration.userContentController.add(probe, name: "probe")
        let window = try host(page.webView)
        defer { window.orderOut(nil) }
        try await waitFor("loaded") { self.current?.loadState == .loaded }
        window.makeFirstResponder(page.webView)
        _ = try await page.webView.evaluateJavaScript("document.getElementById('t').focus(); true")

        let files = NSPasteboard(name: NSPasteboard.Name("agterm-test-\(UUID().uuidString)"))
        defer { files.releaseGlobally() }
        files.clearContents()
        files.writeObjects([pages.appendingPathComponent("secret.txt") as NSURL])
        XCTAssertFalse(page.webView.readSelection(from: files))

        let text = NSPasteboard(name: NSPasteboard.Name("agterm-test-\(UUID().uuidString)"))
        defer { text.releaseGlobally() }
        text.clearContents()
        text.setString("plain words", forType: .string)
        XCTAssertTrue(page.webView.readSelection(from: text))
        try await waitFor("text pasted") { probe.messages.contains("paste:0:plain words") }
        XCTAssertFalse(probe.messages.contains { $0.hasPrefix("file:") || $0.hasPrefix("paste:1") }, "\(probe.messages)")
    }

    func testAFileDropsPageTakesAFileDragAndRefusesAPromiseAndAPaste() async throws {
        let file = pages.appendingPathComponent("b.html") as NSURL
        let port = try await serve(.ipv4(.loopback), ["/": .init(body: """
            <!doctype html><title>D</title><body style="height:300px"><textarea id="t"></textarea><script>
            addEventListener('dragover', e => e.preventDefault());
            </script></body>
            """)])
        let overlay = HtmlOverlay(source: .url(try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/"))), javascript: true,
                                  fileDrops: true, chromeless: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let view = try registry.webPage(for: overlay, store: store).webView
        let window = try host(view)
        defer { window.orderOut(nil) }
        window.makeKeyAndOrderFront(nil)
        try await waitFor("loaded") { self.current?.loadState == .loaded }

        let promise = testPasteboard {
            $0.writeObjects([file])
            $0.addTypes([NSPasteboard.PasteboardType(NSFilePromiseReceiver.readableDraggedTypes[0])], owner: nil)
        }
        XCTAssertEqual(view.draggingEntered(FakeDrag(promise, over: view)), [])
        XCTAssertFalse(view.performDragOperation(FakeDrag(promise, over: view)))
        let files = testPasteboard { $0.writeObjects([file]) }
        window.makeFirstResponder(view)
        _ = try await view.evaluateJavaScript("document.getElementById('t').focus(); true")
        XCTAssertTrue(view.readSelection(from: testPasteboard { $0.setString("plain words", forType: .string) }))
        XCTAssertFalse(view.readSelection(from: files))

        let drag = FakeDrag(files, over: view)
        _ = view.draggingEntered(drag)
        try await waitFor("the page allowed the drop") { view.draggingUpdated(drag) != [] }
    }

    // #753: an Esc the page leaves unhandled reached the window's cancelOperation:, which exits full screen
    func testEscapeOnAPageWithNoKeyHandlerNeverReachesTheWindow() async throws {
        try write("plain.html", "<title>P</title><p>no handlers</p>")
        let page = try registry.webPage(for: try open(file: "plain.html"), store: store)
        let window = try presentRecording(page.webView)
        defer { window.orderOut(nil) }
        try await waitFor("loaded") { self.current?.loadState == .loaded }

        try sendEscape(to: window)
        _ = try await page.webView.evaluateJavaScript("1")

        XCTAssertEqual(window.reached, [])
    }

    private func presentRecording(_ view: NSView) throws -> KeyRecordingWindow {
        let window = KeyRecordingWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled],
                                        backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        view.frame = try XCTUnwrap(window.contentView).bounds
        window.contentView?.addSubview(view)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        return window
    }

    func testPageScriptRunsOnlyWhenTheOverlayAllowsIt() async throws {
        let body = #"<title>S</title><p id="i">static</p><script>document.getElementById('i').textContent = 'inline'</script>"#
            + #"<script src="ext.js"></script><iframe srcdoc="<script>parent.document.documentElement.dataset.frame = 'ran'</script>"></iframe>"#
        try write("scripts.html", body)
        try "document.documentElement.dataset.ext = 'ran'".write(to: pages.appendingPathComponent("ext.js"), atomically: true, encoding: .utf8)
        let port = try await serve(.ipv4(.loopback), [
            "/": .init(body: "<!doctype html><html><body>\(body)</body></html>"),
            "/ext.js": .init(headers: ["Content-Type": "text/javascript"], body: "document.documentElement.dataset.ext = 'ran'"),
        ])
        let text = "<!doctype html><html><body>" + body.replacingOccurrences(
            of: #"<script src="ext.js">"#, with: #"<script src="data:text/javascript,document.documentElement.dataset.ext='ran'">"#)
            + "</body></html>"
        try text.write(to: pages.appendingPathComponent("text.html"), atomically: true, encoding: .utf8)

        for javascript in [false, true] {
            let sources: [(String, () throws -> HtmlOverlay)] = [
                ("text-loaded", { try self.open(file: "text.html", javascript: javascript) }),
                ("granted", { try self.open(file: "scripts.html", grant: self.pages.path, javascript: javascript) }),
                ("url", { try self.openURL("http://127.0.0.1:\(port)/", javascript: javascript) }),
            ]
            for (name, make) in sources {
                let page = try registry.webPage(for: try make(), store: store)
                try await waitFor("\(name) loaded") { self.current?.loadState == .loaded }
                try await Task.sleep(for: .milliseconds(300))
                let seen = try await scriptEffects(page.webView)
                let expected = javascript ? "inline|ran|ran" : "static|none|none"
                XCTAssertEqual(seen, expected, "\(name) with javascript \(javascript)")
                let background = try await variable("--agterm-background", in: page.webView)
                XCTAssertFalse(background?.isEmpty ?? true, "\(name) keeps the theme variables")
                XCTAssertTrue(store.closeOverlay(session.id))
            }
        }
    }

    func testAPanePageClosingItsWindowAfterASwapClosesOnlyItsOwnSlot() async throws {
        store.toggleSplit(session.id)
        session.surface = StubSurface("left")
        session.splitSurface = StubSurface("right")
        let closing = try open(pane: .left, file: "a.html", javascript: true)
        let staying = try open(pane: .right, file: "b.html")
        let live = try registry.webPage(for: closing, store: store)
        _ = try registry.webPage(for: staying, store: store)
        try await waitFor("both loaded") {
            self.session.paneOverlay(.left)?.html?.loadState == .loaded && self.session.paneOverlay(.right)?.html?.loadState == .loaded
        }

        XCTAssertNil(store.swapPanes(session.id))
        _ = try await live.webView.evaluateJavaScript("window.close()")

        try await waitFor("the swapped page closed") { self.session.paneOverlay(.right) == nil }
        XCTAssertEqual(session.paneOverlay(.left)?.html?.id, staying.id)
        XCTAssertNil(registry.existing(closing.id))
    }

    func testAnUndoneCloseOfAPageRowKeepsItOpenAtItsNextMount() async throws {
        var asked: [UUID] = []
        registry.closePageSession = { store, id in
            asked.append(id)
            return store.softCloseSession(id, grace: 60)
        }
        let (row, page) = try openPageRow()
        let companion = try store.addCompanion(to: row.id).get()
        let live = try registry.webPage(for: page, store: store)

        live.webViewDidClose(live.webView)
        try await waitFor("the group soft-closed") { self.store.pendingCloseSession(withID: companion.id) != nil }
        XCTAssertNotNil(store.pendingCloseSession(withID: row.id))
        XCTAssertTrue(store.undoPendingClose())
        live.apply(try XCTUnwrap(row.htmlOverlay))
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertEqual(asked, [row.id])
        XCTAssertNotNil(store.session(withID: row.id))
        XCTAssertNotNil(store.session(withID: companion.id))
        XCTAssertEqual(row.htmlOverlay?.id, page.id)
        store.closeSession(row.id)
    }

    func testAnOverlayOverATerminalClosingItsWindowClosesOnlyTheOverlay() async throws {
        var asked: [UUID] = []
        registry.closePageSession = { _, id in
            asked.append(id)
            return true
        }
        let page = try open(javascript: true)
        let live = try registry.webPage(for: page, store: store)

        live.webViewDidClose(live.webView)
        try await waitFor("the overlay closed") { !self.session.overlayActive }

        XCTAssertTrue(asked.isEmpty)
        XCTAssertNotNil(store.session(withID: session.id))
        XCTAssertNil(registry.existing(page.id))
    }

    func testTaggedControlsRunOnRealInputWithPageScriptOffFromAFolder() async throws {
        try await checkTaggedControls(grant: pages.path, destination: "b.html", javascript: false)
    }

    private final class Recorded { var value: [ControlRequest] = [] }

    private static func taggedPage(destination: String) -> String {
        """
        <title>T</title><script>document.title = 'page script ran'</script>
        <button type="button" id="b" data-agterm="session.select" data-agterm-target="3F2A">go</button>
        <button type="button" id="n" data-agterm="session.select" data-agterm-target="9C41"><span id="inner">in</span></button>
        <form id="f" data-agterm="session.rename" action="\(destination)">
          <input id="i" name="name" value="n"><button id="fb">rename</button>
        </form>
        <form action="\(destination)"><input id="p" name="v" value="1"></form>
        """
    }

    private func checkTaggedControls(grant: String?, destination: String, javascript: Bool) async throws {
        let requests = recordDispatch()
        try write("tags.html", Self.taggedPage(destination: destination))
        let page = try registry.webPage(for: try open(file: "tags.html", grant: grant, javascript: javascript), store: store)
        let window = try present(page.webView)
        defer { window.orderOut(nil) }
        try await waitFor("loaded") { self.current?.loadState == .loaded }
        try await waitForTitle(javascript ? "page script ran" : "T", in: page.webView)
        let start = page.webView.url

        try await click("b", in: page.webView, window: window)
        try await waitFor("button request") { requests.value.count == 1 }
        XCTAssertEqual(requests.value.last?.cmd, .sessionSelect)
        XCTAssertEqual(requests.value.last?.target, "3F2A")

        try await click("inner", in: page.webView, window: window)
        try await waitFor("nested element request") { requests.value.count == 2 }
        XCTAssertEqual(requests.value.last?.target, "9C41")

        try await click("fb", in: page.webView, window: window)
        try await waitFor("submit button request") { requests.value.count == 3 }
        XCTAssertEqual(requests.value.last?.cmd, .sessionRename)

        try await pressReturn(in: "i", view: page.webView, window: window)
        try await waitFor("return request") { requests.value.count == 4 }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(requests.value.count, 4, "each input sends one request")
        XCTAssertEqual(page.webView.url, start, "a tagged form never navigates")

        try await pressReturn(in: "p", view: page.webView, window: window)
        try await waitFor("the untagged form navigates") { page.webView.url != start }
        XCTAssertEqual(requests.value.count, 4)
    }

    func testTheClickedNamedButtonIsTheOnlyButtonSent() async throws {
        let requests = recordDispatch()
        try write("buttons.html", """
            <title>B</title>
            <form id="f" data-agterm="session.overlay.submit">
              <button id="main" name="value" value="main">Main</button><button id="dev" name="value" value="dev">Dev</button>
            </form>
            """)
        let page = try registry.webPage(for: try open(file: "buttons.html"), store: store)
        try await waitForTitle("B", in: page.webView)
        _ = try await page.webView.evaluateJavaScript("document.getElementById('f').requestSubmit(document.getElementById('dev'))")
        try await waitFor("dev request") { requests.value.count == 1 }
        XCTAssertEqual(requests.value.first?.args?.value, "dev")
        _ = try await page.webView.evaluateJavaScript("document.getElementById('f').requestSubmit(document.getElementById('main'))")
        try await waitFor("main request") { requests.value.count == 2 }
        XCTAssertEqual(requests.value.last?.args?.value, "main")
    }

    func testAFrameRequestIsRefused() async throws {
        let requests = recordDispatch()
        try write("frame.html", #"""
            <title>P</title>
            <iframe srcdoc="<script>window.webkit.messageHandlers.agterm.postMessage({cmd: 'version'})
              .then(() => { parent.document.title = 'leaked' }, e => { parent.document.title = 'refused:' + e.message })
            </script>"></iframe>
            """#)
        let page = try registry.webPage(for: try open(file: "frame.html", javascript: true), store: store)
        try await waitForTitle("refused:requests from frames are refused", in: page.webView)
        XCTAssertTrue(requests.value.isEmpty)
    }

    func testAUrlPageGetsNoBridge() async throws {
        let port = try await serve(.ipv4(.loopback), ["/": .init(body: "<title>app</title>")])
        let page = try registry.webPage(for: try openURL("http://127.0.0.1:\(port)/", javascript: true), store: store)
        try await waitFor("loaded") { self.current?.loadState == .loaded && self.current?.current?.title == "app" }
        let helper = try await page.webView.evaluateJavaScript("typeof window.agterm + '|' + typeof window.webkit?.messageHandlers?.agterm")
        XCTAssertEqual(helper as? String, "undefined|undefined")
        let bridge = try await page.webView.evaluateJavaScript("typeof window.webkit?.messageHandlers?.agterm", in: nil,
                                                               contentWorld: HtmlOverlayBridge.world)
        XCTAssertEqual(bridge as? String, "undefined")
    }

    // an unstyled site's black text stayed on the dark theme when the site cancelled the report that it had drawn
    func testAWebPageCancellingItsFrameCallbacksStillGetsTheBrowserCanvas() async throws {
        let cancel = "<script>for (let i = requestAnimationFrame(() => {}); i > 0; i--) cancelAnimationFrame(i)</script>"
        let port = try await serve(.ipv4(.loopback), ["/": .init(body: cancel + "<p>plain</p>")])
        let (page, window) = try shown(try openURL("http://127.0.0.1:\(port)/", javascript: true))
        defer { window.close() }
        // a locked screen hides every window, and WebKit runs no frame callbacks in a hidden one
        page.webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        window.orderFront(nil)
        XCTAssertEqual(page.webView.value(forKey: "drawsBackground") as? Bool, false)
        try await waitFor("browser canvas") { page.webView.value(forKey: "drawsBackground") as? Bool == true }
    }

    func testAClickedDocumentRunsNoTaggedControlAndNoScript() async throws {
        let requests = recordDispatch()
        try write("tags.html", Self.taggedPage(destination: "about:blank"))
        let overlay = HtmlOverlay(source: .document(path: pages.appendingPathComponent("tags.html").path))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))

        try await checkInertDocument(try registry.webPage(for: overlay, store: store), requests: requests)
    }

    func testAClickedDocumentLoadsNothingFromTheNetwork() async throws {
        let (server, path) = try await writeBeacon()
        let overlay = HtmlOverlay(source: .document(path: path))
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))

        try await checkSilentDocument(try registry.webPage(for: overlay, store: store), server: server)
    }

    func testAReviewedPageRunsAndLoadsNothingAndStillTakesANote() async throws {
        let server = try LoopbackServer(.ipv4(.loopback), routes: [:])
        servers.append(server)
        let origin = "http://127.0.0.1:\(try await server.start())"
        let attack = "document.getElementById('p').textContent = 'ran'; webkit.messageHandlers.agtermReview.postMessage({do: 'cancel'})"
        let html = """
            <!doctype html><style>@import "\(origin)/import"; body { background: url(\(origin)/bg) }</style>
            <base href="\(origin)/"><meta http-equiv="refresh" content="0; url=\(origin)/refresh">
            <link rel="preconnect" href="\(origin)"><link rel="stylesheet" href="\(origin)/css">
            <p id="p">text</p>
            <img src="\(origin)/img" onerror="\(attack)"><iframe src="\(origin)/frame"></iframe>
            <iframe srcdoc="<script>parent.\(attack)</script>"></iframe><script>\(attack)</script>
            """
        let review = Review(title: "page.html", path: "page.html", kind: .html)
        _ = try store.openReview(ReviewSource(review: review, text: html, content: ReviewSource.content(html, of: review)),
                                 in: session.id, pane: nil).get()
        let page = try registry.webPage(for: try XCTUnwrap(current), store: store)
        let window = try present(page.webView)
        defer { window.orderOut(nil) }
        let bridge = try XCTUnwrap(page.reviewPage)
        func text() async throws -> String? {
            try await page.webView.callAsyncJavaScript("return document.querySelector('iframe')?.contentDocument?.getElementById('p')?.textContent",
                                                       arguments: [:], in: nil, contentWorld: ReviewPageBridge.world) as? String
        }
        for _ in 0..<2 {
            bridge.load()
            for _ in 0..<100 where try await text() == nil { try await Task.sleep(for: .milliseconds(20)) }
            try await Task.sleep(for: .milliseconds(300))
            let shown = try await text()
            XCTAssertEqual(shown, "text")
        }
        XCTAssertEqual(server.connections, 0)
        XCTAssertNotNil(ReviewRegistry.shared.entry(review.id))

        let place = try await page.webView.callAsyncJavaScript("""
            const frame = document.querySelector('iframe'), at = frame.getBoundingClientRect();
            const r = frame.contentDocument.getElementById('p').getBoundingClientRect();
            return [at.x + r.x + 5, at.y + r.y + r.height / 2];
            """, arguments: [:], in: nil, contentWorld: ReviewPageBridge.world)
        // regression: a drag over the text selected nothing, and its release opened a note
        try click(try XCTUnwrap(place as? [Double]), in: page.webView, window: window, draggedBy: 200)
        func selected() async throws -> Bool {
            try await page.webView.callAsyncJavaScript("return String(document.querySelector('iframe').contentWindow.getSelection()) !== ''",
                                                       arguments: [:], in: nil, contentWorld: ReviewPageBridge.world) as? Bool == true
        }
        for _ in 0..<100 where try await !selected() { try await Task.sleep(for: .milliseconds(10)) }
        let isSelected = try await selected()
        XCTAssertTrue(isSelected)
        XCTAssertNil(bridge.model?.editor)

        try click(try XCTUnwrap(place as? [Double]), in: page.webView, window: window)
        try await waitFor("the note's editor") { bridge.model?.editor?.target == .note(ReviewAnchor(lines: ReviewLines(4, 4))) }

        // regression: with the keyboard outside the open note, the key ended the review in place of saving the note
        try await waitForScript("document.activeElement?.tagName", in: page.webView) { $0 == "TEXTAREA" }
        _ = try await page.webView.evaluateJavaScript("document.activeElement.blur()")
        try sendKey("\r", keyCode: 36, modifiers: .control, to: window)
        try await waitFor("the note closes") { bridge.model?.editor == nil }
        XCTAssertNotNil(ReviewRegistry.shared.entry(review.id))

        try click(try XCTUnwrap(place as? [Double]), in: page.webView, window: window)
        try await waitForScript("document.activeElement?.tagName", in: page.webView) { $0 == "TEXTAREA" }
        page.webView.insertText("dictated")
        try await waitFor("the text arrives") { bridge.model?.editor?.text == "dictated" }
        XCTAssertTrue(ControlServer.pressReturn(in: window, modifiers: .command).ok)
        try await waitFor("the note is saved") { bridge.model?.editor == nil }
        XCTAssertEqual(ReviewRegistry.shared.entry(review.id)?.draft.notes.map(\.text), ["dictated"])
    }

    private func writeBeacon() async throws -> (LoopbackServer, String) {
        let server = try LoopbackServer(.ipv4(.loopback), routes: [:])
        servers.append(server)
        let origin = "http://127.0.0.1:\(try await server.start())"
        try write("beacon.html", """
            <!doctype html><title>B</title><a id="p" href="\(origin)/link" ping="\(origin)/ping">x</a>
            <link rel="stylesheet" href="\(origin)/css"><link rel="prefetch" href="\(origin)/prefetch">
            <style>body { background: url(\(origin)/bg) } @font-face { font-family: f; src: url(\(origin)/font) }</style>
            <img src="\(origin)/img"><video src="\(origin)/video"></video><iframe src="\(origin)/frame"></iframe>
            <link rel="preconnect" href="\(origin)"><link rel="dns-prefetch" href="\(origin)">
            <svg><use href="\(origin)/sprite.svg#a"/></svg>
            """)
        return (server, pages.appendingPathComponent("beacon.html").path)
    }

    private func checkSilentDocument(_ page: HtmlOverlayPage, server: LoopbackServer) async throws {
        let window = try present(page.webView)
        defer { window.orderOut(nil) }
        try await waitFor("loaded") { self.current?.loadState == .loaded }
        try await waitForTitle("B", in: page.webView)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(server.connections, 0, "opening the page contacts nothing")
        try await click("p", in: page.webView, window: window)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(server.requests, [], "a clicked link sends no ping")
    }

    private func checkInertDocument(_ page: HtmlOverlayPage, requests: Recorded) async throws {
        let window = try present(page.webView)
        defer { window.orderOut(nil) }
        try await waitFor("loaded") { self.current?.loadState == .loaded }
        try await waitForTitle("T", in: page.webView)
        for world in [HtmlOverlayBridge.world, WKContentWorld.page] {
            let handler = try await page.webView.evaluateJavaScript("typeof window.webkit?.messageHandlers?.agterm", in: nil,
                                                                    contentWorld: world)
            XCTAssertEqual(handler as? String, "undefined")
        }

        try await click("b", in: page.webView, window: window)
        try await click("fb", in: page.webView, window: window)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(requests.value.isEmpty)
    }

    private func recordDispatch(_ respond: @escaping (ControlRequest) -> ControlResponse = { _ in ControlResponse(ok: true) })
        -> Recorded {
        let recorded = Recorded()
        registry.dispatch = { request in
            recorded.value.append(request)
            return respond(request)
        }
        return recorded
    }

    private func present(_ view: NSView) throws -> NSWindow {
        let window = try host(view)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
        return window
    }

    private func click(_ id: String, in view: WKWebView, window: NSWindow) async throws {
        let value = try await view.evaluateJavaScript("""
            (() => { const r = document.getElementById('\(id)').getBoundingClientRect();
                     return [r.x + r.width / 2, r.y + r.height / 2] })()
            """)
        try click(try XCTUnwrap(value as? [Double]), in: view, window: window)
    }

    private func click(_ center: [Double], in view: WKWebView, window: NSWindow, draggedBy distance: Double = 0) throws {
        let local = NSPoint(x: center[0], y: view.isFlipped ? center[1] : view.bounds.height - center[1])
        let point = view.convert(local, to: nil)
        let content = try XCTUnwrap(window.contentView)
        let hit = try XCTUnwrap(content.hitTest(content.convert(point, from: nil)))
        XCTAssertTrue(hit === view || hit.isDescendant(of: view), "the click must land on the page view")
        for type in distance == 0 ? [NSEvent.EventType.leftMouseDown, .leftMouseUp] : [.leftMouseDown, .leftMouseDragged, .leftMouseUp] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: type == .leftMouseDown ? point : NSPoint(x: point.x + distance, y: point.y), modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1))
            switch type {
            case .leftMouseDown: hit.mouseDown(with: event)
            case .leftMouseDragged: hit.mouseDragged(with: event)
            default: hit.mouseUp(with: event)
            }
        }
    }

    private func pressReturn(in id: String, view: WKWebView, window: NSWindow) async throws {
        try await click(id, in: view, window: window)
        XCTAssertTrue(window.firstResponder === view)
        XCTAssertTrue(ControlServer.pressReturn(in: window).ok)
    }

    private func waitForTitle(_ title: String, in view: WKWebView) async throws {
        try await waitFor("title \(title)") { view.title == title }
    }

    private func scriptEffects(_ view: WKWebView) async throws -> String? {
        let value = try await view.evaluateJavaScript("""
            [document.getElementById('i').textContent, document.documentElement.dataset.ext || 'none',
             document.documentElement.dataset.frame || 'none'].join('|')
            """)
        return value as? String
    }

    private func write(_ name: String, _ body: String) throws {
        try "<!doctype html><html><body>\(body)</body></html>"
            .write(to: pages.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func dropFixture() throws -> (NSWindow, NSView, NSView) {
        let frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let content = NSView(frame: frame)
        window.contentView = content
        let beneath = NSView(frame: content.bounds)
        beneath.registerForDraggedTypes([.fileURL])
        content.addSubview(beneath)
        XCTAssertTrue(try dropTarget(in: content) === beneath)
        return (window, content, beneath)
    }

    // the drag-destination lookup AppKit runs, private and so reached through its implementation
    private func dropTarget(in container: NSView, at spot: NSPoint? = nil) throws -> NSView? {
        let selector = NSSelectorFromString("_hitTest:dragTypes:")
        let method = try XCTUnwrap(class_getInstanceMethod(type(of: container), selector))
        typealias Lookup = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSPoint>, NSSet) -> NSView?
        var point = spot ?? NSPoint(x: container.frame.midX, y: container.frame.midY)
        let types: NSSet = [NSPasteboard.PasteboardType.fileURL.rawValue]
        return unsafeBitCast(method_getImplementation(method), to: Lookup.self)(container, selector, &point, types)
    }

    private func open(pane: OverlayPane? = nil, file: String = "a.html", grant: String? = nil,
                      javascript: Bool = false) throws -> HtmlOverlay {
        let overlay = HtmlOverlay(source: .file(path: pages.appendingPathComponent(file).path, grantRoot: grant),
                                  javascript: javascript)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: pane, overlay: overlay, sizePercent: nil))
        return overlay
    }

    func testAScratchPageTakingFocusKeepsTheSplitsFocus() throws {
        session.isSplit = true
        session.hasSplit = true
        store.toggleScratch(session.id)
        let file = pages.appendingPathComponent("a.html").path
        let sources: [HtmlSource] = [.file(path: file, grantRoot: nil), .text(path: file, line: nil), .files(root: pages.path)]
        for source in sources {
            for (pane, focus) in [(OverlayPane.scratch, true), (.left, false)] {
                session.splitFocused = true
                let overlay = HtmlOverlay(source: source, javascript: false)
                XCTAssertNil(store.openHtmlOverlay(session.id, pane: pane, overlay: overlay, sizePercent: nil))
                switch registry.page(for: overlay, store: store) {
                case let page as HtmlOverlayPage: page.webView.onFocus?()
                case let page as NativeTextPage: page.textView.body.onFocus?()
                case let page as FilesPage: page.filesView.onFocus?()
                default: XCTFail("no focus callback for \(source)")
                }
                XCTAssertEqual(session.splitFocused, focus, "\(source) over \(pane)")
                XCTAssertTrue(store.closePaneOverlay(session.id, pane: pane))
            }
        }
    }

    private func openPageRow() throws -> (Session, HtmlOverlay) {
        let overlay = HtmlOverlay(source: .file(path: pages.appendingPathComponent("a.html").path, grantRoot: nil), javascript: true)
        return (try store.addPageSession(after: session.id, overlay: overlay).get(), overlay)
    }

    private func openURL(_ address: String, javascript: Bool = false, persistent: Bool = false,
                         browse: Bool = false) throws -> HtmlOverlay {
        let overlay = HtmlOverlay(source: .url(try XCTUnwrap(URL(string: address))), javascript: javascript,
                                  persistent: persistent, browse: browse)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        return overlay
    }

    private func useProfile(_ name: String) {
        let profile = BrowserProfile(directory: directory.appendingPathComponent(name))
        profiles.append(profile)
        registry.profile = profile
    }

    private static let putRecord = """
        return await new Promise((resolve, reject) => {
            const open = indexedDB.open('d', 1)
            open.onupgradeneeded = () => open.result.createObjectStore('s')
            open.onerror = () => reject(open.error)
            open.onsuccess = () => {
                const write = open.result.transaction('s', 'readwrite')
                write.objectStore('s').put('iv', 'ik')
                write.onerror = () => reject(write.error)
                write.oncomplete = () => { open.result.close(); resolve(true) }
            }
        })
        """

    private static let getRecord = """
        return await new Promise((resolve, reject) => {
            const open = indexedDB.open('d', 1)
            open.onupgradeneeded = () => open.result.createObjectStore('s')
            open.onerror = () => reject(open.error)
            open.onsuccess = () => {
                const read = open.result.transaction('s').objectStore('s').get('ik')
                read.onerror = () => reject(read.error)
                read.onsuccess = () => { open.result.close(); resolve(read.result ?? null) }
            }
        })
        """

    private func serve(_ host: NWEndpoint.Host, _ routes: [String: LoopbackServer.Response]) async throws -> UInt16 {
        let server = try LoopbackServer(host, routes: routes)
        servers.append(server)
        return try await server.start()
    }
}
