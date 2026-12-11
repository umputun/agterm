import Darwin
import Foundation
import Testing
@testable import SessionHostRuntime

struct SessionHostTrampolineTests {
    private static let probe = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent(".build/debug/session-host-pty-probe").path

    @Test func blockedAndIgnoredSignalsAreResetBeforeExec() throws {
        var blocked = sigset_t()
        sigemptyset(&blocked)
        sigaddset(&blocked, SIGTERM)
        sigaddset(&blocked, SIGHUP)
        var previousMask = sigset_t()
        #expect(pthread_sigmask(SIG_BLOCK, &blocked, &previousMask) == 0)
        // USR2, not TERM: a disposition is process-wide, and concurrent tests end their children with SIGTERM
        let previousHandler = signal(SIGUSR2, SIG_IGN)
        let spawned = Result(catching: { try PTYProcess.spawn(argv: [Self.probe, "signals"], env: [:], cwd: "/tmp", rows: 24, cols: 80) })
        signal(SIGUSR2, previousHandler)
        pthread_sigmask(SIG_SETMASK, &previousMask, nil)
        let result = try collect(try spawned.get())
        #expect(result.output == "TERM blocked=0 ignored=0\nHUP blocked=0 ignored=0\nUSR2 blocked=0 ignored=0\n")
        #expect(result.status == 0)
    }

    @Test func missingWorkingDirectoryReportsErrnoWithoutRunningTheCommand() throws {
        let child = try PTYProcess.spawn(argv: ["/bin/echo", "must not run"], env: [:],
                                        cwd: "/no/such/session-host-directory", rows: 24, cols: 80)
        let result = try collect(child)
        #expect(result.execError == ENOENT)
        #expect(result.status == 127 << 8)
        #expect(result.output.isEmpty)
    }

    // regression: a descriptor another thread had not yet marked close-on-exec reached the pane's program
    @Test func inheritableHostDescriptorDoesNotReachTheExecutedChild() throws {
        let original = open("/dev/null", O_RDONLY | O_CLOEXEC)
        try #require(original >= 0)
        defer { close(original) }
        let inheritable = fcntl(original, F_DUPFD, 201)
        try #require(inheritable >= 0)
        defer { close(inheritable) }
        let child = try PTYProcess.spawn(argv: [Self.probe, "fd", String(inheritable)], env: [:], cwd: "/tmp", rows: 24, cols: 80)
        let result = try collect(child)
        #expect(result.output == "closed\n")
        #expect(result.status == 0)
        #expect(fcntl(inheritable, F_GETFD) == 0)
    }

    private struct Collected {
        let output: String
        let status: Int32
        let execError: Int32?
    }

    private func collect(_ child: PTYProcess) throws -> Collected {
        var status: Int32?
        defer { dispose(child, reap: status == nil) }
        var output = Data()
        var errorData = Data()
        var outputOpen = true
        var errorOpen = true
        var acknowledged = false
        let marker = Data("--pty-probe-end--\r\n".utf8)
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline && (outputOpen || errorOpen || status == nil) {
            var fds = [
                pollfd(fd: outputOpen ? child.ptyFD : -1, events: Int16(POLLIN), revents: 0),
                pollfd(fd: errorOpen ? child.execErrorFD : -1, events: Int16(POLLIN), revents: 0),
            ]
            let polled = fds.withUnsafeMutableBufferPointer { poll($0.baseAddress, nfds_t($0.count), 50) }
            if polled < 0 && errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            if fds[0].revents != 0 { outputOpen = try readAvailable(child.ptyFD, into: &output, pty: true) }
            if !acknowledged, let range = output.range(of: marker) {
                output.removeSubrange(range)
                acknowledged = true
                var ack: UInt8 = 0x0A
                var written: Int
                repeat { written = write(child.ptyFD, &ack, 1) } while written < 0 && errno == EINTR
                guard written == 1 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
            if fds[1].revents != 0 { errorOpen = try readAvailable(child.execErrorFD, into: &errorData, pty: false) }
            if status == nil {
                var rawStatus: Int32 = 0
                let waited = waitpid(child.pid, &rawStatus, WNOHANG)
                if waited == child.pid { status = rawStatus }
                if waited < 0 && errno != EINTR { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            }
        }
        guard !outputOpen, !errorOpen, let status else { throw POSIXError(.ETIMEDOUT) }
        try #require(errorData.isEmpty || errorData.count == MemoryLayout<Int32>.size)
        let execError: Int32? = errorData.isEmpty ? nil : errorData.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        return Collected(output: String(decoding: output, as: UTF8.self).replacingOccurrences(of: "\r\n", with: "\n"),
                         status: status, execError: execError)
    }

    private func readAvailable(_ fd: Int32, into data: inout Data, pty: Bool) throws -> Bool {
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = read(fd, &buffer, buffer.count)
        if count > 0 { data.append(contentsOf: buffer.prefix(count)); return true }
        if count == 0 || (pty && errno == EIO) { return false }
        if errno == EINTR || errno == EAGAIN { return true }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    private func dispose(_ child: PTYProcess, reap: Bool = true) {
        close(child.ptyFD)
        close(child.execErrorFD)
        if reap {
            kill(child.pid, SIGKILL)
            var status: Int32 = 0
            while waitpid(child.pid, &status, 0) < 0 && errno == EINTR {}
        }
    }
}
