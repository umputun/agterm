import agtermCore
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSH

/// SSHTarget is where a connection goes and as whom.
struct SSHTarget: Sendable {
    let host: String
    let port: Int
    let user: String
}

/// HostCheck decides whether to trust the key a host presents, before the phone authenticates: a paired host must
/// present its pinned key, and a host being paired one whose fingerprint its pairing code lists.
enum HostCheck: Sendable {
    case pinned(NIOSSHPublicKey)
    case fingerprints([String])
}

/// SSHParent is one authenticated ssh connection to a host; every command runs on a channel of its own over it.
final class SSHParent: Sendable {
    /// hostKey is the key the host presented and the check accepted.
    let hostKey: NIOSSHPublicKey
    private let channel: Channel
    private let ended = NIOLockedValueBox(false)
    // the system grows this during a long upload, and a key typed meanwhile waits behind everything in it
    private static let sendBuffer: Int32 = 128 * 1024

    private init(channel: Channel, hostKey: NIOSSHPublicKey) {
        self.channel = channel
        self.hostKey = hostKey
    }

    /// connect returns only once the host accepted the phone's key; a TCP connect alone proves neither the host key nor
    /// the authentication. The deadline covers TCP, the handshake and authentication.
    static func connect(to target: SSHTarget, key: NIOSSHPrivateKey, check: HostCheck,
                        deadline: TimeInterval, sleep: @escaping RemoteCatalogClient.Sleep) async throws -> SSHParent {
        let (host, port, user) = (target.host, target.port, target.user)
        // one group for the app: a group stopped with its connection strands every later call on its channels
        let group = MultiThreadedEventLoopGroup.singleton
        let hostCheck = HostKeyCheck(check)
        let handshake = group.next().makePromise(of: Void.self)
        let offer = OfferKey(user: user, key: key) { handshake.fail(LinkError.keyRefused) }
        let late = LateChannel()
        do {
            let channel = try await Deadline.bounded(deadline, sleep: sleep, error: .timedOut("connect")) {
                try await withTaskCancellationHandler {
                    let bootstrap = ClientBootstrap(group: group).channelOption(.socketOption(.so_sndbuf), value: Self.sendBuffer).channelInitializer { channel in
                        channel.eventLoop.makeCompletedFuture {
                            let ssh = NIOSSHHandler(role: .client(.init(userAuthDelegate: offer, serverAuthDelegate: hostCheck)),
                                                    allocator: channel.allocator, inboundChildChannelInitializer: nil)
                            try channel.pipeline.syncOperations.addHandlers(ssh, HandshakeWatcher(handshake))
                        }
                    }
                    .connectTimeout(.milliseconds(Int64(deadline * 1000)))
                    let channel = try await bootstrap.connect(host: host, port: port).get()
                    try late.adopt(channel)
                    // NIOSSHHandler does not pass channelInactive on, so a host closing mid-handshake ends it here
                    channel.closeFuture.whenComplete { _ in
                        handshake.fail(LinkError.closed("the host closed the connection during the handshake"))
                    }
                    try await handshake.futureResult.get()
                    return channel
                } onCancel: {
                    late.abandon()
                }
            }
            guard let presented = hostCheck.presented else { throw LinkError.closed("no host key") }
            return SSHParent(channel: channel, hostKey: presented)
        } catch {
            // a connect that fails before the channel exists completes nothing else, and NIO traps on an unfulfilled
            // promise; a promise already completed ignores this
            handshake.fail(error)
            late.abandon()
            throw error
        }
    }

    /// closed completes when the connection ends, for any reason.
    var closed: EventLoopFuture<Void> { channel.closeFuture }

    /// openChild opens a session channel whose handler runs `command`; it fails when the host refuses the channel.
    /// Abandoning `gate` (or cancelling the task) settles the open at once, and a child the host confirms after that
    /// closes without sending its pty or exec request.
    func openChild(command: String, pty: Bool, grid: PtyGrid = .standard, stdin: Data? = nil, events: ChildEvents,
                   gate: LateChannel) async throws -> Channel {
        guard !ended.withLockedValue({ $0 }) else { throw LinkError.closed("the connection closed") }
        let promise = channel.eventLoop.makePromise(of: Channel.self)
        gate.waits(for: promise)
        let opened = channel.pipeline.handler(type: NIOSSHHandler.self).flatMap { ssh -> EventLoopFuture<Channel> in
            guard !gate.isAbandoned else {
                promise.fail(CancellationError())
                return promise.futureResult
            }
            ssh.createChannel(promise, channelType: .session) { child, _ in
                child.eventLoop.makeCompletedFuture {
                    try child.pipeline.syncOperations.addHandler(ChildHandler(command: command, pty: pty, grid: grid, stdin: stdin,
                                                                                   events: events, gate: gate))
                }
            }
            return promise.futureResult
        }
        opened.whenFailure { promise.fail($0) }
        let child: Channel
        do {
            child = try await withTaskCancellationHandler {
                try await opened.get()
            } onCancel: {
                gate.abandon()
            }
        } catch {
            throw gate.isAbandoned ? CancellationError() : LinkError.refused("channel")
        }
        try gate.adopt(child)
        return child
    }

    /// run runs one command to its end and returns its exit status and stdout; cancelling the task closes its channel,
    /// or keeps a channel still opening from ever sending the command. `stdin` is the command's whole input.
    func run(_ command: RemoteCommand, stdin: Data? = nil,
             onLine: (@Sendable (String) -> Void)? = nil) async throws -> (status: Int32, stdout: String) {
        let output = OneShotOutput(onLine: onLine)
        let gate = LateChannel()
        return try await withTaskCancellationHandler {
            _ = try await openChild(command: command.line, pty: command.pty, stdin: stdin, events: output.events, gate: gate)
            return try await output.result()
        } onCancel: {
            gate.abandon()
        }
    }

    /// eventLoop is the loop this connection's channels run on; a socket accepted there joins a channel without
    /// crossing loops.
    var eventLoop: EventLoop { channel.eventLoop }

    /// forward opens a direct-tcpip channel to `host:port` on the host's side and joins it to `inbound`, a socket
    /// accepted on `eventLoop`; it fails when the host refuses the channel.
    func forward(to host: String, port: Int, for inbound: Channel) -> EventLoopFuture<Void> {
        guard let origin = inbound.remoteAddress ?? Self.loopback else { return inbound.eventLoop.makeFailedFuture(LinkError.refused("forward")) }
        let target = SSHChannelType.directTCPIP(.init(targetHost: host, targetPort: port, originatorAddress: origin))
        let promise = channel.eventLoop.makePromise(of: Channel.self)
        channel.pipeline.handler(type: NIOSSHHandler.self).whenComplete { result in
            guard case .success(let ssh) = result, !self.ended.withLockedValue({ $0 }) else {
                return promise.fail(LinkError.closed("the connection closed"))
            }
            ssh.createChannel(promise, channelType: target) { child, _ in
                child.eventLoop.makeCompletedFuture {
                    let (ours, theirs) = ForwardGlue.matchedPair()
                    try child.pipeline.syncOperations.addHandlers(ForwardFraming(), ours)
                    try inbound.pipeline.syncOperations.addHandler(theirs)
                }
            }
        }
        // the glue joins before the open reaches the host, and a socket closed before it was registered tells the glue
        // nothing, so the channel follows the socket's close itself
        return promise.futureResult.map { child in
            inbound.closeFuture.whenComplete { _ in child.close(promise: nil) }
        }
    }

    /// isProhibited says a channel open failed on the host's own policy, as a phone key's older options refuse a forward.
    static func isProhibited(_ error: Error) -> Bool {
        guard let error = error as? NIOSSHError, error.type == .channelSetupRejected else { return false }
        // the reason code reaches only the error's text; 1 is SSH_OPEN_ADMINISTRATIVELY_PROHIBITED
        return String(describing: error).contains("Reason: 1 ")
    }

    // the originator is only reported to the host, which logs it
    private static let loopback = try? SocketAddress(ipAddress: "127.0.0.1", port: 0)

    /// close ends the connection; a channel open after this is refused.
    func close() {
        ended.withLockedValue { $0 = true }
        channel.close(promise: nil)
    }

    /// shutdown closes the connection and returns once it has closed.
    func shutdown() async {
        close()
        try? await channel.closeFuture.get()
    }
}

/// Deadline bounds an operation: past `seconds` the operation is cancelled and the caller gets `error`. The
/// operation must end promptly on cancellation, which for a NIO future means closing its channel.
enum Deadline {
    static func bounded<T: Sendable>(_ seconds: TimeInterval, sleep: @escaping RemoteCatalogClient.Sleep, error: LinkError,
                                     _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T?.self) { group in
            group.addTask { try await operation() }
            group.addTask {
                await sleep(seconds)
                return nil
            }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let value = first else { throw error }
            return value
        }
    }
}

/// LateChannel closes a channel that was given up on, including one the host opens only afterwards. Abandoning it
/// also fails the open it is waiting on, so whoever awaits that open settles at once.
final class LateChannel: Sendable {
    private let state = NIOLockedValueBox<(channel: Channel?, opening: EventLoopPromise<Channel>?, abandoned: Bool)>(
        (nil, nil, false))

    /// waits records the open this gate covers.
    func waits(for opening: EventLoopPromise<Channel>) {
        let abandoned = state.withLockedValue { value -> Bool in
            value.opening = opening
            return value.abandoned
        }
        if abandoned { opening.fail(CancellationError()) }
    }

    func adopt(_ channel: Channel) throws {
        let abandoned = state.withLockedValue { value -> Bool in
            value.channel = channel
            return value.abandoned
        }
        guard abandoned else { return }
        channel.close(promise: nil)
        throw CancellationError()
    }

    var isAbandoned: Bool { state.withLockedValue { $0.abandoned } }

    @Sendable func abandon() {
        let (channel, opening) = state.withLockedValue { value -> (Channel?, EventLoopPromise<Channel>?) in
            value.abandoned = true
            return (value.channel, value.opening)
        }
        opening?.fail(CancellationError())
        channel?.close(promise: nil)
    }
}

/// HostKeyCheck runs the host check before user authentication and keeps the key it accepted.
private final class HostKeyCheck: NIOSSHClientServerAuthenticationDelegate, Sendable {
    private let check: HostCheck
    private let accepted = NIOLockedValueBox<NIOSSHPublicKey?>(nil)

    init(_ check: HostCheck) { self.check = check }

    var presented: NIOSSHPublicKey? { accepted.withLockedValue { $0 } }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let fingerprint = HostKeyFingerprint.sha256(hostKey)
        switch check {
        case .pinned(let pinned) where pinned != hostKey:
            validationCompletePromise.fail(LinkError.hostKeyChanged(presented: fingerprint))
        case .fingerprints(let listed) where !listed.contains(fingerprint):
            validationCompletePromise.fail(LinkError.hostKeyNotInCode(presented: fingerprint))
        default:
            accepted.withLockedValue { $0 = hostKey }
            validationCompletePromise.succeed(())
        }
    }
}

/// OfferKey offers the phone's key once and nothing else. Being asked again means the host refused it; NIOSSH then
/// neither fails nor closes the connection, so `refused` ends the handshake.
private final class OfferKey: NIOSSHClientUserAuthenticationDelegate, Sendable {
    private let user: String
    private let key: NIOSSHPrivateKey
    private let refused: @Sendable () -> Void
    private let offered = NIOLockedValueBox(false)

    init(user: String, key: NIOSSHPrivateKey, refused: @escaping @Sendable () -> Void) {
        self.user = user
        self.key = key
        self.refused = refused
    }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        let first = offered.withLockedValue { value -> Bool in
            defer { value = true }
            return !value
        }
        guard first, availableMethods.contains(.publicKey) else {
            nextChallengePromise.succeed(nil)
            refused()
            return
        }
        nextChallengePromise.succeed(.init(username: user, serviceName: "", offer: .privateKey(.init(privateKey: key))))
    }
}

/// HandshakeWatcher completes once the host accepted the phone's key, or fails with the handshake's error.
private final class HandshakeWatcher: ChannelInboundHandler, Sendable {
    typealias InboundIn = Any
    private let done: EventLoopPromise<Void>

    init(_ done: EventLoopPromise<Void>) { self.done = done }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent { done.succeed(()) }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        done.fail(error)
        context.close(promise: nil)
    }
}
