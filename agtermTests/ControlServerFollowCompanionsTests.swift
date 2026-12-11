import XCTest
@testable import agterm
import agtermCore

private let child = "0E2B7C1A-5D4F-4E3B-9A61-7C2D8F0B1A23"
private let pageRoot = "3B2A1C0D-9E8F-4A7B-8C6D-5E4F3A2B1C0D"

@MainActor
final class ControlServerFollowCompanionsTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settings: SettingsModel!
    private let endpoint = ControlZmxEndpoint(executable: "/Applications/agterm.app/zmx", socketDirectory: "/tmp/agterm-zmx-abc")

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-follow-companion-tests-\(UUID().uuidString)", isDirectory: true)
        library = WindowLibrary(directory: stateDir)
        settings = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
    }

    override func tearDown() async throws {
        settings = nil
        library = nil
        try? FileManager.default.removeItem(at: stateDir)
        stateDir = nil
        try await super.tearDown()
    }

    func testANewTerminalCompanionAttachesUnderTheRowWithoutTheLeadOrTheSelection() async throws {
        let runner = RoutedRunner { _ in Origin.tree(sessions: Origin.session(child, parent: "origin-1")) }
        let (server, store, transport) = makeServer(runner)
        let row = try parentRow(in: store)
        let selected = store.selectedSessionID
        let stream = try open(row, server: server, transport: transport)

        stream.send(.snapshot(PresentationSnapshot(status: nil, hud: nil, companions: list([child]))))
        let attached = try await companion(of: row, in: store)

        XCTAssertEqual(attached.remoteSessionID, child)
        XCTAssertEqual(attached.remoteHost, "buildbox")
        XCTAssertEqual(ZmxLeadBook.shared.states[attached.paneIdentity]?.attachment.claim, false)
        XCTAssertEqual(store.selectedSessionID, selected)
        XCTAssertTrue(row.followedCompanions.contains(child))
        XCTAssertEqual(runner.invocations.count, 1)
    }

    func testTheUsersOwnNewCompanionIsPlacedOnceAndNoCopyAttachesIt() async throws {
        let created = Flag()
        let gate = Gate()
        let runner = RoutedRunner(gate: gate, gatedCall: 2) { argv in
            let line = argv.joined(separator: " ")
            if line.contains("--parent") {
                created.value = true
                return RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"id":"\#(child)","parent":"origin-1"}}"#, stderr: "")
            }
            return Origin.tree(sessions: Origin.session("origin-1") + (created.value ? "," + Origin.session(child, parent: "origin-1") : ""))
        }
        let (server, store, transport) = makeServer(runner)
        let row = try parentRow(in: store)
        let copy = try parentRow(in: store)
        let streams = try [open(row, server: server, transport: transport), open(copy, server: server, transport: transport)]

        let creating = Task {
            await server.createCompanion(row.id.uuidString, options: CompanionOptions(select: true, tint: SidebarTint(color: .red)), window: nil)
        }
        try await waitUntil { gate.reached }
        for stream in streams { stream.send(.companions(list([child]))) }
        await settled(server, rows: [row, copy])
        XCTAssertTrue(store.companions(of: row.id).isEmpty)
        XCTAssertTrue(store.companions(of: copy.id).isEmpty)
        gate.open()
        let reply = await creating.value
        XCTAssertTrue(reply.ok, reply.error ?? "")
        await settled(server, rows: [row, copy])

        let mine = try XCTUnwrap(store.companions(of: row.id).first)
        XCTAssertEqual(store.companions(of: row.id).count, 1)
        XCTAssertTrue(store.companions(of: copy.id).isEmpty)
        XCTAssertEqual(store.selectedSessionID, mine.id)
        XCTAssertEqual(mine.tint, SidebarTint(color: .red))
        XCTAssertEqual(ZmxLeadBook.shared.states[mine.paneIdentity]?.attachment.claim, true)
        XCTAssertTrue(copy.followedCompanions.contains(child))
    }

    // MARK: - fixtures

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition())
    }

    private func makeServer(_ runner: RoutedRunner) -> (ControlServer, AppStore, StreamTransport) {
        let actions = AppActions(library: library)
        let server = ControlServer(library: library, actions: actions, settingsModel: settings,
                                   identity: AppIdentity(version: "9.9.9", commit: "testsha"), remoteRunner: runner,
                                   socketPath: stateDir.appendingPathComponent("control-\(UUID().uuidString).sock").path)
        server.remoteCompanionPause = {}
        let transport = StreamTransport()
        server.remoteTransport = transport
        addTeardownBlock { @MainActor in server.stopRemotePresentations() }
        return (server, library.activeStore!, transport)
    }

    private func parentRow(in store: AppStore, handled: [String] = [], catalogOwned: Bool = false,
                           origin: String = "origin-1", baselined: Bool = true) throws -> Session {
        let workspace = try XCTUnwrap(store.currentWorkspaceID)
        let row = try XCTUnwrap(store.addSession(toWorkspace: workspace, cwd: NSHomeDirectory(), remoteHost: "buildbox",
                                                 remoteSessionID: origin))
        store.bindRemote(RemoteBinding(remoteSessionID: origin, daemonsByLocalPane: [row.paneIdentity: "agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa1"],
                                       presentationVersion: 1,
                                       origin: RemoteBinding.Origin(host: "buildbox", endpoint: endpoint, sessionName: "parent"),
                                       catalogOwned: catalogOwned),
                         forSession: row.id)
        if baselined { store.baselineCompanions(handled, forSession: row.id) }
        return row
    }

    private struct Stream {
        let line: @MainActor (Data) -> Void
        let revision: Counter

        @MainActor func send(_ body: PresentationFrame.Body) {
            revision.value += 1
            line(try! PresentationCodec.encode(PresentationFrame(gen: 1, rev: revision.value, body: body)).dropLast())
        }
    }

    private func open(_ row: Session, server: ControlServer, transport: StreamTransport) throws -> Stream {
        server.startRemotePresentation(for: row)
        let line = try XCTUnwrap(transport.lines.last)
        line(try frame(.hello(PresentationHello(version: 1, kinds: [PresentationHub.companionsKind], mode: .mirror)), rev: 0))
        return Stream(line: line, revision: Counter())
    }

    private func frame(_ body: PresentationFrame.Body, rev: Int) throws -> Data {
        try PresentationCodec.encode(PresentationFrame(gen: 1, rev: rev, body: body)).dropLast()
    }

    private func list(_ ids: [String], kind: PresentationCompanions.Member.Kind = .terminal) -> PresentationCompanions {
        PresentationCompanions(members: ids.map { PresentationCompanions.Member(id: UUID(uuidString: $0)!, kind: kind) })
    }

    private func companion(of row: Session, in store: AppStore) async throws -> Session {
        let deadline = Date().addingTimeInterval(10)
        while store.companions(of: row.id).isEmpty, Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        return try XCTUnwrap(store.companions(of: row.id).first)
    }

    private func settled(_ server: ControlServer, rows: [Session]) async {
        let deadline = Date().addingTimeInterval(10)
        repeat {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(20))
        } while rows.contains(where: { server.companionFollow.rows[$0.id]?.pass != nil }) && Date() < deadline
    }

    private func page(source: PresentationPageSource, persistent: Bool) -> PresentationPage {
        PresentationPage(page: UUID().uuidString, token: "tok", source: source, identity: "app", chromeless: false, javascript: false,
                         navigation: false, browse: false, persistent: persistent, backgroundColor: nil, pane: nil, sizePercent: nil,
                         follow: false)
    }
}

private enum Origin {
    static func pageAttach(_ argv: [String]) -> Bool { argv.joined(separator: " ").contains("page-attach") }

    static func pageRootEntry(companions: [String]) -> String {
        let members = companions.map { #"{"id":"\#($0)","name":"c"}"# }.joined(separator: ",")
        return #"{"id":"\#(pageRoot)","name":"dash","windowID":"w1","windowName":"main","workspaceID":"ws1","workspaceName":"work","#
            + #""cwd":"/srv","panes":[],"content":"page","companions":[\#(members)]}"#
    }

    static func pageReply(parent: String?) -> RemoteCommandResult {
        let parentKey = parent.map { #""parent":"\#($0)","# } ?? ""
        return RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"id":"\#(child)",\#(parentKey)"companionPage":{"#
            + #""page":"5A1E7C2B-3D4F-4E5A-8B6C-7D8E9F0A1B2C","token":"tok-1","source":{"file":{"path":"/srv/report.html","grantRoot":"/srv"}},"#
            + #""identity":"report.html","chromeless":false,"javascript":true,"navigation":false,"browse":false,"#
            + #""persistent":false,"follow":false}}}"#, stderr: "")
    }

    static func session(_ id: String, parent: String? = nil, companions: [String]? = nil) -> String {
        let parentKey = parent.map { #","parent":"\#($0)""# } ?? ""
        let members = companions.map { #","companions":["# + $0.map { #"{"id":"\#($0)","name":"c"}"# }.joined(separator: ",") + "]" } ?? ""
        return #"{"id":"\#(id)","name":"c","windowID":"w1","windowName":"main","workspaceID":"ws1","workspaceName":"work","#
            + #""cwd":"/repo","panes":[{"pane":"left","daemon":"agterm-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa3"}]\#(parentKey)\#(members)}"#
    }

    static func tree(sessions: String, headless: Bool = false) -> RemoteCommandResult {
        RemoteCommandResult(status: 0, stdout: #"{"ok":true,"result":{"remote":{"#
            + #""endpoint":{"executable":"/Applications/agterm.app/zmx","socketDirectory":"/tmp/agterm-zmx-abc"},"#
            + #""presentation":1,"# + (headless ? #""headless":true,"# : "")
            + #""sessions":[\#(sessions)]}}}"#, stderr: "")
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.withLock { flag } }
        set { lock.withLock { flag = newValue } }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int {
        get { lock.withLock { count } }
        set { lock.withLock { count = newValue } }
    }

    func bump() { lock.withLock { count += 1 } }
}

private final class RoutedRunner: RemoteCommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    private let gate: Gate?
    private let gatedCall: Int
    private let answer: @Sendable ([String]) -> RemoteCommandResult

    init(gate: Gate? = nil, gatedCall: Int = 1, _ answer: @escaping @Sendable ([String]) -> RemoteCommandResult) {
        self.gate = gate
        self.gatedCall = gatedCall
        self.answer = answer
    }

    var invocations: [[String]] { lock.withLock { recorded } }

    func run(_ argv: [String], deadline _: TimeInterval) async -> RemoteCommandResult {
        await Task.yield()
        let count = lock.withLock {
            recorded.append(argv)
            return recorded.count
        }
        let reply = answer(argv)
        if count == gatedCall { await gate?.pass() }
        return reply
    }
}

@MainActor
final class StreamTransport: RemotePresentationTransport {
    final class Link: RemotePresentationLink {
        let sent: (Data) -> Void
        init(sent: @escaping (Data) -> Void) { self.sent = sent }
        func send(_ line: Data) { sent(line) }
        func stop() {}
    }

    var lines: [@MainActor (Data) -> Void] = []
    var closes: [@MainActor (String) -> Void] = []
    var hellos: [PresentationHello] = []
    var viewReports: [PresentationViewReport] = []

    func open(_: [String], onLine: @escaping @MainActor (Data) -> Void,
              onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
        lines.append(onLine)
        closes.append(onClose)
        return Link { [weak self] line in
            switch (try? PresentationCodec.decode(line.dropLast()))?.body {
            case .hello(let hello)?: self?.hellos.append(hello)
            case .viewReport(let report)?: self?.viewReports.append(report)
            default: break
            }
        }
    }
}

/// Gate holds the first runner call until opened, after it has taken its reply.
private final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiter: CheckedContinuation<Void, Never>?
    private var arrived = false

    var reached: Bool { lock.withLock { arrived } }

    func pass() async {
        await withCheckedContinuation { continuation in
            let resume = lock.withLock {
                arrived = true
                guard !opened else { return true }
                waiter = continuation
                return false
            }
            if resume { continuation.resume() }
        }
    }

    func open() {
        let continuation = lock.withLock {
            opened = true
            defer { waiter = nil }
            return waiter
        }
        continuation?.resume()
    }
}
