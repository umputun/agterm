import Foundation
import Testing
@testable import agtermCore

@MainActor
final class RemoteCatalogClientTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agts-client-\(UUID().uuidString)")
    private let store: AppStore
    private let effects = Effects()
    private let transport = Transport()
    private let mirror: RemoteCatalogMirror
    private var answers: [(Int32, String)] = []
    private var connectionUp = true
    private var ran: [[String]] = []
    private static let versions = CatalogVersions(server: "1.2.3", protocolVersion: 1, catalog: 1)

    init() {
        store = AppStore(persistence: PersistenceStore(directory: directory), paneFinalizer: nil)
        mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState())
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    private final class Effects: RemoteCatalogEffects {
        func attachCommand(host: String, pane: CatalogPane, claim: Bool) -> String { "attach \(pane.daemon)\(claim ? " claim" : "")" }
        func catalogRowAdded(_: Session) {}
        func catalogRowRemoved(_: UUID) {}
        func catalogRowEnded(_: UUID) {}
        func catalogPaneNeedsAttach(_: UUID, session _: UUID) {}
        func catalogBound(_: UUID) -> Bool { true }
        func catalogStateChanged(_: RemoteCatalogMirror.State) {}
    }

    private final class Link: RemotePresentationLink {
        var sent: [CatalogFrame] = []
        var stopped = false
        let onLine: @MainActor (Data) -> Void
        let onClose: @MainActor (String) -> Void

        init(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor (String) -> Void) {
            self.onLine = onLine
            self.onClose = onClose
        }

        func send(_ line: Data) {
            if let frame = try? CatalogCodec.decode(line.dropLast()) { sent.append(frame) }
        }

        func stop() { stopped = true }

        @MainActor func deliver(_ frame: CatalogFrame) throws { onLine(try CatalogCodec.encode(frame).dropLast()) }
    }

    private final class Transport: RemotePresentationTransport {
        var links: [Link] = []
        var argv: [[String]] = []

        func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
                  onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
            self.argv.append(argv)
            let link = Link(onLine: onLine, onClose: onClose)
            links.append(link)
            return link
        }
    }

    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var waiters: [CheckedContinuation<Void, Never>] = []
        private var permits = 0

        func wait() async {
            await withCheckedContinuation { continuation in
                let ready = lock.withLock { () -> Bool in
                    guard permits > 0 else {
                        waiters.append(continuation)
                        return false
                    }
                    permits -= 1
                    return true
                }
                if ready { continuation.resume() }
            }
        }

        func release() {
            let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                guard !waiters.isEmpty else {
                    permits += 1
                    return nil
                }
                return waiters.removeFirst()
            }
            waiter?.resume()
        }
    }

    private func client(sleep gate: Gate? = nil) -> RemoteCatalogClient {
        RemoteCatalogClient(mirror: mirror, transport: transport, runner: { [unowned self] argv in
            ran.append(argv)
            return answers.isEmpty ? (255, "") : answers.removeFirst()
        }, sleep: { _ in await gate?.wait() })
    }

    private func versionReply(_ versions: CatalogVersions?) -> String {
        var result = ControlResult(app: AppIdentity(version: "1.2.3"))
        result.versions = versions
        return String(decoding: (try? JSONEncoder().encode(ControlResponse(ok: true, result: result))) ?? Data(), as: UTF8.self)
    }

    private func snapshot(rev: Int = 0) -> CatalogSnapshot {
        CatalogSnapshot(epoch: "e1", rev: rev, catalogID: UUID(), versions: Self.versions,
                        workspaces: [CatalogWorkspace(id: UUID(), name: "w", sessions: [])])
    }

    // regression: a stream reopened with its shared connection gone ran ssh with ControlMaster=auto and logged in on its own
    @Test func aGapWithTheSharedConnectionGoneWaitsForThePoolAndARefusalWaitsForReconnect() async throws {
        let root = directory.appendingPathComponent("ssh").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        var checks = 0
        let pool = SshConnectionPool(host: "box", root: root, key: "w") { [self] argv in
            if argv.contains("check") {
                checks += 1
                return connectionUp ? 0 : 255
            }
            if connectionUp { return 0 }
            let path = argv.joined(separator: " ").components(separatedBy: "ControlPath=").last?
                .components(separatedBy: CharacterSet(charactersIn: " '")).first ?? ""
            try? "agent refused operation\nuser@box: Permission denied (publickey).\n".write(toFile: path + ".log", atomically: true, encoding: .utf8)
            return 255
        }
        let mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState(), pool: pool)
        let client = RemoteCatalogClient(mirror: mirror, transport: transport, runner: { [unowned self] argv in
            ran.append(argv)
            return answers.isEmpty ? (255, "") : answers.removeFirst()
        }, pool: pool, sleep: { _ in })
        answers = [(0, versionReply(Self.versions))]
        await client.connect()
        let first = try #require(transport.links.first)
        try first.deliver(.snapshot(snapshot()))

        connectionUp = false
        try first.deliver(.delta(epoch: "e1", rev: 5, change: .workspaceOrder([])))
        for _ in 0..<200 { await Task.yield() }
        let pausedChecks = checks
        for _ in 0..<200 { await Task.yield() }

        #expect(transport.links.count == 1)
        #expect(store.catalogPaused)
        #expect(checks == pausedChecks)

        connectionUp = true
        answers = [(0, versionReply(Self.versions))]
        pool.resume()
        client.reconnect()
        for _ in 0..<200 { await Task.yield() }
        #expect(!store.catalogPaused)
        #expect(transport.links.count == 2)
    }

    // regression: a catalog master lost while the version probe ran left the subscription to log in on its own
    @Test func aFirstConnectWhoseSharedConnectionDiesDuringTheProbeOpensNoStream() async throws {
        let root = directory.appendingPathComponent("ssh").path
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        var up = true
        let pool = SshConnectionPool(host: "box", root: root, key: "w") { argv in argv.contains("check") && up ? 0 : 255 }
        let mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState(), pool: pool)
        let client = RemoteCatalogClient(mirror: mirror, transport: transport, runner: { [unowned self] _ in
            up = false
            return (0, versionReply(Self.versions))
        }, pool: pool, sleep: { _ in })

        await client.connect()
        client.stop()

        #expect(transport.links.isEmpty)
    }

    @Test func aGapSubscribesAgainOnAFreshStream() async throws {
        answers = [(0, versionReply(Self.versions))]
        let client = client()
        await client.connect()
        let first = try #require(transport.links.first)
        try first.deliver(.snapshot(snapshot()))

        try first.deliver(.delta(epoch: "e1", rev: 5, change: .workspaceOrder([])))

        #expect(first.stopped)
        #expect(transport.links.count == 2)
        #expect(transport.links.last?.sent == [.hello(CatalogHello(version: CatalogCodec.version, pageRows: true))])
    }

    @Test func aReplacedStreamClosingLaterChangesNothing() async throws {
        answers = [(0, versionReply(Self.versions))]
        let client = client()
        await client.connect()
        let first = try #require(transport.links.first)
        try first.deliver(.snapshot(snapshot()))
        try first.deliver(.delta(epoch: "e1", rev: 5, change: .workspaceOrder([])))
        let second = try #require(transport.links.last)
        try second.deliver(.snapshot(snapshot()))

        first.onClose("exit 0")

        #expect(mirror.state == .connected)
        #expect(transport.links.count == 2)
    }

    @Test func startingDuringAFailedProbesBackoffLeavesOneRetryAndOneStream() async {
        answers = [(255, ""), (0, versionReply(Self.versions))]
        let gate = Gate()
        let client = client(sleep: gate)

        client.start()
        for _ in 0..<50 where ran.isEmpty { await Task.yield() }
        client.start()
        for _ in 0..<20 { await Task.yield() }
        let probesDuringBackoff = ran.count
        gate.release()
        for _ in 0..<50 where transport.links.isEmpty { await Task.yield() }
        client.start()
        for _ in 0..<20 { await Task.yield() }
        client.stop()

        #expect(probesDuringBackoff == 1)
        #expect(ran.count == 2)
        #expect(transport.links.count == 1)
    }
}
