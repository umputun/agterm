import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerCatalogPageTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var server: ControlServer!
    private var transport: Transport!
    private var runner: Runner!
    private var launcher: FakePageLauncher!
    private var remoteWindow: UUID!
    private var remoteStore: AppStore!
    private let workspaceID = UUID()
    private let rowID = UUID()
    private static let endpoint = ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx")

    private struct Timeout: Error {}

    private final class Runner: RemoteCommandRunner, @unchecked Sendable {
        private let lock = NSLock()
        private var replies: [String] = []
        private var attaches = 0
        private var holding = false
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var connected = true
        private var refusesAcceptFiles = false
        private var lines: [String] = []

        var attachLines: [String] { lock.withLock { lines } }
        func olderCLI() { lock.withLock { refusesAcceptFiles = true } }

        var attachCount: Int { lock.withLock { attaches } }

        private static let versions: String = {
            var result = ControlResult()
            result.versions = CatalogVersions(server: "1", protocolVersion: 1, catalog: 1)
            result.app = AppIdentity(version: "9.9.9", commit: "testsha")
            return ControlServerCatalogPageTests.json(ControlResponse(ok: true, result: result))
        }()

        func script(_ next: [String]) { lock.withLock { replies = next } }
        func hold() { lock.withLock { holding = true } }
        func setConnection(up: Bool) { lock.withLock { connected = up } }

        func release() {
            let pending = lock.withLock {
                holding = false
                defer { waiters.removeAll() }
                return waiters
            }
            for waiter in pending { waiter.resume() }
        }

        func run(_ argv: [String], deadline _: TimeInterval) async -> RemoteCommandResult {
            let line = (argv.last ?? "").replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\\", with: "")
            if argv.contains("-O") || argv.first == "/bin/sh" {
                return RemoteCommandResult(status: lock.withLock { connected } ? 0 : 255, stdout: "", stderr: "")
            }
            if line.contains("agtermctl version") { return RemoteCommandResult(status: 0, stdout: Self.versions, stderr: "") }
            guard line.contains("session overlay page-attach") else { return RemoteCommandResult(status: 0, stdout: "", stderr: "") }
            let usage = lock.withLock {
                lines.append(line)
                return refusesAcceptFiles && line.contains("--accept-files")
            }
            if usage { return RemoteCommandResult(status: 64, stdout: "", stderr: "Error: Unknown option '--accept-files'") }
            let held = lock.withLock {
                attaches += 1
                return holding
            }
            if held {
                await withCheckedContinuation { waiter in
                    let resumeNow = lock.withLock {
                        guard holding else { return true }
                        waiters.append(waiter)
                        return false
                    }
                    if resumeNow { waiter.resume() }
                }
            }
            let reply = lock.withLock { replies.isEmpty ? "" : replies.removeFirst() }
            return RemoteCommandResult(status: 0, stdout: reply, stderr: "")
        }
    }

    private final class Transport: RemotePresentationTransport {
        final class Link: RemotePresentationLink {
            var sent: [PresentationFrame.Body] = []
            func send(_ line: Data) {
                if let frame = try? PresentationCodec.decode(line.dropLast()) { sent.append(frame.body) }
            }
            func stop() {}
        }

        var catalog: (@MainActor (Data) -> Void)?
        var present: (link: Link, onLine: @MainActor (Data) -> Void, onClose: @MainActor (String) -> Void)?
        var presentOpens = 0

        func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            let link = Link()
            if argv.last?.contains("catalog subscribe") == true { catalog = onLine }
            if argv.last?.contains("zmx present") == true {
                present = (link, onLine, onClose)
                presentOpens += 1
            }
            return link
        }

        @MainActor func feedPresent(_ body: PresentationFrame.Body, rev: Int) throws {
            let line = try PresentationCodec.encode(PresentationFrame(gen: 3, rev: rev, body: body)).dropLast()
            present?.onLine(Data(line))
        }
    }

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-catalog-page-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        let settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        runner = Runner()
        transport = Transport()
        launcher = FakePageLauncher()
        server = ControlServer(library: library, actions: AppActions(library: library), settingsModel: settings,
                               identity: AppIdentity(version: "9.9.9", commit: "testsha"), remoteRunner: runner,
                               socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
        server.remoteTransport = transport
        server.pageLauncher = launcher
        server.catalogPagePause = { await Task.yield() }
        server.wireRemoteCatalogs()
        remoteWindow = library.newRemoteWindow(host: "box").id
        remoteStore = try XCTUnwrap(library.store(for: remoteWindow))
        try await until { self.transport.catalog != nil }
    }

    override func tearDown() async throws {
        runner?.release()
        launcher?.closeAll()
        server?.stop()
        server = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        stateDir = nil
        try await super.tearDown()
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw Timeout()
    }

    private func feed(rev: Int, _ sessions: [CatalogSession]) throws {
        var line = try CatalogCodec.encode(.snapshot(CatalogSnapshot(
            epoch: "e1", rev: rev, catalogID: UUID(), versions: CatalogVersions(server: "1", protocolVersion: 1, catalog: 1),
            workspaces: [CatalogWorkspace(id: workspaceID, name: "main", sessions: sessions)])))
        if line.last == UInt8(ascii: "\n") { line.removeLast() }
        transport.catalog?(line)
    }

    private var pageRow: CatalogSession {
        let page = CatalogPage(kind: "url", identity: "https://example.invalid", endpoint: Self.endpoint)
        return CatalogSession(fields: CatalogSessionFields(id: rowID, name: "docs", parent: nil, cwd: "/srv", primary: rowID,
                                                           axis: nil, shown: false, lifecycle: .live, page: page),
                              panes: [])
    }

    private func handed(_ token: String) -> String {
        let page = PresentationPage(page: UUID().uuidString, token: token, source: .url("https://example.invalid/"),
                                    identity: "https://example.invalid", chromeless: false, javascript: false, navigation: false,
                                    browse: false, persistent: false, backgroundColor: nil, pane: nil, sizePercent: nil,
                                    follow: false)
        return Self.json(ControlResponse(ok: true, result: ControlResult(companionPage: page)))
    }

    private nonisolated static func json(_ response: ControlResponse) -> String {
        String(decoding: (try? JSONEncoder().encode(response)) ?? Data(), as: UTF8.self)
    }

    private var row: Session? { remoteStore.session(withID: rowID) }

    private var shownReplica: Bool { row?.htmlOverlay?.replicaOf != nil }

    private func viewing(_ launches: Int) -> Bool {
        shownReplica && launcher.launches.count == launches && server.catalogPageClaims.isEmpty
    }

    private var failure: String? {
        guard case .unreadable(let reason)? = row?.htmlOverlay?.source else { return nil }
        return reason
    }

    func testAnOlderServerCLIHandsOverAnOrdinaryPageThroughOnePlainRetry() async throws {
        runner.olderCLI()
        runner.script([handed("t1")])

        try feed(rev: 0, [pageRow])
        try await until { self.viewing(1) }

        XCTAssertEqual(runner.attachLines.map { $0.contains("--accept-files") }, [true, false])
        XCTAssertEqual(runner.attachCount, 1)
    }

    func testClosingTheWindowStopsAClaimThatIsBeingRetried() async throws {
        runner.script([])
        server.catalogPagePause = { [unowned self] in library.removeWindow(remoteWindow) }

        try feed(rev: 0, [pageRow])
        try await until { self.server.catalogPageClaims.isEmpty }

        XCTAssertEqual(runner.attachCount, 1)
        XCTAssertTrue(launcher.launches.isEmpty)
    }

    func testALostChannelShowsTheRowReconnectingAndClaimsAViewAgain() async throws {
        runner.script([handed("t5"), handed("t6")])
        try feed(rev: 0, [pageRow])
        try await until { self.viewing(1) }
        let first = try XCTUnwrap(row?.htmlOverlay?.id)

        runner.hold()
        launcher.closeAll()
        try await until { self.runner.attachCount == 2 }

        XCTAssertEqual(failure, "the page's connection to box ended, reconnecting")
        XCTAssertEqual(row?.content, .page)
        runner.release()
        try await until { self.viewing(2) }
        XCTAssertNotEqual(row?.htmlOverlay?.id, first)
        XCTAssertEqual(launcher.launches.count, 2)
    }
}
