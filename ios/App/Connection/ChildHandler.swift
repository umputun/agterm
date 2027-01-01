import Foundation
import NIOCore
import NIOSSH

/// ChildEvents is what one command channel reports, called on the connection's event loop.
struct ChildEvents: Sendable {
    /// started fires once the host accepted the exec request, so input can flow.
    var started: @Sendable () -> Void
    /// output returns false when the receiver cannot take more, which closes the channel.
    var output: @Sendable (Data, _ stderr: Bool) -> Bool
    /// refused names the request the host refused; the channel closes after it.
    var refused: @Sendable (String) -> Void
    /// closed fires once, with the command's exit status when the host sent one.
    var closed: @Sendable (Int32?) -> Void
}

/// PtyGrid is a terminal size in cells.
struct PtyGrid: Equatable, Sendable {
    var cols: Int
    var rows: Int

    static let standard = PtyGrid(cols: 80, rows: 24)
}

/// ChildHandler runs one command on a session channel. It asks for a pty of `grid` first when wanted and sends exec only
/// after the pty was granted, so a command never starts without the terminal it asked for. A channel whose gate was
/// abandoned closes instead of sending either request.
final class ChildHandler: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    private enum Step { case pty, exec, running }
    private static let piece = 16 * 1024

    private let command: String
    private let pty: Bool
    private let grid: PtyGrid
    private let events: ChildEvents
    private let gate: LateChannel
    private var stdin: ByteBuffer?
    private var step = Step.exec
    private var status: Int32?

    /// `stdin`, when given, is written once the host accepts the command and is followed by end of input.
    init(command: String, pty: Bool, grid: PtyGrid = .standard, stdin: Data? = nil, events: ChildEvents, gate: LateChannel) {
        self.stdin = stdin.map { ByteBuffer(bytes: $0) }
        self.command = command
        self.pty = pty
        self.grid = grid
        self.events = events
        self.gate = gate
    }

    func handlerAdded(context: ChannelHandlerContext) {
        do {
            try context.channel.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
        } catch {
            context.fireErrorCaught(error)
        }
    }

    func channelActive(context: ChannelHandlerContext) {
        guard !gate.isAbandoned else {
            context.close(promise: nil)
            return
        }
        if pty {
            step = .pty
            let request = SSHChannelRequestEvent.PseudoTerminalRequest(
                wantReply: true, term: "xterm-256color", terminalCharacterWidth: grid.cols,
                terminalRowHeight: grid.rows, terminalPixelWidth: 0, terminalPixelHeight: 0, terminalModes: .init([:]))
            context.triggerUserOutboundEvent(request, promise: nil)
        } else {
            sendExec(context: context)
        }
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case let exit as SSHChannelRequestEvent.ExitStatus:
            status = Int32(truncatingIfNeeded: exit.exitStatus)
        case is ChannelSuccessEvent where step == .pty:
            sendExec(context: context)
        case is ChannelSuccessEvent where step == .exec:
            step = .running
            events.started()
            sendInput(context: context)
        case is ChannelFailureEvent where step != .running:
            events.refused(step == .pty ? "pty" : "exec")
            context.close(promise: nil)
        default:
            context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let message = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = message.data else { return }
        guard events.output(Data(buffer.readableBytesView), message.type == .stdErr) else {
            context.close(promise: nil)
            return
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        events.closed(status)
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let buffer = unwrapOutboundIn(data)
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(buffer))), promise: promise)
    }

    /// sendInput writes stdin a piece at a time, each once the one before it left: a whole image queued at once holds
    /// back every key typed meanwhile.
    private func sendInput(context: ChannelHandlerContext) {
        guard !gate.isAbandoned, var rest = stdin else { return }
        guard rest.readableBytes > 0, let piece = rest.readSlice(length: min(Self.piece, rest.readableBytes)) else {
            return context.close(mode: .output, promise: nil)
        }
        stdin = rest
        let written = context.writeAndFlush(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(piece)))).assumeIsolated()
        // a turn of the loop between pieces, since a write that completes at once would recurse
        written.whenSuccess { context.eventLoop.assumeIsolated().execute { self.sendInput(context: context) } }
    }

    private func sendExec(context: ChannelHandlerContext) {
        guard !gate.isAbandoned else {
            context.close(promise: nil)
            return
        }
        step = .exec
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true), promise: nil)
    }
}

extension Channel {
    /// send writes `data` to the command's stdin.
    func send(_ data: Data) {
        var buffer = allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)
        writeAndFlush(buffer, promise: nil)
    }

    /// resize tells the command's pty its new size.
    func resize(_ grid: PtyGrid) {
        let change = SSHChannelRequestEvent.WindowChangeRequest(terminalCharacterWidth: grid.cols, terminalRowHeight: grid.rows,
                                                                terminalPixelWidth: 0, terminalPixelHeight: 0)
        triggerUserOutboundEvent(change, promise: nil)
    }
}
