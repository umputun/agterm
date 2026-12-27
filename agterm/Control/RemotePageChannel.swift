import Foundation
import os
import agtermCore

private let channelLogger = Logger(subsystem: "com.umputun.agterm", category: "RemotePage")

/// RemotePageHelper is a started helper carrying one page channel: this Mac's end of the channel, whose
/// descriptor passes to the channel, and the process behind it.
@MainActor
protocol RemotePageHelper: AnyObject {
    var descriptor: Int32 { get }
    func terminate()
}

/// RemotePageLauncher starts the helper for a page channel. `onExit` runs once when the helper ends by itself.
@MainActor
protocol RemotePageLauncher {
    func launch(_ argv: [String], onExit: @escaping @MainActor () -> Void) throws -> RemotePageHelper
}

/// RemotePageProcess runs the helper as a child whose stdin and stdout are one end of a socket pair, so the
/// channel gets one descriptor that a stream owner reads and writes off the main actor.
@MainActor
struct RemotePageProcess: RemotePageLauncher {
    func launch(_ argv: [String], onExit: @escaping @MainActor () -> Void) throws -> RemotePageHelper {
        var pair: [Int32] = [0, 0]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        // the child must not inherit this Mac's end, or the channel would not see EOF when the child exits
        _ = fcntl(pair[0], F_SETFD, FD_CLOEXEC)
        let process = Process()
        let errors = Pipe()
        // env resolves `ssh` through PATH, as the presentation bridge does
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = argv
        let child = FileHandle(fileDescriptor: pair[1], closeOnDealloc: false)
        process.standardInput = child
        process.standardOutput = child
        process.standardError = errors
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                return
            }
            channelLogger.notice("page helper: \(String(decoding: data, as: UTF8.self), privacy: .public)")
        }
        // its last line may still be with the reader, which closes the channel itself at the end of the stream
        process.terminationHandler = { _ in DispatchQueue.main.asyncAfter(deadline: .now() + 1) { MainActor.assumeIsolated { onExit() } } }
        do {
            try process.run()
        } catch {
            close(pair[0])
            close(pair[1])
            errors.fileHandleForReading.readabilityHandler = nil
            throw error
        }
        close(pair[1])
        return ProcessHelper(process: process, descriptor: pair[0])
    }

    private final class ProcessHelper: RemotePageHelper {
        let descriptor: Int32
        private let process: Process

        init(process: Process, descriptor: Int32) {
            self.process = process
            self.descriptor = descriptor
        }

        func terminate() {
            guard process.isRunning else { return }
            process.terminate()
        }
    }
}

/// RemotePagePermits bounds the inbound lines a page channel holds: the reader takes one per line and stops
/// at the bound, a line gives its permit back once handled, and a file chunk only once the page consumed it.
final class RemotePagePermits: @unchecked Sendable {
    private let state = NSCondition()
    private var free: Int
    private var closed = false

    init(_ count: Int) { free = count }

    /// take waits for a permit; false once closed, when nothing more is delivered.
    func take() -> Bool {
        state.lock()
        defer { state.unlock() }
        while !closed, free == 0 { state.wait() }
        guard !closed else { return false }
        free -= 1
        return true
    }

    func give() {
        state.lock()
        defer { state.unlock() }
        free += 1
        state.broadcast()
    }

    func close() {
        state.lock()
        defer { state.unlock() }
        closed = true
        state.broadcast()
    }
}

/// HelperPageTransport carries a page channel over a started helper's descriptor. The reader thread takes a permit
/// per line before handing it to the main actor and blocks at `inboundLimit`, so the channel never holds more.
@MainActor
final class HelperPageTransport: PageServeTransport {
    static let inboundLimit = 64
    static let limits = ControlStreamOwner.Limits(maxLineBytes: PageServeCodec.maxFrameBytes, maxPendingLines: 32,
                                                  writeTimeoutSeconds: 5)

    private let helper: RemotePageHelper
    private let owner: ControlStreamOwner
    private let permits = RemotePagePermits(HelperPageTransport.inboundLimit)

    init(helper: RemotePageHelper) {
        self.helper = helper
        owner = ControlStreamOwner(descriptor: helper.descriptor, limits: Self.limits)
    }

    func start(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor () -> Void) {
        let permits = permits
        owner.start(
            onLine: { line in
                guard permits.take() else { return }
                let copy = Data(line)
                DispatchQueue.main.async { MainActor.assumeIsolated { onLine(copy) } }
            },
            onClose: { DispatchQueue.main.async { MainActor.assumeIsolated { onClose() } } })
    }

    func send(_ line: Data) -> Bool { owner.send(line) }

    func lineHandled() { permits.give() }

    func close() {
        permits.close()
        owner.shutdown()
        helper.terminate()
    }
}

extension PageServeClient {
    /// start launches the helper and reads through it; a helper that cannot start closes the channel at once.
    func start(_ argv: [String], launcher: RemotePageLauncher) {
        guard !closed else { return }
        do {
            let helper = try launcher.launch(argv) { [weak self] in self?.close("helper exited") }
            start(HelperPageTransport(helper: helper))
        } catch {
            close("helper could not start: \(error.localizedDescription)")
        }
    }
}
