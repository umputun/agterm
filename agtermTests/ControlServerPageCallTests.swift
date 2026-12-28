import XCTest
@testable import agterm
import agtermCore

/// Calls a real page through the real control socket.
@MainActor
final class ControlServerPageCallTests: HtmlPageTestCase {
    private var server: ControlServer!
    private var socketPath: String!

    override func setUp() async throws {
        try await super.setUp()
        socketPath = "/tmp/agterm-test-\(UUID().uuidString.prefix(8)).sock"
        let state = directory.appendingPathComponent("library")
        let library = WindowLibrary(directory: state)
        store = try XCTUnwrap(library.activeStore)
        session = try XCTUnwrap(store.addSession(toWorkspace: XCTUnwrap(store.currentWorkspaceID), cwd: "/tmp"))
        let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: state))
        server = ControlServer(library: library, actions: AppActions(library: library), settingsModel: settings,
                               identity: AppIdentity(version: "9.9.9"), socketPath: socketPath)
        server.start()
        XCTAssertEqual(server.boundSocketPath, socketPath)
    }

    override func afterSessionClose() async throws {
        server.stop()
        server = nil
        unlink(socketPath + ".lock")
    }

    func testAHeldCallLeavesTheSocketFreeAndEndsWithItsCaller() async throws {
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
        close(holder)
        try await waitFor("the lost caller's place") { self.server.pageCalls.isEmpty }
        let freed = await call(other, "comments.name")
        XCTAssertEqual(freed?.result?.value, .string("unnamed"))
    }

    func testEveryWayACallEndsAnswersItsCallerOnce() async throws {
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
            let fd = try XCTUnwrap(ControlSocketTestClient.send(request(page, "comments.name"), at: socketPath))
            let raced = await onlyReply(on: fd)
            XCTAssertTrue(raced?.ok == true || raced?.code == .timeout, "\(String(describing: raced))")
        }
        server.pageCallDeadline = .seconds(30)

        let stopped = try await hold(page)
        server.stop()
        let last = await onlyReply(on: stopped)
        XCTAssertEqual(last?.code, .gone)
        try await waitFor("every socket closed") { self.server.pageCalls.isEmpty }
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

    /// hold returns the open connection of a call whose handler is running and has not answered.
    private func hold(_ page: HtmlOverlayPage) async throws -> Int32 {
        _ = try await page.webView.evaluateJavaScript("document.title = 'Ready'")
        let fd = try XCTUnwrap(ControlSocketTestClient.send(request(page, "comments.hold"), at: socketPath))
        try await waitForScript("document.title", in: page.webView) { $0 == "Held" }
        return fd
    }

    private func request(_ page: HtmlOverlayPage, _ method: String, _ params: [String: ControlJSON] = [:]) -> ControlRequest {
        var args = ControlArgs()
        args.method = method
        args.params = .object(params)
        return ControlRequest(cmd: .sessionOverlayCall, target: page.id.uuidString, args: args)
    }

    private func call(_ page: HtmlOverlayPage, _ method: String, _ params: [String: ControlJSON] = [:]) async -> ControlResponse? {
        await send(request(page, method, params))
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
