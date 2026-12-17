import Foundation
import os
import agtermCore

private let processLogger = Logger(subsystem: "com.umputun.agterm", category: "RemotePresentation")

/// Runs the presentation bridge as a long-lived child process, the ssh to an origin in production.
@MainActor
final class RemotePresentationProcess: RemotePresentationTransport {
    func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
              onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
        ProcessLink(argv: argv, onLine: onLine, onClose: onClose)
    }
}

/// One child and its three pipes. Stdout is read a line at a time on a thread of its own and handed to the
/// main actor; stdin takes the client's frames; stderr goes to the log, where an ssh failure is worth reading.
@MainActor
private final class ProcessLink: RemotePresentationLink {
    private let process = Process()
    private let input = Pipe()
    /// Both readers poll its read end beside their own pipe and neither drains it, so one byte ends both.
    /// Closing a descriptor another thread is blocked reading is not an option: it does not reliably wake
    /// the reader and the number can be reused under it.
    private let wake = Pipe()
    /// writer takes the frames for stdin off the main actor, in order; its cleanup alone closes the write end
    private var writer: DispatchIO?
    private var writerOpened = false
    private var sent = 0
    private var written = 0
    private var closed = false
    private var exitReason: String?
    private var exitStatus: Int32?
    private var outputEnded = false
    private var errorsEnded = false
    /// diagnostics holds the stderr lines that can mark an agent refusal, filled by the reader and read at the
    /// close, which may come before the reader ends: a ProxyCommand helper can keep stderr open past ssh's exit.
    private let diagnostics = OSAllocatedUnfairLock(initialState: [String]())
    private var readersEnded = false
    private let onClose: @MainActor (String) -> Void

    init(argv: [String], onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor (String) -> Void) {
        self.onClose = onClose
        let output = Pipe()
        let errors = Pipe()
        // env resolves `ssh` through PATH, so a user who put their own ahead of /usr/bin keeps it
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = argv
        process.standardInput = input
        process.standardOutput = output
        process.standardError = errors
        // a descendant can hold stdin's read end past the child, so a blocking write could never return
        let writeEnd = input.fileHandleForWriting.fileDescriptor
        _ = fcntl(writeEnd, F_SETFL, fcntl(writeEnd, F_GETFL) | O_NONBLOCK)
        _ = fcntl(writeEnd, F_SETNOSIGPIPE, 1)

        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationReason == .exit ? finished.terminationStatus : -1
            let reason = "exit \(finished.terminationStatus)"
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.exited(reason, status: status) } }
        }
        do {
            try process.run()
        } catch {
            let reason = "could not run \(argv.first ?? "the bridge"): \(error.localizedDescription)"
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.finish(reason) } }
            return
        }
        let inputHandle = input.fileHandleForWriting
        let cleanup: @Sendable (Int32) -> Void = { _ in try? inputHandle.close() }
        writer = DispatchIO(type: .stream, fileDescriptor: writeEnd, queue: Self.writeQueue, cleanupHandler: cleanup)
        writerOpened = true
        // the reader stops reading past this many undelivered lines, so a busy main actor backs the child
        // up into its own pipe and never into this app's memory
        let inbound = DispatchSemaphore(value: 64)
        Self.readLines(from: output.fileHandleForReading, wake: wake, deliver: { line in
            inbound.wait()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { onLine(line) }
                inbound.signal()
            }
        }, ended: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.outputDidEnd() } }
        })
        let diagnostics = diagnostics
        Self.readLines(from: errors.fileHandleForReading, wake: wake, drains: true, deliver: { line in
            let text = String(decoding: line, as: UTF8.self)
            processLogger.notice("presentation bridge: \(text, privacy: .public)")
            guard RemotePresentationConnection.refusalMarkers.contains(where: { text.contains($0) }) else { return }
            diagnostics.withLock { lines in
                lines.append(text)
                if lines.count > 8 { lines.removeFirst() }
            }
        }, ended: { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.errorsDidEnd() } }
        })
    }

    func send(_ line: Data) {
        guard !closed, let writer else { return }
        guard sent - written < PresentationCodec.maxPendingFrames else { return stopTakingInput() }
        sent += 1
        let index = sent
        let done: @Sendable (Bool, DispatchData?, Int32) -> Void = { [weak self] finished, _, error in
            guard finished else { return }
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.wrote(error: error) } }
        }
        writer.write(offset: 0, data: line.withUnsafeBytes { DispatchData(bytes: $0) }, queue: Self.writeQueue,
                     ioHandler: done)
        let timeout = PresentationStream.limits.writeTimeoutSeconds
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(timeout)) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.written < index else { return }
                self.stopTakingInput()
            }
        }
    }

    private func wrote(error: Int32) {
        written += 1
        if error != 0 { stopTakingInput() }
    }

    private func stopTakingInput() {
        guard writer != nil else { return }
        processLogger.notice("presentation bridge stopped taking input; ending it")
        stop()
    }

    func stop() {
        writer?.close(flags: .stop)
        writer = nil
        // the client releases a link right after stopping it, so no later callback can end the readers
        endReaders()
        guard process.isRunning else { return }
        process.terminate()
    }

    // the close waits for both outputs' ends, so the child's last frames are delivered and its last stderr
    // lines can name the cause; a descendant can hold a pipe open past the exit, hence the deadline
    private func exited(_ reason: String, status: Int32) {
        exitReason = reason
        exitStatus = status
        if outputEnded, errorsEnded { finishExit(); return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.finishExit() }
        }
    }

    private func outputDidEnd() {
        outputEnded = true
        if exitReason != nil {
            if errorsEnded { finishExit() }
            return
        }
        stop() // nothing more can be read, so the child is of no use
    }

    private func errorsDidEnd() {
        errorsEnded = true
        if exitReason != nil, outputEnded { finishExit() }
    }

    private func finishExit() {
        guard let exitReason, let exitStatus else { return }
        let lines = diagnostics.withLock { $0 }
        let refused = RemotePresentationConnection.refusedByAgent(exitStatus: exitStatus, stderr: lines)
        finish(refused ? RemotePresentationConnection.agentRefusedReason : exitReason)
    }

    /// A descendant of the child can hold its pipes open for good, so the readers never wait on their end.
    private func endReaders() {
        guard !readersEnded else { return }
        readersEnded = true
        try? wake.fileHandleForWriting.write(contentsOf: Data([0]))
    }

    private func finish(_ reason: String) {
        guard !closed else { return }
        closed = true
        writer?.close(flags: .stop)
        writer = nil
        if !writerOpened { try? input.fileHandleForWriting.close() }
        endReaders()
        onClose(reason)
    }

    private nonisolated static let writeQueue = DispatchQueue(label: "com.umputun.agterm.presentation.write")

    // `drains`: stdout's end can wake stderr before it reads the last login diagnostic, which may lack a newline
    /// Reads `handle` on a thread of its own, one line at a time, until its end or a byte on `wake`, then
    /// closes it and calls `ended`. A line over the frame limit ends the read undelivered, which the child
    /// sees as a closed pipe.
    private nonisolated static func readLines(from handle: FileHandle, wake: Pipe, drains: Bool = false,
                                              deliver: @escaping @Sendable (Data) -> Void,
                                              ended: @escaping @Sendable () -> Void) {
        let readPipe: @Sendable () -> Void = {
            let fd = handle.fileDescriptor
            var polled = [pollfd(fd: fd, events: Int16(POLLIN), revents: 0),
                          pollfd(fd: wake.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)]
            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 16 * 1024)
            // bytes left to drain once woken: only what the pipe held at the wake (a pipe's st_size), so a
            // descendant still writing cannot keep the reader going and no read can block
            var remaining: Int?
            reading: while true {
                if remaining == nil {
                    let ready = poll(&polled, 2, -1)
                    if ready < 0, errno == EINTR { continue }
                    guard ready > 0 else { break }
                    if polled[1].revents != 0 {
                        var held = stat()
                        guard drains, fstat(fd, &held) == 0 else { break }
                        remaining = Int(held.st_size)
                    }
                }
                if remaining == 0 { break }
                let count = read(fd, &chunk, min(chunk.count, remaining ?? chunk.count))
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { break }
                remaining = remaining.map { $0 - count }
                buffer.append(contentsOf: chunk[0..<count])
                while let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    guard newline - buffer.startIndex <= PresentationCodec.maxFrameBytes else { break reading }
                    deliver(Data(buffer[buffer.startIndex..<newline]))
                    buffer.removeSubrange(buffer.startIndex...newline)
                }
                guard buffer.count <= PresentationCodec.maxFrameBytes else { break }
            }
            if drains, !buffer.isEmpty, buffer.count <= PresentationCodec.maxFrameBytes { deliver(buffer) }
            try? handle.close()
            ended()
        }
        let thread = Thread(block: readPipe)
        thread.name = "com.umputun.agterm.presentation.read"
        thread.start()
    }
}
