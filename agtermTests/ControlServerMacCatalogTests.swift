import Darwin
import XCTest
@testable import agterm
import agtermCore

@MainActor
final class ControlServerMacCatalogTests: XCTestCase {
    private final class Client: @unchecked Sendable {
        let fd: Int32
        private var buffer = Data()

        init?(path: String) {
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
            var wait = timeval(tv_sec: 5, tv_usec: 0)
            setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &wait, socklen_t(MemoryLayout<timeval>.size))
            fd = descriptor
        }

        func send(_ line: String) {
            let payload = Array((line + "\n").utf8)
            _ = payload.withUnsafeBufferPointer { Darwin.write(fd, $0.baseAddress, $0.count) }
        }

        func readLine() -> String? {
            while true {
                if let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                    buffer.removeSubrange(buffer.startIndex...newline)
                    return line
                }
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = read(fd, &chunk, chunk.count)
                guard count > 0 else { return nil }
                buffer.append(contentsOf: chunk[0..<count])
            }
        }

        func frame() -> CatalogFrame? {
            readLine().flatMap { try? CatalogCodec.decode(Data($0.utf8)) }
        }
    }

    private final class Box<T>: @unchecked Sendable { var value: T? }

    private var stateDir: URL!
    private var socketPath: String!
    private var server: ControlServer!
    private var library: WindowLibrary!
    private var clients: [Client] = []

    override func setUp() async throws {
        try await super.setUp()
        stateDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-mac-catalog-tests-\(UUID().uuidString)", isDirectory: true)
        socketPath = "/tmp/agterm-cat-\(UUID().uuidString.prefix(8)).sock"
        library = WindowLibrary(directory: stateDir)
        server = ControlServer(library: library, actions: AppActions(library: library),
                               settingsModel: SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir)),
                               identity: AppIdentity(version: "9.9.9"), launchRestoreMode: .live, socketPath: socketPath)
        server.originLiveActive = { true }
        server.start()
        XCTAssertNotNil(server.boundSocketPath)
    }

    override func tearDown() async throws {
        for client in clients { close(client.fd) }
        clients.removeAll()
        server.stop()
        unlink(socketPath)
        unlink(socketPath + ".lock")
        try? FileManager.default.removeItem(at: stateDir)
        try await super.tearDown()
    }

    private func offMain<T: Sendable>(_ body: @escaping @Sendable () -> T) -> T? {
        let done = expectation(description: "client work finished")
        let box = Box<T>()
        Thread {
            box.value = body()
            done.fulfill()
        }.start()
        wait(for: [done], timeout: 10)
        return box.value
    }

    private func window() throws -> UUID { try XCTUnwrap(library.activeWindowID) }

    private func session() throws -> Session {
        try XCTUnwrap(library.store(for: try window())?.workspaces.first?.sessions.first)
    }

    private func subscribe(window: String) throws -> (Client, [CatalogFrame]) {
        let client = try XCTUnwrap(Client(path: socketPath))
        clients.append(client)
        let hello = String(decoding: try CatalogCodec.encode(.hello(CatalogHello(version: 1, pageRows: true, window: window))), as: UTF8.self)
            .trimmingCharacters(in: .newlines)
        let frames = offMain { () -> (String?, CatalogFrame?, CatalogFrame?) in
            client.send(#"{"cmd":"catalog.subscribe"}"#)
            let reply = client.readLine()
            client.send(hello)
            let first = client.frame()
            return (reply, first, first.flatMap { if case .hello = $0 { client.frame() } else { nil } })
        }
        let (reply, first, second) = try XCTUnwrap(frames)
        XCTAssertTrue(try XCTUnwrap(reply).contains(#""ok":true"#), reply ?? "")
        return (client, [first, second].compactMap { $0 })
    }

    private func request(_ line: String) throws -> ControlResponse {
        let client = try XCTUnwrap(Client(path: socketPath))
        clients.append(client)
        let reply = offMain { () -> String? in
            client.send(line)
            return client.readLine()
        }
        return try JSONDecoder().decode(ControlResponse.self, from: Data(try XCTUnwrap(reply ?? nil).utf8))
    }

    private func rename(_ session: Session, to name: String, opID: String, window: UUID) throws -> ControlResponse {
        try request(#"{"cmd":"session.rename","target":"\#(session.id.uuidString)","args":{"name":"\#(name)","opID":"\#(opID)","#
            + #""epoch":"\#(server.originEpoch)","window":"\#(window.uuidString)"}}"#)
    }

    private func rename(workspace: UUID, to name: String, opID: String, window: UUID) throws -> ControlResponse {
        try request(#"{"cmd":"workspace.rename","target":"\#(workspace.uuidString)","args":{"name":"\#(name)","opID":"\#(opID)","#
            + #""epoch":"\#(server.originEpoch)","window":"\#(window.uuidString)"}}"#)
    }

    private func workspace(in window: UUID) throws -> Workspace {
        try XCTUnwrap(library.store(for: window)?.workspaces.first)
    }

    func testPageEventsSkipTheCatalogPaneScan() throws {
        let id = try window()
        _ = try subscribe(window: id.uuidString)
        server.originSignatures[id] = nil
        server.originEvent(ControlEvent(seq: 1, ts: 0, kind: .page, window: id.uuidString))
        XCTAssertNil(server.originSignatures[id])
        server.originEvent(ControlEvent(seq: 2, ts: 0, kind: .treeChanged, window: id.uuidString))
        XCTAssertNotNil(server.originSignatures[id])
    }

    func testAHelloForAWindowGetsItsCatalogAndARowOnceItsPaneRuns() throws {
        let window = try window()
        let session = try session()

        let (client, frames) = try subscribe(window: window.uuidString)

        guard frames.count == 2, case .hello = frames[0], case .snapshot(let snapshot) = frames[1] else {
            return XCTFail("expected hello then a snapshot, got \(frames)")
        }
        XCTAssertEqual(snapshot.catalogID, window)
        XCTAssertEqual(snapshot.workspaces.flatMap(\.sessions).count, 0, "a pane not running yet is not listed")
        XCTAssertEqual(server.buildWindowList().first { $0.id == window.uuidString }?.catalogViewers, 1)
        XCTAssertEqual(try server.buildTree(in: XCTUnwrap(library.store(for: window))).catalogViewers, 1)

        server.originCatalogs[window]?.projection.evidence = CatalogPaneEvidence(running: [session.paneIdentity])

        let delta = offMain { client.frame() } ?? nil
        guard case .delta(_, _, .sessionAdded(let added, _, _))? = delta else { return XCTFail("expected the row, got \(String(describing: delta))") }
        XCTAssertEqual(added.id, session.id)
    }

    private func windows(on client: Client, until done: @escaping @Sendable ([CatalogWindowEntry]) -> Bool) -> [CatalogWindowEntry]? {
        offMain { () -> [CatalogWindowEntry]? in
            while let frame = client.frame() {
                if case .windows(let entries) = frame, done(entries) { return entries }
            }
            return nil
        } ?? nil
    }

    private func operation(_ cmd: String, target: String? = nil, args: String = "", opID: String, window: UUID) throws -> ControlResponse {
        let targetField = target.map { #""target":"\#($0)","# } ?? ""
        return try request(#"{"cmd":"\#(cmd)",\#(targetField)"args":{\#(args)"opID":"\#(opID)","#
            + #""epoch":"\#(server.originEpoch)","window":"\#(window.uuidString)"}}"#)
    }

    func testUndoAndRecentClosedFromAnotherMacLeaveTheOriginSelectionAlone() throws {
        let window = try window()
        let store = try XCTUnwrap(library.store(for: window))
        let kept = try session()
        let workspace = try workspace(in: window)
        let undone = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        let reopened = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        store.setSplitVisibility(reopened.id, shown: true)
        store.setSplitVisibility(reopened.id, shown: false)
        store.selectSession(kept.id)
        var selections: [String?] = []
        let hooks = library.onControlEvent
        defer { library.onControlEvent = hooks }
        library.onControlEvent = { event in
            hooks?(event)
            if event.kind == .sessionSelected { selections.append(event.session) }
        }

        let closed = try operation("session.close", target: undone.id.uuidString, args: #""undoable":true,"#, opID: "op-1", window: window)
        let undoID = try XCTUnwrap(closed.result?.undoID, closed.error ?? "")
        XCTAssertTrue(try operation("session.undo", target: undoID, opID: "op-2", window: window).ok)
        let hard = try operation("session.close", target: reopened.id.uuidString, opID: "op-3", window: window)
        let recentID = try XCTUnwrap(hard.result?.recentID, hard.error ?? "")
        XCTAssertTrue(try operation("recent.open", target: recentID, args: #""attachPending":true,"#, opID: "op-4", window: window).ok)

        XCTAssertNotNil(store.session(withID: undone.id))
        let row = try XCTUnwrap(store.session(withID: reopened.id))
        XCTAssertNotNil(row.hiddenSplitToStart)
        XCTAssertEqual(row.hiddenSplitToStart, row.splitPaneIdentity)
        XCTAssertFalse(row.isSplit)
        XCTAssertEqual(store.selectedSessionID, kept.id)
        XCTAssertEqual(selections, [])
    }

    func testASplitFromAnotherMacLeavesTheOriginsPaneFocus() throws {
        let window = try window()
        let store = try XCTUnwrap(library.store(for: window))
        let session = try session()
        store.selectSession(session.id)

        let response = try operation("session.split", target: session.id.uuidString, args: #""mode":"on","#, opID: "op-1", window: window)

        XCTAssertTrue(response.ok, response.error ?? "")
        XCTAssertTrue(session.isSplit)
        XCTAssertFalse(session.splitFocused)
    }

    func testASubscribeWhosePaneReadFailsIsRefusedForARetry() async throws {
        let other = WindowLibrary(directory: stateDir.appendingPathComponent("other", isDirectory: true))
        let path = "/tmp/agterm-cat-\(UUID().uuidString.prefix(8)).sock"
        let failing = ControlServer(library: other, actions: AppActions(library: other),
                                    settingsModel: SettingsModel(library: other, settingsStore: SettingsStore(directory: stateDir)),
                                    identity: AppIdentity(version: "9.9.9"),
                                    zmxClient: ZmxClient(executablePath: stateDir.appendingPathComponent("no-zmx").path,
                                                         socketDirectory: stateDir.path),
                                    socketPath: path)
        failing.originLiveActive = { true }
        defer { unlink(path + ".lock") }

        let response = await failing.catalogSubscribe()

        XCTAssertFalse(response.ok)
        XCTAssertEqual(response.error, "\(failing.originHostName) could not list its sessions")
        XCTAssertNil(failing.originEvidence)
    }
}
