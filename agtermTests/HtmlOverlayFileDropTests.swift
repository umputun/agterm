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
        var delivered: [HtmlOverlayFiles] = []
        var answer: Result<[String], PasteFailure> = .success(["/copied"])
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
            return copies.answer
        }
        HtmlOverlayFileDrop.refuse = { reason, _ in copies.refusals.append(reason) }
    }

    override func tearDown() async throws {
        HtmlOverlayFileDrop.copy = savedCopy
        HtmlOverlayFileDrop.refuse = savedRefuse
        try await super.tearDown()
    }

    @MainActor
    private final class HeldDispatch {
        var pending: [CheckedContinuation<ControlResponse, Never>] = []

        func release() {
            pending.forEach { $0.resume(returning: ControlResponse(ok: true)) }
            pending = []
        }
    }

    func testAnEvaluatedScriptRunsWithUserActivation() async throws {
        try write("probe.html", "<title>P</title>")
        let page = registry.page(for: try open("probe.html"), store: store)
        try await waitFor("loaded") { page.webView.title == "P" }
        _ = try await page.webView.evaluateJavaScript("document.title = 'act:' + navigator.userActivation.isActive")
        try await waitFor("probe ran") { page.webView.title?.hasPrefix("act:") == true }
        XCTAssertEqual(page.webView.title, "act:true")
    }

    func testAReplyAnsweredAtOnceResolvesWithoutUserActivation() async throws {
        registry.dispatch = { _ in ControlResponse(ok: true) }
        try write("now.html", Self.activationProbe)
        let page = registry.page(for: try open("now.html"), store: store)
        try await waitFor("continuation ran") { page.webView.title?.hasPrefix("act:") == true }
        XCTAssertEqual(page.webView.title, "act:false")
    }

    func testAReplyAnsweredLaterResolvesWithoutUserActivation() async throws {
        let held = holdDispatch()
        defer { held.release() }
        try write("later.html", Self.activationProbe)
        let page = registry.page(for: try open("later.html"), store: store)
        try await waitFor("request held") { held.pending.count == 1 }
        XCTAssertEqual(page.webView.title, "W")
        held.release()
        try await waitFor("continuation ran") { page.webView.title?.hasPrefix("act:") == true }
        XCTAssertEqual(page.webView.title, "act:false")
    }

    func testAReplyAfterALinkNavigationLeavesTheNewDocumentUntouched() async throws {
        let held = holdDispatch()
        defer { held.release() }
        try write("b.html", "<title>B</title>")
        try write("a.html", """
            <title>A</title><a id="go" href="b.html">b</a><script>
            agterm.request('version').then(() => { document.title = 'late' }, () => { document.title = 'late' });
            </script>
            """)
        let page = registry.page(for: try open("a.html"), store: store)
        try await waitFor("request held") { held.pending.count == 1 }
        _ = try await page.webView.evaluateJavaScript("document.getElementById('go').click()")
        try await waitFor("navigated") { page.webView.title == "B" }
        held.release()
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(page.webView.title, "B")
    }

    func testAnAcceptingPageTakesAFileDragAndAnImageOnlyDragAsPaths() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let view = page.webView
        let file = pages.appendingPathComponent("a b.txt")
        let files = testPasteboard { $0.writeObjects([file as NSURL]) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }

        for board in [files, image] {
            XCTAssertEqual(view.draggingEntered(FakeDrag(board, over: view)), .copy)
            XCTAssertEqual(view.draggingUpdated(FakeDrag(board, over: view)), .copy)
            XCTAssertTrue(view.performDragOperation(FakeDrag(board, over: view)))
        }

        try await waitFor("both drops copied") { self.copies.delivered.count == 2 }
        XCTAssertEqual(copies.calls.map(\.offer), [PasteOffer(urls: [file]), PasteOffer(image: Self.png)])
        XCTAssertEqual(copies.calls.map(\.row), [session.id, session.id])
        XCTAssertEqual(copies.calls.map(\.viaOrigin), [false, false])
        XCTAssertEqual(copies.delivered.map(\.kind), [.drop, .drop])
        XCTAssertEqual(copies.delivered.map(\.paths), [["/copied"], ["/copied"]])
    }

    func testAnAcceptingPageLeavesTextLinksAndAnImageCarryingItsURLToWebKit() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let view = page.webView
        let web = try XCTUnwrap(URL(string: "https://example.com/cat.png"))
        let linked = testPasteboard {
            $0.writeObjects([web as NSURL])
            $0.setData(Self.png, forType: .png)
        }
        let captioned = testPasteboard {
            $0.setString("a cat", forType: .string)
            $0.setData(Self.png, forType: .png)
        }
        let text = testPasteboard { $0.setString("plain words", forType: .string) }

        for board in [linked, captioned, text] {
            XCTAssertFalse(HtmlOverlayFileDrop.admits(board))
            XCTAssertNotEqual(view.draggingEntered(FakeDrag(board, over: view)), [])
        }

        XCTAssertTrue(copies.calls.isEmpty)
    }

    func testAnAcceptingPageStillRefusesAFilePromiseOnlyDrag() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let view = page.webView
        let promise = try XCTUnwrap(NSFilePromiseReceiver.readableDraggedTypes.first)
        let promised = testPasteboard { $0.setData(Data("x".utf8), forType: NSPasteboard.PasteboardType(promise)) }

        XCTAssertEqual(view.draggingEntered(FakeDrag(promised, over: view)), [])
        XCTAssertFalse(view.performDragOperation(FakeDrag(promised, over: view)))
        XCTAssertTrue(copies.calls.isEmpty)
    }

    func testADropPointIsInCSSPixelsFromTheTopLeftAtThePageZoom() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let view = page.webView
        view.pageZoom = 1.5
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        let fromTop = NSPoint(x: 30, y: 45)
        let point = NSPoint(x: fromTop.x, y: view.isFlipped ? fromTop.y : view.bounds.height - fromTop.y)

        XCTAssertTrue(view.performDragOperation(FakeDrag(image, over: view, at: point)))

        try await waitFor("delivered") { self.copies.delivered.count == 1 }
        XCTAssertEqual(copies.delivered.first?.point, CGPoint(x: 20, y: 30))
    }

    func testAnAcceptingPageTakesAPastedFileOrImageAndNoPasteEventReachesThePage() async throws {
        let (page, window) = try await accepting(probe: Self.pasteProbe)
        defer { window.orderOut(nil) }
        let file = pages.appendingPathComponent("a.txt")
        let files = testPasteboard { $0.writeObjects([file as NSURL]) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        let text = testPasteboard { $0.setString("plain words", forType: .string) }

        XCTAssertTrue(page.webView.readSelection(from: files))
        XCTAssertTrue(page.webView.readSelection(from: image))
        XCTAssertTrue(page.webView.readSelection(from: text))

        try await waitFor("text pasted") { self.probe.messages.contains("paste:0:plain words") }
        try await waitFor("both copied") { self.copies.delivered.count == 2 }
        XCTAssertEqual(probe.messages, ["paste:0:plain words"])
        XCTAssertEqual(copies.calls.map(\.offer), [PasteOffer(urls: [file]), PasteOffer(image: Self.png)])
        XCTAssertEqual(copies.delivered.map(\.kind), [.paste, .paste])
        XCTAssertEqual(copies.delivered.map(\.point), [nil, nil])
    }

    func testAFinderFilePasteThroughTheMenuSelectorsIsTakenAsAPath() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        preserveGeneralPasteboard()
        let file = pages.appendingPathComponent("a.txt")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([file as NSURL])

        page.webView.pasteRefusingFiles(nil)
        page.webView.pasteAsPlainTextRefusingFiles(nil)

        try await waitFor("both copied") { self.copies.delivered.count == 2 }
        XCTAssertEqual(copies.calls.map(\.offer), [PasteOffer(urls: [file]), PasteOffer(urls: [file])])
    }

    func testAPageWithoutTheOptionStillHandsAnImagePasteToWebKit() async throws {
        let overlay = try open("plain.html", html: Self.pasteProbe)
        let page = registry.page(for: overlay, store: store)
        page.webView.configuration.userContentController.add(probe, name: "probe")
        let window = try host(page.webView)
        defer { window.orderOut(nil) }
        try await waitFor("loaded") { page.webView.title == "P" }
        window.makeFirstResponder(page.webView)
        _ = try await page.webView.evaluateJavaScript("document.getElementById('t').focus(); true")

        XCTAssertNil(page.webView.fileDrop)
        XCTAssertTrue(page.webView.readSelection(from: testPasteboard { $0.setData(Self.png, forType: .png) }))

        try await waitFor("image pasted") { self.probe.messages.contains("paste:1:") }
        XCTAssertTrue(copies.calls.isEmpty)
    }

    func testAnAdmittedOfferWhoseImageCannotBeReadIsRefused() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let empty = testPasteboard { $0.declareTypes([.png], owner: nil) }

        XCTAssertTrue(HtmlOverlayFileDrop.admits(empty))
        XCTAssertFalse(page.webView.readSelection(from: empty))
        XCTAssertTrue(copies.calls.isEmpty)
    }

    func testACopyFailureIsShownAndDeliversNothing() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        copies.answer = .failure(PasteFailure("the paste could not be copied (exit 255)"))

        XCTAssertTrue(page.webView.readSelection(from: testPasteboard { $0.writeObjects([self.pages.appendingPathComponent("a.txt") as NSURL]) }))

        try await waitFor("refused") { self.copies.refusals == ["the paste could not be copied (exit 255)"] }
        XCTAssertTrue(copies.delivered.isEmpty)
    }

    func testAPageShownForAnotherMacCopiesThroughItsOrigin() async throws {
        let overlay = HtmlOverlay(source: .replica(path: "/origin/drop.html", content: .html), javascript: true,
                                  acceptFiles: true, replicaOf: UUID())
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = registry.page(for: overlay, store: store, replica: replicaLink())
        let window = try host(page.webView)
        defer { window.orderOut(nil) }
        page.webView.fileDrop?.deliver = { [copies] in copies?.delivered.append($0) }

        XCTAssertTrue(page.webView.performDragOperation(FakeDrag(testPasteboard { $0.setData(Self.png, forType: .png) }, over: page.webView)))

        try await waitFor("copied") { self.copies.delivered.count == 1 }
        XCTAssertEqual(copies.calls.map(\.viaOrigin), [true])
        XCTAssertEqual(copies.calls.map(\.row), [session.id])
    }

    private let probe = PageProbe()

    private static let pasteProbe = """
        <title>P</title><textarea id="t"></textarea><script>
        document.addEventListener('paste', e => {
          const d = e.clipboardData;
          webkit.messageHandlers.probe.postMessage('paste:' + d.files.length + ':' + d.getData('text/plain'));
        });
        </script>
        """

    private static let png: Data = {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 2, pixelsHigh: 2, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        return rep?.representation(using: .png, properties: [:]) ?? Data()
    }()

    private func accepting(probe html: String = "<title>P</title><textarea id=\"t\"></textarea>") async throws
        -> (HtmlOverlayPage, NSWindow) {
        let overlay = try open("drop.html", html: html, accepting: true)
        let page = registry.page(for: overlay, store: store)
        page.webView.configuration.userContentController.add(probe, name: "probe")
        page.webView.fileDrop?.deliver = { [copies] in copies?.delivered.append($0) }
        let window = try host(page.webView)
        try await waitFor("loaded") { page.webView.title == "P" }
        window.makeFirstResponder(page.webView)
        _ = try await page.webView.evaluateJavaScript("document.getElementById('t').focus(); true")
        return (page, window)
    }

    private static let activationProbe = """
        <title>W</title><script>
        agterm.request('version').then(() => { document.title = 'act:' + navigator.userActivation.isActive });
        </script>
        """

    private func holdDispatch() -> HeldDispatch {
        let held = HeldDispatch()
        registry.dispatch = { _ in
            await withCheckedContinuation { held.pending.append($0) }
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
