import agtermCore
import Foundation
import Observation

/// MacFeed keeps a Mac's all-windows catalog stream open: the Mac lists its windows, and the feed asks for each window's
/// catalog one at a time, so a Mac with many windows never sends them all at once. A stream that ends or goes silent is
/// opened again on its own, and the last catalogs stay, marked stale, until fresh ones arrive.
@MainActor
@Observable
final class MacFeed {
    /// Catalog is one window's catalog as the feed holds it.
    struct Catalog: Equatable {
        var snapshot: CatalogSnapshot?
        /// fresh is true while `snapshot` belongs to the open stream's newest request for the window.
        var fresh = false
        /// refusal is why the Mac will not serve this window.
        var refusal: String?
    }

    /// rereads is how many times a window whose catalog cannot be followed is asked for again before it is given up.
    static let rereads = 2

    /// Events are what a feed reports to its owner.
    struct Events {
        /// catalog is a window's catalog after a change; `whole` marks a whole snapshot for the newest request.
        var catalog: (UUID, CatalogSnapshot, _ whole: Bool) -> Void = { _, _, _ in }
        /// removed is the windows the open stream's new window list no longer has.
        var removed: (Set<UUID>) -> Void = { _ in }
        /// listed is every window list's windows, the first one after a launch included.
        var listed: (Set<UUID>) -> Void = { _ in }
    }

    /// windows is the Mac's last window list, in its window order, kept across a lost stream.
    private(set) var windows: [CatalogWindowEntry] = []
    /// listed is true once the open stream sent its window list.
    private(set) var listed = false
    private(set) var catalogs: [UUID: Catalog] = [:]
    /// refusal is why the Mac will not serve this phone at all; only `connected` asks again.
    private(set) var refusal: String?
    /// dropped is why the last stream ended, until a stream serves again; nil when it ended without saying.
    private(set) var dropped: String?

    @ObservationIgnored private let host: String
    @ObservationIgnored private let transport: RemotePresentationTransport
    @ObservationIgnored private let sleep: RemoteCatalogClient.Sleep
    @ObservationIgnored private let events: Events
    @ObservationIgnored private var link: RemotePresentationLink?
    @ObservationIgnored private var cursors: [UUID: CatalogCursor] = [:]
    /// unanswered counts each window's asks whose hello has not come back; frames before the newest one are dropped.
    @ObservationIgnored private var unanswered: [UUID: Int] = [:]
    /// misreads counts each window's catalog failures since its last whole snapshot, a gap or an unreadable snapshot.
    @ObservationIgnored private var misreads: [UUID: Int] = [:]
    /// closedRetries counts each window's refusals as closed while the Mac still lists it, for the retry's backoff.
    @ObservationIgnored private var closedRetries: [UUID: Int] = [:]
    @ObservationIgnored private var queue: [UUID] = []
    @ObservationIgnored private var asking: UUID?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var retry: Task<Void, Never>?
    @ObservationIgnored private var silence: Task<Void, Never>?

    init(host: String, transport: RemotePresentationTransport, sleep: @escaping RemoteCatalogClient.Sleep, events: Events = Events()) {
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
        send(.hello(CatalogHello(version: CatalogCodec.version, activity: true, windows: true)))
        listen(current)
    }

    /// close ends the stream and any retry, keeping the last window list and catalogs, all stale.
    func close() {
        generation += 1
        retry?.cancel()
        retry = nil
        silence?.cancel()
        silence = nil
        let old = link
        link = nil
        old?.stop()
        cursors = [:]
        unanswered = [:]
        misreads = [:]
        closedRetries = [:]
        queue = []
        asking = nil
        listed = false
        for window in catalogs.keys { catalogs[window]?.fresh = false }
    }

    /// connected starts over after the host connection came back or a reload, with the backoff reset; a final refusal
    /// is asked again, since the Mac may serve the phone now.
    func connected() {
        failures = 0
        refusal = nil
        dropped = nil
        open()
    }

    /// refresh asks for `window`'s catalog again at once; its next whole snapshot is reported as `whole`.
    func refresh(_ window: UUID) {
        guard listed, windows.contains(where: { $0.id == window }) else { return }
        queue.removeAll { $0 == window }
        ask(window)
    }

    private func receive(_ line: Data, _ current: Int) {
        guard current == generation else { return }
        listen(current)
        guard let frame = try? CatalogCodec.decode(line) else { return ended(current) }
        switch frame {
        case .hello(let hello):
            if let reason = CatalogCursor.refusal(hello.versions, host: host) { refuse(reason) }
        case .windows(let entries):
            list(entries)
        case .window(let window, let inner):
            receive(inner, window: window, current)
        case .ping:
            send(.ack)
        case .refused(let reason, final: true):
            refuse(reason)
        case .refused(_, final: false):
            ended(current)
        default:
            break
        }
    }

    private func receive(_ frame: CatalogFrame, window: UUID, _ current: Int) {
        guard listed, windows.contains(where: { $0.id == window }) else { return }
        // a window given up on is still subscribed on the Mac, which closes the whole stream on an unanswered ping
        if case .ping = frame {
            send(.window(window, .ack))
            return
        }
        if let pending = unanswered[window], pending > 0 {
            // an ask is answered by its hello, or by a refusal sent in its place
            switch frame {
            case .hello, .refused: unanswered[window] = pending - 1
            default: return
            }
            guard pending == 1 else { return }
        }
        guard var cursor = cursors[window] else { return }
        let outcome = cursor.take(frame, host: host)
        cursors[window] = cursor
        switch outcome {
        case .none:
            break
        case .snapshot:
            guard let snapshot = cursor.snapshot else { return }
            catalogs[window] = Catalog(snapshot: snapshot, fresh: true)
            failures = 0
            misreads[window] = nil
            closedRetries[window] = nil
            events.catalog(window, snapshot, true)
            advance(past: window)
        case .changed:
            guard let snapshot = cursor.snapshot else { return }
            catalogs[window, default: Catalog()].snapshot = snapshot
            events.catalog(window, snapshot, false)
        case .reply(let reply):
            send(.window(window, reply))
        case .resubscribe:
            misread(window)
        case .refused(let reason, let final):
            catalogs[window, default: Catalog()].refusal = reason
            catalogs[window]?.fresh = false
            advance(past: window)
            if !final { retryClosed(window, current) }
        }
    }

    /// misread asks for a window whose catalog cannot be followed again, and gives it up after `rereads` tries, so one
    /// window's gap or oversized snapshot never restarts the others.
    private func misread(_ window: UUID) {
        let count = misreads[window, default: 0] + 1
        misreads[window] = count
        guard count > Self.rereads else { return ask(window) }
        let name = windows.first { $0.id == window }?.name ?? "a window"
        catalogs[window, default: Catalog()].refusal = "\(host) sent \(name)'s sessions in a form this iPhone cannot read"
        catalogs[window]?.fresh = false
        unanswered[window] = nil
        cursors[window] = nil
        advance(past: window)
    }

    /// retryClosed asks again, after the backoff, for a window refused as closed that the Mac still lists: it may have
    /// reopened without the list changing.
    private func retryClosed(_ window: UUID, _ current: Int) {
        let count = closedRetries[window, default: 0] + 1
        closedRetries[window] = count
        Task { [weak self, sleep] in
            await sleep(RemoteRetryBackoff.delay(afterFailures: count))
            // a whole snapshot or a later refusal since this one took the window over
            guard let self, current == self.generation, self.closedRetries[window] == count,
                  self.windows.contains(where: { $0.id == window }) else { return }
            self.queue.removeAll { $0 == window }
            self.queue.append(window)
            self.askNext()
        }
    }

    /// list takes the Mac's window list: windows gone drop their catalogs, and new ones are asked for in turn.
    private func list(_ entries: [CatalogWindowEntry]) {
        let ids = Set(entries.map(\.id))
        let removed = Set(windows.map(\.id)).subtracting(ids)
        windows = entries
        listed = true
        dropped = nil
        if !removed.isEmpty { events.removed(removed) }
        events.listed(ids)
        for window in Array(catalogs.keys) where !ids.contains(window) { catalogs[window] = nil }
        cursors = cursors.filter { ids.contains($0.key) }
        unanswered = unanswered.filter { ids.contains($0.key) }
        misreads = misreads.filter { ids.contains($0.key) }
        closedRetries = closedRetries.filter { ids.contains($0.key) }
        queue.removeAll { !ids.contains($0) }
        if let asking, !ids.contains(asking) { self.asking = nil }
        for entry in entries where cursors[entry.id] == nil && !queue.contains(entry.id) { queue.append(entry.id) }
        askNext()
    }

    private func ask(_ window: UUID) {
        cursors[window] = CatalogCursor()
        unanswered[window, default: 0] += 1
        catalogs[window, default: Catalog()].fresh = false
        send(.window(window, .hello(CatalogHello(version: CatalogCodec.version, pageRows: true, activity: true, panel: true))))
    }

    private func askNext() {
        guard asking == nil, !queue.isEmpty else { return }
        let next = queue.removeFirst()
        asking = next
        ask(next)
    }

    private func advance(past window: UUID) {
        guard asking == window else { return }
        asking = nil
        askNext()
    }

    private func refuse(_ reason: String) {
        close()
        refusal = reason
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
            await sleep(CatalogFeed.silenceLimit)
            guard let self, !Task.isCancelled, current == self.generation else { return }
            self.dropped = CatalogFeed.silent
            self.open()
        }
    }

    private func send(_ frame: CatalogFrame) {
        guard let line = try? CatalogCodec.encode(frame) else { return }
        link?.send(line)
    }
}
