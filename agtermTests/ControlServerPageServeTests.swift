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

    func testARemoteOpenSkipsTheLocalPageFollowAndStore() throws {
        let fix = try fixture()
        let other = try XCTUnwrap(fix.store.addSession(toWorkspace: try XCTUnwrap(fix.store.currentWorkspaceID), cwd: "/tmp"))
        fix.store.selectSession(other.id)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       follow: true, page: .url(try XCTUnwrap(URL(string: "https://example.com/a?b=1"))),
                                                       persistent: true)

        let response = fix.server.openSessionOverlay(fix.session.id.uuidString, window: nil, options: options)

        XCTAssertTrue(response.ok, response.error ?? "")
        let page = try XCTUnwrap(response.result?.pageID.flatMap(UUID.init(uuidString:)))
        XCTAssertNil(HtmlOverlayRegistry.shared.existing(page))
        XCTAssertEqual(fix.store.selectedSessionID, other.id)
        XCTAssertFalse(fix.session.overlayActive)
        XCTAssertNotNil(fix.presenter.token)
    }

    func testALoopbackUrlGoesToAPresenterThatForwardsIt() throws {
        let fix = try fixture()

        _ = try openContent(fix, .url(try XCTUnwrap(URL(string: "http://localhost:8080/app?x=1"))))

        let request = try XCTUnwrap(fix.presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.last)
        XCTAssertEqual(request.source, .forwarded("http://localhost:8080/app?x=1"))
    }

    func testALoopbackUrlForAPresenterThatCannotForwardIsRefused() throws {
        let fix = try fixture(kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageForwardKind })
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       page: .url(try XCTUnwrap(URL(string: "http://localhost:8080/"))))
        let response = fix.server.openSessionOverlay(fix.session.id.uuidString, window: nil, options: options)
        XCTAssertEqual(response.error, OverlayHtmlError.remoteLoopback)
    }

    func testAPageTooLargeForOneFrameIsRefused() throws {
        let fix = try fixture()
        let query = String(repeating: "q", count: PresentationCodec.maxFrameBytes)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       page: .url(try XCTUnwrap(URL(string: "https://example.com/?q=\(query)"))))
        let response = fix.server.openSessionOverlay(fix.session.id.uuidString, window: nil, options: options)
        XCTAssertEqual(response.error, OverlayHtmlError.remoteTooLarge)
        XCTAssertTrue(fix.session.remoteOverlays.slots.isEmpty)
        XCTAssertFalse(fix.session.overlayActive)
    }

    func testAClaimedChannelServesThePageAndAFileInsideItsGrant() throws {
        let fix = try fixture()
        let big = Data((0..<200_000).map { UInt8($0 % 251) })
        try big.write(to: docs.appendingPathComponent("big.bin"))
        _ = try openFile(fix)
        let (client, reply) = try claim(try XCTUnwrap(fix.presenter.token))
        XCTAssertTrue(try XCTUnwrap(reply).contains(#""ok":true"#))
        let index = docs.appendingPathComponent("index.html").path, bigPath = docs.appendingPathComponent("big.bin").path

        let served = offMain { () -> [(String?, Data, String?)] in
            client.send(.resource(id: 1, path: index))
            let first = client.body(1)
            client.send(.resource(id: 2, path: bigPath))
            return [first, client.body(2)]
        }

        let answers = try XCTUnwrap(served)
        XCTAssertEqual(answers[0].0, "text/html")
        XCTAssertEqual(answers[0].1, Data("<p>index</p>".utf8))
        XCTAssertNil(answers[1].2)
        XCTAssertEqual(answers[1].1, big)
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

    func testACancelledTransferStopsAndTheNextRequestIsServed() throws {
        let fix = try fixture()
        try Data(count: 8 * 1024 * 1024).write(to: docs.appendingPathComponent("huge.bin"))
        _ = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        let huge = docs.appendingPathComponent("huge.bin").path, index = docs.appendingPathComponent("index.html").path

        let result = offMain { () -> (sawHugeEnd: Bool, index: Data?) in
            client.send(.resource(id: 1, path: huge))
            client.send(.cancel(id: 1))
            Thread.sleep(forTimeInterval: 0.3)
            client.send(.resource(id: 2, path: index))
            var sawHugeEnd = false
            var indexData = Data()
            while let frame = client.frame() {
                switch frame {
                case .end(1): sawHugeEnd = true
                case .chunk(2, let data): indexData.append(data)
                case .end(2): return (sawHugeEnd, indexData)
                default: continue
                }
            }
            return (sawHugeEnd, nil)
        }

        let answer = try XCTUnwrap(result)
        XCTAssertFalse(answer.sawHugeEnd)
        XCTAssertEqual(answer.index, Data("<p>index</p>".utf8))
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

    func testABridgeRequestForAPageThatEndedIsRefused() throws {
        let fix = try fixture()
        var pair: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair), 0)
        let peer = HelperClient(fd: pair[1])
        clients.append(peer)
        let owner = ControlStreamOwner(descriptor: pair[0], limits: ControlServer.pageServeLimits)
        let stream = PageServeStream(page: UUID(), source: .file(path: docs.appendingPathComponent("index.html").path,
                                                                 grantRoot: docs.path), owner: owner, host: fix.server,
                                     mimeType: { ControlServer.pageMimeType($0) }, attachment: nil)
        owner.start(onLine: { _ in }, onClose: {})
        defer { stream.shutdown() }
        XCTAssertTrue(stream.bridgeSlots.tryAcquire())

        stream.receive(.bridge(id: 3, request: #"{"cmd":"tree"}"#))

        XCTAssertEqual(offMain { peer.frame() } ?? nil, .failure(id: 3, error: "page closed"))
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
        let owner = ControlStreamOwner(descriptor: pair[0], limits: ControlServer.pageServeLimits)
        let retired = PageServeStream(page: page, source: .file(path: docs.appendingPathComponent("index.html").path, grantRoot: docs.path),
                                      owner: owner, host: fix.server, mimeType: { ControlServer.pageMimeType($0) }, attachment: nil)
        owner.start(onLine: { _ in }, onClose: {})
        defer { retired.shutdown() }
        XCTAssertTrue(retired.bridgeSlots.tryAcquire())

        retired.receive(.bridge(id: 5, request: #"{"cmd":"session.rename","args":{"name":"renamed"}}"#))

        XCTAssertEqual(offMain { peer.frame() } ?? nil, .failure(id: 5, error: "page closed"))
        XCTAssertNil(fix.session.customName)
    }

    func testABridgeRequestAdmittedBeforeItsPageClosedDoesNotRun() throws {
        let fix = try fixture()
        let page = try openFile(fix)
        _ = try claim(try XCTUnwrap(fix.presenter.token))
        waitUntil("the channel is adopted") { fix.server.pageServeStreams[page] != nil }
        let stream = try XCTUnwrap(fix.server.pageServeStreams[page])
        XCTAssertTrue(stream.bridgeSlots.tryAcquire())

        stream.receive(.bridge(id: 4, request: #"{"cmd":"session.rename","args":{"name":"renamed"}}"#))
        fix.server.endRemotePage(page)

        waitUntil("the channel closes") { fix.server.pageServeStreams[page] == nil }
        XCTAssertNil(fix.session.customName)
    }

    func testAMalformedFrameEndsThePageAndKeepsThePresenter() throws {
        let fix = try fixture()
        let page = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        waitUntil("the channel is adopted") { fix.server.pageServeStreams[page] != nil }

        client.send("not a frame")

        waitUntil("the page ends") { fix.session.remoteOverlays.slots.isEmpty }
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page)?.outcome, .dismissed)
        XCTAssertTrue(fix.presenter.bodies.contains(.pageClose(PresentationPageChange(page: page.uuidString))))
        XCTAssertTrue(fix.server.presentationHub.hasPresenter(session: fix.session.id))
        XCTAssertNil(offMain { client.readLine() } ?? nil)
    }

    func testAFileThatFailsToReadAnswersAFailure() throws {
        let fix = try fixture()
        let folder = docs.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        _ = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))

        let answer = offMain { () -> String? in
            client.send(.resource(id: 1, path: folder.path))
            return client.body(1).error
        } ?? nil

        XCTAssertEqual(answer, "file cannot be read")
    }

    func testShuttingDownWithPipelinedRequestsClosesTheChannel() throws {
        let fix = try fixture()
        try Data(count: 8 * 1024 * 1024).write(to: docs.appendingPathComponent("huge.bin"))
        let page = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        waitUntil("the channel is adopted") { fix.server.pageServeStreams[page] != nil }
        let huge = docs.appendingPathComponent("huge.bin").path

        for id in 1...(ControlServer.pageServeResourceLimit * 3) { client.send(.resource(id: id, path: huge)) }
        Thread.sleep(forTimeInterval: 0.3)
        fix.server.pageServeStreams[page]?.shutdown()

        waitUntil("the channel's threads finish") { fix.server.pageServeStreams[page] == nil }
        XCTAssertFalse(fix.session.remoteOverlays.slots.isEmpty)
    }

    func testASaturatedChannelStillServesCancelsAndBridgeCalls() throws {
        let fix = try fixture()
        try Data(count: 8 * 1024 * 1024).write(to: docs.appendingPathComponent("huge.bin"))
        let page = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        waitUntil("the channel is adopted") { fix.server.pageServeStreams[page] != nil }
        let huge = docs.appendingPathComponent("huge.bin").path
        let limit = ControlServer.pageServeResourceLimit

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

    func testOverloadWithAFullWriterQueueEndsThePageWithoutWaiting() throws {
        let fix = try fixture()
        try Data(count: 8 * 1024 * 1024).write(to: docs.appendingPathComponent("huge.bin"))
        let page = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        waitUntil("the channel is adopted") { fix.server.pageServeStreams[page] != nil }
        let huge = docs.appendingPathComponent("huge.bin").path
        client.send(.resource(id: 1, path: huge))
        let filled = Date().addingTimeInterval(0.5)
        waitUntil("the transfer fills the writer queue") { Date() >= filled }
        let started = Date()

        for id in 2...(ControlServer.pageServeResourceLimit + 1) { client.send(.resource(id: id, path: huge)) }

        waitUntil("the page ends") { fix.session.remoteOverlays.slots.isEmpty }
        XCTAssertLessThan(Date().timeIntervalSince(started), Double(ControlServer.pageServeLimits.writeTimeoutSeconds) - 1)
        XCTAssertTrue(fix.server.presentationHub.hasPresenter(session: fix.session.id))
    }

    func testAdmissionRefusesPastItsLimitUntilASlotIsReleased() {
        let admission = PageServeAdmission(limit: 2)

        XCTAssertTrue(admission.tryAcquire())
        XCTAssertTrue(admission.tryAcquire())
        XCTAssertFalse(admission.tryAcquire())
        admission.release()
        XCTAssertTrue(admission.tryAcquire())
    }

    func testReloadAndNavigationOfARemotePageReachThePresenter() throws {
        let fix = try fixture()
        _ = try openFile(fix)
        let target = fix.session.id.uuidString

        XCTAssertTrue(fix.server.reloadSessionOverlay(target, window: nil, pane: nil, current: true).ok)
        XCTAssertTrue(fix.server.navigateSessionOverlay(target, window: nil, pane: nil, navigation: .back).ok)
        let browser = fix.server.navigateSessionOverlay(target, window: nil, pane: nil, navigation: .browser)

        XCTAssertEqual(browser.error, OverlayHtmlError.remotePage)
        let actions = fix.presenter.bodies.compactMap { if case .pageCommand(let command) = $0 { command.action } else { nil } }
        XCTAssertEqual(actions, [.reloadCurrent, .back])
    }

    func testAResultOrReadOfARemotePageGivesThePageAnswers() throws {
        let fix = try fixture()
        _ = try openFile(fix)
        let target = fix.session.id.uuidString

        XCTAssertEqual(fix.server.sessionOverlayResult(target, window: nil, pane: nil).error, OverlayHtmlError.noResult)
        XCTAssertEqual(fix.server.copySessionOverlaySelection(target, window: nil, pane: nil).error, OverlayHtmlError.noRead)
        let text = fix.server.readSessionOverlayText(target, window: nil,
                                                     options: ControlSessionOverlayTextOptions(pane: nil, all: false, lines: nil))
        XCTAssertEqual(text.error, OverlayHtmlError.noRead)
    }

    func testATokenClaimsOnce() throws {
        let fix = try fixture()
        _ = try openFile(fix)
        let token = try XCTUnwrap(fix.presenter.token)
        _ = try claim(token)

        let (_, reply) = try claim(token)

        XCTAssertTrue(try XCTUnwrap(reply).contains("page not claimable"))
    }

    func testAClaimWhoseReplyFailsEndsThePage() throws {
        let fix = try fixture(responseWriter: { _, response in !response.ok })
        let page = try openFile(fix)

        let (_, reply) = try claim(try XCTUnwrap(fix.presenter.token))

        XCTAssertNil(reply)
        waitUntil("the page ends") { fix.session.remoteOverlays.slots.isEmpty }
        XCTAssertTrue(fix.server.pendingPageClaims.isEmpty)
        XCTAssertNil(fix.server.pageServeStreams[page])
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page)?.outcome, .dismissed)
    }

    func testAnImagePageTravelsWithItsPixelsAndNoOriginSize() throws {
        let fix = try fixture()
        let shot = docs.appendingPathComponent("shot.png")
        try png(width: 30, height: 20).write(to: shot)

        _ = try openContent(fix, .image(path: shot.path))

        let request = try XCTUnwrap(fix.presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.last)
        XCTAssertEqual(request.source, .image(path: shot.path, width: 30, height: 20))
        XCTAssertNil(request.sizePercent)
        XCTAssertEqual(request.points, OverlayPointSize())
        XCTAssertFalse(fix.session.overlayActive)
    }

    func testContentPagesServeTheirFilesUnderTheirCaps() throws {
        let fix = try fixture()
        let shot = docs.appendingPathComponent("shot.png"), notes = docs.appendingPathComponent("notes.go")
        try png(width: 8, height: 8).write(to: shot)
        try Data("package main\n".utf8).write(to: notes)
        _ = try openContent(fix, .image(path: shot.path))
        let (imageClient, _) = try claim(try XCTUnwrap(fix.presenter.token))
        let image = offMain { () -> (String?, Data, String?) in
            imageClient.send(.resource(id: 1, path: shot.path))
            return imageClient.body(1)
        }
        XCTAssertTrue(fix.server.closeSessionOverlay(fix.session.id.uuidString, window: nil, pane: nil).ok)
        _ = try openContent(fix, .text(path: notes.path, line: 1))
        let (textClient, _) = try claim(try XCTUnwrap(fix.presenter.token))

        let text = offMain { () -> [(String?, Data, String?)] in
            textClient.send(.resource(id: 1, path: notes.path))
            let own = textClient.body(1)
            textClient.send(.resource(id: 2, path: shot.path))
            return [own, textClient.body(2)]
        }

        XCTAssertEqual(image?.0, "image/png")
        XCTAssertEqual(image?.1, try Data(contentsOf: shot))
        let answers = try XCTUnwrap(text)
        XCTAssertEqual(answers[0].1, Data("package main\n".utf8))
        XCTAssertNil(answers[0].2)
        XCTAssertEqual(answers[1].2, "file is outside the page's folder")
    }

    func testAMarkdownPageServesOnlyPicturesFromItsFolder() throws {
        let fix = try fixture()
        let readme = docs.appendingPathComponent("README.md")
        try Data("# notes\n".utf8).write(to: readme)
        try png(width: 4, height: 4).write(to: docs.appendingPathComponent("plot"))
        var large = try png(width: 4, height: 4)
        large.append(Data(count: 5 << 20))
        try large.write(to: docs.appendingPathComponent("large.png"))
        try Data("secret".utf8).write(to: docs.appendingPathComponent("notes.txt"))
        try Data("<svg/>".utf8).write(to: docs.appendingPathComponent("fake.png"))
        _ = try openContent(fix, .markdown(path: readme.path))
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))

        let folder = docs.path
        let served = offMain { () -> [String: (String?, Data, String?)] in
            var answers: [String: (String?, Data, String?)] = [:]
            for (id, name) in ["README.md", "plot", "large.png", "notes.txt", "fake.png"].enumerated() {
                client.send(.resource(id: id + 1, path: folder + "/" + name))
                answers[name] = client.body(id + 1)
            }
            return answers
        }

        let answers = try XCTUnwrap(served)
        XCTAssertEqual(answers["README.md"]?.1, Data("# notes\n".utf8))
        XCTAssertEqual(answers["plot"]?.0, "image/png")
        XCTAssertNil(answers["large.png"]?.2)
        XCTAssertEqual(answers["large.png"]?.1.count, large.count)
        XCTAssertEqual(answers["notes.txt"]?.2, "not a png, jpg, gif or webp image")
        XCTAssertEqual(answers["notes.txt"]?.1, Data())
        XCTAssertEqual(answers["fake.png"]?.2, "not a png, jpg, gif or webp image")
    }

    func testALinkPageServesLinkedMarkdownAsTextAndEverythingElseOnlyAsAPicture() throws {
        let fix = try fixture()
        let fm = FileManager.default
        try fm.createDirectory(at: docs.appendingPathComponent("sub"), withIntermediateDirectories: true)
        for (name, text) in [("a.md", "# a\n"), ("sub/b.md", "# b\n"), ("large.md", "# large\n"), (".env", "SECRET=1\n")] {
            try Data(text.utf8).write(to: docs.appendingPathComponent(name))
        }
        try png(width: 4, height: 4).write(to: docs.appendingPathComponent("sub/plot.png"))
        try fm.createSymbolicLink(at: docs.appendingPathComponent("picture.png"), withDestinationURL: docs.appendingPathComponent("large.md"))
        try fm.createSymbolicLink(at: docs.appendingPathComponent("alias.png"), withDestinationURL: docs.appendingPathComponent("a.md"))
        try fm.createSymbolicLink(at: docs.appendingPathComponent("guide.md"), withDestinationURL: docs.appendingPathComponent(".env"))
        let grant = try XCTUnwrap(MarkdownPage.linkGrant(for: docs.appendingPathComponent("a.md").path))
        _ = try openContent(fix, .markdown(path: docs.appendingPathComponent("a.md").path), links: grant)
        let request = fix.presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.last
        XCTAssertEqual(request?.markdownLinks, grant)
        XCTAssertEqual(request?.navigation, true)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))

        let names = ["a.md", "sub/b.md", "sub/plot.png", "picture.png", "alias.png", "guide.md", "../outside.md"]
        let served = offMain { () -> [String: (String?, Data, String?)] in
            var answers: [String: (String?, Data, String?)] = [:]
            for (id, name) in names.enumerated() {
                client.send(.resource(id: id + 1, path: grant.root + "/" + name))
                answers[name] = client.body(id + 1)
            }
            return answers
        }

        let answers = try XCTUnwrap(served)
        XCTAssertEqual(answers["a.md"]?.1, Data("# a\n".utf8))
        XCTAssertEqual(answers["sub/b.md"]?.1, Data("# b\n".utf8))
        XCTAssertEqual(answers["sub/plot.png"]?.0, "image/png")
        for refused in ["picture.png", "alias.png", "guide.md", "../outside.md"] {
            XCTAssertNotNil(answers[refused]?.2, refused)
            XCTAssertEqual(answers[refused]?.1, Data(), refused)
        }
    }

    func testAPresenterThatCannotFollowLinksIsServedThePageAsBeforeLinks() throws {
        let fix = try fixture(kinds: PresentationHub.supportedKinds.filter { $0 != PresentationHub.pageLinksKind })
        try FileManager.default.createDirectory(at: docs.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("# real\n".utf8).write(to: docs.appendingPathComponent("sub/real.md"))
        try Data("# picture text\n".utf8).write(to: docs.appendingPathComponent("sub/pic.md"))
        let readme = docs.appendingPathComponent("README.md")
        try FileManager.default.createSymbolicLink(at: readme, withDestinationURL: docs.appendingPathComponent("sub/real.md"))
        let grant = try XCTUnwrap(MarkdownPage.linkGrant(for: readme.path))
        _ = try openContent(fix, .markdown(path: readme.path), links: grant)
        let request = fix.presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.last
        XCTAssertNil(request?.markdownLinks)
        XCTAssertEqual(request?.navigation, false)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        let picture = docs.appendingPathComponent("sub/pic.md").path

        let served = offMain { () -> [(String?, Data, String?)] in
            client.send(.resource(id: 1, path: readme.path))
            let original = client.body(1)
            client.send(.resource(id: 2, path: picture))
            return [original, client.body(2)]
        }

        let answers = try XCTUnwrap(served)
        XCTAssertEqual(answers[0].1, Data("# real\n".utf8))
        XCTAssertNotNil(answers[1].2)
        XCTAssertEqual(answers[1].1, Data())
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
        XCTAssertTrue(fix.server.closeSessionOverlay(fix.session.id.uuidString, window: nil, pane: nil).ok)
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

    func testAMacLogPageServesItsTailOverItsChannel() throws {
        let fix = try fixture()
        let log = docs.appendingPathComponent("app.log")
        try Data("one\ntwo\n".utf8).write(to: log)
        let page = HtmlSource.text(path: log.path, line: nil), tail = TextLog(tail: 50, follow: true)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       page: page, textLog: tail)
        XCTAssertEqual(fix.store.openRemotePage(fix.session.id, overlay: HtmlOverlay(source: page, textLog: tail), options: options),
                       .opened)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))

        let frames = offMain { () -> [PageServeFrame] in
            client.send(.logTail(id: 1, stamp: nil))
            var frames: [PageServeFrame] = []
            while let frame = client.frame() {
                frames.append(frame)
                if case .end(1) = frame { break }
            }
            return frames
        }

        let local = try XCTUnwrap(try BoundedFile.readTail(path: log.path, maxBytes: TextPage.maxTailBytes).get())
        XCTAssertEqual(frames, [.logHead(id: 1, stamp: local.stamp, offset: 0), .chunk(id: 1, data: local.data), .end(id: 1)])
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

    func testADocumentPageHasNoBridge() throws {
        let fix = try fixture()
        let page = docs.appendingPathComponent("pr.html")
        try Data("<title>pr</title>".utf8).write(to: page)
        _ = try openContent(fix, .document(path: page.path))
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))

        let answer = offMain { () -> PageServeFrame? in
            client.send(.bridge(id: 4, request: #"{"cmd":"tree"}"#))
            return client.frame()
        } ?? nil

        XCTAssertEqual(answer, .failure(id: 4, error: "this page has no bridge"))
    }

    func testAPdfPageServesItsFileAsAPdfAndHasNoBridge() throws {
        let fix = try fixture()
        let spec = docs.appendingPathComponent("spec.pdf")
        try Data("%PDF-1.4\n%%EOF\n".utf8).write(to: spec)
        _ = try openContent(fix, .pdf(path: spec.path))
        let request = try XCTUnwrap(fix.presenter.bodies.compactMap { if case .pageRequest(let r) = $0 { r } else { nil } }.last)
        XCTAssertEqual(request.source, .pdf(path: spec.path))
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))

        let answers = offMain { () -> ((String?, Data, String?), PageServeFrame?) in
            client.send(.resource(id: 1, path: spec.path))
            let body = client.body(1)
            client.send(.bridge(id: 2, request: #"{"cmd":"tree"}"#))
            return (body, client.frame())
        }

        XCTAssertEqual(answers?.0.0, PdfPage.mimeType)
        XCTAssertEqual(answers?.0.1, try Data(contentsOf: spec))
        XCTAssertEqual(answers?.1, .failure(id: 2, error: "this page has no bridge"))
    }

    func testAPdfFileThatStoppedBeingAPdfOrGrewPastTheCapIsRefused() throws {
        let fix = try fixture()
        let spec = docs.appendingPathComponent("spec.pdf")
        try Data("%PDF-1.4\n".utf8).write(to: spec)
        _ = try openContent(fix, .pdf(path: spec.path))
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        try Data("<html><script>x</script>".utf8).write(to: spec)

        let notPdf = offMain { () -> String? in
            client.send(.resource(id: 1, path: spec.path))
            return client.body(1).error
        } ?? nil
        try Data("%PDF-1.4\n".utf8).write(to: spec)
        let handle = try FileHandle(forWritingTo: spec)
        try handle.truncate(atOffset: UInt64(PdfPage.maxBytes + 1))
        try handle.close()
        let tooLarge = offMain { () -> String? in
            client.send(.resource(id: 2, path: spec.path))
            return client.body(2).error
        } ?? nil

        XCTAssertEqual(notPdf, "not a pdf file")
        XCTAssertEqual(tooLarge, "file is too large for the page")
    }

    func testLosingTheHelperEndsOnlyThePage() throws {
        let fix = try fixture()
        let page = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        waitUntil("the channel is adopted") { fix.server.pageServeStreams[page] != nil }

        close(client.fd)
        clients.removeAll()

        waitUntil("the page ends") { fix.session.remoteOverlays.slots.isEmpty }
        XCTAssertTrue(fix.presenter.bodies.contains(.pageClose(PresentationPageChange(page: page.uuidString))))
        XCTAssertTrue(fix.server.presentationHub.hasPresenter(session: fix.session.id))
    }

    func testLosingThePresenterBringsThePageHereAndClosesItsChannel() throws {
        let fix = try fixture()
        let page = try openFile(fix)
        let (client, _) = try claim(try XCTUnwrap(fix.presenter.token))
        waitUntil("the channel is adopted") { fix.server.pageServeStreams[page] != nil }

        fix.server.presentationHub.unsubscribe(fix.presenterID)

        waitUntil("the page comes here") { fix.session.htmlOverlay?.id == page }
        XCTAssertTrue(fix.session.remoteOverlays.slots.isEmpty)
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page)?.outcome, .pending)
        XCTAssertNil(offMain { client.readLine() } ?? nil)
    }

    private func viewer(_ fix: Fixture, session: Session? = nil) throws -> (gen: Int, sink: Sink) {
        let sink = Sink()
        let target = session ?? fix.session
        if ZmxLeadBook.shared.role(pane: target.paneIdentity) == nil {
            let attachment = ZmxLeadAttachment(claim: false)
            ZmxLeadBook.shared.begin(attachment, pane: target.paneIdentity)
            _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):follower:1")), pane: target.paneIdentity)
            leads.append(target.paneIdentity)
        }
        let hello = PresentationHello(version: 1, kinds: PresentationHub.supportedKinds, mode: .presenter)
        let id = try fix.server.presentationHub.subscribe(session: target.id, hello: hello, sink: sink) {
            PresentationSnapshot(status: nil, hud: nil)
        }
        fix.server.presentationHub.receive(PresentationFrame(gen: sink.frames[0].gen, rev: 0, body: .leadReport(
            PresentationLeadReport(leaders: [target.paneIdentity]))), from: id)
        return (sink.frames[0].gen, sink)
    }

    private func served(_ client: HelperClient) -> Data? {
        let index = docs.appendingPathComponent("index.html").path
        return offMain { () -> Data in
            client.send(.resource(id: 1, path: index))
            return client.body(1).data
        }
    }

    private func leadHere(_ pane: UUID) throws {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: pane)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):leader:1")), pane: pane)
        leads.append(pane)
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { DispatchQueue.main.async { drained.fulfill() } }
        wait(for: [drained], timeout: 5)
    }

    func testAPageTheOriginLeadsComesHomeOnceItsSlotHereFrees() throws {
        let fix = try fixture()
        let page = try openFile(fix)
        fix.session.overlayActive = true
        try leadHere(fix.session.paneIdentity)
        drainMainQueue()
        XCTAssertEqual(fix.session.remoteOverlays.slot(nil)?.owner, fix.presenter.frames[0].gen)

        fix.session.overlayActive = false

        waitUntil("the page comes home") { fix.session.htmlOverlay?.id == page }
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page)?.outcome, .pending)
        XCTAssertEqual(ZmxLeadBook.shared.role(pane: fix.session.paneIdentity), .leader)
    }

    func testAPaneThePageIsForComesHomeOnceThatPaneIsShownAgain() throws {
        let fix = try fixture()
        fix.store.toggleSplit(fix.session.id)
        let right = try XCTUnwrap(fix.session.splitPaneIdentity)
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: right)
        _ = ZmxLeadBook.shared.apply(try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):follower:1")), pane: right)
        leads.append(right)
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       pane: .right, page: .file(path: docs.appendingPathComponent("index.html").path,
                                                                                 grantRoot: docs.path))
        let response = fix.server.openSessionOverlay(fix.session.id.uuidString, window: nil, options: options)
        let page = try XCTUnwrap(response.result?.pageID.flatMap(UUID.init(uuidString:)), response.error ?? "")
        fix.session.splitFocused = false
        fix.store.toggleSplit(fix.session.id)
        XCTAssertFalse(fix.session.rendersPane(.right))
        try leadHere(right)
        drainMainQueue()
        XCTAssertEqual(fix.session.remoteOverlays.slot(.right)?.page?.overlay.id, page)

        fix.store.toggleSplit(fix.session.id)

        waitUntil("the page comes home") { fix.session.paneOverlay(.right)?.html?.id == page }
        XCTAssertNil(fix.session.remoteOverlays.slot(.right))
    }

    func testAnOfferAdoptedOnItsChannelTakesThePageAndOutlivesTheRetiredChannel() throws {
        let fix = try fixture()
        let page = try openFile(fix)
        let (first, _) = try claim(try XCTUnwrap(fix.presenter.token))
        waitUntil("the first channel is adopted") { fix.server.pageServeStreams[page] != nil }
        let retired = fix.server.pageServeStreams[page]
        let next = try viewer(fix)
        XCTAssertTrue(fix.store.offerPageCandidate(page, forSession: fix.session.id, to: next.gen))

        let (client, reply) = try claim(try XCTUnwrap(next.sink.token))

        XCTAssertTrue(try XCTUnwrap(reply).contains(#""ok":true"#))
        waitUntil("the offer's channel replaces the first") {
            fix.server.pageServeStreams[page] != nil && fix.server.pageServeStreams[page] !== retired
        }
        XCTAssertEqual(fix.session.remoteOverlays.slot(nil)?.owner, next.gen)
        XCTAssertTrue(fix.presenter.bodies.contains(.pageClose(PresentationPageChange(page: page.uuidString,
                                                                                      reason: PresentationPageChange.channelLost))))
        XCTAssertNil(offMain { first.readLine() } ?? nil)
        XCTAssertEqual(served(client), Data("<p>index</p>".utf8))
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page)?.outcome, .pending)
    }

    func testAHolderThatStallsOnItsCloseLeavesTheMovedPageWithItsNewViewer() throws {
        let fix = try fixture()
        let page = try openFile(fix)
        let next = try viewer(fix)
        XCTAssertTrue(fix.store.offerPageCandidate(page, forSession: fix.session.id, to: next.gen))
        fix.presenter.stallsOnClose = true

        let (client, _) = try claim(try XCTUnwrap(next.sink.token))

        waitUntil("the offer's channel is adopted") { fix.server.pageServeStreams[page] != nil }
        XCTAssertFalse(fix.server.presentationHub.isConnected(owner: fix.presenter.frames[0].gen))
        XCTAssertEqual(fix.session.remoteOverlays.slot(nil)?.owner, next.gen)
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page)?.outcome, .pending)
        XCTAssertEqual(served(client), Data("<p>index</p>".utf8))
    }

    func testAPageShownHereIsClaimedByTheViewerItIsOfferedToAndServedFromHere() throws {
        let fix = try fixture()
        let other = try XCTUnwrap(fix.store.addSession(toWorkspace: try XCTUnwrap(fix.store.currentWorkspaceID), cwd: "/tmp"))
        let page = HtmlOverlay(source: .file(path: docs.appendingPathComponent("index.html").path, grantRoot: docs.path))
        XCTAssertNil(fix.store.openHtmlOverlay(other.id, pane: nil, overlay: page, sizePercent: nil))
        let next = try viewer(fix, session: other)
        XCTAssertTrue(fix.store.offerPageCandidate(page.id, forSession: other.id, to: next.gen))
        XCTAssertEqual(other.htmlOverlay?.id, page.id)

        let (client, reply) = try claim(try XCTUnwrap(next.sink.token))

        XCTAssertTrue(try XCTUnwrap(reply).contains(#""ok":true"#))
        waitUntil("the offer's channel is adopted") { fix.server.pageServeStreams[page.id] != nil }
        XCTAssertNil(other.htmlOverlay)
        XCTAssertEqual(other.remoteOverlays.slot(nil)?.owner, next.gen)
        XCTAssertEqual(served(client), Data("<p>index</p>".utf8))
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page.id)?.outcome, .pending)
    }

    func testAnOfferWhoseClaimReplyFailsLeavesThePageWithItsHolder() throws {
        let fix = try fixture(responseWriter: { _, response in !response.ok })
        let page = try openFile(fix)
        let next = try viewer(fix)
        XCTAssertTrue(fix.store.offerPageCandidate(page, forSession: fix.session.id, to: next.gen))

        let (_, reply) = try claim(try XCTUnwrap(next.sink.token))

        XCTAssertNil(reply)
        waitUntil("the offer is taken down") {
            next.sink.bodies.contains(.pageClose(PresentationPageChange(page: page.uuidString, reason: PresentationPageChange.channelLost)))
        }
        XCTAssertEqual(fix.session.remoteOverlays.slot(nil)?.owner, fix.presenter.frames[0].gen)
        XCTAssertNil(fix.server.pageServeStreams[page])
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page)?.outcome, .pending)
    }
}
