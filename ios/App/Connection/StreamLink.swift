import agtermCore
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import os

/// ChildEvent is one step of a channel's life, delivered to the main actor in the order it happened.
enum ChildEvent: Sendable {
    case started
    case line(Data)
    case closed(String)
}

/// LineFramer splits a channel's stdout into lines on the event loop and hands them to the main actor in order. A line
/// longer than a protocol frame, or more lines waiting than the main actor has taken, closes the channel rather than
/// dropping a frame or growing without bound.
final class LineFramer: Sendable {
    static let maxPending = 256

    private let maxLine: Int
    private let continuation: AsyncStream<ChildEvent>.Continuation
    private let state = NIOLockedValueBox<(buffer: Data, pending: Int, done: Bool)>((Data(), 0, false))

    init(maxLine: Int = PresentationCodec.maxFrameBytes, continuation: AsyncStream<ChildEvent>.Continuation) {
        self.maxLine = maxLine
        self.continuation = continuation
    }

    func started() {
        guard !state.withLockedValue({ $0.done }) else { return }
        continuation.yield(.started)
    }

    /// feed takes stdout bytes and returns false once the channel has to close.
    func feed(_ data: Data) -> Bool {
        let (lines, overflow) = state.withLockedValue { value -> ([Data], Bool?) in
            guard !value.done else { return ([], nil) }
            value.buffer.append(data)
            var lines: [Data] = []
            while let newline = value.buffer.firstIndex(of: 0x0A) {
                lines.append(Data(value.buffer[value.buffer.startIndex..<newline]))
                value.buffer.removeSubrange(value.buffer.startIndex...newline)
            }
            let overflow = value.buffer.count > maxLine || lines.contains { $0.count > maxLine }
                || value.pending + lines.count > Self.maxPending
            if overflow {
                value.done = true
                return ([], true)
            }
            value.pending += lines.count
            return (lines, false)
        }
        guard let overflow else { return false }
        for line in lines { continuation.yield(.line(line)) }
        guard overflow else { return true }
        continuation.yield(.closed("the host sent more than the phone could take"))
        continuation.finish()
        return false
    }

    /// consumed is called by the main actor for each line it took.
    func consumed() {
        state.withLockedValue { $0.pending -= 1 }
    }

    /// end delivers a last line that had no newline, then the close.
    func end(status: Int32?) {
        let last = state.withLockedValue { value -> Data?? in
            guard !value.done else { return .none }
            value.done = true
            return .some(value.buffer.isEmpty || value.buffer.count > maxLine ? nil : value.buffer)
        }
        guard let last else { return }
        if let last { continuation.yield(.line(last)) }
        continuation.yield(.closed(status.map { "exit \($0)" } ?? "closed"))
        continuation.finish()
    }

    /// fail ends the stream with `reason` unless it already ended.
    func fail(_ reason: String) {
        guard state.withLockedValue({ value -> Bool in
            defer { value.done = true }
            return !value.done
        }) else { return }
        continuation.yield(.closed(reason))
        continuation.finish()
    }
}

/// StreamLink is one long-lived command channel for the core clients. What the client sends before the host started
/// the command waits and goes out in order; after `stop` the link calls nothing back.
@MainActor
final class StreamLink: RemotePresentationLink {
    nonisolated private static let logger = Logger(subsystem: "com.umputun.agterm.ios", category: "stream")

    private let onLine: @MainActor (Data) -> Void
    private let onClose: @MainActor (String) -> Void
    private let framer: LineFramer
    /// gate is abandoned when the link stops or fails, so a channel still opening never sends its command.
    let gate = LateChannel()
    private var release: (() -> Void)?
    private var channel: Channel?
    private var queued: [Data] = []
    private var started = false
    private var stopped = false
    private var finished = false

    init(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor (String) -> Void,
         release: @escaping () -> Void) {
        self.onLine = onLine
        self.onClose = onClose
        self.release = release
        let (stream, continuation) = AsyncStream<ChildEvent>.makeStream()
        framer = LineFramer(continuation: continuation)
        Task { @MainActor in
            for await event in stream { self.handle(event) }
        }
    }

    /// events are the callbacks the channel's handler reports through.
    var events: ChildEvents {
        let framer = framer
        return ChildEvents(
            started: { framer.started() },
            output: { data, stderr in
                guard stderr else { return framer.feed(data) }
                Self.logger.notice("stderr: \(String(decoding: data.prefix(512), as: UTF8.self), privacy: .public)")
                return true
            },
            refused: { framer.fail("the host refused the \($0) request") },
            closed: { framer.end(status: $0) })
    }

    /// isOpening is true until the host started the command or the link ended.
    var isOpening: Bool { !started && !finished && !stopped }

    /// attach hands the link its channel once it opened; a link already stopped or ended closes it.
    func attach(_ channel: Channel) {
        guard !stopped, !finished else {
            channel.close(promise: nil)
            return
        }
        self.channel = channel
        flush()
    }

    /// fail ends a link that could not open or start.
    func fail(_ error: LinkError) {
        gate.abandon()
        framer.fail(String(describing: error))
    }

    func send(_ line: Data) {
        guard !stopped, !finished else { return }
        guard started, let channel else {
            queued.append(line)
            return
        }
        channel.send(line)
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        queued = []
        gate.abandon()
        releaseSlot()
        framer.fail("stopped")
    }

    private func handle(_ event: ChildEvent) {
        switch event {
        case .started:
            started = true
            flush()
        case .line(let line):
            framer.consumed()
            guard !stopped else { return }
            onLine(line)
        case .closed(let reason):
            finished = true
            queued = []
            channel?.close(promise: nil)
            releaseSlot()
            guard !stopped else { return }
            onClose(reason)
        }
    }

    private func flush() {
        guard started, let channel, !queued.isEmpty else { return }
        for line in queued { channel.send(line) }
        queued = []
    }

    private func releaseSlot() {
        release?()
        release = nil
    }
}
