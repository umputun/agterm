import Foundation
import NIOConcurrencyHelpers
import NIOCore

/// AttachEnd is how a pane attach ended: the remote command's exit status, a host that refused the channel, its pty
/// or its command, or a channel that ended without a status.
enum AttachEnd: Equatable, Sendable {
    case exit(Int32)
    case refused(String)
    case lost(String)
}

/// AttachEvent is one step of an attach channel, delivered to the main actor in order.
enum AttachEvent: Sendable {
    case started
    case output(Data)
    case ended(AttachEnd)
}

/// ByteFeed hands an attach's output to the main actor in order and never drops a byte. Past `high` unconsumed bytes
/// it stops reading the channel, so the host waits at the ssh channel window, and reads again below `low`. `high` is a
/// mark, not a cap: what NIOSSH is already delivering and one channel window still arrive.
final class ByteFeed: Sendable {
    static let high = 1 << 20
    static let low = 256 << 10

    private let continuation: AsyncStream<AttachEvent>.Continuation
    private struct State: Sendable {
        var pending = 0
        var paused = false
        var done = false
        var channel: Channel?
    }

    private let state = NIOLockedValueBox(State())

    init(continuation: AsyncStream<AttachEvent>.Continuation) {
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

    func feed(_ data: Data) {
        let pause = state.withLockedValue { value -> Channel?? in
            guard !value.done else { return .none }
            value.pending += data.count
            guard value.pending > Self.high, !value.paused else { return .some(nil) }
            value.paused = true
            return .some(value.channel)
        }
        guard let pause else { return }
        continuation.yield(.output(data))
        pause?.setOption(ChannelOptions.autoRead, value: false).whenFailure { _ in }
    }

    /// consumed is called by the main actor for each chunk it took.
    func consumed(_ count: Int) {
        let resume = state.withLockedValue { value -> Channel? in
            value.pending -= count
            guard value.paused, value.pending < Self.low else { return nil }
            value.paused = false
            return value.channel
        }
        // NIOSSH's child channel only records the flag, so the read that drains its pending data is asked for here
        resume?.setOption(ChannelOptions.autoRead, value: true).whenSuccess { resume?.read() }
    }

    func end(_ end: AttachEnd) {
        guard state.withLockedValue({ value -> Bool in
            defer { value.done = true }
            return !value.done
        }) else { return }
        continuation.yield(.ended(end))
        continuation.finish()
    }
}

/// AttachLink is one pane attach: a pty command whose output arrives as ordered bytes, whose pty follows the pane's
/// grid, and whose end says whether the command exited. After `close` it calls nothing back.
@MainActor
final class AttachLink {
    private let onOutput: @MainActor (Data) -> Void
    private let onStart: @MainActor () -> Void
    private let onEnd: @MainActor (AttachEnd) -> Void
    private let feed: ByteFeed
    /// gate is abandoned when the link closes or fails, so a channel still opening never sends its command.
    let gate = LateChannel()
    private var release: (() -> Void)?
    private var channel: Channel?
    private var grid: PtyGrid
    private var sentGrid: PtyGrid
    private(set) var started = false
    private var closed = false
    private var ended = false
    /// held keeps what the channel reported before its open returned, so a reply to the first output has a channel.
    private var held: [AttachEvent] = []

    init(grid: PtyGrid, onStart: @escaping @MainActor () -> Void, onOutput: @escaping @MainActor (Data) -> Void,
         onEnd: @escaping @MainActor (AttachEnd) -> Void, release: @escaping () -> Void) {
        self.grid = grid
        sentGrid = grid
        self.onStart = onStart
        self.onOutput = onOutput
        self.onEnd = onEnd
        self.release = release
        let (stream, continuation) = AsyncStream<AttachEvent>.makeStream()
        feed = ByteFeed(continuation: continuation)
        Task { @MainActor in
            for await event in stream { self.handle(event) }
        }
    }

    /// openGrid is the size the pty request carries.
    var openGrid: PtyGrid { sentGrid }

    var events: ChildEvents {
        let feed = feed
        return ChildEvents(
            started: { feed.started() },
            output: { data, stderr in
                if !stderr { feed.feed(data) }
                return true
            },
            refused: { feed.end(.refused("the host refused the \($0) request")) },
            closed: { status in feed.end(status.map(AttachEnd.exit) ?? .lost("the channel closed")) })
    }

    var isOpening: Bool { !started && !ended && !closed }

    func attach(_ channel: Channel) {
        guard !closed, !ended else {
            channel.close(promise: nil)
            return
        }
        self.channel = channel
        feed.adopt(channel)
        sendGrid()
        let waiting = held
        held = []
        for event in waiting { deliver(event) }
    }

    func fail(_ error: LinkError) {
        gate.abandon()
        guard case .refused = error else { return feed.end(.lost(String(describing: error))) }
        feed.end(.refused(String(describing: error)))
    }

    /// send writes input to the pane; nothing is kept for later before the command started or after it ended.
    func send(_ data: Data) {
        guard started, !closed, !ended, let channel else { return }
        channel.send(data)
    }

    /// resize sends one window change when the grid differs from what the pty was last told.
    func resize(_ next: PtyGrid) {
        grid = next
        sendGrid()
    }

    func close() {
        guard !closed else { return }
        closed = true
        gate.abandon()
        releaseSlot()
        feed.end(.lost("closed"))
    }

    private func sendGrid() {
        guard let channel, !closed, !ended, grid != sentGrid else { return }
        sentGrid = grid
        channel.resize(grid)
    }

    private func handle(_ event: AttachEvent) {
        if case .ended = event {
            let waiting = held
            held = []
            for event in waiting { deliver(event) }
        } else if channel == nil {
            held.append(event)
            return
        }
        deliver(event)
    }

    private func deliver(_ event: AttachEvent) {
        switch event {
        case .started:
            started = true
            guard !closed else { return }
            onStart()
        case .output(let data):
            feed.consumed(data.count)
            guard !closed else { return }
            onOutput(data)
        case .ended(let end):
            ended = true
            channel?.close(promise: nil)
            releaseSlot()
            guard !closed else { return }
            onEnd(end)
        }
    }

    private func releaseSlot() {
        release?()
        release = nil
    }
}
