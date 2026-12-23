import WebKit
import XCTest
@testable import agterm
import agtermCore

final class HtmlOverlayFileDropTests: HtmlPageTestCase {
    @MainActor
    private final class Copies {
        struct Call: Equatable {
            let offer: PasteOffer
            let row: UUID
            let viaOrigin: Bool
        }

        var calls: [Call] = []
        var refusals: [String] = []
        var answer: Result<[String], PasteFailure> = .success(["/copied"])
        var holding = false
        var held: CheckedContinuation<Void, Never>?
        var answered = 0

        func release() {
            held?.resume()
            held = nil
        }
    }

    private struct Event: Decodable, Equatable {
        let paths: [String]
        let kind: String
        var x: Double?
        var y: Double?
        var active = false
        var title = "P"
    }

    private var copies: Copies!
    private var savedCopy: (@MainActor (PasteOffer, UUID, Bool) async -> Result<[String], PasteFailure>)!
    private var savedRefuse: (@MainActor (String, UUID) -> Void)!

    override func setUp() async throws {
        try await super.setUp()
        let copies = Copies()
        self.copies = copies
        savedCopy = HtmlOverlayFileDrop.copy
        savedRefuse = HtmlOverlayFileDrop.refuse
        HtmlOverlayFileDrop.copy = { offer, row, viaOrigin in
            copies.calls.append(Copies.Call(offer: offer, row: row, viaOrigin: viaOrigin))
            if copies.holding {
                await withCheckedContinuation { copies.held = $0 }
                copies.answered += 1
            }
            return copies.answer
        }
        HtmlOverlayFileDrop.refuse = { reason, _ in copies.refusals.append(reason) }
    }

    override func tearDown() async throws {
        copies.release()
        HtmlOverlayFileDrop.copy = savedCopy
        HtmlOverlayFileDrop.refuse = savedRefuse
        try await super.tearDown()
    }

    @MainActor
    private final class HeldFetch {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var released = false

        func holding(_ name: String, in link: HtmlReplicaLink) -> HtmlReplicaLink {
            HtmlReplicaLink(fetch: { path, revision in
                if path.hasSuffix(name), !self.released { await withCheckedContinuation { self.waiting.append($0) } }
                return try await link.fetch(path, revision)
            }, bridge: link.bridge, logTail: link.logTail)
        }

        func release() {
            released = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    @MainActor
    private final class HeldDispatch {
        var pending: [CheckedContinuation<ControlResponse, Never>] = []
        var answered = 0

        func release() {
            pending.forEach { $0.resume(returning: ControlResponse(ok: true)) }
            pending = []
        }
    }

    func testAReplyAnsweredLaterResolvesWithoutUserActivation() async throws {
        let held = holdDispatch()
        defer { held.release() }
        try write("later.html", Self.activationProbe)
        let page = try registry.webPage(for: try open("later.html"), store: store)
        try await waitFor("request held") { held.pending.count == 1 }
        try await waitFor("title before reply") { page.webView.title == "W" }
        held.release()
        try await waitFor("continuation ran") { page.webView.title?.hasPrefix("act:") == true }
        XCTAssertEqual(page.webView.title, "act:false")
    }

    func testAHeldCopyEndsSilentlyAcrossANavigationAndADropAfterBackIsDelivered() async throws {
        try write("b.html", Self.listening(title: "B"))
        let (page, window) = try await accepting(probe: Self.listening(extra: "<a id=\"go\" href=\"b.html\">b</a>"))
        defer { window.orderOut(nil) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        copies.holding = true
        try await ready(page)
        XCTAssertTrue(page.webView.readSelection(from: image))
        try await waitFor("copy held") { self.copies.held != nil }

        _ = try await page.webView.evaluateJavaScript("document.getElementById('go').click()")
        try await waitFor("navigated") { page.webView.title == "B" }
        try await ready(page)
        page.webView.goBack()
        try await waitFor("back") { page.webView.title == "P" }
        try await answerHeld(.success(["/copied"]))
        try await ready(page)
        try await settle(page)
        XCTAssertTrue(events.isEmpty)
        XCTAssertTrue(copies.refusals.isEmpty)

        XCTAssertTrue(page.webView.readSelection(from: image))
        try await waitFor("delivered after back") { self.events.count == 1 }
        XCTAssertEqual(events.first?.title, "P")
    }

    func testASubframeCannotWaitForFiles() async throws {
        let frame = "<script>webkit.messageHandlers.agtermFiles.postMessage(null).then(() => {}, e => " +
            "webkit.messageHandlers.probe.postMessage('frame:' + e.message))</script>"
        let html = Self.listening(extra: "<iframe srcdoc=\"\(frame.replacingOccurrences(of: "\"", with: "&quot;"))\"></iframe>")
        let (page, window) = try await accepting(probe: html)
        defer { window.orderOut(nil) }

        try await waitFor("frame refused") { self.probe.messages.contains { $0.hasPrefix("frame:") } }

        XCTAssertEqual(probe.messages.filter { $0.hasPrefix("frame:") }, ["frame:requests from frames are refused"])
        try await ready(page)
    }

    func testAnAcceptingPageTakesAPastedFileOrImageAndNoPasteEventReachesThePage() async throws {
        let (page, window) = try await accepting(probe: Self.listening(extra: Self.pasteListener))
        defer { window.orderOut(nil) }
        let file = pages.appendingPathComponent("a.txt")
        let files = testPasteboard { $0.writeObjects([file as NSURL]) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        let text = testPasteboard { $0.setString("plain words", forType: .string) }

        for (index, board) in [files, image].enumerated() {
            try await ready(page)
            XCTAssertTrue(page.webView.readSelection(from: board))
            try await waitFor("paste \(index) delivered") { self.events.count == index + 1 }
        }
        XCTAssertTrue(page.webView.readSelection(from: text))

        try await waitFor("text pasted") { self.probe.messages.contains("paste:0:plain words") }
        XCTAssertEqual(probe.messages.filter { $0.hasPrefix("paste:") }, ["paste:0:plain words"])
        XCTAssertEqual(copies.calls.map(\.offer), [PasteOffer(urls: [file]), PasteOffer(image: Self.png)])
        XCTAssertEqual(events.map(\.kind), ["paste", "paste"])
        XCTAssertEqual(events.map(\.x), [nil, nil])
    }

    func testAPageShownForAnotherMacCopiesThroughItsOrigin() async throws {
        try write("drop.html", Self.listening(extra: "<img src=\"held.png\">"))
        let image = HeldFetch()
        defer { image.release() }
        let overlay = HtmlOverlay(source: .replica(path: pages.appendingPathComponent("drop.html").path, content: .html),
                                  javascript: true, acceptFiles: true, replicaOf: UUID())
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = try registry.webPage(for: overlay, store: store, replica: image.holding("held.png", in: replicaLink(mimeType: "text/html")))
        page.webView.configuration.userContentController.add(probe, name: "probe")
        let window = try host(page.webView)
        defer { window.orderOut(nil) }

        try await ready(page)
        XCTAssertEqual(page.webView.awaitsFirstContent?(), true)
        XCTAssertFalse(page.webView.readSelection(from: testPasteboard { $0.setData(Self.png, forType: .png) }))
        XCTAssertEqual(copies.refusals, [HtmlOverlayFileDrop.notReady])
        XCTAssertTrue(copies.calls.isEmpty)
        window.makeKeyAndOrderFront(nil)
        XCTAssertTrue(window.makeFirstResponder(page.webView))
        try await waitForScript("(document.getElementById('t').focus(), document.activeElement.id)", in: page.webView) { $0 == "t" }
        _ = try await page.webView.evaluateJavaScript("window.keys = []; addEventListener('keydown', e => keys.push(e.key)); 0")
        XCTAssertFalse(page.webView.readSelection(from: testPasteboard { $0.setString("pasted", forType: .string) }))
        window.sendEvent(try keyEvent("a", keyCode: 0, in: window))
        window.sendEvent(try keyEvent("", keyCode: 55, modifiers: .command, in: window, type: .flagsChanged))
        XCTAssertFalse(window.performKeyEquivalent(with: try keyEvent("v", keyCode: 9, modifiers: .command, in: window)))
        image.release()

        try await waitFor("replica ready to receive files") {
            page.webView.fileDrop?.ready == true && page.webView.awaitsFirstContent?() == false
        }
        XCTAssertTrue(window.performKeyEquivalent(with: try keyEvent("v", keyCode: 9, modifiers: .command, in: window, repeating: true)))
        window.sendEvent(try keyEvent("a", keyCode: 0, in: window, repeating: true))
        window.sendEvent(try keyEvent("a", keyCode: 0, in: window, type: .keyUp))
        try sendKey("b", keyCode: 11, to: window)
        try await waitForScript("document.getElementById('t').value", in: page.webView) { $0.hasSuffix("b") }
        let typed = try await page.webView.evaluateJavaScript("document.getElementById('t').value + ' ' + keys") as? String
        XCTAssertEqual(typed, "b b")
        XCTAssertTrue(page.webView.performDragOperation(FakeDrag(testPasteboard { $0.setData(Self.png, forType: .png) }, over: page.webView)))

        try await waitFor("delivered") { self.events.count == 1 }
        XCTAssertEqual(copies.calls.map(\.viaOrigin), [true])
        XCTAssertEqual(copies.calls.map(\.row), [session.id])
    }

    private let probe = PageProbe()

    private var events: [Event] {
        probe.messages.compactMap { message in
            guard message.hasPrefix("files:") else { return nil }
            return try? JSONDecoder().decode(Event.self, from: Data(message.dropFirst(6).utf8))
        }
    }

    private static let pasteListener = """
        <script>
        document.addEventListener('paste', e => {
          const d = e.clipboardData;
          webkit.messageHandlers.probe.postMessage('paste:' + d.files.length + ':' + d.getData('text/plain'));
        });
        </script>
        """

    private static func listening(title: String = "P", extra: String = "") -> String {
        """
        <title>\(title)</title><textarea id="t"></textarea>\(extra)<script>
        addEventListener('agterm:files', e => webkit.messageHandlers.probe.postMessage('files:' + JSON.stringify(
          Object.assign({}, e.detail, {active: navigator.userActivation.isActive, title: document.title}))));
        </script>
        """
    }

    private static let png: Data = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return rep?.representation(using: .png, properties: [:]) ?? Data()
    }()

    private func accepting(probe html: String = listening()) async throws -> (HtmlOverlayPage, NSWindow) {
        let overlay = try open("drop.html", html: html, accepting: true)
        let page = try registry.webPage(for: overlay, store: store)
        page.webView.configuration.userContentController.add(probe, name: "probe")
        let window = try host(page.webView)
        try await waitFor("loaded") { page.webView.title == "P" }
        window.makeFirstResponder(page.webView)
        _ = try await page.webView.evaluateJavaScript("document.getElementById('t').focus(); true")
        return (page, window)
    }

    private func ready(_ page: HtmlOverlayPage) async throws {
        try await waitFor("the page waits for files") { page.webView.fileDrop?.ready == true }
    }

    private func answerHeld(_ answer: Result<[String], PasteFailure>) async throws {
        let answered = copies.answered
        copies.holding = false
        copies.answer = answer
        copies.release()
        try await waitFor("the held copy answered") { self.copies.answered > answered }
        copies.answer = .success(["/copied"])
    }

    private func settle(_ page: HtmlOverlayPage) async throws {
        _ = try await page.webView.evaluateJavaScript("1")
    }

    private static let activationProbe = """
        <title>W</title><script>
        agterm.request('version').then(() => { document.title = 'act:' + navigator.userActivation.isActive });
        </script>
        """

    private func holdDispatch() -> HeldDispatch {
        let held = HeldDispatch()
        registry.dispatch = { _ in
            let response = await withCheckedContinuation { held.pending.append($0) }
            held.answered += 1
            return response
        }
        return held
    }

    private func write(_ name: String, _ html: String) throws {
        try html.write(to: pages.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }

    private func open(_ file: String, html: String? = nil, accepting: Bool = false) throws -> HtmlOverlay {
        if let html { try write(file, html) }
        let overlay = HtmlOverlay(source: .file(path: pages.appendingPathComponent(file).path, grantRoot: pages.path),
                                  javascript: true, acceptFiles: accepting)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        return overlay
    }
}
