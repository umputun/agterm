import AppKit
import XCTest
@testable import agterm
@testable import agtermCore

@MainActor
final class ControlServerPageServeTests: XCTestCase {
    private final class HelperClient: @unchecked Sendable {
        let fd: Int32
        private var buffer = Data()

        convenience init?(path: String) {
            let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
            guard descriptor >= 0 else { return nil }
            var addr = sockaddr_un()
            addr.sun_family = sa_family_t(AF_UNIX)
            let bytes = path.utf8CString
            withUnsafeMutablePointer(to: &addr.sun_path) { dst in
                dst.withMemoryRebound(to: CChar.self, capacity: bytes.count) { buf in
                    bytes.withUnsafeBufferPointer { src in buf.update(from: src.baseAddress!, count: src.count) }
                }
            }
            let connected = withUnsafePointer(to: &addr) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                    connect(descriptor, sa, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0
                }
            }
            guard connected else {
                close(descriptor)
                return nil
            }
            self.init(fd: descriptor)
        }

        init(fd: Int32) {
            var wait = timeval(tv_sec: 3, tv_usec: 0)
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
            self.fd = fd
        }

        func send(_ line: String) {
            let payload = Array((line + "\n").utf8)
            _ = payload.withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress, $0.count) }
        }

        func send(_ frame: PageServeFrame) {
            guard let line = try? PageServeCodec.encode(frame) else { return }
            _ = line.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        }

        func readLine() -> String? {
            while true {
                if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex...newline)
                    return line
                }
                var chunk = [UInt8](repeating: 0, count: 64 * 1024)
                let count = read(fd, &chunk, chunk.count)
                guard count > 0 else { return nil }
                buffer.append(contentsOf: chunk[0..<count])
            }
        }

        func frame() -> PageServeFrame? {
            readLine().flatMap { try? PageServeCodec.decode(Data($0.utf8)) }
        }

        func body(_ id: Int) -> (mime: String?, data: Data, error: String?) {
            var mime: String?
            var data = Data()
            while let frame = frame() {
                switch frame {
                case .head(id, let type): mime = type
                case .chunk(id, let bytes): data.append(bytes)
                case .end(id): return (mime, data, nil)
                case .failure(id, let error): return (mime, data, error)
                default: continue
                }
            }
            return (mime, data, "channel closed")
        }
    }

    private final class Sink: PresentationSink {
        var frames: [PresentationFrame] = []
        var stallsOnClose = false

        func offer(_ frame: PresentationFrame) -> Bool {
            if stallsOnClose, case .pageClose = frame.body { return false }
            frames.append(frame)
            return true
        }

        func close(_: PresentationHub.CloseReason) {}

        var bodies: [PresentationFrame.Body] { frames.map(\.body) }

        var token: String? { bodies.compactMap { if case .pageRequest(let r) = $0 { r.token } else { nil } }.last }
    }

    private final class Box<T>: @unchecked Sendable { var value: T? }

    private var stateDir: URL!
    private var socketPath: String!
    private var docs: URL!
    private var servers: [ControlServer] = []
    private var clients: [HelperClient] = []
    private var leads: [UUID] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-page-serve-tests-\(UUID().uuidString)", isDirectory: true)
        socketPath = "/tmp/agterm-page-\(UUID().uuidString.prefix(8)).sock"
        docs = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-page-docs-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
        try Data("<p>index</p>".utf8).write(to: docs.appendingPathComponent("index.html"))
    }

    override func tearDown() async throws {
        for client in clients { close(client.fd) }
        clients.removeAll()
        for server in servers { server.stop() }
        servers.removeAll()
        for pane in leads { ZmxLeadBook.shared.forget(pane: pane) }
        RemotePageEnds.shared.onEnd = nil
        unlink(socketPath)
        unlink(socketPath + ".lock")
        try? FileManager.default.removeItem(at: stateDir)
        try? FileManager.default.removeItem(at: docs)
        try await super.tearDown()
    }

    private struct Fixture {
        let server: ControlServer
        let store: AppStore
        let session: Session
        let presenter: Sink
        let presenterID: PresentationHub.SubscriberID
    }

    private func fixture(responseWriter: @escaping ControlServer.ResponseWriter = ControlServer.writeResponse,
                         kinds: [String] = PresentationHub.supportedKinds) throws -> Fixture {
        let library = WindowLibrary(directory: stateDir)
        let server = ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
            identity: AppIdentity(version: "9.9.9"),
            socketPath: socketPath,
            responseWriter: responseWriter
        )
        servers.append(server)
        server.start()
        server.attachPresentationHub()
        XCTAssertNotNil(server.boundSocketPath)
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory()))
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: session.paneIdentity)
        let notice = try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):follower:1"))
        _ = ZmxLeadBook.shared.apply(notice, pane: session.paneIdentity)
        leads.append(session.paneIdentity)
        let presenter = Sink()
        let hello = PresentationHello(version: 1, kinds: kinds, mode: .presenter)
        let id = try server.presentationHub.subscribe(session: session.id, hello: hello, sink: presenter) {
            PresentationSnapshot(status: nil, hud: nil)
        }
        server.presentationHub.receive(PresentationFrame(gen: presenter.frames[0].gen, rev: 0, body: .presenterAcquire), from: id)
        return Fixture(server: server, store: store, session: session, presenter: presenter, presenterID: id)
    }

    private func openFile(_ fix: Fixture, grant: Bool = true) throws -> UUID {
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil,
                                                       backgroundColor: nil, page: .file(path: docs.appendingPathComponent("index.html").path,
                                                                                         grantRoot: grant ? docs.path : nil),
                                                       javascript: true)
        let response = fix.server.openSessionOverlay(fix.session.id.uuidString, window: nil, options: options)
        XCTAssertTrue(response.ok, response.error ?? "")
        return try XCTUnwrap(response.result?.pageID.flatMap(UUID.init(uuidString:)))
    }

    private func openContent(_ fix: Fixture, _ page: HtmlSource, links: MarkdownLinkGrant? = nil) throws -> UUID {
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil,
                                                       backgroundColor: nil, page: page, navigation: links != nil, markdownLinks: links)
        let response = fix.server.openSessionOverlay(fix.session.id.uuidString, window: nil, options: options)
        XCTAssertTrue(response.ok, response.error ?? "")
        return try XCTUnwrap(response.result?.pageID.flatMap(UUID.init(uuidString:)))
    }

    private func png(width: Int, height: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    private func offMain<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T? {
        let done = expectation(description: "helper work finished")
        let box = Box<T>()
        Thread {
            box.value = body()
            done.fulfill()
        }.start()
        wait(for: [done], timeout: 15)
        return box.value
    }

    private func waitUntil(_ what: String, _ condition: @escaping @MainActor () -> Bool) {
        let met = expectation(description: what)
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(8)
            while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
            met.fulfill()
        }
        wait(for: [met], timeout: 10)
        XCTAssertTrue(condition(), what)
    }

    private func claim(_ token: String) throws -> (HelperClient, String?) {
        let client = try XCTUnwrap(HelperClient(path: socketPath))
        clients.append(client)
        let reply = offMain { () -> String? in
            client.send(#"{"cmd":"session.overlay.page.serve","target":"\#(token)"}"#)
            return client.readLine()
        } ?? nil
        return (client, reply)
    }

    func testCallReportsWhenAnotherDeviceShowsThePage() async throws {
        let fix = try fixture()
        let id = try openFile(fix)
        var args = ControlArgs()
        args.method = "comments.name"
        let response = await fix.server.dispatch(ControlRequest(cmd: .sessionOverlayCall, target: id.uuidString, args: args))
        XCTAssertEqual(response.code, .noService)
        XCTAssertEqual(response.error, "the page is shown on another device")
    }

    func testARemoteHtmlOverlayCannotSendCheckedClose() throws {
        let fix = try fixture()
        _ = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        let window = try XCTUnwrap(fix.server.library.activeWindowID)
        let request = #"{"cmd":"session.close.checked","target":"\#(fix.session.id)","args":{"window":"\#(window)","expectCompanions":[]}}"#

        let answer = offMain { () -> PageServeFrame? in
            client.send(.bridge(id: 4, request: request))
            return client.frame()
        } ?? nil

        XCTAssertEqual(answer, .failure(id: 4, error: "session.close.checked is unavailable from a remote page"))
        XCTAssertTrue(fix.store.session(withID: fix.session.id) === fix.session)
    }

    func testAFileOutsideTheGrantIsRefusedOnTheChannel() throws {
        let fix = try fixture()
        _ = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        let outside = docs.deletingLastPathComponent().appendingPathComponent("elsewhere.txt").path

        let answer = offMain { () -> String? in
            client.send(.resource(id: 1, path: outside))
            return client.body(1).error
        } ?? nil

        XCTAssertEqual(answer, "file is outside the page's folder")
    }

    func testARelayedSubmitIsRecordedOnThisMac() throws {
        let fix = try fixture()
        let page = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))

        let afterSubmit = offMain { () -> String? in
            client.send(.bridge(id: 7, request: #"{"cmd":"session.overlay.submit","args":{"value":"notes"}}"#))
            return client.readLine()
        } ?? nil

        XCTAssertNil(afterSubmit, "the submit closes the page, and its channel with it")
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page)?.value, "notes")
        XCTAssertTrue(fix.presenter.bodies.contains(.pageClose(PresentationPageChange(page: page.uuidString))))
        XCTAssertTrue(fix.session.remoteOverlays.slots.isEmpty)
    }

    func testABridgeRequestOnAChannelThePageMovedOffDoesNotRun() throws {
        let fix = try fixture()
        let page = try openFile(fix)
        _ = try claim(try XCTUnwrap(fix.presenter.token))
        waitUntil("the channel is adopted") { fix.server.pageServeStreams[page] != nil }
        var pair: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        let peer = HelperClient(fd: pair[1])
        clients.append(peer)
        let owner = ControlStreamOwner(descriptor: pair[0], limits: PageServeStream.limits)
        let retired = PageServeStream(page: page, source: .file(path: docs.appendingPathComponent("index.html").path, grantRoot: docs.path),
                                      owner: owner, host: fix.server, mimeType: { ControlServer.pageMimeType($0) }, attachment: nil)
        owner.start(onLine: { _ in }, onClose: {})
        defer { retired.shutdown() }
        XCTAssertTrue(retired.bridgeSlots.tryAcquire())

        retired.receive(.bridge(id: 5, request: #"{"cmd":"session.rename","args":{"name":"renamed"}}"#))

        XCTAssertEqual(offMain { peer.frame() } ?? nil, .failure(id: 5, error: "page closed"))
        XCTAssertNil(fix.session.customName)
    }

    func testASaturatedChannelStillServesCancelsAndBridgeCalls() throws {
        let fix = try fixture()
        try Data(count: 8 * 1024 * 1024).write(to: docs.appendingPathComponent("huge.bin"))
        let page = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        waitUntil("the channel is adopted") { fix.server.pageServeStreams[page] != nil }
        let huge = docs.appendingPathComponent("huge.bin").path
        let limit = PageServeStream.resourceLimit

        let seen = offMain { () -> (failures: [Int: String], ends: Set<Int>, replied: Bool) in
            for id in 1...limit { client.send(.resource(id: id, path: huge)) }
            for id in 1...limit { client.send(.cancel(id: id)) }
            client.send(.bridge(id: 100, request: #"{"cmd":"version"}"#))
            var failures: [Int: String] = [:], ends: Set<Int> = [], replied = false
            while failures.count < limit || !replied, let frame = client.frame() {
                switch frame {
                case .failure(let id, let error): failures[id] = error
                case .end(let id): ends.insert(id)
                case .reply(100, _): replied = true
                default: continue
                }
            }
            return (failures, ends, replied)
        }

        let answer = try XCTUnwrap(seen)
        for id in 1...limit { XCTAssertEqual(answer.failures[id], PageServeFrame.cancelled, "transfer \(id)") }
        XCTAssertTrue(answer.ends.isEmpty)
        XCTAssertTrue(answer.replied)
        XCTAssertFalse(fix.session.remoteOverlays.slots.isEmpty)
        XCTAssertTrue(fix.server.presentationHub.hasPresenter(session: fix.session.id))
    }

    func testAContentFileGrownPastItsCapOrReplacedByAFifoIsRefused() throws {
        let fix = try fixture()
        let notes = docs.appendingPathComponent("notes.go"), log = docs.appendingPathComponent("app.log")
        try Data("x".utf8).write(to: notes)
        try Data("y".utf8).write(to: log)
        _ = try openContent(fix, .text(path: notes.path, line: nil))
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        try Data(count: TextPage.maxBytes + 1).write(to: notes)

        let grown = offMain { () -> String? in
            client.send(.resource(id: 1, path: notes.path))
            return client.body(1).error
        } ?? nil

        XCTAssertEqual(grown, "file is too large for the page")
        XCTAssertTrue(fix.store.closeRemoteOverlay(fix.session.id, pane: nil))
        _ = try openContent(fix, .text(path: log.path, line: nil))
        let (second, _) = try claim(try XCTUnwrap(fix.presenter.token))
        try FileManager.default.removeItem(at: log)
        XCTAssertEqual(mkfifo(log.path, 0o600), 0)
        let fifo = offMain { () -> String? in
            second.send(.resource(id: 1, path: log.path))
            return second.body(1).error
        } ?? nil
        XCTAssertEqual(fifo, "file cannot be read")
    }

    func testAContentPageHasNoBridge() throws {
        let fix = try fixture()
        let readme = docs.appendingPathComponent("README.md")
        try Data("# notes\n".utf8).write(to: readme)
        _ = try openContent(fix, .markdown(path: readme.path))
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))

        let answer = offMain { () -> PageServeFrame? in
            client.send(.bridge(id: 4, request: #"{"cmd":"tree"}"#))
            return client.frame()
        } ?? nil

        XCTAssertEqual(answer, .failure(id: 4, error: "this page has no bridge"))
    }
}
