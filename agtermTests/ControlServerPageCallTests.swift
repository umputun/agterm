import XCTest
@testable import agterm
import agtermCore
import os

@MainActor
final class ControlServerPageCallTests: HtmlPageTestCase {
    private var server: ControlServer!
    private var socketPath: String!

    private func startServer(writer: @escaping ControlServer.ResponseWriter = ControlServer.writeResponse) throws {
        socketPath = "/tmp/agterm-test-\(UUID().uuidString.prefix(8)).sock"
        let state = directory.appendingPathComponent("library")
        let library = WindowLibrary(directory: state)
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

        // the value alone fits the page's own limit
        let large = await call(page, "comments.fill", ["bytes": .integer(Int64(HtmlPageCalls.maxValueBytes))])
        XCTAssertEqual(large?.code, .tooLarge)

        server.pageCallDeadline = .zero
        let late = await call(page, "comments.hold")
        XCTAssertEqual(late?.code, .timeout)
        // the deadline and the handler's answer arrive together, in either order
        server.pageCallDeadline = .milliseconds(1)
        for _ in 0..<20 {
            let fd = try XCTUnwrap(ControlSocketTestClient.send(request(page.id, "comments.name"), at: socketPath))
            let raced = await onlyReply(on: fd)
            XCTAssertTrue(raced?.ok == true || raced?.code == .timeout, "\(String(describing: raced))")
        }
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

    /// onlyReply reads one reply, then nil unless the server closed the connection with nothing after it.
    private func onlyReply(on fd: Int32) async -> ControlResponse? {
        await ControlSocketTestClient.offThread {
            defer { close(fd) }
            let reply = ControlSocketTestClient.reply(on: fd)
            var byte: UInt8 = 0
            return read(fd, &byte, 1) == 0 ? reply : nil
        }.value
    }
}
