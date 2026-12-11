import AppKit
import Darwin
import XCTest
@testable import agterm
import agtermCore
import AgtermResponsibility

@MainActor
final class ControlServerLiveResetTests: XCTestCase {
    private var stateDir: URL!
    private var library: WindowLibrary!
    private var settingsModel: SettingsModel!
    private var socketPath: String!
    private var server: ControlServer?

    override func setUp() async throws {
        try await super.setUp()
        await MainActor.run {
            stateDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("agterm-live-reset-tests-\(UUID().uuidString)", isDirectory: true)
            library = WindowLibrary(directory: stateDir)
            settingsModel = SettingsModel(library: library, settingsStore: SettingsStore(directory: stateDir))
            socketPath = "/tmp/agterm-lr-\(UUID().uuidString.prefix(8)).sock"
        }
    }

    override func tearDown() async throws {
        await MainActor.run {
            server?.stop()
            server = nil
            unlink(socketPath)
            unlink(socketPath + ".lock")
            settingsModel = nil
            library = nil
            try? FileManager.default.removeItem(at: stateDir)
        }
        try await super.tearDown()
    }

    private static let orphanProbe = LiveAttributionProbe(responsible: { .live($0) }, hosts: { _ in .init() }, appPID: 300)

    private func makeCoordinator(active: RestoreMode = .live, configured: RestoreMode = .live) -> LiveResetCoordinator {
        XCTAssertTrue(settingsModel.setRestoreMode(configured))
        return LiveResetCoordinator(settingsModel: settingsModel, selection: { nil }, activeMode: { active }, terminate: {})
    }

    private func makeServer(liveReset: LiveResetCoordinator, runner: @escaping ZmxClient.Runner,
                            probe: LiveAttributionProbe = orphanProbe,
                            outdatedBefore: Date? = nil,
                            remoteRunner: (any RemoteCommandRunner)? = nil,
                            responseWriter: @escaping ControlServer.ResponseWriter = ControlServer.writeResponse) -> ControlServer {
        let client = ZmxClient(executablePath: "/tmp/zmx", socketDirectory: "/tmp/zmx-dir", runner: runner)
        let resolver = ZmxForegroundResolver(leaderProvider: { [:] }, leaderProbe: { .foreground($0) })
        let server = ControlServer(library: library, actions: AppActions(library: library), settingsModel: settingsModel,
                                   identity: AppIdentity(version: "test", commit: "test"), zmxForegroundResolver: resolver,
                                   zmxClient: client, zmxOutdatedBefore: outdatedBefore, liveAttributionProbe: probe,
                                   remoteRunner: remoteRunner,
                                   socketPath: socketPath, responseWriter: responseWriter)
        liveReset.selection = { [weak server] in server?.liveResetSelection() }
        server.liveReset = liveReset
        self.server = server
        return server
    }

    private func addOrphanedSession() throws -> (session: Session, rows: String) {
        let store = try XCTUnwrap(library.activeStore)
        let workspace = try XCTUnwrap(store.workspaces.first)
        let session = try XCTUnwrap(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        return (session, "name=\(ZmxSupport.daemonName(for: session.paneIdentity))\tpid=200\tclients=0")
    }

    func testResetRefusedOnIncompleteInventory() throws {
        let fixture = try addOrphanedSession()
        let windows = stateDir.appendingPathComponent("windows")
        try? FileManager.default.removeItem(at: windows)
        try "not a directory".write(to: windows, atomically: true, encoding: .utf8)
        let liveReset = makeCoordinator()

        let response = makeServer(liveReset: liveReset, runner: { _ in fixture.rows }).resetLiveSessions()

        XCTAssertEqual(response.error, LiveResetCoordinator.Refusal.inventoryIncomplete.message)
        XCTAssertNil(liveReset.pending)
    }

    private func sendTask(_ request: ControlRequest) -> Task<ControlResponse?, Never> {
        Self.detachedRoundTrip(request, at: socketPath)
    }

    nonisolated private static func detachedRoundTrip(_ request: ControlRequest, at path: String) -> Task<ControlResponse?, Never> {
        Task.detached { [request, path] in roundTrip(request, at: path) }
    }

    nonisolated private static func roundTrip(_ request: ControlRequest, at path: String) -> ControlResponse? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: addr.sun_path)
        withUnsafeMutablePointer(to: &addr.sun_path) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { chars in
                _ = strlcpy(chars, path, capacity)
            }
        }
        let connected = withUnsafePointer(to: &addr) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 }
        }
        guard connected, var payload = try? JSONEncoder().encode(request) else { return nil }
        payload.append(UInt8(ascii: "\n"))
        let written = payload.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard written == payload.count else { return nil }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = buffer.withUnsafeMutableBufferPointer { Darwin.read(fd, $0.baseAddress, $0.count) }
            guard count > 0 else { break }
            data.append(contentsOf: buffer[0..<count])
            if data.last == UInt8(ascii: "\n") { break }
        }
        return try? JSONDecoder().decode(ControlResponse.self, from: data)
    }

    private final class TerminationLog {
        var count = 0
    }

    private func expectTermination(of liveReset: LiveResetCoordinator) -> (expectation: XCTestExpectation, log: TerminationLog) {
        let expectation = expectation(description: "terminate")
        let log = TerminationLog()
        liveReset.terminate = { log.count += 1; expectation.fulfill() }
        return (expectation, log)
    }

    func testTerminationWaitsForReplyWrite() async throws {
        let fixture = try addOrphanedSession()
        let liveReset = makeCoordinator()
        let terminated = expectTermination(of: liveReset)
        let gate = DispatchSemaphore(value: 0)
        defer { gate.signal() }
        let writerEntered = expectation(description: "reset writer held")
        makeServer(liveReset: liveReset, runner: { _ in fixture.rows }, responseWriter: { conn, response in
            if response.result?.liveReset != nil {
                writerEntered.fulfill()
                gate.wait()
            }
            return ControlServer.writeResponse(conn, response)
        }).start()

        let reply = sendTask(ControlRequest(cmd: .zmxReset, args: ControlArgs(force: true)))
        await fulfillment(of: [writerEntered], timeout: 2)
        XCTAssertEqual(terminated.log.count, 0, "the quit must wait for the reply frame")
        gate.signal()
        let replied = await reply.value
        let response = try XCTUnwrap(replied)

        XCTAssertTrue(response.ok)
        await fulfillment(of: [terminated.expectation], timeout: 2)
        XCTAssertEqual(terminated.log.count, 1)
    }

    private static let lastOutcome = LiveReset.Outcome(
        panes: LiveReset.PaneCounts(confirmed: 2, killed: 1, gone: 0, skipped: 1), unconfirmed: [],
        sessions: LiveReset.SessionCounts(affected: 2, reset: 1, partial: 1, unconfirmed: 0), inventoryFailed: false)
}
