import agtermCore
import Foundation
import LocalAuthentication
import NIOSSH
import Observation
import os

/// KeySource gives the phone's private key for one dial, asking for Face ID first when the key needs it.
@MainActor
protocol KeySource: AnyObject {
    /// publicKeyLine is the key as authorized_keys takes it, which pairing sends to the host.
    var publicKeyLine: String { get }
    func signingKey() async throws -> NIOSSHPrivateKey
    /// forget drops a kept Face ID answer the Secure Enclave no longer takes.
    func forget()
}

/// LinkTiming holds the deadlines of a host connection and the sleep that measures them and the redial backoff.
struct LinkTiming: Sendable {
    var connect: TimeInterval = 10
    var open: TimeInterval = 10
    var run: TimeInterval = 15
    /// confirm bounds a pairing request the host confirms: its two-minute window plus the host's own margin.
    var confirm: TimeInterval = 150
    var sleep: RemoteCatalogClient.Sleep = { try? await Task.sleep(for: .seconds($0)) }
}

/// HostLink owns the one ssh connection to a paired host: it dials, redials after a loss with the remote clients'
/// backoff, and serves the core clients' channels over whichever connection is current.
@MainActor
@Observable
final class HostLink {
    enum State: Equatable {
        /// idle is a link nobody wants now, such as one of a backgrounded app.
        case idle
        case connecting
        case connected
        /// reconnecting is a connection lost after it was up, being dialed again.
        case reconnecting
        /// unreachable is a host not reached since the link was started, still being dialed.
        case unreachable
        /// stopped waits for the user: a changed host key, a refused phone key or a declined Face ID.
        case stopped(LinkError)
    }

    private static let logger = Logger(subsystem: "com.umputun.agterm.ios", category: "link")

    private(set) var state = State.idle
    /// failure is why the last dial failed while the link keeps dialing; nil once it connects, stops or is suspended.
    private(set) var failure: String?
    /// dialing is a connection attempt under way, not one waiting out the backoff.
    private(set) var dialing = false
    let host: Host
    /// onConnected runs each time a connection comes up, so the streams over it can open again.
    @ObservationIgnored var onConnected: () -> Void = {}

    @ObservationIgnored private let keys: KeySource
    @ObservationIgnored private let timing: LinkTiming
    @ObservationIgnored private let seen: @MainActor (Date) -> Void
    @ObservationIgnored private var parent: SSHParent?
    @ObservationIgnored private var budget = ChannelBudget()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var attempt: Task<Void, Never>?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var everConnected = false

    init(host: Host, keys: KeySource, timing: LinkTiming = LinkTiming(), seen: @escaping @MainActor (Date) -> Void = { _ in }) {
        self.host = host
        self.keys = keys
        self.timing = timing
        self.seen = seen
    }

    /// start dials unless a connection or an attempt is already there, or the link waits for the user.
    func start() {
        guard parent == nil, attempt == nil else { return }
        if case .stopped(let reason) = state, reason != .presenceNeeded { return }
        dial(after: 0)
    }

    /// retry dials at once on a tap, also after a refused key, which the user may have installed since.
    func retry() {
        if case .stopped(.hostKeyChanged) = state { return }
        failures = 0
        closeParent()
        dial(after: 0)
    }

    /// suspend drops the connection, the attempt and the redial, as backgrounding or removing the host needs.
    func suspend() {
        generation += 1
        attempt?.cancel()
        attempt = nil
        dialing = false
        closeParent()
        everConnected = false
        failure = nil
        if case .stopped(let reason) = state, reason != .presenceNeeded { return }
        state = .idle
    }

    /// transport carries the core clients' streams of one kind over the current connection.
    func transport(_ kind: ChannelKind) -> RemotePresentationTransport {
        LinkTransport(link: self, kind: kind)
    }

    /// run is the catalog client's runner: one command to its end within the run deadline, or `-1` with no output.
    func run(_ argv: [String], stdin: Data? = nil) async -> (status: Int32, stdout: String) {
        await run(argv, deadline: timing.run, stdin: stdin)
    }

    /// run runs one command, its deadline covering the wait for a slot, the channel open and the reply. A command whose
    /// task is cancelled before it is sent never runs. `stdin` is the command's whole input.
    func run(_ argv: [String], deadline: TimeInterval, stdin: Data? = nil) async -> (status: Int32, stdout: String) {
        (try? await attempt(argv, deadline: deadline, stdin: stdin)) ?? (-1, "")
    }

    /// attempt is `run` that throws the error `run` turns into `-1`.
    func attempt(_ argv: [String], deadline: TimeInterval? = nil, stdin: Data? = nil) async throws -> (status: Int32, stdout: String) {
        guard let command = RemoteCommand(argv: argv) else { throw LinkError.closed("not a remote command") }
        guard let parent else { throw LinkError.closed("not connected") }
        let budget = budget
        do {
            return try await Deadline.bounded(deadline ?? timing.run, sleep: timing.sleep, error: .timedOut("run")) {
                guard await budget.queue(.oneShot) else { throw LinkError.closed("no slot") }
                do {
                    let result = try await parent.run(command, stdin: stdin)
                    await budget.release(.oneShot)
                    return result
                } catch {
                    await budget.release(.oneShot)
                    throw error
                }
            }
        } catch {
            Self.logger.notice("run failed: \(String(describing: error), privacy: .public)")
            throw error
        }
    }

    fileprivate func openStream(_ argv: [String], kind: ChannelKind, onLine: @escaping @MainActor (Data) -> Void,
                                onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
        guard let parent, budget.take(kind) else {
            let link = StreamLink(onLine: onLine, onClose: onClose, release: {})
            link.fail(parent == nil ? .closed("not connected") : .channelLimit(kind))
            return link
        }
        let budget = budget
        let link = StreamLink(onLine: onLine, onClose: onClose, release: { budget.release(kind) })
        guard let command = RemoteCommand(argv: argv) else {
            link.fail(.closed("not a remote command"))
            return link
        }
        let (events, gate) = (link.events, link.gate)
        Task {
            do {
                link.attach(try await parent.openChild(command: command.line, pty: command.pty, events: events, gate: gate))
            } catch {
                link.fail(error as? LinkError ?? .closed(String(describing: error)))
            }
        }
        let current = generation
        Task { [timing] in
            await timing.sleep(timing.open)
            guard link.isOpening else { return }
            link.fail(.timedOut("open"))
            // an open that never answers means the connection went silent without an end, as after a network change
            self.connectionLost(current)
        }
        return link
    }

    /// attach opens a pane attach on the connection's one attach slot, its pty sized to `grid` from the first request.
    /// A link that could not open ends at once with `.lost`.
    func attach(_ argv: [String], grid: PtyGrid, onStart: @escaping @MainActor () -> Void,
                onOutput: @escaping @MainActor (Data) -> Void, onEnd: @escaping @MainActor (AttachEnd) -> Void) -> AttachLink {
        guard let parent, budget.take(.attach) else {
            let link = AttachLink(grid: grid, onStart: onStart, onOutput: onOutput, onEnd: onEnd, release: {})
            link.fail(parent == nil ? .closed("not connected") : .channelLimit(.attach))
            return link
        }
        let budget = budget
        let link = AttachLink(grid: grid, onStart: onStart, onOutput: onOutput, onEnd: onEnd, release: { budget.release(.attach) })
        guard let command = RemoteCommand(argv: argv), command.pty else {
            link.fail(.closed("not a pty command"))
            return link
        }
        let (events, gate) = (link.events, link.gate)
        Task {
            do {
                link.attach(try await parent.openChild(command: command.line, pty: true, grid: grid, events: events, gate: gate))
            } catch {
                link.fail(error as? LinkError ?? .closed(String(describing: error)))
            }
        }
        let current = generation
        Task { [timing] in
            await timing.sleep(timing.open)
            guard link.isOpening else { return }
            link.fail(.timedOut("open"))
            self.connectionLost(current)
        }
        return link
    }

    /// pageLink is a page channel running `argv` once `start` is called; it waits for a free page slot rather than being
    /// refused, and the origin's claim deadline bounds that wait.
    func pageLink(_ argv: [String]) -> PageLink {
        PageLink { [weak self] link in self?.openPage(argv, link) }
    }

    /// pageForward is a forward to `page` over the current connection, nil with no connection, a page off the host's
    /// loopback or no free local port.
    func pageForward(_ page: ForwardedPage, onRefused: @escaping @Sendable () -> Void) -> PhoneForward? {
        parent.flatMap { PhoneForward(page, over: $0, onRefused: onRefused) }
    }

    /// KeyUpgrade is the host's answer to `upgradeKey`.
    enum KeyUpgrade {
        case changed, current, failed
    }

    /// upgradeKey asks the host to give this phone's key line the current options. sshd applies them only at the next
    /// authentication, so a changed line redials the connection it was asked over, unless that one was since dropped.
    func upgradeKey() async -> KeyUpgrade {
        guard let argv = try? RemoteSession.phoneUpgradeCommand(host: host.address, key: keys.publicKeyLine) else { return .failed }
        let current = generation
        let reply = await run(argv)
        guard reply.status == 0 else { return .failed }
        switch reply.stdout.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "changed":
            if current == generation, parent != nil { retry() }
            return .changed
        case "current": return .current
        default: return .failed
        }
    }

    private func openPage(_ argv: [String], _ link: PageLink) {
        guard let parent, let command = RemoteCommand(argv: argv) else { return link.fail(parent == nil ? "no connection" : "bad command") }
        let (budget, timing, current) = (budget, timing, generation)
        let (events, gate) = (link.events, link.gate)
        link.opening = Task { [weak self] in
            guard await budget.queue(.page) else { return link.fail("no page slot") }
            link.holdSlot { budget.release(.page) }
            Task { [weak self] in
                await timing.sleep(timing.open)
                guard link.isOpening else { return }
                link.fail(String(describing: LinkError.timedOut("open")))
                self?.connectionLost(current)
            }
            do {
                link.attach(try await parent.openChild(command: command.line, pty: command.pty, events: events, gate: gate))
            } catch {
                link.fail(String(describing: error))
            }
        }
    }

    private func dial(after delay: TimeInterval) {
        attempt?.cancel()
        generation += 1
        let current = generation
        if case .stopped = state { state = .connecting }
        if state == .idle { state = .connecting }
        if state == .connected { state = .reconnecting }
        dialing = delay == 0
        attempt = Task { [host, keys, timing] in
            if delay > 0 { await timing.sleep(delay) }
            guard !Task.isCancelled, current == self.generation else { return }
            self.dialing = true
            do {
                let key = try await keys.signingKey()
                guard !Task.isCancelled, current == self.generation else { return }
                let pinned = try NIOSSHPublicKey(openSSHPublicKey: host.hostKey)
                let parent = try await SSHParent.connect(to: SSHTarget(host: host.address, port: host.port, user: host.user), key: key,
                                                         check: .pinned(pinned), deadline: timing.connect, sleep: timing.sleep)
                guard !Task.isCancelled, current == self.generation else {
                    parent.close()
                    return
                }
                self.adopt(parent, generation: current)
            } catch {
                guard current == self.generation else { return }
                self.failed(error)
            }
        }
    }

    private func adopt(_ parent: SSHParent, generation current: Int) {
        attempt = nil
        dialing = false
        self.parent = parent
        budget = ChannelBudget()
        failures = 0
        everConnected = true
        failure = nil
        state = .connected
        seen(Date())
        onConnected()
        parent.closed.whenComplete { _ in
            Task { @MainActor in self.connectionLost(current) }
        }
    }

    private func connectionLost(_ lost: Int) {
        guard lost == generation, parent != nil else { return }
        closeParent()
        state = .reconnecting
        failures += 1
        dial(after: RemoteRetryBackoff.delay(afterFailures: failures))
    }

    private func failed(_ error: Error) {
        attempt = nil
        dialing = false
        if (error as NSError).domain == LAError.errorDomain {
            keys.forget()
            failure = nil
            state = .stopped(.presenceNeeded)
            return
        }
        if let reason = error as? LinkError, reason.waitsForUser {
            failure = nil
            state = .stopped(reason)
            return
        }
        Self.logger.notice("dial failed: \(String(describing: error), privacy: .public)")
        failure = LinkFailure.words(error)
        failures += 1
        state = everConnected ? .reconnecting : .unreachable
        dial(after: RemoteRetryBackoff.delay(afterFailures: failures))
    }

    private func closeParent() {
        budget.close()
        parent?.close()
        parent = nil
    }
}

/// LinkTransport is a `RemotePresentationTransport` for one kind of stream over a host link.
@MainActor
private final class LinkTransport: RemotePresentationTransport {
    private let link: HostLink
    private let kind: ChannelKind

    init(link: HostLink, kind: ChannelKind) {
        self.link = link
        self.kind = kind
    }

    func open(_ argv: [String], onLine: @escaping @MainActor (Data) -> Void,
              onClose: @escaping @MainActor (String) -> Void) -> RemotePresentationLink {
        link.openStream(argv, kind: kind, onLine: onLine, onClose: onClose)
    }
}
