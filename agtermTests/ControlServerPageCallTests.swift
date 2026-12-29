import XCTest
@testable import agterm
import agtermCore
import os

@MainActor
final class ControlServerPageCallTests: HtmlPageTestCase {
    private var server: ControlServer!
    private var library: WindowLibrary!
    private var socketPath: String!

    private func startServer(writer: @escaping ControlServer.ResponseWriter = ControlServer.writeResponse) throws {
        socketPath = "/tmp/agterm-test-\(UUID().uuidString.prefix(8)).sock"
        let state = directory.appendingPathComponent("library")
        library = WindowLibrary(directory: state)
        store = try XCTUnwrap(library.activeStore)
        session = try XCTUnwrap(store.addSession(toWorkspace: XCTUnwrap(store.currentWorkspaceID), cwd: "/tmp"))
        let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: state))
        server = ControlServer(library: library, actions: AppActions(library: library), settingsModel: settings,
                               identity: AppIdentity(version: "9.9.9"), socketPath: socketPath, responseWriter: writer)
        server.start()
        XCTAssertEqual(server.boundSocketPath, socketPath)
    }

    override func afterSessionClose() async throws {
        server.stop()
        server = nil
        library = nil
        unlink(socketPath + ".lock")
    }

    func testOnlyAnOpenScriptedSessionFileCanBeWaitingForItsView() async throws {
        try startServer()
        let file = HtmlSource.file(path: pages.appendingPathComponent("page.html").path, grantRoot: pages.path)
        let page = HtmlOverlay(source: file, javascript: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: page, sizePercent: nil))
        let waiting = await send(request(page.id, "comments.name"))
        XCTAssertEqual(waiting?.code, .notReady)
        XCTAssertNil(registry.existing(page.id))
        XCTAssertTrue(store.closeHtmlOverlay(page.id))
        let closed = await send(request(page.id, "comments.name"))
        XCTAssertEqual(closed?.code, .noService)

        let panel = HtmlOverlay(source: file, javascript: true)
        store.openSidebarPanel(SidebarPanel(overlay: panel, height: 180))
        defer { store.closeSidebarPanel() }
        let sidebar = await send(request(panel.id, "comments.name"))
        XCTAssertEqual(sidebar?.code, .noService)

        let plain = HtmlOverlay(source: file, javascript: false)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: plain, sizePercent: nil))
        let disabled = await send(request(plain.id, "comments.name"))
        XCTAssertEqual(disabled?.code, .noService)
    }

    func testTheTreeNamesOnlyTheMethodsEachPageOffersNow() async throws {
        try startServer()
        let url = pages.appendingPathComponent("review.html")
        let html = """
            <!doctype html><title>Loading</title><script type=module>
            await agterm.expose('comments', {reply: () => true});
            window.remove = await agterm.expose('comments', {pending: () => []});
            document.title = 'Ready';
            </script>
            """
        try html.write(to: url, atomically: true, encoding: .utf8)
        let source = HtmlSource.file(path: url.path, grantRoot: pages.path)
        let other = try XCTUnwrap(store.addSession(toWorkspace: XCTUnwrap(store.currentWorkspaceID), cwd: "/tmp"))
        let page = try await openLoaded(HtmlOverlay(source: source, javascript: true), in: session)
        let twin = try await openLoaded(HtmlOverlay(source: source, javascript: true), in: other)
        let both = ["comments.pending", "comments.reply"]
        var listed = try await listedPages()
        XCTAssertEqual(listed, [Listed(session: session.id, page: page.id, methods: both),
                                Listed(session: other.id, page: twin.id, methods: both)])

        page.webView.evaluateJavaScript("remove().then(() => { document.title = 'Removed' }); 0", completionHandler: nil)
        try await waitForScript("document.title", in: page.webView) { $0 == "Removed" }
        listed = try await listedPages()
        XCTAssertEqual(listed.map(\.methods), [["comments.reply"], both])

        // the failed reload leaves the old document alive in the web view
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(store.reloadHtmlOverlay(session.id, pane: nil))
        listed = try await listedPages()
        XCTAssertEqual(listed.map(\.methods), [nil, both])
        page.apply(try XCTUnwrap(store.htmlOverlay(withID: page.id)))
        try await waitFor("missing file") { self.store.htmlOverlay(withID: page.id)?.loadState == .failed }
        listed = try await listedPages()
        XCTAssertEqual(listed.map(\.methods), [nil, both])

        try html.replacingOccurrences(of: "reply:", with: "resolve:").write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(store.reloadHtmlOverlay(session.id, pane: nil))
        page.apply(try XCTUnwrap(store.htmlOverlay(withID: page.id)))
        try await waitUntilReady(page)
        listed = try await listedPages()
        XCTAssertEqual(listed.map(\.methods), [["comments.pending", "comments.resolve"], both])

        XCTAssertTrue(store.closeHtmlOverlay(twin.id))
        let unrealized = HtmlOverlay(source: source, javascript: true)
        XCTAssertNil(store.openHtmlOverlay(other.id, pane: nil, overlay: unrealized, sizePercent: nil))
        listed = try await listedPages()
        XCTAssertEqual(listed.last, Listed(session: other.id, page: unrealized.id, methods: nil))
    }

    func testAHeldCallLeavesTheSocketFreeAndCountsAcrossPages() async throws {
        try startServer()
        let page = try await openPage(in: session)
        let other = try await openPage(in: XCTUnwrap(store.addSession(toWorkspace: XCTUnwrap(store.currentWorkspaceID), cwd: "/tmp")))
        let holder = try await hold(page)

        let tree = await send(ControlRequest(cmd: .tree))
        XCTAssertNotNil(tree?.result?.tree)
        let named = await call(page, "comments.name", ["name": .string("first")])
        XCTAssertEqual(named?.result?.value, .string("first"))
        let untouched = await call(other, "comments.name")
        XCTAssertEqual(untouched?.result?.value, .string("unnamed"))
        let nested = await call(page, "comments.tree")
        XCTAssertEqual(nested?.result?.value, .bool(true))

        server.pageCallLimit = 1
        let busy = await call(other, "comments.name")
        XCTAssertEqual(busy?.code, .busy)
        server.pageCallLimit = 2
        let release = await call(page, "comments.release")
        XCTAssertEqual(release?.ok, true)
        let finished = await onlyReply(on: holder)
        XCTAssertEqual(finished?.result?.value, .string("released"))
    }

    func testAReplyStillBeingWrittenCountsAgainstTheLimit() async throws {
        let writing = OSAllocatedUnfairLock(initialState: false)
        let resume = DispatchSemaphore(value: 0)
        try startServer { fd, response in
            if response.result?.value == .string("slow") {
                XCTAssertEqual(fcntl(fd, F_GETFD) & FD_CLOEXEC, FD_CLOEXEC)
                writing.withLock { $0 = true }
                XCTAssertEqual(resume.wait(timeout: .now() + 10), .success)
            }
            return ControlServer.writeResponse(fd, response)
        }
        server.pageCallLimit = 1
        let page = try await openPage(in: session)
        let slow = request(page.id, "comments.name", ["name": .string("slow")])
        let fd = try XCTUnwrap(ControlSocketTestClient.send(slow, at: socketPath))
        try await waitFor("worker writing the reply") { writing.withLock { $0 } }
        let busy = await call(page, "comments.tree")
        resume.signal()
        XCTAssertEqual(busy?.code, .busy)
        let reply = await onlyReply(on: fd)
        XCTAssertEqual(reply?.result?.value, .string("slow"))
        let next = await call(page, "comments.tree")
        XCTAssertEqual(next?.result?.value, .bool(true))
    }

    func testEveryWayACallEndsAnswersItsCallerOnce() async throws {
        try startServer()
        let page = try await openPage(in: session)
        let halfClosed = try await hold(page)
        shutdown(halfClosed, SHUT_WR)
        let released = await call(page, "comments.release")
        XCTAssertEqual(released?.ok, true)
        let held = await onlyReply(on: halfClosed)
        XCTAssertEqual(held?.result?.value, .string("released"))

        let large = await call(page, "comments.fill", ["bytes": .integer(Int64(HtmlPageCalls.maxValueBytes))])
        XCTAssertEqual(large?.code, .tooLarge)

        server.pageCallDeadline = .zero
        let late = await call(page, "comments.hold")
        XCTAssertEqual(late?.code, .timeout)
        server.pageCallDeadline = .milliseconds(1)
        for _ in 0..<20 {
            let fd = try XCTUnwrap(ControlSocketTestClient.send(request(page.id, "comments.name"), at: socketPath))
            let raced = await onlyReply(on: fd)
            XCTAssertTrue(raced?.ok == true || raced?.code == .timeout, "\(String(describing: raced))")
        }
    }

    func testEmittedEventsReachReadersAndHooksWithTheirNativeIdentity() async throws {
        try startServer()
        let hooked = directory.appendingPathComponent("hooked")
        let hooks = HookScheduler(launcher: HookProcessRunner(socketProvider: { "" }))
        hooks.apply(parseHooksConf("on page cat >> '\(hooked.path)'").hooks)
        library.onControlEvent = { hooks.dispatch($0) }
        let start = try await readEvents(after: nil)
        let page = try await openScript(#"""
            const loop = {}; loop.self = loop;
            let deep = 1; for (let i = 0; i < 100; i += 1) deep = [deep];
            const bad = [[undefined], ['comments'], ['a.b.c'], ['a b.c'], ['a.b', loop], ['a.b', 1n], ['a.b', () => 1], ['a.b', deep],
                         ['a.b', '\ud800'], ['a.b', 'x'.repeat(16384)], ['a.b', 'é'.repeat(9000)]];
            window.accepted = [];
            for (const [i, [name, data]] of bad.entries()) await agterm.emit(name, data).then(() => accepted.push(i), () => {});
            await agterm.emit('comments.changed', {revision: 3, page: 'forged', at: new Date(0), skipped: undefined, tags: [NaN, {text: '"é"\n/'}]});
            await agterm.emit('comments.none');
            await agterm.emit('comments.null', null);
            """#)
        let accepted = try await page.webView.evaluateJavaScript("accepted.join()") as? String
        XCTAssertEqual(accepted, "")

        let events = try await readEvents(after: start).items
        XCTAssertEqual(events.map(\.payload.event), ["comments.changed", "comments.none", "comments.null"])
        XCTAssertEqual(events.map(\.payload.pageData), [
            .object(["revision": .integer(3), "page": .string("forged"), "at": .string("1970-01-01T00:00:00.000Z"),
                     "tags": .array([.null, .object(["text": .string("\"é\"\n/")])])]),
            nil, .null,
        ])
        for event in events {
            XCTAssertEqual(event.payload.page, page.id.uuidString)
            XCTAssertEqual(event.session, session.id.uuidString)
            XCTAssertEqual(event.workspace, store.currentWorkspaceID?.uuidString)
            XCTAssertEqual(event.window, library.activeWindowID?.uuidString)
        }

        try await waitFor("hooks to run") { (try? String(contentsOf: hooked, encoding: .utf8))?.filter { $0 == "\n" }.count == 3 }
        let lines = try String(contentsOf: hooked, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(try lines.map { try JSONDecoder().decode(ControlEvent.self, from: Data($0.utf8)) }, events)
    }

    func testPageEventsFollowTheSessionToAnotherWorkspace() async throws {
        try startServer()
        let start = try await readEvents(after: nil)
        let original = try XCTUnwrap(store.workspace(forSession: session.id))
        let page = try await openScript("await agterm.emit('comments.before')")
        let target = store.addWorkspace(name: "target")
        XCTAssertTrue(store.moveSession(session.id, toWorkspace: target.id))
        _ = try await page.webView.callAsyncJavaScript("await agterm.emit('comments.after')", arguments: [:], in: nil, in: .page)

        let events = try await readEvents(after: start).items
        XCTAssertEqual(events.map(\.workspace), [original.id.uuidString, target.id.uuidString])
        XCTAssertEqual(events.map(\.payload.page), [page.id.uuidString, page.id.uuidString])
    }

    func testAFrameOrAReplacedDocumentCannotEmit() async throws {
        try startServer()
        let start = try await readEvents(after: nil)
        let page = try await openScript("""
            window.send = name => { agterm.emit(name).then(() => { document.title = 'Sent' }, () => { document.title = 'Refused' }); return 0 };
            const frame = document.createElement('iframe');
            frame.srcdoc = `<script>webkit.messageHandlers.agtermCalls.postMessage({event: 'from.frame'})
              .then(() => { parent.framed = 'taken' }, () => { parent.framed = 'refused' })</` + `script>`;
            document.body.append(frame);
            await agterm.emit('page.started');
            """)
        try await waitForScript("window.framed", in: page.webView) { $0 == "refused" }
        try await waitFor("page load") { self.current?.loadState == .loaded }

        let url = pages.appendingPathComponent("emit.html")
        let html = try String(contentsOf: url, encoding: .utf8)
        try FileManager.default.removeItem(at: url)
        XCTAssertNil(store.reloadHtmlOverlay(session.id, pane: nil))
        _ = try await page.webView.evaluateJavaScript("send('while.reloading')")
        try await waitForScript("document.title", in: page.webView) { $0 == "Refused" }
        page.apply(try XCTUnwrap(current))
        try await waitFor("missing file") { self.current?.loadState == .failed }
        _ = try await page.webView.evaluateJavaScript("document.title = 'Failed'; send('after.failure')")
        try await waitForScript("document.title", in: page.webView) { $0 == "Refused" }

        try html.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNil(store.reloadHtmlOverlay(session.id, pane: nil))
        page.apply(try XCTUnwrap(current))
        try await waitForScript("document.title", in: page.webView) { $0 == "Ready" }
        let events = try await readEvents(after: start).items
        XCTAssertEqual(events.map(\.payload.event), ["page.started", "page.started"])
    }

    /// readEvents is the socket's `events.read` reply for page events after `batch`, or the current position for nil.
    private func readEvents(after batch: ControlEventBatch?) async throws -> ControlEventBatch {
        let args = batch.map { ControlArgs(after: String($0.next), run: $0.run.uuidString, kinds: ["page"]) }
        let reply = await send(ControlRequest(cmd: .eventsRead, args: args))
        return try XCTUnwrap(reply?.result?.events)
    }

    private func openScript(_ script: String) async throws -> HtmlOverlayPage {
        let url = pages.appendingPathComponent("emit.html")
        try "<!doctype html><meta charset=utf-8><title>Loading</title><body><script type=module>\(script)\ndocument.title = 'Ready';</script>"
            .write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .file(path: url.path, grantRoot: pages.path), javascript: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = try registry.webPage(for: overlay, store: store)
        try await waitForScript("document.title", in: page.webView) { $0 == "Ready" }
        return page
    }

    private struct Listed: Equatable {
        let session: UUID
        let page: UUID
        let methods: [String]?
    }

    private func listedPages() async throws -> [Listed] {
        let reply = await send(ControlRequest(cmd: .tree))
        let tree = try XCTUnwrap(reply?.result?.tree)
        return try tree.workspaces.flatMap(\.sessions).flatMap { node in
            try (node.htmlOverlays ?? []).map {
                Listed(session: try XCTUnwrap(UUID(uuidString: node.id)), page: try XCTUnwrap($0.id.flatMap { UUID(uuidString: $0) }), methods: $0.methods)
            }
        }
    }

    private func openLoaded(_ overlay: HtmlOverlay, in session: Session) async throws -> HtmlOverlayPage {
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = try registry.webPage(for: overlay, store: store)
        try await waitUntilReady(page)
        return page
    }

    private func waitUntilReady(_ page: HtmlOverlayPage) async throws {
        try await waitFor("page load") { self.store.htmlOverlay(withID: page.id)?.loadState == .loaded }
        try await waitForScript("document.title", in: page.webView) { $0 == "Ready" }
    }

    private func openPage(in session: Session) async throws -> HtmlOverlayPage {
        let url = pages.appendingPathComponent("review.html")
        try """
            <!doctype html><meta charset=utf-8><title>Loading</title><script type=module>
            let name = 'unnamed', release;
            await agterm.expose('comments', {
              hold: () => new Promise(done => { release = () => done('released'); document.title = 'Held' }),
              release: () => { release(); return true },
              name: (params) => name = params.name ?? name,
              tree: async () => (await agterm.request('tree')).tree !== undefined,
              fill: ({bytes}) => 'x'.repeat(bytes - 2),
            });
            document.title = 'Ready';
            </script>
            """.write(to: url, atomically: true, encoding: .utf8)
        let overlay = HtmlOverlay(source: .file(path: url.path, grantRoot: pages.path), javascript: true)
        XCTAssertNil(store.openHtmlOverlay(session.id, pane: nil, overlay: overlay, sizePercent: nil))
        let page = try registry.webPage(for: overlay, store: store)
        try await waitForScript("document.title", in: page.webView) { $0 == "Ready" }
        return page
    }

    private func hold(_ page: HtmlOverlayPage) async throws -> Int32 {
        _ = try await page.webView.evaluateJavaScript("document.title = 'Ready'")
        let fd = try XCTUnwrap(ControlSocketTestClient.send(request(page.id, "comments.hold"), at: socketPath))
        try await waitForScript("document.title", in: page.webView) { $0 == "Held" }
        return fd
    }

    private func request(_ page: UUID, _ method: String, _ params: [String: ControlJSON] = [:]) -> ControlRequest {
        var args = ControlArgs()
        args.method = method
        args.params = .object(params)
        return ControlRequest(cmd: .sessionOverlayCall, target: page.uuidString, args: args)
    }

    private func call(_ page: HtmlOverlayPage, _ method: String, _ params: [String: ControlJSON] = [:]) async -> ControlResponse? {
        await send(request(page.id, method, params))
    }

    private func send(_ request: ControlRequest) async -> ControlResponse? {
        let path = socketPath!
        return await ControlSocketTestClient.offThread { ControlSocketTestClient.roundTrip(request, at: path) }.value
    }

    private func onlyReply(on fd: Int32) async -> ControlResponse? {
        await ControlSocketTestClient.offThread {
            defer { close(fd) }
            let reply = ControlSocketTestClient.reply(on: fd)
            var byte: UInt8 = 0
            return read(fd, &byte, 1) == 0 ? reply : nil
        }.value
    }
}
