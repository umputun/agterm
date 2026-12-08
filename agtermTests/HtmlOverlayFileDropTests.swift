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

    @MainActor
    private final class GestureOnEvent: NSObject, WKScriptMessageHandler {
        var gesture: () -> (ready: Bool, taken: Bool) = { (false, false) }
        var answers: [(ready: Bool, taken: Bool)] = []

        func userContentController(_: WKUserContentController, didReceive _: WKScriptMessage) {
            answers.append(gesture())
        }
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
    private final class HeldDispatch {
        var pending: [CheckedContinuation<ControlResponse, Never>] = []
        var answered = 0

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
        try await waitFor("title before reply") { page.webView.title == "W" }
        held.release()
        try await waitFor("continuation ran") { page.webView.title?.hasPrefix("act:") == true }
        XCTAssertEqual(page.webView.title, "act:false")
    }

    func testAReplyAfterALinkNavigationRunsNoContinuationOfTheDocumentLeft() async throws {
        let held = holdDispatch()
        defer { held.release() }
        try write("b.html", "<title>B</title>")
        try write("a.html", """
            <title>A</title><a id="go" href="b.html">b</a><script>
            const late = () => webkit.messageHandlers.probe.postMessage('late');
            agterm.request('version').then(late, late);
            </script>
            """)
        let page = registry.page(for: try open("a.html"), store: store)
        page.webView.configuration.userContentController.add(probe, name: "probe")
        try await waitFor("request held") { held.pending.count == 1 }
        _ = try await page.webView.evaluateJavaScript("document.getElementById('go').click()")
        try await waitFor("navigated") { page.webView.title == "B" }

        held.release()
        try await waitFor("the request answered") { held.answered == 1 }
        try await settle(page)

        XCTAssertFalse(probe.messages.contains("late"))
    }

    func testAnAcceptingPageTakesAFileDragAndAnImageOnlyDragAsPaths() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let view = page.webView
        let file = pages.appendingPathComponent("a b.txt")
        let files = testPasteboard { $0.writeObjects([file as NSURL]) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }

        for (index, board) in [files, image].enumerated() {
            try await ready(page)
            XCTAssertEqual(view.draggingEntered(FakeDrag(board, over: view)), .copy)
            XCTAssertEqual(view.draggingUpdated(FakeDrag(board, over: view)), .copy)
            XCTAssertTrue(view.performDragOperation(FakeDrag(board, over: view)))
            try await waitFor("drop \(index) delivered") { self.events.count == index + 1 }
        }

        XCTAssertEqual(copies.calls.map(\.offer), [PasteOffer(urls: [file]), PasteOffer(image: Self.png)])
        XCTAssertEqual(copies.calls.map(\.row), [session.id, session.id])
        XCTAssertEqual(copies.calls.map(\.viaOrigin), [false, false])
        XCTAssertEqual(events.map(\.kind), ["drop", "drop"])
        XCTAssertEqual(events.map(\.paths), [["/copied"], ["/copied"]])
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

    func testAListenerGetsADropAtItsCSSPointAndALaterPasteWithNoPoint() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let view = page.webView
        view.pageZoom = 1.5
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        let fromTop = NSPoint(x: 30, y: 45)
        let point = NSPoint(x: fromTop.x, y: view.isFlipped ? fromTop.y : view.bounds.height - fromTop.y)

        try await ready(page)
        XCTAssertTrue(view.performDragOperation(FakeDrag(image, over: view, at: point)))
        try await waitFor("drop delivered") { self.events.count == 1 }
        try await ready(page)
        XCTAssertTrue(view.readSelection(from: image))
        try await waitFor("paste delivered") { self.events.count == 2 }

        XCTAssertEqual(events, [Event(paths: ["/copied"], kind: "drop", x: 20, y: 30), Event(paths: ["/copied"], kind: "paste")])
    }

    func testTheListenerRunsWithoutUserActivationForAnImmediateAndAHeldCopy() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }

        try await ready(page)
        XCTAssertTrue(page.webView.readSelection(from: image))
        try await waitFor("delivered at once") { self.events.count == 1 }
        copies.holding = true
        try await ready(page)
        XCTAssertTrue(page.webView.readSelection(from: image))
        try await waitFor("copy held") { self.copies.held != nil }
        copies.release()
        try await waitFor("delivered later") { self.events.count == 2 }

        XCTAssertEqual(events.map(\.active), [false, false])
    }

    func testAPasteDuringAHeldCopyIsRefusedAndOnlyTheFirstIsDelivered() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let view = page.webView
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        copies.holding = true
        try await ready(page)
        XCTAssertTrue(view.readSelection(from: image))
        try await waitFor("copy held") { self.copies.held != nil }

        XCTAssertEqual(view.draggingEntered(FakeDrag(image, over: view)), .copy)
        XCTAssertFalse(view.performDragOperation(FakeDrag(image, over: view)))
        XCTAssertFalse(view.readSelection(from: image))
        copies.release()
        try await waitFor("first delivered") { self.events.count == 1 }

        XCTAssertEqual(copies.refusals, [HtmlOverlayFileDrop.notReady, HtmlOverlayFileDrop.notReady])
        XCTAssertEqual(copies.calls.count, 1)
    }

    func testAListenerADeferredScriptRegistersGetsThePasteMadeOnceItRan() async throws {
        let listener = """
            addEventListener('agterm:files', e => webkit.messageHandlers.probe.postMessage('files:' + JSON.stringify(
              Object.assign({}, e.detail, {active: navigator.userActivation.isActive, title: document.title}))));
            webkit.messageHandlers.probe.postMessage('listening');
            """
        try write("drop.html", "<title>P</title><textarea id=\"t\"></textarea><script defer src=\"listener.js\"></script>")
        try write("listener.js", listener)
        let script = ScriptHold()
        defer { script.release() }
        let link = HtmlReplicaLink(fetch: { path, _ in
            if path.hasSuffix(".js") { await withCheckedContinuation { script.held = $0 } }
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            return HtmlPageResource(mimeType: path.hasSuffix(".js") ? "text/javascript" : "text/html", chunks: AsyncThrowingStream {
                $0.yield(data)
                $0.finish()
            })
        }, bridge: { _ in throw RemotePageChannel.Failure.closed }, logTail: { _ in nil })
        let overlay = HtmlOverlay(source: .replica(path: pages.appendingPathComponent("drop.html").path, content: .html),
                                  javascript: true, acceptFiles: true, replicaOf: UUID())
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = registry.page(for: overlay, store: store, replica: link)
        page.webView.configuration.userContentController.add(probe, name: "probe")
        let window = try host(page.webView)
        defer { window.orderOut(nil) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }

        try await waitFor("the listener script held") { script.held != nil }
        try await waitFor("parsed") { page.webView.title == "P" }
        XCTAssertFalse(page.webView.fileDrop?.ready ?? true)
        XCTAssertFalse(page.webView.readSelection(from: image))
        script.release()
        try await waitFor("listening") { self.probe.messages.contains("listening") }
        try await ready(page)
        XCTAssertTrue(page.webView.readSelection(from: image))

        try await waitFor("delivered") { self.events.count == 1 }
        XCTAssertEqual(copies.refusals, [HtmlOverlayFileDrop.notReady])
    }

    func testAPageThatStopsItsDOMContentLoadedStillWaitsForFiles() async throws {
        let stop = "<script>document.addEventListener('DOMContentLoaded', e => e.stopPropagation())</script>"
        let (page, window) = try await accepting(probe: Self.listening(extra: stop))
        defer { window.orderOut(nil) }

        try await ready(page)
        XCTAssertTrue(page.webView.readSelection(from: testPasteboard { $0.setData(Self.png, forType: .png) }))

        try await waitFor("delivered") { self.events.count == 1 }
    }

    func testAGestureBeforeThePageFirstArmsIsRefused() throws {
        let overlay = try open("drop.html", html: Self.listening(), accepting: true)
        let page = registry.page(for: overlay, store: store)

        XCTAssertFalse(page.webView.readSelection(from: testPasteboard { $0.setData(Self.png, forType: .png) }))

        XCTAssertEqual(copies.refusals, [HtmlOverlayFileDrop.notReady])
        XCTAssertTrue(copies.calls.isEmpty)
    }

    func testAGestureAfterAnEventBeforeThePageArmsAgainIsRefused() async throws {
        let onEvent = GestureOnEvent()
        let html = "<title>P</title><script>addEventListener('agterm:files', () => webkit.messageHandlers.onFiles.postMessage(1))</script>"
        let overlay = try open("drop.html", html: html, accepting: true)
        let page = registry.page(for: overlay, store: store)
        page.webView.configuration.userContentController.add(onEvent, name: "onFiles")
        let window = try host(page.webView)
        defer { window.orderOut(nil) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        onEvent.gesture = { (page.webView.fileDrop?.ready ?? true, page.webView.readSelection(from: image)) }

        try await ready(page)
        XCTAssertTrue(page.webView.readSelection(from: image))
        try await waitFor("event seen") { onEvent.answers.count == 1 }

        XCTAssertEqual(onEvent.answers.map(\.ready), [false])
        XCTAssertEqual(onEvent.answers.map(\.taken), [false])
        XCTAssertEqual(copies.refusals, [HtmlOverlayFileDrop.notReady])
        try await ready(page)
    }

    func testAnAcceptingPageWhoseReloadFailsRefusesEveryDrop() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let view = page.webView
        let files = testPasteboard { $0.writeObjects([pages.appendingPathComponent("a b.txt") as NSURL]) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        try await ready(page)
        try FileManager.default.removeItem(at: pages.appendingPathComponent("drop.html"))
        XCTAssertNil(registry.reload(page.id, target: .original, store: store))
        try await waitFor("the reload failed") { self.current?.loadState == .failed }
        XCTAssertEqual(view.fileDrop?.ready, true)

        for board in [files, image] {
            XCTAssertEqual(view.draggingEntered(FakeDrag(board, over: view)), [])
            XCTAssertEqual(view.draggingUpdated(FakeDrag(board, over: view)), [])
            XCTAssertFalse(view.performDragOperation(FakeDrag(board, over: view)))
        }
        try await settle(page)
        XCTAssertTrue(copies.calls.isEmpty)
        XCTAssertTrue(events.isEmpty)
    }

    func testAHeldCopyEndsSilentlyOnReloadAndThemeReloadAndTheNextDropIsDelivered() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        let changes: [(answer: Result<[String], PasteFailure>, change: () -> Void)] = [
            (.success(["/copied"]), { XCTAssertNil(self.registry.reload(page.id, target: .original, store: self.store)) }),
            (.failure(PasteFailure("the paste could not be copied (exit 255)")), { page.applyTheme(HtmlOverlayTheme(background: "#000000", foreground: "#102030", dark: true)) }),
        ]

        for (answer, change) in changes {
            copies.holding = true
            try await ready(page)
            XCTAssertTrue(page.webView.readSelection(from: image))
            try await waitFor("copy held") { self.copies.held != nil }
            _ = try await page.webView.evaluateJavaScript("window.before = 1")
            change()
            try await waitForScript("String(window.before === undefined)", in: page.webView) { $0 == "true" }
            try await answerHeld(answer)
            try await ready(page)
        }
        try await settle(page)
        XCTAssertTrue(events.isEmpty)
        XCTAssertTrue(copies.refusals.isEmpty)

        XCTAssertTrue(page.webView.readSelection(from: image))
        try await waitFor("fresh paste delivered") { self.events.count == 1 }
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

    func testADocumentShownAgainFromTheHistoryCacheArmsAFreshWait() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        try await ready(page)

        _ = try await page.webView.evaluateJavaScript("""
            dispatchEvent(new PageTransitionEvent('pagehide', {persisted: true}));
            dispatchEvent(new PageTransitionEvent('pageshow', {persisted: true}));
            true
            """)
        try await ready(page)
        try await settle(page)
        XCTAssertTrue(page.webView.readSelection(from: testPasteboard { $0.setData(Self.png, forType: .png) }))

        try await waitFor("delivered to the fresh wait") { self.events.count == 1 }
    }

    func testAWaitReplacedDuringAHeldCopyNeverGetsThatCopysFilesAndTakesItsOwn() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        copies.holding = true
        try await ready(page)
        XCTAssertTrue(page.webView.readSelection(from: image))
        try await waitFor("copy held") { self.copies.held != nil }

        _ = try await page.webView.evaluateJavaScript("""
            webkit.messageHandlers.agtermFiles.postMessage(null).then(
              f => webkit.messageHandlers.probe.postMessage('second:' + f.kind), e => webkit.messageHandlers.probe.postMessage('second:' + e.message));
            true
            """)
        try await waitFor("replaced") { self.probe.messages.contains("second:document changed") }
        try await answerHeld(.success(["/copied"]))
        try await settle(page)
        XCTAssertTrue(events.isEmpty)
        XCTAssertTrue(copies.refusals.isEmpty)

        try await ready(page)
        XCTAssertTrue(page.webView.readSelection(from: image))
        try await waitFor("its own paste delivered") { self.events.count == 1 }
    }

    func testAHeldCopyEndsSilentlyOnUnmountAndTheRemountedPageTakesTheNextDrop() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        copies.holding = true
        try await ready(page)
        XCTAssertTrue(page.webView.readSelection(from: image))
        try await waitFor("copy held") { self.copies.held != nil }

        page.webView.removeFromSuperview()
        try await answerHeld(.failure(PasteFailure("the paste could not be copied (exit 255)")))
        window.contentView?.addSubview(page.webView)
        try await ready(page)
        try await settle(page)
        XCTAssertTrue(events.isEmpty)
        XCTAssertTrue(copies.refusals.isEmpty)

        XCTAssertTrue(page.webView.readSelection(from: image))
        try await waitFor("delivered after remount") { self.events.count == 1 }
    }

    func testAHeldCopyEndsSilentlyWhenThePageClosesOrItsProcessDies() async throws {
        let image = testPasteboard { $0.setData(Self.png, forType: .png) }
        let failed = PasteFailure("the paste could not be copied (exit 255)")
        let ends: [(HtmlOverlayPage) -> Void] = [
            { _ in self.store.closeOverlay(self.session.id) },
            { $0.webViewWebContentProcessDidTerminate($0.webView) },
        ]

        for end in ends {
            let (page, window) = try await accepting()
            defer { window.orderOut(nil) }
            copies.holding = true
            try await ready(page)
            XCTAssertTrue(page.webView.readSelection(from: image))
            try await waitFor("copy held") { self.copies.held != nil }
            end(page)
            try await answerHeld(.failure(failed))
            XCTAssertTrue(events.isEmpty)
            XCTAssertTrue(copies.refusals.isEmpty)
            store.closeOverlay(session.id)
        }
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

    func testAFinderFilePasteThroughTheMenuSelectorsIsTakenAsAPath() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        preserveGeneralPasteboard()
        let file = pages.appendingPathComponent("a.txt")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([file as NSURL])

        try await ready(page)
        page.webView.pasteRefusingFiles(nil)
        try await waitFor("paste delivered") { self.events.count == 1 }
        try await ready(page)
        page.webView.pasteAsPlainTextRefusingFiles(nil)
        try await waitFor("plain paste delivered") { self.events.count == 2 }

        XCTAssertEqual(copies.calls.map(\.offer), [PasteOffer(urls: [file]), PasteOffer(urls: [file])])
    }

    func testTheContextMenuPasteOfAnAcceptingPageTakesAFinderFileAsAPath() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        preserveGeneralPasteboard()
        let file = pages.appendingPathComponent("a.txt")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([file as NSURL])
        let webKit = WebKitMenuTarget()
        let (menu, paste) = Self.webKitMenu(webKit)

        try await ready(page)
        page.webView.willOpenMenu(menu, with: try Self.rightClick(in: window))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(paste.action), to: paste.target, from: paste))

        try await waitFor("paste delivered") { self.events.count == 1 }
        XCTAssertEqual(copies.calls.map(\.offer), [PasteOffer(urls: [file])])
        XCTAssertEqual(events.map(\.kind), ["paste"])
        XCTAssertTrue(webKit.received.isEmpty)
    }

    func testTheContextMenuPasteOfAnAcceptingPageSendsTextOnToWebKitsOwnAction() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        preserveGeneralPasteboard()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("plain words", forType: .string)
        let webKit = WebKitMenuTarget()
        let (menu, paste) = Self.webKitMenu(webKit)

        page.webView.willOpenMenu(menu, with: try Self.rightClick(in: window))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(paste.action), to: paste.target, from: paste))

        XCTAssertEqual(webKit.received.count, 1)
        XCTAssertTrue(webKit.received.first === paste)
        XCTAssertTrue(copies.calls.isEmpty)
    }

    func testTheContextMenuPasteOfAnAcceptingPageRefusesAFilePromiseOffer() async throws {
        let (page, window) = try await accepting()
        defer { window.orderOut(nil) }
        preserveGeneralPasteboard()
        let promise = try XCTUnwrap(NSFilePromiseReceiver.readableDraggedTypes.first)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(Data("x".utf8), forType: NSPasteboard.PasteboardType(promise))
        let webKit = WebKitMenuTarget()
        let (menu, paste) = Self.webKitMenu(webKit)

        page.webView.willOpenMenu(menu, with: try Self.rightClick(in: window))
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(paste.action), to: paste.target, from: paste))

        XCTAssertTrue(webKit.received.isEmpty)
        XCTAssertTrue(copies.calls.isEmpty)
    }

    func testThePlainPageContextMenuPasteRefusesAFinderFileAndSendsTextOnToWebKit() throws {
        let overlay = try open("plain.html", html: "<title>P</title>")
        let page = registry.page(for: overlay, store: store)
        let window = try host(page.webView)
        defer { window.orderOut(nil) }
        preserveGeneralPasteboard()
        let webKit = WebKitMenuTarget()
        let (menu, paste) = Self.webKitMenu(webKit)
        page.webView.willOpenMenu(menu, with: try Self.rightClick(in: window))
        let action = try XCTUnwrap(paste.action)

        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([pages.appendingPathComponent("a.txt") as NSURL])
        XCTAssertTrue(NSApp.sendAction(action, to: paste.target, from: paste))
        XCTAssertTrue(webKit.received.isEmpty)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("plain words", forType: .string)
        XCTAssertTrue(NSApp.sendAction(action, to: paste.target, from: paste))

        XCTAssertEqual(webKit.received.count, 1)
        XCTAssertTrue(webKit.received.first === paste)
        XCTAssertTrue(copies.calls.isEmpty)
    }

    func testAPageWithoutTheOptionHasNoFileWaitAndStillHandsAnImagePasteToWebKit() async throws {
        let overlay = try open("plain.html", html: "<title>P</title><textarea id=\"t\"></textarea>" + Self.pasteListener)
        let page = registry.page(for: overlay, store: store)
        page.webView.configuration.userContentController.add(probe, name: "probe")
        let window = try host(page.webView)
        defer { window.orderOut(nil) }
        try await waitFor("loaded") { page.webView.title == "P" }
        window.makeFirstResponder(page.webView)
        _ = try await page.webView.evaluateJavaScript("document.getElementById('t').focus(); true")

        XCTAssertNil(page.webView.fileDrop)
        let handler = try await page.webView.evaluateJavaScript("String(window.webkit.messageHandlers.agtermFiles === undefined)")
        XCTAssertEqual(handler as? String, "true")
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

        try await ready(page)
        XCTAssertTrue(page.webView.readSelection(from: testPasteboard { $0.writeObjects([self.pages.appendingPathComponent("a.txt") as NSURL]) }))

        try await waitFor("refused") { self.copies.refusals == ["the paste could not be copied (exit 255)"] }
        try await settle(page)
        XCTAssertTrue(events.isEmpty)
    }

    func testAPageShownForAnotherMacCopiesThroughItsOrigin() async throws {
        try write("drop.html", Self.listening())
        let overlay = HtmlOverlay(source: .replica(path: pages.appendingPathComponent("drop.html").path, content: .html),
                                  javascript: true, acceptFiles: true, replicaOf: UUID())
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = registry.page(for: overlay, store: store, replica: replicaLink(mimeType: "text/html"))
        page.webView.configuration.userContentController.add(probe, name: "probe")
        let window = try host(page.webView)
        defer { window.orderOut(nil) }

        try await ready(page)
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
        let page = registry.page(for: overlay, store: store)
        page.webView.configuration.userContentController.add(probe, name: "probe")
        let window = try host(page.webView)
        try await waitFor("loaded") { page.webView.title == "P" }
        window.makeFirstResponder(page.webView)
        _ = try await page.webView.evaluateJavaScript("document.getElementById('t').focus(); true")
        return (page, window)
    }

    @MainActor
    private final class ScriptHold {
        var held: CheckedContinuation<Void, Never>?

        func release() {
            held?.resume()
            held = nil
        }
    }

    @MainActor
    private final class WebKitMenuTarget: NSObject {
        var received: [NSMenuItem] = []

        @objc func forward(_ sender: NSMenuItem) {
            received.append(sender)
        }
    }

    private static func webKitMenu(_ target: WebKitMenuTarget) -> (NSMenu, NSMenuItem) {
        let menu = NSMenu()
        let paste = NSMenuItem(title: "item", action: #selector(WebKitMenuTarget.forward(_:)), keyEquivalent: "")
        paste.identifier = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierPaste")
        paste.target = target
        menu.addItem(paste)
        return (menu, paste)
    }

    private static func rightClick(in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: NSPoint(x: 20, y: 20), modifierFlags: [], timestamp: 0,
                                         windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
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
