import agtermCore
import CryptoKit
import Foundation
import NIOConcurrencyHelpers
import NIOCore
import NIOPosix
import NIOSSH
@testable import agterm

/// TestSSHServer is an ssh server on 127.0.0.1 whose replies to each command a test scripts.
final class TestSSHServer: Sendable {
    enum Reply: Sendable {
        case exit(stdout: String, status: Int)
        case refuseExec
        /// silent never answers the exec request.
        case silent
        /// stream accepts and stays open; `emit` writes to it.
        case stream
        /// streamWith is a stream that writes its first output right after the host accepted the command.
        case streamWith(String)
        /// exitAfterInput answers once the client has sent its whole stdin, as a command reading its input does.
        case exitAfterInput(stdout: String, status: Int)

        /// redeemed answers `phone redeem` as a host that installed the key, and nil for any other command.
        nonisolated static func redeemed(_ command: String) -> Reply? {
            command.contains("phone redeem") ? .exitAfterInput(stdout: #"{"added":true}"#, status: 0) : nil
        }
    }

    struct Seen: Sendable {
        var authRequests = 0
        /// authenticated are the user keys the server accepted, in order, as authorized_keys lines.
        var authenticated: [String] = []
        var connections = 0
        var openConnections = 0
        /// mostOpenAtOnce is the peak of connections open together.
        var mostOpenAtOnce = 0
        var commands: [String] = []
        var stdin = Data()
        var channelOpens = 0
        var ptyRequests = 0
        /// grids are the sizes the pty requests asked for, as "COLSxROWS".
        var grids: [String] = []
        /// resizes are the window changes received, as "COLSxROWS".
        var resizes: [String] = []
        var channelCloses = 0
    }

    struct Shared {
        var seen = Seen()
        var accepted: [NIOSSHPublicKey]
        var open: [Channel] = []
        var streams: [Channel] = []
        /// held collects auth answers while `holdAuth` is in effect; nil answers at once.
        var held: [EventLoopPromise<NIOSSHUserAuthenticationOutcome>]?
        /// heldOpens keeps channel open confirmations while `holdOpens` is in effect.
        var heldOpens: [EventLoopPromise<Void>]?
        /// heldPTY keeps pty replies while `holdPTY` is in effect.
        var heldPTY: [Channel]?
        /// inputs is what each channel received, so a stream can be picked by what its client sent.
        var inputs: [ObjectIdentifier: Data] = [:]
    }

    let hostKey: NIOSSHPrivateKey
    let port: Int
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let listener: Channel
    private let state: NIOLockedValueBox<Shared>
    private let reply: @Sendable (String) -> Reply

    init(port: Int = 0, hostKey: NIOSSHPrivateKey = NIOSSHPrivateKey(ed25519Key: .init()), accept: [NIOSSHPublicKey],
         refusesPTY: Bool = false, reply: @escaping @Sendable (String) -> Reply = { _ in .exit(stdout: "", status: 0) }) throws {
        let state = NIOLockedValueBox(Shared(accepted: accept))
        self.state = state
        self.reply = reply
        self.hostKey = hostKey
        let auth = Auth(state: state)
        let children = Children(state: state, refusesPTY: refusesPTY, reply: reply)
        listener = try ServerBootstrap(group: group)
            .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .childChannelInitializer { channel in
                state.withLockedValue {
                    $0.seen.connections += 1
                    $0.seen.openConnections += 1
                    $0.seen.mostOpenAtOnce = max($0.seen.mostOpenAtOnce, $0.seen.openConnections)
                    $0.open.append(channel)
                }
                channel.closeFuture.whenComplete { _ in state.withLockedValue { $0.seen.openConnections -= 1 } }
                return channel.eventLoop.makeCompletedFuture {
                    try channel.pipeline.syncOperations.addHandler(NIOSSHHandler(
                        role: .server(.init(hostKeys: [hostKey], userAuthDelegate: auth)),
                        allocator: channel.allocator, inboundChildChannelInitializer: children.initialize))
                }
            }
            .bind(host: "127.0.0.1", port: port).wait()
        self.port = listener.localAddress?.port ?? 0
    }

    var seen: Seen { state.withLockedValue { $0.seen } }

    /// accept changes which user keys the server takes.
    func accept(_ keys: [NIOSSHPublicKey]) {
        state.withLockedValue { $0.accepted = keys }
    }

    /// holdAuth keeps every authentication answer until `releaseAuth`, as a slow host would.
    func holdAuth() {
        state.withLockedValue { $0.held = [] }
    }

    /// releaseAuth answers the held authentications: success for an accepted key.
    func releaseAuth() {
        let held = state.withLockedValue { value -> [EventLoopPromise<NIOSSHUserAuthenticationOutcome>] in
            defer { value.held = nil }
            return value.held ?? []
        }
        for promise in held { promise.succeed(.success) }
    }

    /// holdOpens keeps every channel open unconfirmed until `releaseOpens`.
    func holdOpens() {
        state.withLockedValue { $0.heldOpens = [] }
    }

    func releaseOpens() {
        let held = state.withLockedValue { value -> [EventLoopPromise<Void>] in
            defer { value.heldOpens = nil }
            return value.heldOpens ?? []
        }
        for promise in held { promise.succeed() }
    }

    /// holdPTY keeps every pty reply until `releasePTY`.
    func holdPTY() {
        state.withLockedValue { $0.heldPTY = [] }
    }

    func releasePTY() {
        let held = state.withLockedValue { value -> [Channel] in
            defer { value.heldPTY = nil }
            return value.heldPTY ?? []
        }
        for channel in held { channel.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil) }
    }

    var streamsOpened: Int { state.withLockedValue { $0.streams.count } }

    /// streamsOpened counts the streams, ended ones included, whose client sent `marker`.
    func streamsOpened(sent marker: String) -> Int { streams(sent: marker).count }

    /// endStreams closes every open stream from the host's side, or only those whose client sent `marker`.
    func endStreams(sent marker: String? = nil) {
        for channel in streams(sent: marker) { channel.close(promise: nil) }
    }

    /// emit writes `text` to every open stream, or only to those whose client sent `marker`.
    func emit(_ text: String, sent marker: String? = nil) {
        emit(Data(text.utf8), sent: marker)
    }

    /// emit writes `data` to every open stream, or only to those whose client sent `marker`.
    func emit(_ data: Data, sent marker: String? = nil) {
        for channel in streams(sent: marker) {
            var buffer = channel.allocator.buffer(capacity: data.count)
            buffer.writeBytes(data)
            channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
        }
    }

    private func streams(sent marker: String?) -> [Channel] {
        state.withLockedValue { value in
            guard let marker else { return value.streams }
            return value.streams.filter { channel in
                value.inputs[ObjectIdentifier(channel)].map { String(decoding: $0, as: UTF8.self).contains(marker) } == true
            }
        }
    }

    /// exitStreams ends every open stream with `status`, as a command that exits does.
    func exitStreams(status: Int) {
        for channel in state.withLockedValue({ $0.streams }) {
            channel.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: status)).whenComplete { _ in
                channel.close(promise: nil)
            }
        }
    }

    /// dropConnections closes every connection, as a host restart or a lost network would.
    func dropConnections() {
        for channel in state.withLockedValue({ $0.open }) { channel.close(promise: nil) }
    }

    func stop() {
        dropConnections()
        listener.close(promise: nil)
        try? group.syncShutdownGracefully()
    }

    private final class Auth: NIOSSHServerUserAuthenticationDelegate, Sendable {
        let state: NIOLockedValueBox<Shared>

        init(state: NIOLockedValueBox<Shared>) {
            self.state = state
        }

        var supportedAuthenticationMethods: NIOSSHAvailableUserAuthenticationMethods { .publicKey }

        func requestReceived(request: NIOSSHUserAuthenticationRequest,
                             responsePromise: EventLoopPromise<NIOSSHUserAuthenticationOutcome>) {
            let (ok, held) = state.withLockedValue { value -> (Bool, Bool) in
                value.seen.authRequests += 1
                guard case .publicKey(let offered) = request.request, value.accepted.contains(offered.publicKey) else {
                    return (false, false)
                }
                value.seen.authenticated.append(String(openSSHPublicKey: offered.publicKey))
                guard value.held != nil else { return (true, false) }
                value.held?.append(responsePromise)
                return (true, true)
            }
            guard !held else { return }
            responsePromise.succeed(ok ? .success : .failure)
        }
    }

    private final class Children: Sendable {
        let state: NIOLockedValueBox<Shared>
        let refusesPTY: Bool
        let reply: @Sendable (String) -> Reply

        init(state: NIOLockedValueBox<Shared>,
             refusesPTY: Bool, reply: @escaping @Sendable (String) -> Reply) {
            self.state = state
            self.refusesPTY = refusesPTY
            self.reply = reply
        }

        func initialize(_ channel: Channel, _ type: SSHChannelType) -> EventLoopFuture<Void> {
            let (state, refusesPTY, reply) = (state, refusesPTY, reply)
            let added = channel.eventLoop.makeCompletedFuture {
                try channel.pipeline.syncOperations.addHandler(ServerCommand(state: state, refusesPTY: refusesPTY, reply: reply))
            }
            let held = state.withLockedValue { value -> EventLoopPromise<Void>? in
                value.seen.channelOpens += 1
                guard value.heldOpens != nil else { return nil }
                let promise = channel.eventLoop.makePromise(of: Void.self)
                value.heldOpens?.append(promise)
                return promise
            }
            guard let held else { return added }
            return added.flatMap { held.futureResult }
        }
    }

    private final class ServerCommand: ChannelInboundHandler {
        typealias InboundIn = SSHChannelData
        let state: NIOLockedValueBox<Shared>
        let refusesPTY: Bool
        let reply: @Sendable (String) -> Reply
        private var afterInput: (stdout: String, status: Int)?

        init(state: NIOLockedValueBox<Shared>,
             refusesPTY: Bool, reply: @escaping @Sendable (String) -> Reply) {
            self.state = state
            self.refusesPTY = refusesPTY
            self.reply = reply
        }

        func handlerAdded(context: ChannelHandlerContext) {
            try? context.channel.syncOptions?.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
        }

        func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
            switch event {
            case ChannelEvent.inputClosed:
                guard let (stdout, status) = afterInput else { return }
                afterInput = nil
                exit(stdout, status, context.channel)
            case let pty as SSHChannelRequestEvent.PseudoTerminalRequest:
                let held = state.withLockedValue { value -> Bool in
                    value.seen.ptyRequests += 1
                    value.seen.grids.append("\(pty.terminalCharacterWidth)x\(pty.terminalRowHeight)")
                    guard value.heldPTY != nil else { return false }
                    value.heldPTY?.append(context.channel)
                    return true
                }
                if held { return }
                if refusesPTY {
                    context.triggerUserOutboundEvent(ChannelFailureEvent(), promise: nil)
                } else {
                    context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
                }
            case let change as SSHChannelRequestEvent.WindowChangeRequest:
                state.withLockedValue { $0.seen.resizes.append("\(change.terminalCharacterWidth)x\(change.terminalRowHeight)") }
            case let exec as SSHChannelRequestEvent.ExecRequest:
                state.withLockedValue { $0.seen.commands.append(exec.command) }
                answer(exec.command, context: context)
            default:
                context.fireUserInboundEventTriggered(event)
            }
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            let message = unwrapInboundIn(data)
            guard case .byteBuffer(let buffer) = message.data else { return }
            state.withLockedValue {
                $0.seen.stdin.append(contentsOf: buffer.readableBytesView)
                $0.inputs[ObjectIdentifier(context.channel), default: Data()].append(contentsOf: buffer.readableBytesView)
            }
        }

        func channelInactive(context: ChannelHandlerContext) {
            state.withLockedValue { $0.seen.channelCloses += 1 }
            context.fireChannelInactive()
        }

        private func exit(_ stdout: String, _ status: Int, _ channel: Channel) {
            var buffer = channel.allocator.buffer(capacity: stdout.utf8.count)
            buffer.writeString(stdout)
            channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer))).whenComplete { _ in
                channel.triggerUserOutboundEvent(SSHChannelRequestEvent.ExitStatus(exitStatus: status), promise: nil)
                channel.close(promise: nil)
            }
        }

        private func answer(_ command: String, context: ChannelHandlerContext) {
            switch reply(command) {
            case .exit(let stdout, let status):
                context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
                exit(stdout, status, context.channel)
            case .exitAfterInput(let stdout, let status):
                afterInput = (stdout, status)
                context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
            case .refuseExec:
                context.triggerUserOutboundEvent(ChannelFailureEvent(), promise: nil)
            case .silent:
                break
            case .stream:
                state.withLockedValue { $0.streams.append(context.channel) }
                context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
            case .streamWith(let first):
                state.withLockedValue { $0.streams.append(context.channel) }
                context.triggerUserOutboundEvent(ChannelSuccessEvent(), promise: nil)
                var buffer = context.channel.allocator.buffer(capacity: first.utf8.count)
                buffer.writeString(first)
                context.channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)), promise: nil)
            }
        }
    }
}

/// SilentListener accepts TCP connections and never speaks ssh, like a host that went quiet mid-handshake.
final class SilentListener: Sendable {
    let port: Int
    private let group = MultiThreadedEventLoopGroup(numberOfThreads: 1)
    private let listener: Channel

    init() throws {
        listener = try ServerBootstrap(group: group).bind(host: "127.0.0.1", port: 0).wait()
        self.port = listener.localAddress?.port ?? 0
    }

    func stop() {
        listener.close(promise: nil)
        try? group.syncShutdownGracefully()
    }
}

/// ManualSleep holds every sleep until the test fires its duration, so deadlines and backoff never wait on the clock.
final class ManualSleep: Sendable {
    private let waiters = NIOLockedValueBox<[(id: UUID, seconds: TimeInterval, resume: CheckedContinuation<Void, Never>)]>([])

    var sleep: @Sendable (TimeInterval) async -> Void {
        { [self] seconds in
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let cancelled = waiters.withLockedValue { value -> Bool in
                        guard !Task.isCancelled else { return true }
                        value.append((id, seconds, continuation))
                        return false
                    }
                    if cancelled { continuation.resume() }
                }
            } onCancel: {
                wake { $0.id == id }
            }
        }
    }

    var pending: [TimeInterval] { waiters.withLockedValue { $0.map(\.seconds) } }

    /// fire ends every sleep of `seconds`; it returns how many it woke.
    @discardableResult
    func fire(_ seconds: TimeInterval) -> Int {
        wake { $0.seconds == seconds }
    }

    @discardableResult
    private func wake(_ match: (_ waiter: (id: UUID, seconds: TimeInterval, resume: CheckedContinuation<Void, Never>)) -> Bool) -> Int {
        let woken = waiters.withLockedValue { value in
            let woken = value.filter(match)
            value.removeAll(where: match)
            return woken
        }
        for waiter in woken { waiter.resume.resume() }
        return woken.count
    }
}

/// FakeKeys hands out one software key, or fails the way a declined Face ID does.
@MainActor
final class FakeKeys: KeySource {
    let key = P256.Signing.PrivateKey()
    var declines = false
    var refusal: Error?
    private(set) var asked = 0
    private(set) var forgotten = 0

    var publicKey: NIOSSHPublicKey { NIOSSHPrivateKey(p256Key: key).publicKey }

    var publicKeyLine: String { String(openSSHPublicKey: publicKey) + " agterm-phone" }

    func signingKey() async throws -> NIOSSHPrivateKey {
        asked += 1
        if declines { throw LinkError.presenceNeeded }
        if let refusal { throw refusal }
        return NIOSSHPrivateKey(p256Key: key)
    }

    func forget() {
        forgotten += 1
    }
}

/// eventually polls `condition` on the main actor until it holds or `seconds` pass.
@MainActor
func eventually(_ seconds: TimeInterval = 10, _ condition: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

enum CatalogFixture {
    static let versions = CatalogVersions(server: "1", protocolVersion: 1, catalog: CatalogCodec.version)

    static func session(_ name: String, id: UUID = UUID(), parent: UUID? = nil, status: AgentStatus? = nil,
                        context: String? = nil, ended: Bool = false) -> CatalogSession {
        CatalogSession(fields: CatalogSessionFields(
            id: id, name: name, parent: parent, cwd: "/tmp", primary: UUID(), axis: nil, shown: false,
            lifecycle: ended ? .ended : .live, context: context,
            status: status.map { CatalogStatus(state: $0, pane: .identity(UUID())) }), panes: [])
    }

    static func workspace(_ name: String, id: UUID = UUID(), _ sessions: [CatalogSession]) -> CatalogWorkspace {
        CatalogWorkspace(id: id, name: name, sessions: sessions)
    }

    static func snapshot(epoch: String = "e1", rev: Int = 1, _ workspaces: [CatalogWorkspace]) -> CatalogSnapshot {
        CatalogSnapshot(epoch: epoch, rev: rev, catalogID: UUID(), versions: versions, workspaces: workspaces)
    }

    static func line(_ frame: CatalogFrame) -> Data {
        (try? CatalogCodec.encode(frame)) ?? Data()
    }

    static func text(_ frames: [CatalogFrame]) -> String {
        frames.map { String(decoding: line($0), as: UTF8.self) }.joined()
    }

    static func hello(epoch: String = "e1") -> CatalogFrame {
        .hello(CatalogHello(version: CatalogCodec.version, epoch: epoch, versions: versions))
    }
}

enum AskFixture {
    static let buttons = [ControlAskButton(id: "decline", label: "In Claude"), ControlAskButton(id: "send", label: "Send")]
    static let choices = [ControlAskChoice(id: "0", label: "Yes"), ControlAskChoice(id: "1", label: "No")]
    static let radio = AskForm.choices(AskChoiceForm(choices: choices, other: "Other"))
    static let checkbox = AskForm.choices(AskChoiceForm(choices: choices, multiple: true, other: "Other"))
    static let line = AskForm.input(AskInputForm(mode: .line))
    static let multiline = AskForm.input(AskInputForm(mode: .multiline))

    static func request(_ form: AskForm? = nil, id: String = "a1", pane: PresentationPane? = nil, remaining: Double? = nil,
                        offer: Int? = 3) -> PresentationAsk {
        let pending = PendingAsk(id: id, title: "Which?", message: "Claude Code", buttons: buttons, defaultID: "send", form: form,
                                 cancelID: "decline")
        var request = PresentationAsk(pending, pane: pane, owner: 2, offer: offer)
        request.remaining = remaining
        return request
    }
}
