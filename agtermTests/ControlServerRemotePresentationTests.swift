import AppKit
import WebKit
import XCTest
@testable import agterm
@testable import agtermCore

@MainActor
final class ControlServerRemotePresentationTests: XCTestCase {
    private var stateDir: URL!
    private var servers: [ControlServer] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-remote-presentation-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        for server in servers { server.stop() }
        servers.removeAll()
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private func fixture(player: StatusSoundPlayer = .shared, headless: Bool = false) throws
        -> (server: ControlServer, store: AppStore, session: Session) {
        let library = WindowLibrary(directory: stateDir)
        let server = ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
            identity: AppIdentity(version: "9.9.9"),
            statusSoundPlayer: player,
            socketPath: "/tmp/agterm-rp-\(UUID().uuidString.prefix(8)).sock"
        )
        servers.append(server)
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(),
                                                     remoteHost: "buildbox"))
        store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [:], presentationVersion: 1,
                                       originHeadless: headless),
                         forSession: session.id)
        return (server, store, session)
    }

    private func hud(_ message: String, remaining: Double? = nil, generation: Int = 1) -> PresentationHud {
        PresentationHud(spec: HudSpec(message: message, hideAfter: 600), pane: nil, generation: generation,
                        remaining: remaining)
    }

    private func body(of session: Session) -> String {
        (try? String(contentsOfFile: ControlServer.bodyFile(for: session.id), encoding: .utf8)) ?? ""
    }

    @MainActor
    private final class Transport: RemotePresentationTransport {
        final class Link: RemotePresentationLink {
            var stopped = false
            var sent: [PresentationFrame.Body] = []
            func send(_ line: Data) {
                if let frame = try? PresentationCodec.decode(line.dropLast()) { sent.append(frame.body) }
            }
            func stop() { stopped = true }
        }

        var launches: [[String]] = []
        var links: [Link] = []
        var deliver: [(Data) -> Void] = []

        func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            launches.append(argv)
            deliver.append(onLine)
            let link = Link()
            links.append(link)
            return link
        }

        func feed(_ body: PresentationFrame.Body, rev: Int) throws {
            let line = try PresentationCodec.encode(PresentationFrame(gen: 3, rev: rev, body: body)).dropLast()
            deliver.last?(Data(line))
        }
    }

    private func connected(player: StatusSoundPlayer = .shared, headless: Bool = false, kinds: [String] = ["status"],
                           remoteSplit: UUID? = nil) throws
        -> (fix: (server: ControlServer, store: AppStore, session: Session), transport: Transport) {
        let fix = try fixture(player: player, headless: headless)
        XCTAssertFalse(fix.store.catalogMirrored)
        if let remoteSplit {
            fix.store.toggleSplit(fix.session.id)
            let split = try XCTUnwrap(fix.session.splitPaneIdentity)
            fix.store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [split: ZmxSupport.daemonName(for: remoteSplit)],
                                               presentationVersion: 1), forSession: fix.session.id)
        }
        let transport = Transport()
        fix.server.remoteTransport = transport
        fix.server.startRemotePresentation(for: fix.session)
        try transport.feed(.hello(PresentationHello(version: 1, kinds: kinds, mode: .mirror)), rev: 0)
        return (fix, transport)
    }

    private func heldExitRow(connect: Bool, kinds: [String] = ["status", PresentationHub.endedKind], realized: Bool = false) throws
        -> (fix: (server: ControlServer, store: AppStore, session: Session), view: GhosttySurfaceView, transport: Transport) {
        let fix = try fixture()
        let pane = fix.session.paneIdentity
        fix.store.bindRemote(RemoteBinding(remoteSessionID: "s1", daemonsByLocalPane: [pane: ZmxSupport.daemonName(for: UUID())],
                                           presentationVersion: 1), forSession: fix.session.id)
        let services = agtermApp.SurfaceServices(library: fix.server.library, actions: AppActions(library: fix.server.library),
                                                 zmxForegroundResolver: nil, spawnRegistry: nil,
                                                 launchContext: agtermApp.LaunchSpawnContext())
        let view = agtermApp.makeSurface(for: fix.session, store: fix.store, env: [:], services: services)
        fix.session.surface = view
        if realized {
            let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 480, height: 320), styleMask: [],
                                  backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = view
            addTeardownBlock { window.orderOut(nil) }
            XCTAssertTrue(view.isRealized)
        }
        PaneLead.heldExit = { [weak server = fix.server] in server?.remotePaneHeld($0) }
        addTeardownBlock {
            PaneLead.heldExit = nil
            RemoteEndBook.shared.clear(session: fix.session.id)
        }
        let transport = Transport()
        fix.server.remoteTransport = transport
        if connect {
            fix.server.startRemotePresentation(for: fix.session)
            try transport.feed(.hello(PresentationHello(version: 1, kinds: kinds, mode: .mirror)), rev: 0)
            try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        }
        return (fix, view, transport)
    }

    private func attachEnded(_ fix: (server: ControlServer, store: AppStore, session: Session)) -> Bool? {
        fix.store.controlTree(paneForeground: { _ in nil }).workspaces.flatMap(\.sessions)
            .first { $0.id == fix.session.id.uuidString }?.surfaces?.first { $0.kind == "left" }?.attachEnded
    }

    func testAHeldExitWaitsForTheOriginAndAnEndedItQueuedFirstClosesTheRowUnseen() throws {
        let (fix, view, transport) = try heldExitRow(connect: true)
        let pane = fix.session.paneIdentity
        XCTAssertTrue(view.consumesHeldExit)

        try XCTUnwrap(view.onExitHeld)()

        XCTAssertTrue(RemoteEndBook.shared.settling(session: fix.session.id))
        XCTAssertNil(RemoteEndBook.shared.notice(pane: pane))
        XCTAssertNil(attachEnded(fix))
        XCTAssertEqual(transport.links.last?.sent.last, .ping)

        try transport.feed(.ended, rev: 2)

        XCTAssertNil(fix.store.session(withID: fix.session.id))
        XCTAssertNil(RemoteEndBook.shared.entries[pane])
    }

    func testADetachedRowsStreamStopsAndItsAskLeavesWithoutAnAnswer() throws {
        let (fix, transport) = try connected(headless: true)
        try transport.feed(.snapshot(PresentationSnapshot(status: nil, hud: nil)), rev: 1)
        let ask = PresentationAsk(PendingAsk(id: "a1", title: "deploy?", buttons: [ControlAskButton(id: "yes", label: "Yes")]),
                                  pane: nil, owner: 2)
        try transport.feed(.askRequest(ask), rev: 2)
        XCTAssertEqual(fix.session.askPending?.id, "a1")
        let sent = transport.links[0].sent

        let effects = RemoteCatalogWindow(window: try XCTUnwrap(fix.server.library.windowID(for: fix.store)), server: fix.server,
                                          pool: SshConnectionPool(host: "buildbox", root: "/tmp", key: UUID().uuidString) { _ in 0 })
        effects.catalogRowRemoved(fix.session.id)
        fix.store.closeSession(fix.session.id)

        XCTAssertTrue(transport.links[0].stopped)
        XCTAssertEqual(transport.links[0].sent, sent)
    }

    func testASoftCloseStopsTheClientAndUndoStartsAFreshOne() throws {
        let (fix, transport) = try connected()
        fix.server.refreshWindowCache()

        XCTAssertTrue(fix.store.softCloseSession(fix.session.id))
        XCTAssertTrue(transport.links[0].stopped)
        XCTAssertNil(fix.server.remoteClients[fix.session.id])

        XCTAssertTrue(fix.store.undoPendingClose())
        XCTAssertEqual(transport.launches.count, 2)
        XCTAssertNotNil(fix.server.remoteClients[fix.session.id])
    }

    @MainActor
    private final class BridgeTransport: RemotePresentationTransport {
        let argv: [String]
        private let dropKind: (@Sendable (String) -> Bool)?
        private let process = RemotePresentationProcess()

        init(argv: [String], dropKind: (@Sendable (String) -> Bool)? = nil) {
            self.argv = argv
            self.dropKind = dropKind
        }

        func open(_ ignored: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            let link = process.open(argv, onLine: onLine, onClose: onClose)
            return dropKind.map { OlderPresenterLink(inner: link, dropKind: $0) } ?? link
        }
    }

    @MainActor
    private final class OlderPresenterLink: RemotePresentationLink {
        private let inner: RemotePresentationLink
        private let dropKind: @Sendable (String) -> Bool

        init(inner: RemotePresentationLink, dropKind: @escaping @Sendable (String) -> Bool) {
            self.inner = inner
            self.dropKind = dropKind
        }

        func send(_ line: Data) {
            guard let frame = try? PresentationCodec.decode(line.dropLast()), case .hello(let hello) = frame.body,
                  let older = try? PresentationCodec.encode(PresentationFrame(gen: frame.gen, rev: frame.rev, body: .hello(
                      PresentationHello(version: hello.version, kinds: hello.kinds.filter { !dropKind($0) },
                                        mode: hello.mode)))) else { return inner.send(line) }
            inner.send(older)
        }

        func stop() { inner.stop() }
    }

    private final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var lines: [String] = []
        private var joins = 0
        var all: [String] { lock.withLock { lines } }
        var frames: [PageServeFrame] { all.compactMap { try? PageServeCodec.decode(Data($0.utf8)) } }
        var joinsClosed: Int { lock.withLock { joins } }
        func append(_ line: String) { lock.withLock { lines.append(line) } }
        func joinClosed() { lock.withLock { joins += 1 } }
    }

    @MainActor
    private final class RelayLauncher: RemotePageLauncher {
        final class Helper: RemotePageHelper {
            let descriptor: Int32
            private let real: RemotePageHelper

            init(descriptor: Int32, real: RemotePageHelper) {
                self.descriptor = descriptor
                self.real = real
            }

            func terminate() { real.terminate() }
        }

        let toOrigin = Lines()
        private(set) var helpers: [RemotePageHelper] = []
        private let cli: String
        private let socketPath: String

        init(cli: String, socketPath: String) {
            self.cli = cli
            self.socketPath = socketPath
        }

        func launch(_ argv: [String], onExit: @escaping @MainActor () -> Void) throws -> RemotePageHelper {
            let pattern = /[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}/.ignoresCase()
            guard let token = argv.last?.firstMatch(of: pattern).map({ String($0.output) }) else { throw POSIXError(.EINVAL) }
            let real = try RemotePageProcess().launch([cli, "session", "overlay", "page-serve", token, "--socket", socketPath],
                                                      onExit: onExit)
            var pair: [Int32] = [0, 0]
            guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw POSIXError(.EIO) }
            Self.join(pair[1], real.descriptor, record: toOrigin)
            helpers.append(real)
            return Helper(descriptor: pair[0], real: real)
        }

        // nonisolated, or the notify block inherits the main actor and traps on the global queue
        private nonisolated static func join(_ local: Int32, _ remote: Int32, record: Lines) {
            let done = DispatchGroup()
            relay(from: local, to: remote, record: record, done: done)
            relay(from: remote, to: local, record: nil, done: done)
            done.notify(queue: .global()) {
                close(local)
                close(remote)
                record.joinClosed()
            }
        }

        private nonisolated static func relay(from source: Int32, to destination: Int32, record: Lines?, done: DispatchGroup) {
            done.enter()
            Thread {
                var pending = Data()
                var chunk = [UInt8](repeating: 0, count: 16 * 1024)
                while true {
                    let count = read(source, &chunk, chunk.count)
                    guard count > 0 else { break }
                    if let record {
                        pending.append(contentsOf: chunk[0..<count])
                        while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                            record.append(String(decoding: pending[pending.startIndex..<newline], as: UTF8.self))
                            pending.removeSubrange(pending.startIndex...newline)
                        }
                    }
                    var offset = 0
                    while offset < count {
                        let written = chunk[offset..<count].withUnsafeBytes { Darwin.write(destination, $0.baseAddress, $0.count) }
                        guard written > 0 else { break }
                        offset += written
                    }
                }
                Darwin.shutdown(destination, SHUT_WR)
                done.leave()
            }.start()
        }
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

    private struct BridgedPair {
        let server: ControlServer
        let store: AppStore
        let origin: Session
        let viewer: Session
        let socketPath: String
        let cli: String
    }

    private func bridgedPair(dropKind: (@Sendable (String) -> Bool)? = nil) throws -> BridgedPair {
        let library = WindowLibrary(directory: stateDir)
        let socketPath = "/tmp/agterm-e2e-\(UUID().uuidString.prefix(8)).sock"
        let server = ControlServer(
            library: library,
            actions: AppActions(library: library),
            settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
            identity: AppIdentity(version: "9.9.9"),
            socketPath: socketPath
        )
        servers.append(server)
        addTeardownBlock {
            unlink(socketPath)
            unlink(socketPath + ".lock")
        }
        server.start()
        XCTAssertNotNil(server.boundSocketPath)
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let origin = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory()))
        origin.surface = GhosttySurfaceView(workingDirectory: NSHomeDirectory(), backedByZmx: true)
        let viewer = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(),
                                                    remoteHost: "buildbox"))
        store.bindRemote(RemoteBinding(remoteSessionID: origin.id.uuidString,
                                       daemonsByLocalPane: [viewer.paneIdentity: ZmxSupport.daemonName(for: origin.paneIdentity)],
                                       presentationVersion: PresentationCodec.version), forSession: viewer.id)
        let cli = try XCTUnwrap(Bundle.main.executableURL).deletingLastPathComponent()
            .appendingPathComponent("agtermctl").path
        server.remoteTransport = BridgeTransport(argv: [cli, "zmx", "present", origin.id.uuidString,
                                                        "--socket", socketPath], dropKind: dropKind)

        server.startRemotePresentation(for: viewer)
        waitUntil("the viewer's stream connects") { viewer.remotePresentation?.connection == .connected }
        waitUntil("the viewer is granted the presenter role") { viewer.remotePresentation?.mode == .presenter }
        return BridgedPair(server: server, store: store, origin: origin, viewer: viewer, socketPath: socketPath, cli: cli)
    }

    func testAnAskAndAnOverlayJobHandedToTheViewerCompleteOnTheOrigin() throws {
        let pair = try bridgedPair()
        let (server, origin, viewer) = (pair.server, pair.origin, pair.viewer)
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: origin.paneIdentity)
        let notice = try XCTUnwrap(ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):follower:1"))
        _ = ZmxLeadBook.shared.apply(notice, pane: origin.paneIdentity)
        defer { ZmxLeadBook.shared.forget(pane: origin.paneIdentity) }
        let ask = PendingAsk(id: UUID().uuidString, title: "deploy?",
                             buttons: [ControlAskButton(id: "yes", label: "Yes"), ControlAskButton(id: "no", label: "No")])

        XCTAssertTrue(server.openAsk(ask, target: origin.id.uuidString, window: nil, placement: ControlAskPlacement(),
                                     follow: false).ok)
        waitUntil("the ask is drawn on the viewer") { viewer.askReplica && viewer.askPending?.id == ask.id }
        XCTAssertTrue(origin.askPresentedRemotely, "the origin's dialog is gated off")
        viewer.resolveAsk(id: ask.id, ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0))
        waitUntil("the viewer's answer completes the caller") {
            server.askResult(ask.id, window: nil).result?.ask?.result == .answered
        }
        XCTAssertEqual(server.askResult(ask.id, window: nil).result?.ask?.id, "yes")

        let ranFile = "/tmp/agterm-e2e-ran-\(UUID().uuidString.prefix(8))"
        defer { unlink(ranFile) }
        let options = ControlSessionOverlayOpenOptions(command: "echo ran >> \(ranFile); exit 7", cwd: "/tmp", wait: false,
                                                       sizePercent: nil, backgroundColor: nil, follow: false, pane: nil)
        XCTAssertTrue(server.openSessionOverlay(origin.id.uuidString, window: nil, options: options).ok)
        waitUntil("the overlay is shown on the viewer") { viewer.overlayReplica != nil }
        XCTAssertTrue(DeckPaneGates.coverActive(viewer))
        XCTAssertFalse(DeckPaneGates.coverActive(origin), "the origin's session stays uncovered")
        let job = try XCTUnwrap(viewer.overlayReplica?.job)
        let handed = try XCTUnwrap(viewer.overlayCommand)
        let token = try XCTUnwrap(handed.firstMatch(of: /--token[^0-9A-F]*([0-9A-F-]{36})/)?.1, "the viewer hands its helper the offer token")

        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        helper.arguments = ["-q", "/dev/null", "/bin/sh", "-c",
                            "'\(pair.cli)' session overlay run-job \(job) --token \(token) --socket '\(pair.socketPath)'; true"]
        helper.standardInput = Pipe()
        helper.standardOutput = FileHandle.nullDevice
        helper.standardError = FileHandle.nullDevice
        try helper.run()
        defer { if helper.isRunning { kill(helper.processIdentifier, SIGKILL) } }

        waitUntil("the program's status is the origin's result") {
            server.sessionOverlayResult(origin.id.uuidString, window: nil, pane: nil).result?.exitCode == 7
        }
        XCTAssertEqual(try String(contentsOfFile: ranFile, encoding: .utf8), "ran\n", "the program ran once")
    }

    private func follow(_ origin: Session) {
        let attachment = ZmxLeadAttachment(claim: false)
        ZmxLeadBook.shared.begin(attachment, pane: origin.paneIdentity)
        if let notice = ZmxLeadNotice(title: "zmx-role;\(attachment.nonce):follower:1") {
            _ = ZmxLeadBook.shared.apply(notice, pane: origin.paneIdentity)
        }
        addTeardownBlock { @MainActor in ZmxLeadBook.shared.forget(pane: origin.paneIdentity) }
    }

    private func relay(_ pair: BridgedPair) -> RelayLauncher {
        let launcher = RelayLauncher(cli: pair.cli, socketPath: pair.socketPath)
        pair.server.pageLauncher = launcher
        addTeardownBlock { @MainActor in for helper in launcher.helpers { helper.terminate() } }
        return launcher
    }

    private func pageDir(_ files: [String: String]) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-e2e-page-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, text) in files { try Data(text.utf8).write(to: dir.appendingPathComponent(name)) }
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func openPage(_ pair: BridgedPair, in dir: URL) throws -> ControlResponse {
        let options = ControlSessionOverlayOpenOptions(command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: nil,
                                                       page: .file(path: dir.appendingPathComponent("index.html").path,
                                                                   grantRoot: dir.path),
                                                       javascript: true)
        return pair.server.openSessionOverlay(pair.origin.id.uuidString, window: nil, options: options)
    }

    func testAFilePageHandedToTheViewerSubmitsThroughItsChannel() throws {
        let pair = try bridgedPair()
        follow(pair.origin)
        let launcher = relay(pair)
        var replicas: Set<UUID> = []
        let report = pair.store.onReplicaPageChanged
        pair.store.onReplicaPageChanged = { replicas.insert($0); report?($0) }
        let dir = try pageDir([
            "style.css": "#p { color: rgb(1, 2, 3); }",
            "index.html": """
                <title>E</title><link rel="stylesheet" href="style.css"><p id="p">x</p>
                <script>window.addEventListener('load', () => agterm.request('session.overlay.submit',
                  {args: {value: getComputedStyle(document.getElementById('p')).color}}))</script>
                """,
        ])

        let opened = try openPage(pair, in: dir)

        XCTAssertTrue(opened.ok, opened.error ?? "")
        let page = try XCTUnwrap(opened.result?.pageID.flatMap(UUID.init(uuidString:)))
        waitUntil("the viewer's submit reaches the origin's ledger") {
            pair.server.htmlPageResult(page).result?.pageOutcome?.outcome == .submitted
        }
        XCTAssertEqual(pair.server.htmlPageResult(page).result?.pageOutcome?.value, "rgb(1, 2, 3)")
        let sent = launcher.toOrigin.frames
        XCTAssertTrue(sent.contains { if case .resource(_, let path) = $0 { path == dir.appendingPathComponent("style.css").path } else { false } })
        XCTAssertTrue(sent.contains { if case .bridge(_, let request) = $0 { request.contains("session.overlay.submit") } else { false } })
        XCTAssertFalse(replicas.isEmpty)
        for local in replicas { XCTAssertNil(HtmlPageOutcomes.shared.outcome(for: local)) }
        XCTAssertTrue(pair.origin.remoteOverlays.slots.isEmpty)
    }

    func testTheOriginReadsTheViewersPageStateAndPresenterLossBringsItHere() throws {
        let pair = try bridgedPair()
        follow(pair.origin)
        let launcher = relay(pair)
        let dir = try pageDir(["index.html": "<title>S</title><p>still</p>"])
        let index = dir.appendingPathComponent("index.html").path

        let opened = try openPage(pair, in: dir)

        let page = try XCTUnwrap(opened.result?.pageID.flatMap(UUID.init(uuidString:)))
        let node: () -> ControlHtmlOverlayNode? = {
            pair.store.controlTree().workspaces.flatMap(\.sessions).first { $0.id == pair.origin.id.uuidString }?.htmlOverlays?.first
        }
        waitUntil("the viewer's page state reaches the origin") { node()?.title == "S" && node()?.page == index }
        XCTAssertEqual(node()?.remote, true)
        XCTAssertEqual(node()?.id, page.uuidString)

        pair.server.shutdownPresentationStreams()

        waitUntil("presenter loss brings the page here") { pair.origin.htmlOverlay?.id == page }
        XCTAssertEqual(HtmlPageOutcomes.shared.outcome(for: page)?.outcome, .pending)
        XCTAssertTrue(pair.origin.remoteOverlays.slots.isEmpty)
        waitUntil("the viewer's replica is gone") { pair.viewer.htmlOverlay == nil && pair.server.replicaPages.isEmpty }
        waitUntil("the channel's helper is gone") { launcher.toOrigin.joinsClosed == 1 }
    }

    private func png(width: Int, height: Int) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
