import agtermCore
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import os

/// PageLineFeed splits a page channel's stdout into lines on the event loop and hands them to the main actor in order.
/// Past `high` lines the page has not handled it stops reading the channel, so the host waits at the ssh channel window,
/// and reads again below `low`. A line longer than a page-serve frame closes the channel.
final class PageLineFeed: Sendable {
    static let high = 64
    static let low = 32

    enum Event: Sendable {
        case started
        case line(Data)
        case closed
    }

    private struct State: Sendable {
        var buffer = Data()
        var pending = 0
        var paused = false
        var done = false
        var channel: Channel?
    }

    private let continuation: AsyncStream<Event>.Continuation
    private let state = NIOLockedValueBox(State())

    init(continuation: AsyncStream<Event>.Continuation) {
        self.continuation = continuation
    }

    func adopt(_ channel: Channel) {
        let paused = state.withLockedValue { value -> Bool in
            value.channel = channel
            return value.paused
        }
        if paused { channel.setOption(ChannelOptions.autoRead, value: false).whenFailure { _ in } }
    }

    func started() {
        guard !state.withLockedValue({ $0.done }) else { return }
        continuation.yield(.started)
    }

    /// feed takes stdout bytes and returns false once the channel has to close.
    func feed(_ data: Data) -> Bool {
        let (lines, pause, keep) = state.withLockedValue { value -> ([Data], Channel?, Bool) in
            guard !value.done else { return ([], nil, false) }
            value.buffer.append(data)
            var lines: [Data] = []
            while let newline = value.buffer.firstIndex(of: 0x0A) {
                lines.append(Data(value.buffer[value.buffer.startIndex..<newline]))
                value.buffer.removeSubrange(value.buffer.startIndex...newline)
            }
            guard value.buffer.count <= PageServeCodec.maxFrameBytes, !lines.contains(where: { $0.count > PageServeCodec.maxFrameBytes }) else {
                value.done = true
                return ([], nil, false)
            }
            value.pending += lines.count
            guard value.pending >= Self.high, !value.paused else { return (lines, nil, true) }
            value.paused = true
            return (lines, value.channel, true)
        }
        for line in lines { continuation.yield(.line(line)) }
        pause?.setOption(ChannelOptions.autoRead, value: false).whenFailure { _ in }
        guard keep else {
            end()
            return false
        }
        return true
    }

    /// handled is called by the main actor for each line the page client is done with.
    func handled() {
        let resume = state.withLockedValue { value -> Channel? in
            value.pending -= 1
            guard value.paused, value.pending < Self.low else { return nil }
            value.paused = false
            return value.channel
        }
        // NIOSSH's child channel only records the flag, so the read that drains its pending data is asked for here
        resume?.setOption(ChannelOptions.autoRead, value: true).whenSuccess { resume?.read() }
    }

    /// end finishes the stream unless it already ended.
    func end() {
        state.withLockedValue { $0.done = true }
        continuation.yield(.closed)
        continuation.finish()
    }
}

/// PageLink is a page's channel to its origin over the host link: an exec channel running `page-serve`, opened once a
/// page slot is free. What the client sends before the command started waits and goes out in order; after `close` it
/// calls nothing back.
@MainActor
final class PageLink: PageServeTransport {
    nonisolated private static let logger = Logger(subsystem: "com.umputun.agterm.ios", category: "page")
    /// gate is abandoned when the link closes or fails, so a channel still opening never sends its command.
    let gate = LateChannel()
    /// opening is the slot wait and open the host link runs; closing the link cancels it.
    var opening: Task<Void, Never>?
    private let open: @MainActor (PageLink) -> Void
    private let feed: PageLineFeed
    private var onLine: (@MainActor (Data) -> Void)?
    private var onClose: (@MainActor () -> Void)?
    private var release: (() -> Void)?
    private var channel: Channel?
    private var queued: [Data] = []
    private var started = false
    private var stopped = false
    private var finished = false

    init(open: @escaping @MainActor (PageLink) -> Void) {
        self.open = open
        let (stream, continuation) = AsyncStream<PageLineFeed.Event>.makeStream()
        feed = PageLineFeed(continuation: continuation)
        Task { @MainActor in
            for await event in stream { self.handle(event) }
        }
    }

    var events: ChildEvents {
        let feed = feed
        return ChildEvents(
            started: { feed.started() },
            output: { data, stderr in
                guard stderr else { return feed.feed(data) }
                Self.logger.notice("stderr: \(String(decoding: data.prefix(512), as: UTF8.self), privacy: .public)")
                return true
            },
            refused: { request in
                Self.logger.notice("the host refused the \(request, privacy: .public) request")
                feed.end()
            },
            closed: { status in
                if let status, status != 0 { Self.logger.notice("page-serve exited \(status, privacy: .public)") }
                feed.end()
            })
    }

    /// isOpening is true from the slot being taken until the host started the command or the link ended.
    var isOpening: Bool { release != nil && !started && !finished && !stopped }

    func start(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor () -> Void) {
        self.onLine = onLine
        self.onClose = onClose
        open(self)
    }

    /// holdSlot records the page slot the link took; a link already closed hands it straight back.
    func holdSlot(_ release: @escaping () -> Void) {
        guard !stopped, !finished else { return release() }
        self.release = release
    }

    func attach(_ channel: Channel) {
        guard !stopped, !finished else {
            channel.close(promise: nil)
            return
        }
        self.channel = channel
        feed.adopt(channel)
        flush()
    }

    /// fail ends a link that could not open or start, logging why.
    func fail(_ reason: String) {
        Self.logger.notice("page channel not opened: \(reason, privacy: .public)")
        gate.abandon()
        feed.end()
    }

    func send(_ line: Data) -> Bool {
        guard !stopped, !finished else { return false }
        guard started, let channel else {
            queued.append(line)
            return true
        }
        channel.send(line)
        return true
    }

    func lineHandled() { feed.handled() }

    func close() {
        guard !stopped else { return }
        stopped = true
        queued = []
        opening?.cancel()
        gate.abandon()
        releaseSlot()
        feed.end()
    }

    private func handle(_ event: PageLineFeed.Event) {
        switch event {
        case .started:
            started = true
            flush()
        case .line(let line):
            guard !stopped else { return feed.handled() }
            onLine?(line)
        case .closed:
            guard !finished else { return }
            finished = true
            queued = []
            channel?.close(promise: nil)
            releaseSlot()
            guard !stopped else { return }
            onClose?()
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
