import WebKit
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class HtmlPageCallsTests: HtmlPageTestCase {
    func testAnswersReachTheCallerAsTheJSONTheHandlerGave() async throws {
        let (_, calls) = try await open("""
            const loop = {}; loop.self = loop;
            await agterm.expose('comments', {
              reply: async ({id, text}) => { await new Promise(r => setTimeout(r)); return {id, text, tags: [true, 0, 1.5, null, {}]} },
              none: () => null,
              refused: () => ({ok: false}),
              invalid: () => ({run: () => true}),
              nan: () => NaN,
              infinite: () => Infinity,
              big: () => 1n,
              loop: () => loop,
              date: () => new Date(),
              throws: () => { throw new Error('stale revision') },
              fits: ({bytes}) => 'x'.repeat(bytes - 2),
              wide: ({bytes}) => 'é'.repeat(bytes / 2),
            });
            """)
        let text: ControlJSON = .string("a \"quoted\" 'line'\n`${1}` </script> \\ \u{2028} é 🙂")
        let reply = await calls.call(request("comments.reply", ["id": .string("n3"), "text": text]))
        XCTAssertEqual(reply, .value(.object(["id": .string("n3"), "text": text,
                                              "tags": .array([.bool(true), .integer(0), .number(1.5), .null, .object([:])])])))
        let none = await calls.call(request("comments.none"))
        XCTAssertEqual(none, .value(.null))
        let refused = await calls.call(request("comments.refused"))
        XCTAssertEqual(refused, .value(.object(["ok": .bool(false)])))
        for method in ["invalid", "nan", "infinite", "big", "loop", "date"] {
            let outcome = await calls.call(request("comments.\(method)"))
            XCTAssertEqual(code(outcome), .failed, method)
        }
        let thrown = await calls.call(request("comments.throws"))
        XCTAssertEqual(thrown, .failure(.failed, "stale revision"))
        let limit = Int64(HtmlPageCalls.maxValueBytes)
        let fits = await calls.call(request("comments.fits", ["bytes": .integer(limit)]))
        XCTAssertNil(code(fits))
        let wide = await calls.call(request("comments.wide", ["bytes": .integer(limit)]))
        XCTAssertEqual(code(wide), .tooLarge)
    }

    func testUndefinedAnswersAndOptionalFields() async throws {
        let (_, calls) = try await open("""
            await agterm.expose('comments', {
              save() {},
              async update() {},
              optional: () => ({id: 42, text: undefined, tags: [undefined, , {name: undefined}, false]}),
            });
            """)
        for method in ["save", "update"] {
            let answer = await calls.call(request("comments.\(method)"))
            XCTAssertEqual(answer, .value(.null), method)
        }
        let optional = await calls.call(request("comments.optional"))
        XCTAssertEqual(optional, .value(.object(["id": .integer(42), "tags": .array([.null, .null, .object([:]), .bool(false)])])))
    }

    func testAStaleRegistrationNeitherRunsNorRemovesItsReplacement() async throws {
        let (page, calls) = try await open("""
            window.ran = [];
            const remove = await agterm.expose('comments', {reply: () => ran.push('old')});
            window.refusals = [];
            for (const group of [{}, {extra: () => 1, reply: () => 1}, Object.create({inherited: () => 1}), {extra: 1}]) {
              await agterm.expose('comments', group).catch(() => refusals.push(1));
            }
            window.swap = async () => {
              remove();
              await agterm.expose('comments', {reply: () => { ran.push('new'); return ran.join() }});
              await remove();
              document.title = 'Swapped';
            };
            """)
        try await waitForScript("refusals.length", in: page.webView) { $0 == "4" }
        let extra = await calls.call(request("comments.extra"))
        XCTAssertEqual(code(extra), .noMethod)

        page.webView.evaluateJavaScript("swap(); 0", completionHandler: nil)
        let late = await calls.call(request("comments.reply"))
        XCTAssertEqual(code(late), .noMethod)

        try await waitForScript("document.title", in: page.webView) { $0 == "Swapped" }
        let current = await calls.call(request("comments.reply"))
        XCTAssertEqual(current, .value(.string("new")))
    }

    func testReloadRefusesCallsToTheOldDocumentUntilTheFileLoadsAgain() async throws {
        let url = pages.appendingPathComponent("reload.html")
        let html = """
            <title>Loading</title><script type=module>
            window.ran = 0;
            await agterm.expose('comments', {reply: () => ++window.ran});
            document.title = 'Ready';
            </script>
            """
        try html.write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .file(path: url.path, grantRoot: nil), javascript: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = try registry.webPage(for: overlay, store: store)
        let calls = try XCTUnwrap(page.calls)
        try await waitFor("initial load") { self.current?.loadState == .loaded }
        try await waitForScript("document.title", in: page.webView) { $0 == "Ready" }

        try FileManager.default.removeItem(at: url)
        XCTAssertNil(store.reloadHtmlOverlay(session.id, pane: nil))
        let loading = await calls.call(request("comments.reply"))
        XCTAssertEqual(code(loading), .notReady)
        page.apply(try XCTUnwrap(current))
        try await waitFor("missing file") { self.current?.loadState == .failed }
        let failed = await calls.call(request("comments.reply"))
        XCTAssertEqual(failed, .failure(.failed, try XCTUnwrap(current?.loadError)))
        let ran = try await page.webView.evaluateJavaScript("window.ran") as? Int
        XCTAssertEqual(ran, 0)

        try html.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(store.reloadHtmlOverlay(session.id, pane: nil))
        page.apply(try XCTUnwrap(current))
        try await waitFor("restored file") { self.current?.loadState == .loaded }
        try await waitForScript("document.title", in: page.webView) { $0 == "Ready" }
        let restored = await calls.call(request("comments.reply"))
        XCTAssertEqual(restored, .value(.integer(1)))
    }

    func testAPageThatStopsItsLoadStillAnswersCalls() async throws {
        let (server, page, _) = try await openUnfinished()
        defer { close(server) }
        XCTAssertEqual(current?.loadState, .loading)
        page.webView.evaluateJavaScript("window.stop(); 0", completionHandler: nil)
        try await waitFor("stopped page") { self.current?.loadState == .loaded }
        let answer = await page.calls?.call(request("comments.reply"))
        XCTAssertEqual(answer, .value(.bool(true)))
    }

    func testALoadThatEndsAfterAFailedReloadLeavesThePageFailed() async throws {
        let (server, page, file) = try await openUnfinished()
        try FileManager.default.removeItem(at: file)
        XCTAssertNil(store.reloadHtmlOverlay(session.id, pane: nil))
        page.apply(try XCTUnwrap(current))
        XCTAssertEqual(current?.loadState, .failed)
        XCTAssertTrue(page.webView.isLoading)
        close(server)
        try await waitFor("first load's end") { !page.webView.isLoading }
        XCTAssertEqual(current?.loadState, .failed)
    }

    func testAReloadEndsAHeldCallAndTheNewDocumentNeverRunsIt() async throws {
        let (page, calls) = try await open("""
            window.ran = 0;
            await agterm.expose('comments', {reply: () => { ran += 1; document.title = 'Held'; return new Promise(() => {}) }});
            """)
        let held = Task { await calls.call(request("comments.reply")) }
        try await waitForScript("document.title", in: page.webView) { $0 == "Held" }
        page.webView.reload()
        let outcome = await held.value
        XCTAssertEqual(code(outcome), .gone)
        try await waitForScript("document.title + window.ran", in: page.webView) { $0 == "Ready0" }
    }

    func testBackBringsADocumentsMethodsWithIt() async throws {
        try "<title>Other</title>".write(to: pages.appendingPathComponent("other.html"), atomically: true, encoding: .utf8)
        let (page, calls) = try await open("await agterm.expose('comments', {reply: () => true});")
        _ = try await page.webView.evaluateJavaScript("location.href = 'other.html'; 0")
        try await waitForScript("document.title", in: page.webView) { $0 == "Other" }
        let away = await calls.call(request("comments.reply"))
        XCTAssertNotNil(code(away))
        page.webView.goBack()
        try await waitForScript("document.title", in: page.webView) { $0 == "Ready" }
        var back = await calls.call(request("comments.reply"))
        for _ in 0..<100 where code(back) != nil {
            try await Task.sleep(for: .milliseconds(20))
            back = await calls.call(request("comments.reply"))
        }
        XCTAssertEqual(back, .value(.bool(true)))
    }

    func testACallStopsWaitingAtItsDeadlineAndItsPagesClose() async throws {
        let (page, calls) = try await open("""
            window.held = 0;
            await agterm.expose('comments', {reply: () => { held += 1; return new Promise(() => {}) }, ping: () => held});
            """)
        let limit = HtmlPageCalls.maxCalls
        for _ in 0...limit {
            let late = await calls.call(request("comments.reply"), deadline: .zero)
            XCTAssertEqual(code(late), .timeout)
        }
        try await waitForScript("held", in: page.webView) { $0 == "\(limit + 1)" }

        let ping = await calls.call(request("comments.ping"))
        XCTAssertEqual(ping, .value(.integer(Int64(limit + 1))))

        let waiting = (0..<limit).map { _ in Task { await calls.call(request("comments.reply")) } }
        try await waitForScript("held", in: page.webView) { $0 == "\(limit * 2 + 1)" }
        let busy = await calls.call(request("comments.ping"))
        XCTAssertEqual(code(busy), .busy)

        XCTAssertTrue(store.closeHtmlOverlay(page.id))
        for call in waiting {
            let outcome = await call.value
            XCTAssertEqual(code(outcome), .gone)
        }
        let closed = await calls.call(request("comments.ping"))
        XCTAssertEqual(code(closed), .noService)
    }

    func testAnUndoableCloseEndsAHeldCallAndUndoKeepsTheMethods() async throws {
        let (page, calls) = try await open("""
            await agterm.expose('comments', {
              reply: () => true,
              hold: () => { document.title = 'Held'; return new Promise(() => {}) },
            });
            """)
        let held = Task { await calls.call(request("comments.hold")) }
        try await waitForScript("document.title", in: page.webView) { $0 == "Held" }
        XCTAssertTrue(store.softCloseSession(session.id, grace: 60))
        let ended = await held.value
        XCTAssertEqual(code(ended), .gone)
        let hidden = await calls.call(request("comments.reply"))
        XCTAssertEqual(code(hidden), .noService)
        XCTAssertTrue(store.undoPendingClose())
        let restored = await calls.call(request("comments.reply"))
        XCTAssertEqual(restored, .value(.bool(true)))
    }

    func testOnlyALocalSessionPagesMainFrameCanExpose() async throws {
        let (page, _) = try await open("""
            const frame = document.createElement('iframe');
            frame.srcdoc = `<script>webkit.messageHandlers.agtermCalls.postMessage({token: 't', names: ['a.b']})
              .then(() => { parent.framed = 'taken' }, e => { parent.framed = 'refused' })</` + `script>`;
            document.body.append(frame);
            """)
        try await waitForScript("window.framed", in: page.webView) { $0 == "refused" }

        let source = HtmlSource.file(path: pages.appendingPathComponent("page.html").path, grantRoot: pages.path)
        let panel = HtmlOverlay(source: source, javascript: true)
        store.openSidebarPanel(SidebarPanel(overlay: panel, height: 180))
        defer { store.closeSidebarPanel() }
        XCTAssertNil(registry.panelPage(for: panel, store: store).calls)
        XCTAssertTrue(store.closeHtmlOverlay(page.id))
        let replica = openReplica(pages.appendingPathComponent("page.html").path, .html)
        XCTAssertNil(try registry.webPage(for: replica, store: store, replica: replicaLink()).calls)
    }

    private func open(_ script: String) async throws -> (HtmlOverlayPage, HtmlPageCalls) {
        let url = pages.appendingPathComponent("page.html")
        let html = "<!doctype html><meta charset=utf-8><title>Loading</title><body><script type=module>\(script)\ndocument.title = 'Ready';</script>"
        try html.write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .file(path: url.path, grantRoot: pages.path), javascript: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = try registry.webPage(for: overlay, store: store)
        try await waitForScript("document.title", in: page.webView) { $0 == "Ready" }
        return (page, try XCTUnwrap(page.calls))
    }

    private func openUnfinished() async throws -> (socket: Int32, page: HtmlOverlayPage, file: URL) {
        let server = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(server, $0, length) == 0 && listen(server, 8) == 0 && getsockname(server, $0, &length) == 0
            }
        }
        guard bound else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let file = pages.appendingPathComponent("unfinished.html")
        try """
            <title>Loading</title><img src="http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/"><script type=module>
            await agterm.expose('comments', {reply: () => true});
            document.title = 'Ready';
            </script>
            """.write(to: file, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .file(path: file.path, grantRoot: nil), javascript: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = try registry.webPage(for: overlay, store: store)
        try await waitForScript("document.title", in: page.webView) { $0 == "Ready" }
        return (server, page, file)
    }

    private func request(_ method: String, _ params: [String: ControlJSON] = [:]) -> PageCall {
        let wire = ControlRequest(cmd: .sessionOverlayCall, target: UUID().uuidString, args: {
            var args = ControlArgs()
            args.method = method
            args.params = .object(params)
            return args
        }())
        guard case .success(let call) = PageCall.parse(wire) else { preconditionFailure("the test's own call is malformed") }
        return call
    }

    private func code(_ outcome: PageCallOutcome) -> ControlErrorCode? {
        if case .failure(let code, _) = outcome { code } else { nil }
    }
}
