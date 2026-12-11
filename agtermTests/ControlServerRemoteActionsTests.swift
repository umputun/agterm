import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerRemoteActionsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private var server: ControlServer!
    private var transport: Transport!
    private var runner: Runner!
    private var remoteWindow: UUID!
    private var remoteStore: AppStore!
    private var socketPath: String!
    private let workspaceID = UUID()
    private let otherWorkspaceID = UUID()
    private let rootID = UUID()
    private static let endpoint = ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx")

    private struct Timeout: Error {}

    private final class Runner: RemoteCommandRunner, @unchecked Sendable {
        private let lock = NSLock()
        private var recorded: [String] = []
        private var rev = 0
        private let versions: String
        private var resultReads: [String] = []
        private var results: [String] = []
        var created: UUID?
        var createdPage: UUID?
        var restartedPane: UUID?
        private var renameHold: (entered: @Sendable () -> Void, release: AsyncStream<Void>)?

        func holdRenames(entered: @escaping @Sendable () -> Void) -> AsyncStream<Void>.Continuation {
            let (stream, continuation) = AsyncStream<Void>.makeStream()
            lock.withLock { renameHold = (entered, stream) }
            return continuation
        }

        private var plainRequests: [String] = []

        var operations: [String] { lock.withLock { recorded } }
        var requests: [String] { lock.withLock { plainRequests } }
        var reads: [String] { lock.withLock { resultReads } }

        func answerResults(_ outcomes: [ControlHtmlPageOutcome]) {
            lock.withLock { results = outcomes.map { Self.json(ControlResponse(ok: true, result: ControlResult(pageOutcome: $0))) } }
        }

        init() {
            var result = ControlResult()
            result.versions = CatalogVersions(server: "1", protocolVersion: 1, catalog: 1)
            result.app = AppIdentity(version: "9.9.9", commit: "testsha")
            versions = Self.json(ControlResponse(ok: true, result: result))
        }

        func run(_ argv: [String], deadline _: TimeInterval) async -> RemoteCommandResult {
            let line = (argv.last ?? "").replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\\", with: "")
            if argv.contains("-O") { return RemoteCommandResult(status: 0, stdout: "", stderr: "") }
            if line.contains("agtermctl version") { return RemoteCommandResult(status: 0, stdout: versions, stderr: "") }
            if line.contains("session overlay result") {
                return lock.withLock {
                    resultReads.append(line)
                    return RemoteCommandResult(status: 0, stdout: results.isEmpty ? "" : results.removeFirst(), stderr: "")
                }
            }
            if line.contains("recent list") || line.contains("recent clear") {
                return lock.withLock {
                    plainRequests.append(line)
                    return RemoteCommandResult(status: 0, stdout: Self.json(ControlResponse(ok: true, result: ControlResult(recent: []))), stderr: "")
                }
            }
            if line.contains("session rename"), let hold = lock.withLock({ renameHold }) {
                hold.entered()
                for await _ in hold.release { break }
            }
            guard let opRange = line.range(of: "--op-id ") else { return RemoteCommandResult(status: 0, stdout: "", stderr: "") }
            let opID = String(line[opRange.upperBound...].prefix(36))
            return lock.withLock {
                recorded.append(line)
                rev += 1
                var result = ControlResult(id: line.contains("session new") ? created?.uuidString : nil,
                                           pageID: line.contains("session overlay open") ? createdPage?.uuidString : nil)
                result.receipt = CatalogReceipt(opID: opID, epoch: "e1", outcome: .applied, rev: rev)
                if line.contains("session restart"), let pane = restartedPane {
                    result.restart = ControlRestartReceipt(paneID: pane.uuidString, oldPid: 10, newPid: 11)
                }
                return RemoteCommandResult(status: 0, stdout: Self.json(ControlResponse(ok: true, result: result)), stderr: "")
            }
        }

        private static func json(_ response: ControlResponse) -> String {
            String(decoding: (try? JSONEncoder().encode(response)) ?? Data(), as: UTF8.self)
        }
    }

    private final class Transport: RemotePresentationTransport {
        final class Link: RemotePresentationLink {
            func send(_: Data) {}
            func stop() {}
        }

        var catalog: (@MainActor (Data) -> Void)?

        func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose _: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            if argv.last?.contains("catalog subscribe") == true { catalog = onLine }
            return Link()
        }
    }

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-remote-actions-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
        runner = Runner()
        transport = Transport()
        socketPath = "/tmp/agterm-ra-\(UUID().uuidString.prefix(8)).sock"
        server = ControlServer(library: library, actions: AppActions(library: library), settingsModel: settings,
                               identity: AppIdentity(version: "9.9.9", commit: "testsha"), remoteRunner: runner,
                               socketPath: socketPath)
        server.remoteTransport = transport
        server.wireRemoteCatalogs()
        remoteWindow = library.newRemoteWindow(host: "box").id
        remoteStore = try XCTUnwrap(library.store(for: remoteWindow))
        try await until { self.transport.catalog != nil }
    }

    override func tearDown() async throws {
        server?.stop()
        server = nil
        unlink(socketPath)
        unlink(socketPath + ".lock")
        settings = nil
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

    private func feed(_ frame: CatalogFrame) throws {
        var line = try CatalogCodec.encode(frame)
        if line.last == UInt8(ascii: "\n") { line.removeLast() }
        transport.catalog?(line)
    }

    private func catalogSession(_ id: UUID = UUID(), name: String = "build", split: Bool = false) -> CatalogSession {
        let panes = (split ? [UUID(), UUID()] : [UUID()]).map {
            CatalogPane(identity: $0, daemon: "agterm-\($0.uuidString)", endpoint: Self.endpoint)
        }
        return CatalogSession(fields: CatalogSessionFields(id: id, name: name, parent: nil, cwd: "/srv", primary: panes[0].identity,
                                                           axis: split ? "vertical" : nil, shown: split, lifecycle: .live),
                              panes: panes)
    }

    private func open(_ sessions: [CatalogSession], tint: String? = nil, root: [CatalogSession]? = nil) throws {
        let workspaces = [CatalogWorkspace(id: workspaceID, name: "main", tint: tint, sessions: sessions),
                          CatalogWorkspace(id: otherWorkspaceID, name: "spare", tint: tint, sessions: [])]
            + (root.map { [CatalogWorkspace(id: rootID, name: "", root: true, sessions: $0)] } ?? [])
        try feed(.snapshot(CatalogSnapshot(epoch: "e1", rev: 0, catalogID: UUID(),
                                           versions: CatalogVersions(server: "1", protocolVersion: 1, catalog: 1),
                                           workspaces: workspaces)))
        XCTAssertEqual(remoteStore.remoteActions?.mirror.state, .connected)
    }

    private func send(_ cmd: Command, target: String? = nil, args: ControlArgs? = nil) async throws -> ControlResponse {
        let dispatch = try XCTUnwrap(HtmlOverlayRegistry.shared.dispatch)
        return await dispatch(ControlRequest(cmd: cmd, target: target, args: args))
    }

    private func shownIDs() -> Set<UUID> { Set(remoteStore.workspaces.flatMap(\.sessions).map(\.id)) }

    func testAControlCloseOfACatalogRowInABackgroundWindowAsksTheServerAndTheRowLeavesWithItsRemoval() async throws {
        let entry = catalogSession()
        try open([entry])
        let local = library.newWindow().id
        XCTAssertEqual(library.activeWindowID, local)

        let reply = try await send(.sessionClose, target: entry.id.uuidString)

        XCTAssertTrue(reply.ok, reply.error ?? "")
        XCTAssertEqual(runner.operations.count, 1)
        XCTAssertTrue(runner.operations[0].contains("session close --target \(entry.id.uuidString)"))
        XCTAssertTrue(shownIDs().contains(entry.id))
        try feed(.delta(epoch: "e1", rev: 1, change: .sessionRemoved(entry.id)))
        XCTAssertFalse(shownIDs().contains(entry.id))
        XCTAssertTrue(library.recentClosedItems.isEmpty)
    }

    func testAPageResultIsReadFromTheServerAfterTheWindowThatCreatedItClosed() async throws {
        let entry = catalogSession()
        try open([entry])
        let page = UUID()
        runner.createdPage = page
        runner.answerResults([ControlHtmlPageOutcome(pageID: page.uuidString, outcome: .dismissed)])
        var html = ControlArgs()
        html.url = "https://example.com/form"
        var read = ControlArgs()
        read.page = page.uuidString
        _ = try await send(.sessionPage, target: entry.id.uuidString, args: html)

        library.closeWindow(remoteWindow)
        try await until { self.server.remoteCatalogs[self.remoteWindow] == nil }
        let reply = try await send(.sessionOverlayResult, args: read)

        XCTAssertEqual(reply.result?.pageOutcome?.outcome, .dismissed)
        XCTAssertEqual(runner.reads.count, 1)
    }

    func testARemoteRenameOverTheSocketLeavesTheAcceptLoopFreeWhileTheServerHoldsIt() async throws {
        let entry = catalogSession()
        try open([entry])
        let held = expectation(description: "the rename reached the server")
        let release = runner.holdRenames { held.fulfill() }
        defer { release.finish() }
        server.start()
        XCTAssertNotNil(server.boundSocketPath)
        server.refreshWindowCache()
        let path: String = socketPath

        let rename = ControlRequest(cmd: .sessionRename, target: entry.id.uuidString, args: ControlArgs(name: "renamed"))
        let renameReply = ControlSocketTestClient.offThread { ControlSocketTestClient.roundTrip(rename, at: path) }
        await fulfillment(of: [held], timeout: 10)

        let list = await ControlSocketTestClient.offThread { ControlSocketTestClient.roundTrip(ControlRequest(cmd: .windowList), at: path) }.value
        XCTAssertEqual(list?.ok, true, list?.error ?? "no reply")

        release.yield()
        let renamed = await renameReply.value
        XCTAssertEqual(renamed?.ok, true, renamed?.error ?? "no reply")
        XCTAssertTrue(runner.operations.contains { $0.contains("session rename --target \(entry.id.uuidString)") })
    }
}
