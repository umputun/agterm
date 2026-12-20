import agtermCore
import Foundation
import Observation

/// CatalogFeed keeps one catalog stream open: a Mac window's, or agterm-server's one catalog. A stream that ends or
/// goes silent is opened again on its own, and the last snapshot stays, marked stale, until a fresh one arrives.
@MainActor
@Observable
final class CatalogFeed {
    /// silenceLimit is how long a stream may stay quiet; the server pings every 10 seconds.
    static let silenceLimit: TimeInterval = 35
    /// silent is `dropped` for a stream reopened after `silenceLimit`, whose own close is never reported.
    static let silent = "no session list updates for \(Int(silenceLimit)) seconds"

    /// Events are what a feed reports to its owner.
    struct Events {
        /// windowClosed is a Mac refusing the window as closed; the owner lists its windows again.
        var windowClosed: () -> Void = {}
        /// snapshot is each fresh whole catalog, the one moment its workspaces are known for certain.
        var snapshot: (CatalogSnapshot) -> Void = { _ in }
    }

    let window: UUID?
    /// snapshot is the last catalog taken, kept across a resubscription and a lost connection.
    private(set) var snapshot: CatalogSnapshot?
    /// fresh is true while `snapshot` belongs to the open subscription.
    private(set) var fresh = false
    /// refusal is why the host will not serve this catalog; the backoff never retries it, only `connected` does.
    private(set) var refusal: String?
    /// dropped is why the last stream ended, until a stream serves again; nil when it ended without saying.
    private(set) var dropped: String?

    @ObservationIgnored private let host: String
    @ObservationIgnored private let transport: RemotePresentationTransport
    @ObservationIgnored private let sleep: RemoteCatalogClient.Sleep
    @ObservationIgnored private let events: Events
    @ObservationIgnored private var link: RemotePresentationLink?
    @ObservationIgnored private var cursor = CatalogCursor()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var silence: Task<Void, Never>?

    init(window: UUID?, host: String, transport: RemotePresentationTransport, sleep: @escaping RemoteCatalogClient.Sleep,
         events: Events = Events()) {
        self.window = window
        self.host = host
        self.transport = transport
        self.sleep = sleep
        self.events = events
    }

    /// open subscribes afresh, replacing any stream or retry in progress.
    func open() {
        guard refusal == nil, let argv = try? RemoteSession.catalogCommand(host: host) else { return }
        close()
        let current = generation
        link = transport.open(argv, onLine: { [weak self] line in self?.receive(line, current) },
                              onClose: { [weak self] reason in self?.ended(current, reason) })
        send(.hello(CatalogHello(version: CatalogCodec.version, pageRows: true, window: window?.uuidString, activity: true)))
        listen(current)
    }

    /// close ends the stream and any retry, keeping the last snapshot.
    func close() {
        generation += 1
        retry?.cancel()
        retry = nil
        silence?.cancel()
        silence = nil
        let old = link
        link = nil
        old?.stop()
        cursor.reset()
        fresh = false
    }

    /// connected starts over after the host connection came back or a reload, with the backoff reset; a final refusal
    /// is asked again, since the host may serve the catalog now.
    func connected() {
        failures = 0
        refusal = nil
        dropped = nil
        open()
    }

    private func receive(_ line: Data, _ current: Int) {
        guard current == generation else { return }
        listen(current)
        switch cursor.take(line, host: host) {
        case .none:
            break
        case .snapshot:
            guard let taken = cursor.snapshot else { return }
            snapshot = taken
            fresh = true
            dropped = nil
            failures = 0
            events.snapshot(taken)
        case .changed:
            snapshot = cursor.snapshot
            if let snapshot { events.snapshot(snapshot) }
        case .reply(let frame):
            send(frame)
        case .resubscribe:
            // through the backoff: a snapshot past the cap or one that never decodes comes back on every subscription
            ended(current)
        case .refused(let reason, final: true):
            close()
            refusal = reason
        case .refused(_, final: false):
            close()
            events.windowClosed()
        }
    }

    /// ended opens the stream again after the backoff; a parent that cannot open it is the host link's to redial.
    private func ended(_ current: Int, _ reason: String? = nil) {
        guard current == generation else { return }
        close()
        dropped = reason.map(LinkFailure.bounded)
        let current = generation
        failures += 1
        let delay = RemoteRetryBackoff.delay(afterFailures: failures)
        retry = Task { [weak self, sleep] in
            await sleep(delay)
            guard let self, !Task.isCancelled, current == self.generation else { return }
            self.open()
        }
    }

    private func listen(_ current: Int) {
        silence?.cancel()
        silence = Task { [weak self, sleep] in
            await sleep(Self.silenceLimit)
            guard let self, !Task.isCancelled, current == self.generation else { return }
            self.dropped = Self.silent
            self.open()
        }
    }

    private func send(_ frame: CatalogFrame) {
        guard let line = try? CatalogCodec.encode(frame) else { return }
        link?.send(line)
    }
}
