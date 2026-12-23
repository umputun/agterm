import agtermCore
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSH

/// PhoneForward carries a page on the host's loopback to a listener at a free port on the phone's own loopback, one
/// direct-tcpip channel per connection the page's web view opens. Only a loopback destination is ever forwarded, and
/// stopping it ends every connection it carries.
final class PhoneForward: Sendable {
    private struct State {
        var listeners: [Channel] = []
        var accepted: [ObjectIdentifier: Channel] = [:]
        var stopped = false
    }

    let page: ForwardedPage
    let port: Int
    private let parent: SSHParent
    private let state = NIOLockedValueBox(State())
    private let onRefused: @Sendable () -> Void

    /// init picks the local port; nil for a page off the host's loopback, at a port that cannot exist, which swift-nio-ssh
    /// traps on, or with no free port. `onRefused` runs for a connection the host's own policy refuses.
    init?(_ page: ForwardedPage, over parent: SSHParent, onRefused: @escaping @Sendable () -> Void) {
        guard Self.binds(page.host) != nil, UInt16(exactly: page.port) != nil,
              let port = LoopbackPort.free(host: page.host == "::1" ? "::1" : "127.0.0.1") else {
            return nil
        }
        self.page = page
        self.port = port
        self.parent = parent
        self.onRefused = onRefused
    }

    var url: URL? { page.url(localPort: port) }

    /// start binds the listener; it throws when the page's own loopback address cannot be bound.
    func start() async throws {
        guard let hosts = Self.binds(page.host) else { throw LinkError.refused("forward") }
        let (parent, target, port, onRefused) = (parent, page.host, page.port, onRefused)
        // the parent's loop for listener and sockets alike, so each socket and its channel share one loop
        let bootstrap = ServerBootstrap(group: parent.eventLoop)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { [weak self] inbound in
                guard let self, admit(inbound) else { return inbound.eventLoop.makeFailedFuture(LinkError.closed("the forward stopped")) }
                return parent.forward(to: target, port: port, for: inbound).flatMapErrorThrowing { error in
                    if SSHParent.isProhibited(error) { onRefused() }
                    throw error
                }
            }
        for (index, host) in hosts.enumerated() {
            let listener: Channel
            do {
                listener = try await bootstrap.bind(host: host, port: self.port).get()
            } catch let error as IOError where index > 0 && [EADDRNOTAVAIL, EAFNOSUPPORT].contains(error.errnoCode) {
                // a phone with no IPv6 loopback still reaches `localhost` on 127.0.0.1
                continue
            } catch {
                stop()
                throw error
            }
            let kept = state.withLockedValue { state -> Bool in
                guard !state.stopped else { return false }
                state.listeners.append(listener)
                return true
            }
            if !kept { listener.close(promise: nil) }
        }
    }

    /// stop closes the listener and every connection it accepted.
    func stop() {
        let channels = state.withLockedValue { state -> [Channel] in
            state.stopped = true
            defer { (state.listeners, state.accepted) = ([], [:]) }
            return state.listeners + Array(state.accepted.values)
        }
        for channel in channels { channel.close(promise: nil) }
    }

    private func admit(_ inbound: Channel) -> Bool {
        let key = ObjectIdentifier(inbound)
        let admitted = state.withLockedValue { state -> Bool in
            guard !state.stopped else { return false }
            state.accepted[key] = inbound
            return true
        }
        if admitted {
            inbound.closeFuture.whenComplete { [weak self] _ in self?.state.withLockedValue { _ = $0.accepted.removeValue(forKey: key) } }
        }
        return admitted
    }

    // the page's own loopback host decides where the local end listens, so the web view's lookup lands there
    private static func binds(_ host: String) -> [String]? {
        switch host {
        case "127.0.0.1": ["127.0.0.1"]
        case "::1": ["::1"]
        case "localhost": ["127.0.0.1", "::1"]
        default: nil
        }
    }
}

/// ForwardFraming turns a forward channel's ssh data into plain bytes and back.
final class ForwardFraming: ChannelDuplexHandler {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        guard case .channel = unwrapInboundIn(data).type, case .byteBuffer(let buffer) = unwrapInboundIn(data).data else { return }
        context.fireChannelRead(wrapInboundOut(buffer))
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(unwrapOutboundIn(data)))), promise: promise)
    }
}

/// ForwardGlue joins a local socket and its forward channel on one event loop, reading from either side only while
/// the other can take the bytes, as swift-nio-ssh's port forwarding example does.
final class ForwardGlue: ChannelDuplexHandler {
    typealias InboundIn = NIOAny
    typealias OutboundIn = NIOAny
    typealias OutboundOut = NIOAny

    private var partner: ForwardGlue?
    private var context: ChannelHandlerContext?
    private var pendingRead = false

    static func matchedPair() -> (ForwardGlue, ForwardGlue) {
        let (first, second) = (ForwardGlue(), ForwardGlue())
        first.partner = second
        second.partner = first
        return (first, second)
    }

    func handlerAdded(context: ChannelHandlerContext) {
        self.context = context
        if context.channel.isWritable { partner?.partnerBecameWritable() }
    }

    func handlerRemoved(context: ChannelHandlerContext) {
        self.context = nil
        partner = nil
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        partner?.context?.write(data, promise: nil)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        partner?.context?.flush()
    }

    // a full close fails the partner's queued writes, so the tail of a response from a server that closes right after
    // sending it would be lost; closing the output first waits for those writes to drain
    func channelInactive(context: ChannelHandlerContext) {
        guard let other = partner?.context?.channel else { return }
        let drained = other.eventLoop.makePromise(of: Void.self)
        drained.futureResult.whenComplete { _ in other.close(promise: nil) }
        other.flush()
        other.close(mode: .output, promise: drained)
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        guard let event = event as? ChannelEvent, case .inputClosed = event else { return }
        partner?.context?.close(mode: .output, promise: nil)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        partner?.context?.close(promise: nil)
        context.close(promise: nil)
    }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        if context.channel.isWritable { partner?.partnerBecameWritable() }
    }

    func read(context: ChannelHandlerContext) {
        guard let partner, partner.context?.channel.isWritable == true else {
            pendingRead = true
            return
        }
        context.read()
    }

    private func partnerBecameWritable() {
        guard pendingRead else { return }
        pendingRead = false
        context?.read()
    }
}
