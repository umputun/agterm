import ArgumentParser
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct SocketClientTests {
    // a `session.text --all` payload exceeds the old 1 MiB read cap; it must round-trip, not fail.
    @Test func roundTripLargeResponse() throws {
        let big = String(repeating: "scrollback line\n", count: 200_000) // ~3 MiB, well over 1 MiB
        let server = StubServer(response: ControlResponse(ok: true, result: ControlResult(text: big)))
        try server.start()
        defer { server.stop() }

        let client = SocketClient(path: server.path)
        let reply = try client.send(ControlRequest(cmd: .sessionText, target: "active"))

        #expect(reply.response.ok)
        #expect(reply.response.result?.text == big)
    }

    // the server hangs up mid-request when it rejects an oversized line; without SO_NOSIGPIPE the
    // client's next write raises the default-fatal SIGPIPE and the process dies with no output.
    @Test func writeToHungUpPeerThrowsInsteadOfDying() throws {
        let server = HangUpStubServer()
        try server.start()
        defer { server.stop() }
        // under the request cap but far over the socket buffer, so writeAll is mid-write when the close lands
        let payload = String(repeating: "x", count: 900_000)
        let client = SocketClient(path: server.path)

        do {
            _ = try client.send(ControlRequest(cmd: .sessionType, target: "active", args: ControlArgs(text: payload)))
            Issue.record("expected the write to a hung-up peer to fail")
        } catch let error as SocketClientError {
            #expect(error.description.hasPrefix("write failed"))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
    }

    @Test func runEchoesNewIdForCreateCommand() throws {
        let server = StubServer(response: ControlResponse(ok: true, result: ControlResult(id: "9f3c")))
        try server.start()
        defer { server.stop() }

        let run = try runCLI(["session", "new", "--socket", server.path])
        #expect(run.status == 0)
        #expect(run.out == Data("9f3c\n".utf8))
    }

    @Test(arguments: [
        (["session", "close", "--terminate", "--target", "s1"], Command.sessionTerminate, "terminate"),
        (["zmx", "kill", "--target", "s1", "--pane", "left", "--pane-id", "tok", "--force"], .zmxKillPane, "a pinned pane kill"),
    ])
    func anAppTooOldForTerminateOrAPinnedKillIsNamed(argv: [String], command: Command, what: String) throws {
        let decodeError = "invalid request: Cannot initialize Command from invalid String value \(command.rawValue)"
        let server = StubServer(response: ControlResponse(ok: false, error: decodeError))
        try server.start()
        defer { server.stop() }

        let run = try runCLI(argv + ["--socket", server.path])

        #expect(run.status == 1)
        #expect(run.out.isEmpty)
        #expect(String(decoding: run.err, as: UTF8.self) == "error: the running app is too old for \(what)\n")
        #expect(server.received?.cmd == command)
    }

    @Test func runQuietsIdForNonCreateCommand() throws {
        let server = StubServer(response: ControlResponse(ok: true, result: ControlResult(id: "9f3c")))
        try server.start()
        defer { server.stop() }

        let run = try runCLI(["tree", "--socket", server.path])
        #expect(run.status == 0)
        #expect(run.out == Data("ok\n".utf8))
    }

    // a separate process: redirecting this one's stdout or stderr also catches what parallel suites print
    private func runCLI(_ args: [String]) throws -> (status: Int32, out: Data, err: Data) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent(".build/debug/agtermctl")
        process.arguments = args
        let out = Pipe(), err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let clock = ContinuousClock(), started = clock.now
        while process.isRunning, clock.now - started < .seconds(10) { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning {
            Issue.record("agtermctl \(args) did not exit within 10 s")
            kill(process.processIdentifier, SIGKILL)
            process.waitUntilExit()
        }
        return (process.terminationStatus, out.fileHandleForReading.readDataToEndOfFile(),
                err.fileHandleForReading.readDataToEndOfFile())
    }

    @Test func runThrowsExitCodeFailureOnErrorResponse() throws {
        let server = StubServer(response: ControlResponse(ok: false, error: "boom"))
        try server.start()
        defer { server.stop() }

        let command = try Tree.parse(["--socket", server.path, "--json"])
        #expect(throws: ExitCode.failure) { try command.run() }
    }

    @Test func checkedCloseDoesNotFallBackAfterAnUnknownCommandError() throws {
        let server = ScriptedStubServer { request in
            #expect(request.cmd == .sessionCloseChecked)
            let message = "invalid request: Cannot initialize Command from invalid String value session.close.checked"
            return ControlResponse(ok: false, error: message)
        }
        try server.start()
        defer { server.stop() }

        let command = try Session.Close.parse(["--target", UUID().uuidString, "--window", UUID().uuidString, "--expect-companions", "", "--socket", server.path])
        #expect(throws: ExitCode.failure) { try command.run() }
    }

    // drives the real run() against a scripted multi-connection server: open, poll, exit with the status.
    @Test func blockPollsResultThenExitsWithStatus() throws {
        let script = OverlayResultScript(stillRunningTimes: 1,
                                         finalResult: ControlResponse(ok: true, result: ControlResult(id: "abc", exitCode: 7)))
        let server = ScriptedStubServer(responder: script.respond)
        try server.start()
        defer { server.stop() }

        let command = try Session.Overlay.Open.parse(["echo", "--block", "--socket", server.path])
        do {
            try command.run()
            Issue.record("expected --block to exit with the program's status")
        } catch let code as ExitCode {
            #expect(code.rawValue == 7)
        }
    }

    // an ok result with no exitCode is a protocol violation → --block fails, never exits 0.
    @Test func blockFailsWhenResultMissingExitCode() throws {
        let script = OverlayResultScript(stillRunningTimes: 0,
                                         finalResult: ControlResponse(ok: true, result: ControlResult(id: "abc")))
        let server = ScriptedStubServer(responder: script.respond)
        try server.start()
        defer { server.stop() }

        let command = try Session.Overlay.Open.parse(["echo", "--block", "--socket", server.path])
        #expect(throws: ExitCode.failure) { try command.run() }
    }

    @Test(arguments: [
        (ControlPickOutcome.pending, Int32(1)),
        (.picked, Int32(0)),
        (.custom, Int32(0)),
        (.cancelled, Int32(2))
    ])
    func pickExitCodeMapsEveryOutcome(_ outcome: ControlPickOutcome, _ expected: Int32) {
        #expect(SocketClient.pickExitCode(for: outcome).rawValue == expected)
    }

    @Test func pickBlockCancelsThePickerItCanNoLongerWaitOn() throws {
        let command = try Pick.Open.parse([])
        var sent: [ControlRequest] = []
        // ok, but with no pick payload: the server still holds the picker, so it must be dismissed.
        let malformedPoll: (ControlRequest) throws -> SocketReply = { request in
            sent.append(request)
            return request.cmd == .pickOpen
                ? SocketReply(ControlResponse(ok: true, result: ControlResult(id: "pick-1")))
                : SocketReply(ControlResponse(ok: true))
        }

        #expect(throws: ExitCode.failure) {
            try command.execute(input: Data("One\n".utf8), send: malformedPoll,
                                sleep: { _ in }, output: { _ in }, errorOutput: { _ in })
        }
        #expect(sent.map(\.cmd) == [.pickOpen, .pickResult, .pickCancel],
                "a poll that cannot continue must dismiss the picker it opened")
        #expect(sent.last?.target == "pick-1")

        sent.removeAll()
        #expect(throws: ExitCode.failure) {
            try command.execute(
                input: Data("One\n".utf8),
                send: { request in
                    guard request.cmd != .pickCancel else { throw SocketClientError("socket gone") }
                    return try malformedPoll(request)
                },
                sleep: { _ in }, output: { _ in }, errorOutput: { _ in }
            )
        }
        #expect(sent.map(\.cmd) == [.pickOpen, .pickResult],
                "a failing cancel is best effort and must not replace the poll failure")
    }

    /// Fields this build does not model, at both levels, plus spelling the encoder would never produce:
    /// boundary and separator spaces, a `\u0020` escape, and a decomposed `é`, which `String ==` would
    /// equate with the precomposed form. #625: a re-encode drops the fields and rewrites the rest.
    private static let unmodeledLine = " {\"ok\": true, \"result\": {\"tree\": {\"idleMs\": 1, \"sidebarMode\": \"tree\", \"workspaces\": []}, "
        + "\"futureField\": {\"a\": 1}}, \"warning\": \"deprecated\\u0020flag e\u{0301}\"} "

    @Test(arguments: [["tree", "--json"], ["call", "tree"], ["call", "catalog.subscribe"]])
    func jsonPrintsTheServerLineUnchanged(argv: [String]) throws {
        let server = StubServer(line: Data(Self.unmodeledLine.utf8))
        try server.start()
        defer { server.stop() }

        let run = try runCLI(argv + ["--socket", server.path])
        #expect(run.status == 0)
        #expect(run.out == Data((Self.unmodeledLine + "\n").utf8))
    }

    #if canImport(Darwin)
    @Test func refusedConnectWithAHeldOwnershipLockReportsThePresentOwner() throws {
        let socket = try RefusedSocket()
        defer { socket.stop() }
        let lock = try socket.holdOwnershipLock()
        defer { close(lock) }

        let error = try #require(throws: SocketClientError.self) { _ = try SocketClient(path: socket.path).connect() }
        #expect(error.description.contains("the socket owner is present but not accepting connections"))
        #expect(error.description.contains("Connection refused"))
    }
    #endif

    @Test func probingTheOwnershipLockLeavesItAcquirable() throws {
        let socket = try RefusedSocket()
        defer { socket.stop() }
        close(try socket.holdOwnershipLock(hold: false))

        _ = try? SocketClient(path: socket.path).connect()

        let owner = open(ControlResolve.ownershipLockPath(forSocket: socket.path), O_CREAT | O_RDWR, 0o600)
        defer { close(owner) }
        #expect(flock(owner, LOCK_EX | LOCK_NB) == 0)
    }
}

private final class RefusedSocket {
    let path: String
    private let fd: Int32

    init() throws {
        path = NSTemporaryDirectory() + "agterm-refused-\(UUID().uuidString.prefix(8)).sock"
        fd = socket(AF_UNIX, unixStreamType, 0)
        guard fd >= 0 else { throw SocketClientError("refused socket() failed") }
        unlink(path)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = path.utf8CString
        withUnsafeMutablePointer(to: &addr.sun_path) { dst in
            dst.withMemoryRebound(to: CChar.self, capacity: bytes.count) { buf in
                bytes.withUnsafeBufferPointer { src in buf.update(from: src.baseAddress!, count: src.count) }
            }
        }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            throw SocketClientError("refused bind() failed: \(String(cString: strerror(errno)))")
        }
    }

    func holdOwnershipLock(hold: Bool = true) throws -> Int32 {
        let lockFD = open(ControlResolve.ownershipLockPath(forSocket: path), O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard lockFD >= 0 else { throw SocketClientError("lock open() failed") }
        guard hold else { return lockFD }
        guard flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            close(lockFD)
            throw SocketClientError("lock flock() failed")
        }
        return lockFD
    }

    func stop() {
        close(fd)
        unlink(path)
        unlink(ControlResolve.ownershipLockPath(forSocket: path))
    }
}

/// A `SocketReply` for a fake `send`, carrying the response's own encoding as the line it arrived as.
extension SocketReply {
    init(_ response: ControlResponse) {
        self.init(response: response, raw: try! JSONEncoder().encode(response)) // swiftlint:disable:this force_try
    }
}

/// An in-process unix-socket server for the round-trip tests: binds a short temp path, accepts one
/// connection, reads the request line, records it, and writes back a canned `ControlResponse`.
final class StubServer: @unchecked Sendable {
    let path: String
    private let canned: Data?
    private var listenFD: Int32 = -1
    private let queue = DispatchQueue(label: "stub.server")
    private let finished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stopped = false
    private(set) var received: ControlRequest?

    /// Answers with `line` exactly, so a test can send bytes no encoder would produce.
    init(line: Data) {
        self.canned = line
        self.path = NSTemporaryDirectory() + "agterm-stub-\(UUID().uuidString.prefix(8)).sock"
    }

    convenience init(response: ControlResponse) {
        self.init(line: try! JSONEncoder().encode(response)) // swiftlint:disable:this force_try
    }

    init() {
        self.canned = nil
        self.path = NSTemporaryDirectory() + "agterm-stub-\(UUID().uuidString.prefix(8)).sock"
    }

    func start() throws {
        let fd = systemSocket()
        guard fd >= 0 else { throw SocketClientError("stub socket() failed") }
        unlink(path)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = path.utf8CString
        withUnsafeMutablePointer(to: &addr.sun_path) { dst in
            dst.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { buf in
                pathBytes.withUnsafeBufferPointer { src in buf.update(from: src.baseAddress!, count: src.count) }
            }
        }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            throw SocketClientError("stub bind failed: \(String(cString: strerror(errno)))")
        }
        guard listen(fd, 1) == 0 else {
            close(fd)
            throw SocketClientError("stub listen failed")
        }
        listenFD = fd
        queue.async { [self] in accept(fd); finished.signal() }
    }

    private func accept(_ fd: Int32) {
        let conn = systemAccept(fd)
        lock.lock(); let done = stopped; lock.unlock()
        // stop() woke this accept only to join it — don't serve a request on a stopping server.
        if done { if conn >= 0 { close(conn) }; return }
        guard conn >= 0 else { return }
        defer { close(conn) }

        var buffer = Data()
        var byte: UInt8 = 0
        var complete = false
        while true {
            let n = read(conn, &byte, 1)
            if n <= 0 { break }
            if byte == UInt8(ascii: "\n") { complete = true; break }
            buffer.append(byte)
        }
        received = try? JSONDecoder().decode(ControlRequest.self, from: buffer)
        // a request cut off before its newline means the client hung up, so nobody reads a reply
        guard complete, let canned else { return }

        var data = canned
        data.append(UInt8(ascii: "\n"))
        data.withUnsafeBytes { raw in
            var offset = 0
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            while offset < data.count {
                let written = UnixSocket.write(conn, base + offset, data.count - offset)
                if written <= 0 { break }
                offset += written
            }
        }
    }

    func stop() {
        guard listenFD >= 0 else { unlink(path); return }
        lock.lock(); stopped = true; lock.unlock()
        wakeAccept(path)                        // unblock a pending accept() so the loop observes `stopped`
        _ = finished.wait(timeout: .now() + 2)  // join the accept loop before freeing the fd
        close(listenFD); listenFD = -1
        unlink(path)
    }
}

/// A server that accepts one connection and closes it immediately without reading the request — the
/// shape of the real server rejecting an oversized line. A client mid-write on that connection gets
/// EPIPE, which is the SIGPIPE hazard `SO_NOSIGPIPE` exists to defuse.
private final class HangUpStubServer: @unchecked Sendable {
    let path: String
    private var listenFD: Int32 = -1
    private let queue = DispatchQueue(label: "hangup.stub.server")
    private let finished = DispatchSemaphore(value: 0)

    init() {
        self.path = NSTemporaryDirectory() + "agterm-hangup-\(UUID().uuidString.prefix(8)).sock"
    }

    func start() throws {
        let fd = systemSocket()
        guard fd >= 0 else { throw SocketClientError("stub socket() failed") }
        unlink(path)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = path.utf8CString
        withUnsafeMutablePointer(to: &addr.sun_path) { dst in
            dst.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { buf in
                pathBytes.withUnsafeBufferPointer { src in buf.update(from: src.baseAddress!, count: src.count) }
            }
        }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            throw SocketClientError("stub bind failed: \(String(cString: strerror(errno)))")
        }
        guard listen(fd, 1) == 0 else {
            close(fd)
            throw SocketClientError("stub listen failed")
        }
        listenFD = fd
        queue.async { [self] in
            let conn = systemAccept(fd)
            if conn >= 0 { close(conn) }
            finished.signal()
        }
    }

    func stop() {
        guard listenFD >= 0 else { unlink(path); return }
        wakeAccept(path)                        // unblock a still-pending accept() so it can finish
        _ = finished.wait(timeout: .now() + 2)  // join the accept before freeing the fd
        close(listenFD); listenFD = -1
        unlink(path)
    }
}

/// Connect once to `path` and immediately close, to wake a stub server's blocked `accept()` so its
/// background loop can observe `stopped` and exit. Best-effort — a failed connect is ignored. Shared by
/// both stub servers so `stop()` can JOIN the accept loop before the listen fd is closed, which is what
/// keeps a lingering loop from serving the next server's client on a reused fd number.
private func wakeAccept(_ path: String) {
    let fd = systemSocket()
    guard fd >= 0 else { return }
    defer { close(fd) }
    var addr = sockaddr_un()
    addr.sun_family = sa_family_t(AF_UNIX)
    let pathBytes = path.utf8CString
    withUnsafeMutablePointer(to: &addr.sun_path) { dst in
        dst.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { buf in
            pathBytes.withUnsafeBufferPointer { src in buf.update(from: src.baseAddress!, count: src.count) }
        }
    }
    _ = withUnsafePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
            systemConnect(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
        }
    }
}

/// A multi-connection unix-socket server: accepts connections in a loop until `stop()`, answering each
/// request via `responder`. Used to drive the `--block` flow, which makes several round trips (open,
/// then one connection per `session.overlay.result` poll).
private final class ScriptedStubServer: @unchecked Sendable {
    let path: String
    private let responder: @Sendable (ControlRequest) -> ControlResponse
    private var listenFD: Int32 = -1
    private let queue = DispatchQueue(label: "scripted.stub.server")
    private let finished = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var stopped = false

    init(responder: @escaping @Sendable (ControlRequest) -> ControlResponse) {
        self.responder = responder
        self.path = NSTemporaryDirectory() + "agterm-scripted-\(UUID().uuidString.prefix(8)).sock"
    }

    func start() throws {
        let fd = systemSocket()
        guard fd >= 0 else { throw SocketClientError("scripted socket() failed") }
        unlink(path)

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let pathBytes = path.utf8CString
        withUnsafeMutablePointer(to: &addr.sun_path) { dst in
            dst.withMemoryRebound(to: CChar.self, capacity: pathBytes.count) { buf in
                pathBytes.withUnsafeBufferPointer { src in buf.update(from: src.baseAddress!, count: src.count) }
            }
        }
        let bound = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                bind(fd, sa, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else {
            close(fd)
            throw SocketClientError("scripted bind failed: \(String(cString: strerror(errno)))")
        }
        guard listen(fd, 4) == 0 else {
            close(fd)
            throw SocketClientError("scripted listen failed")
        }
        listenFD = fd
        queue.async { [self] in acceptLoop(fd); finished.signal() }
    }

    private func acceptLoop(_ fd: Int32) {
        while true {
            let conn = systemAccept(fd)
            lock.lock(); let done = stopped; lock.unlock()
            // stop() flips `stopped` then self-connects to wake this accept; observing it here is what
            // lets the loop exit (and be joined) before the fd is closed, so it can never run accept on a
            // number the next server has reused.
            if done { if conn >= 0 { close(conn) }; return }
            if conn < 0 { return }
            handle(conn)
            close(conn)
        }
    }

    private func handle(_ conn: Int32) {
        var buffer = Data()
        var byte: UInt8 = 0
        while true {
            let n = read(conn, &byte, 1)
            if n <= 0 { return }
            if byte == UInt8(ascii: "\n") { break }
            buffer.append(byte)
        }
        guard let request = try? JSONDecoder().decode(ControlRequest.self, from: buffer) else { return }
        guard var data = try? JSONEncoder().encode(responder(request)) else { return }
        data.append(UInt8(ascii: "\n"))
        data.withUnsafeBytes { raw in
            var offset = 0
            let base = raw.bindMemory(to: UInt8.self).baseAddress!
            while offset < data.count {
                let written = UnixSocket.write(conn, base + offset, data.count - offset)
                if written <= 0 { break }
                offset += written
            }
        }
    }

    func stop() {
        guard listenFD >= 0 else { unlink(path); return }
        lock.lock(); stopped = true; lock.unlock()
        wakeAccept(path)                        // unblock a pending accept() so the loop observes `stopped`
        _ = finished.wait(timeout: .now() + 2)  // join the accept loop before freeing the fd
        close(listenFD); listenFD = -1
        unlink(path)
    }
}

#if canImport(Darwin)
let unixStreamType = SOCK_STREAM
#else
let unixStreamType = Int32(SOCK_STREAM.rawValue)
#endif

private func systemSocket() -> Int32 {
    socket(AF_UNIX, unixStreamType, 0)
}

private func systemAccept(_ fd: Int32) -> Int32 {
    #if canImport(Darwin)
    return Darwin.accept(fd, nil, nil)
    #else
    return Glibc.accept(fd, nil, nil)
    #endif
}

private func systemConnect(_ fd: Int32, _ addr: UnsafePointer<sockaddr>, _ len: socklen_t) -> Int32 {
    #if canImport(Darwin)
    return Darwin.connect(fd, addr, len)
    #else
    return Glibc.connect(fd, addr, len)
    #endif
}

/// Scripts the `--block` round trips: `session.overlay.open` returns a fixed id; `session.overlay.result`
/// errors `stillRunning` for the first `stillRunningTimes` calls, then returns `finalResult`.
private final class OverlayResultScript: @unchecked Sendable {
    private let lock = NSLock()
    private var resultCalls = 0
    private let stillRunningTimes: Int
    private let finalResult: ControlResponse

    init(stillRunningTimes: Int, finalResult: ControlResponse) {
        self.stillRunningTimes = stillRunningTimes
        self.finalResult = finalResult
    }

    func respond(_ request: ControlRequest) -> ControlResponse {
        switch request.cmd {
        case .sessionOverlayOpen:
            return ControlResponse(ok: true, result: ControlResult(id: "abc"))
        case .sessionOverlayResult:
            lock.lock(); resultCalls += 1; let n = resultCalls; lock.unlock()
            return n <= stillRunningTimes
                ? ControlResponse(ok: false, error: OverlayResultError.stillRunning)
                : finalResult
        default:
            return ControlResponse(ok: false, error: "unexpected cmd \(request.cmd)")
        }
    }

}
