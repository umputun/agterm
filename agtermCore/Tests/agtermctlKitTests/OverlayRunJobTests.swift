import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

@Suite(.serialized)
struct OverlayRunJobTests {
    final class FakeOrigin: @unchecked Sendable {
        let helper: Int32
        let origin: Int32
        private let lock = NSLock()
        private var received: [OverlayJobFrame] = []
        private var finished = false

        init() {
            var pair: [Int32] = [-1, -1]
            socketpair(AF_UNIX, unixStreamType, 0, &pair)
            #if canImport(Darwin)
            var noSigPipe: Int32 = 1
            for fd in pair { setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size)) }
            #endif
            helper = pair[0]
            origin = pair[1]
        }

        func serve(reply: String, context: OverlayLaunchContext?) {
            Thread { [self] in
                _ = readLine()
                write(reply + "\n")
                if let context, let line = try? OverlayJobFrame.context(context).line() {
                    write(String(decoding: line, as: UTF8.self))
                }
                while let line = readLine() {
                    if let frame = try? JSONDecoder().decode(OverlayJobFrame.self, from: line) {
                        lock.withLock { received.append(frame) }
                    }
                }
                lock.withLock { finished = true }
            }.start()
        }

        func send(_ frame: OverlayJobFrame) {
            guard let line = try? frame.line() else { return }
            write(String(decoding: line, as: UTF8.self))
        }

        func frames() async -> [OverlayJobFrame] {
            close(helper)
            let deadline = Date().addingTimeInterval(5)
            while !lock.withLock({ finished }), Date() < deadline { try? await Task.sleep(for: .milliseconds(10)) }
            close(origin)
            return lock.withLock { received }
        }

        private func write(_ text: String) {
            _ = StreamBridge.writeAll(origin, Data(text.utf8))
        }

        private func readLine() -> Data? {
            var line = Data()
            var byte: UInt8 = 0
            while true {
                guard read(origin, &byte, 1) == 1 else { return nil }
                if byte == UInt8(ascii: "\n") { return line }
                line.append(byte)
            }
        }
    }

    static let okReply = #"{"ok":true,"result":{"id":"job"}}"#

    static let base = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]

    func context(_ command: String) -> OverlayLaunchContext {
        OverlayLaunchContext(command: command, cwd: "/tmp", sessionEnvironment: ["AGTERM_ENABLED": "1"])
    }

    func gone(_ pid: pid_t) async -> Bool {
        for _ in 0..<100 {
            if kill(pid, 0) != 0 || zombie(pid) { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    func zombie(_ pid: pid_t) -> Bool {
        #if os(Linux)
        guard let stat = try? String(contentsOfFile: "/proc/\(pid)/stat", encoding: .utf8) else { return false }
        return OverlayJobRunner.statusFields(stat)?.state == "Z"
        #else
        false
        #endif
    }

    func pidFile() -> String {
        (NSTemporaryDirectory() as NSString).appendingPathComponent("agterm-run-job-\(UUID().uuidString).pid")
    }

    func readPID(_ path: String) async -> pid_t? {
        for _ in 0..<100 {
            if let text = try? String(contentsOfFile: path, encoding: .utf8), let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                return pid
            }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    @Test func aProgramExitingThreeReportsThreeAndTheHelperExitsThree() async throws {
        let origin = FakeOrigin()
        origin.serve(reply: Self.okReply, context: context("exit 3"))
        let runner = OverlayJobRunner(socket: origin.helper)

        let status = runner.run(try runner.claim("job"), baseEnvironment: Self.base)

        #expect(status == 3)
        #expect(await origin.frames() == [.started, .exited(3)])
    }

    @Test func aRefusedClaimLaunchesNothing() async {
        let origin = FakeOrigin()
        origin.serve(reply: #"{"ok":false,"error":"job not claimable"}"#, context: nil)
        let runner = OverlayJobRunner(socket: origin.helper)

        #expect(throws: SocketClientError.self) { try runner.claim("job") }
        #expect(await origin.frames().isEmpty)
    }

    @Test func aCancelKillsAProgramThatIgnoresTheFirstSignal() async throws {
        let origin = FakeOrigin()
        origin.serve(reply: Self.okReply, context: context(#"trap "" TERM; sleep 30"#))
        let runner = OverlayJobRunner(socket: origin.helper, grace: 0.3)
        let claimed = try runner.claim("job")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { runner.cancel() }
        let started = Date()

        let status = runner.run(claimed, baseEnvironment: Self.base)

        #expect(status == 128 + SIGKILL)
        #expect(Date().timeIntervalSince(started) < 10)
        let frames = await origin.frames()
        #expect(frames == [.started, .canceled])
    }

    #if canImport(Darwin)
    // regression: a descriptor another thread had not yet marked close-on-exec reached the overlay's program
    @Test func anInheritableHelperDescriptorDoesNotReachTheProgram() async throws {
        let original = open("/dev/null", O_RDONLY | O_CLOEXEC)
        try #require(original >= 0)
        defer { close(original) }
        let inheritable = fcntl(original, F_DUPFD, 202)
        try #require(inheritable >= 0)
        defer { close(inheritable) }
        let origin = FakeOrigin()
        origin.serve(reply: Self.okReply, context: context("test ! -e /dev/fd/\(inheritable)"))
        let runner = OverlayJobRunner(socket: origin.helper)

        #expect(runner.run(try runner.claim("job"), baseEnvironment: Self.base) == 0)
        #expect(await origin.frames() == [.started, .exited(0)])
    }
    #endif

    struct TerminfoCase: Sendable, CustomTestStringConvertible {
        let name: String
        let term: String
        let terminfo: String?
        let bundled: String?
        let expected: String?
        var testDescription: String { name }
    }

    static let terminfoCases: [TerminfoCase] = [
        TerminfoCase(name: "unset is filled", term: "xterm-ghostty", terminfo: nil, bundled: "/b", expected: "/b"),
        TerminfoCase(name: "empty is filled", term: "xterm-ghostty", terminfo: "", bundled: "/b", expected: "/b"),
        TerminfoCase(name: "existing is kept", term: "xterm-ghostty", terminfo: "/mine", bundled: "/b", expected: "/mine"),
        TerminfoCase(name: "other terminal is left alone", term: "xterm-256color", terminfo: nil, bundled: "/b", expected: nil),
        TerminfoCase(name: "no bundled database leaves it unset", term: "xterm-ghostty", terminfo: nil, bundled: nil, expected: nil),
    ]

    @Test(arguments: terminfoCases)
    func theBundledTerminfoBacksAGhosttyTerminal(_ tc: TerminfoCase) {
        var base = Self.base
        base["TERM"] = tc.term
        base["TERMINFO"] = tc.terminfo

        let environment = OverlayJobRunner.terminalEnvironment(base, bundledTerminfo: tc.bundled)

        #expect(environment["TERMINFO"] == tc.expected)
        #expect(environment["TERM"] == tc.term)
        #expect(environment["PATH"] == base["PATH"])
    }

    @Test func theProgramGetsTheHelpersEnvironmentUnderTheContext() async throws {
        let bin = (NSTemporaryDirectory() as NSString).appendingPathComponent("agterm-run-job-bin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: bin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: bin) }
        let tool = (bin as NSString).appendingPathComponent("agterm-fixture-tool")
        try "#!/bin/sh\nexit 0\n".writeExecutable(to: URL(fileURLWithPath: tool))
        let session = UUID()
        let environment = SurfaceEnvironment.session(sessionID: session, windowID: nil, workspaceID: nil,
                                                     socketPath: "/tmp/origin.sock", programVersion: "9.9.9")
        let origin = FakeOrigin()
        origin.serve(reply: Self.okReply, context: OverlayLaunchContext(
            command: #"agterm-fixture-tool && test -n "$HOME" && test "$AGTERM_SESSION_ID" = "\#(session.uuidString)""#,
            cwd: "/tmp", sessionEnvironment: environment))
        let runner = OverlayJobRunner(socket: origin.helper)

        let status = runner.run(try runner.claim("job"), baseEnvironment: ["PATH": "\(bin):/usr/bin:/bin", "HOME": "/Users/x",
                                                                           "AGTERM_SESSION_ID": "stale"])

        #expect(status == 0)
        #expect(await origin.frames() == [.started, .exited(0)])
    }

    @Test func aCancelEndsTheProgramsDescendantsToo() async throws {
        let origin = FakeOrigin()
        let path = pidFile()
        defer { try? FileManager.default.removeItem(atPath: path) }
        origin.serve(reply: Self.okReply, context: context("/bin/sleep 60 & echo $! > \(path); wait"))
        let runner = OverlayJobRunner(socket: origin.helper, grace: 0.3)
        let claimed = try runner.claim("job")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { origin.send(.cancel) }

        _ = runner.run(claimed, baseEnvironment: Self.base)

        let descendant = try #require(await readPID(path))
        #expect(await gone(descendant))
        #expect(await origin.frames() == [.started, .canceled])
    }
}
