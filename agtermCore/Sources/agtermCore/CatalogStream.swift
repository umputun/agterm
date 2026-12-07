import Foundation

private let catalogLog = CoreLog(category: "CatalogStream")

/// CatalogSubscription is a host's answer to a viewer's hello: the hub and versions serving it, or why not.
public enum CatalogSubscription {
    case serve(CatalogHub, CatalogVersions)
    /// refuse sends the reason as the stream's last frame; a final refusal stops the viewer's retries.
    case refuse(reason: String, final: Bool)
}

/// CatalogWindowsSubscription is a Mac's answer to an all-windows hello: its versions and the windows it serves.
public enum CatalogWindowsSubscription {
    case serve(CatalogVersions, [CatalogWindowEntry])
    case refuse(reason: String, final: Bool)
}

/// CatalogStreamHost serves catalog streams: agterm-server's one catalog, or a Mac's windows. Adoption,
/// subscription and the heartbeat are shared through this protocol's extension.
@MainActor
public protocol CatalogStreamHost: AnyObject {
    var catalogStreams: [CatalogStream] { get set }
    var catalogHeartbeat: Task<Void, Never>? { get set }
    /// catalogHelloDeadline is how long a stream may go without its hello before it is closed.
    var catalogHelloDeadline: TimeInterval { get }
    var catalogHubs: [CatalogHub] { get }
    func catalogSubscription(for hello: CatalogHello) -> CatalogSubscription
    /// catalogWindows answers an all-windows hello; each window is then subscribed through `catalogSubscription`.
    func catalogWindows(for hello: CatalogHello) -> CatalogWindowsSubscription
    /// catalogViewersChanged follows every subscribe and unsubscribe.
    func catalogViewersChanged()
    /// catalogNow and catalogStaleTimeout judge an all-windows stream's own ping, as each hub judges its viewers'.
    func catalogNow() -> Date
    var catalogStaleTimeout: TimeInterval { get }
}

/// CatalogStream is one viewer's catalog stream: a hub's sink on one side, a `ControlStreamOwner` on the other.
/// The viewer speaks first; its hello subscribes it to the hub the host picks. An all-windows hello gets the window
/// list instead, and each window the viewer then asks for with a wrapped hello gets a hub of its own on this stream.
@MainActor
public final class CatalogStream: CatalogSink {
    static let limits = ControlStreamOwner.Limits(maxLineBytes: CatalogCodec.maxFrameBytes,
                                                  maxPendingLines: PresentationCodec.maxPendingFrames, writeTimeoutSeconds: 5)
    static let heartbeatSeconds: UInt64 = 10

    private let owner: ControlStreamOwner
    private weak var host: (any CatalogStreamHost)?
    private var hub: CatalogHub?
    private var subscriber: CatalogHub.SubscriberID?
    /// windows is the all-windows mode's subscriptions by window, nil on a single-catalog stream.
    private var windows: [UUID: WindowSink]?
    /// pingedAt is when the all-windows stream's own ping went out unanswered.
    private var pingedAt: Date?

    init(owner: ControlStreamOwner, host: any CatalogStreamHost) {
        self.owner = owner
        self.host = host
    }

    public var subscribed: Bool { subscriber != nil || windows != nil }

    public func serves(_ hub: CatalogHub) -> Bool { self.hub === hub }

    /// refuse sends `reason` as the stream's last frame and closes it; a final refusal stops the viewer's retries.
    public func refuse(reason: String, final: Bool) {
        catalogLog.notice("refusing a catalog stream: \(reason)")
        guard let line = try? CatalogCodec.encode(.refused(reason: reason, final: final)), owner.sendFinal(line) else {
            owner.shutdown()
            return
        }
    }

    public func offer(_ frame: CatalogFrame) -> Bool {
        do {
            return owner.send(try CatalogCodec.encode(frame))
        } catch {
            catalogLog.error("closing a catalog stream on an unsendable frame: \(error)")
            return false
        }
    }

    public func close(_ reason: CatalogHub.CloseReason) {
        catalogLog.notice("closing a catalog stream: \(reason)")
        owner.shutdown()
    }

    public func shutdown() { owner.shutdown() }

    func receive(_ line: Data) {
        guard let host else { return }
        let frame: CatalogFrame
        do {
            frame = try CatalogCodec.decode(line)
        } catch {
            catalogLog.error("closing a catalog stream on a bad frame: \(error)")
            owner.shutdown()
            return
        }
        if let hub, let subscriber {
            hub.receive(frame, from: subscriber)
            return
        }
        if windows != nil {
            receiveWindowed(frame, host: host)
            return
        }
        guard case .hello(let hello) = frame else {
            catalogLog.error("closing a catalog stream that did not open with hello")
            owner.shutdown()
            return
        }
        if hello.windows == true {
            openWindows(hello, host: host)
            return
        }
        switch host.catalogSubscription(for: hello) {
        case .serve(let hub, let versions):
            do {
                subscriber = try hub.subscribe(hello: hello, sink: self, versions: versions)
                self.hub = hub
                host.catalogViewersChanged()
            } catch {
                catalogLog.error("refusing a catalog stream: \(error)")
                owner.shutdown()
            }
        case .refuse(let reason, let final):
            refuse(reason: reason, final: final)
        }
    }

    func closed() {
        if let hub, let subscriber {
            hub.unsubscribe(subscriber)
            host?.catalogViewersChanged()
        }
        subscriber = nil
        hub = nil
        for window in Array((windows ?? [:]).keys) { dropWindow(window) }
        host?.catalogStreams.removeAll { $0 === self }
    }

    /// windowsChanged sends an all-windows viewer the new window list and drops the windows no longer in it.
    public func windowsChanged(_ entries: [CatalogWindowEntry]) {
        guard let windows, sendWindowed(.windows(entries)) else { return }
        let listed = Set(entries.map(\.id))
        for window in windows.keys where !listed.contains(window) { dropWindow(window) }
    }

    /// beat pings an all-windows viewer on the stream itself, which no hub watches while no window is asked for, and
    /// closes it once a ping goes unanswered past the stale timeout.
    func beat() {
        guard windows != nil, let host else { return }
        let now = host.catalogNow()
        if let pingedAt, now.timeIntervalSince(pingedAt) > host.catalogStaleTimeout {
            catalogLog.notice("closing an all-windows catalog stream that left a ping unanswered")
            owner.shutdown()
            return
        }
        if pingedAt == nil { pingedAt = now }
        sendWindowed(.ping)
    }

    private func openWindows(_ hello: CatalogHello, host: any CatalogStreamHost) {
        switch host.catalogWindows(for: hello) {
        case .refuse(let reason, let final):
            refuse(reason: reason, final: final)
        case .serve(let versions, let entries):
            windows = [:]
            let answer = CatalogHello(version: min(hello.version, CatalogCodec.version), versions: versions)
            guard sendWindowed(.hello(answer)) else { return }
            sendWindowed(.windows(entries))
        }
    }

    private func receiveWindowed(_ frame: CatalogFrame, host: any CatalogStreamHost) {
        switch frame {
        case .window(let window, .hello(let hello)):
            subscribeWindow(window, hello: hello, host: host)
        case .window(let window, let inner):
            guard let sink = windows?[window], let hub = sink.hub, let id = sink.subscriber else { return }
            hub.receive(inner, from: id)
        case .ping:
            sendWindowed(.ack)
        case .ack:
            pingedAt = nil
        default:
            break
        }
    }

    /// sendWindowed sends a frame of the all-windows stream itself; one the queue cannot take closes the stream, as a
    /// stalled window does, since the viewer would wait on it forever.
    @discardableResult
    private func sendWindowed(_ frame: CatalogFrame) -> Bool {
        guard offer(frame) else {
            owner.shutdown()
            return false
        }
        return true
    }

    /// subscribeWindow serves one window, afresh when it was already served, so the viewer gets its hello and a whole
    /// snapshot again.
    private func subscribeWindow(_ window: UUID, hello: CatalogHello, host: any CatalogStreamHost) {
        dropWindow(window)
        var plain = hello
        plain.window = window.uuidString
        plain.windows = nil
        switch host.catalogSubscription(for: plain) {
        case .refuse(let reason, let final):
            sendWindowed(.window(window, .refused(reason: reason, final: final)))
        case .serve(let hub, let versions):
            let sink = WindowSink(window: window, stream: self)
            windows?[window] = sink
            do {
                sink.subscriber = try hub.subscribe(hello: plain, sink: sink, versions: versions)
                sink.hub = hub
                host.catalogViewersChanged()
            } catch {
                windows?[window] = nil
                sendWindowed(.window(window, .refused(reason: "\(error)", final: true)))
            }
        }
    }

    private func dropWindow(_ window: UUID) {
        guard let sink = windows?.removeValue(forKey: window) else { return }
        sink.stream = nil
        if let hub = sink.hub, let id = sink.subscriber {
            hub.unsubscribe(id)
            host?.catalogViewersChanged()
        }
    }

    /// offerWindow wraps one window's frame; a snapshot the wrapper pushes past the frame cap goes as chunks instead.
    fileprivate func offerWindow(_ window: UUID, _ frame: CatalogFrame) -> Bool {
        let line: Data
        do {
            line = try CatalogCodec.encode(.window(window, frame))
        } catch {
            guard case .snapshot(let snapshot) = frame, let chunks = try? CatalogCodec.chunkFrames(snapshot) else {
                catalogLog.error("closing a catalog stream on an unsendable window frame: \(error)")
                return false
            }
            return chunks.allSatisfy { offerWindow(window, $0) }
        }
        return owner.send(line)
    }
}

/// WindowSink is one window's subscription on an all-windows stream: it tags what the window's hub sends, and a stall
/// or a stale window closes the whole stream, since every window shares its queue.
@MainActor
private final class WindowSink: CatalogSink {
    let window: UUID
    weak var stream: CatalogStream?
    var hub: CatalogHub?
    var subscriber: CatalogHub.SubscriberID?

    init(window: UUID, stream: CatalogStream) {
        self.window = window
        self.stream = stream
    }

    func offer(_ frame: CatalogFrame) -> Bool { stream?.offerWindow(window, frame) ?? false }

    func close(_ reason: CatalogHub.CloseReason) {
        catalogLog.notice("closing an all-windows catalog stream: window \(window) \(reason)")
        stream?.shutdown()
    }
}

extension CatalogStreamHost {
    public func catalogViewersChanged() {}

    public func catalogWindows(for hello: CatalogHello) -> CatalogWindowsSubscription {
        .refuse(reason: "this host serves one catalog, not windows", final: true)
    }

    public func catalogNow() -> Date { Date() }

    public var catalogStaleTimeout: TimeInterval { 30 }

    /// adoptCatalogStream takes over a connection whose `catalog.subscribe` was just answered ok.
    public func adoptCatalogStream(descriptor: Int32) {
        let owner = ControlStreamOwner(descriptor: descriptor, limits: CatalogStream.limits)
        let stream = CatalogStream(owner: owner, host: self)
        catalogStreams.append(stream)
        startCatalogHeartbeat()
        // reads carry no idle timeout, so a peer that takes the reply and says nothing would hold the connection
        let deadline = catalogHelloDeadline
        Task { @MainActor [weak stream] in
            try? await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
            guard let stream, !stream.subscribed else { return }
            catalogLog.notice("closing a catalog stream that sent no hello")
            stream.shutdown()
        }
        let inbound = DispatchSemaphore(value: 64)
        owner.start(
            onLine: { [weak stream] line in
                let copy = Data(line)
                inbound.wait()
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { stream?.receive(copy) }
                    inbound.signal()
                }
            },
            onClose: { [weak stream] in
                DispatchQueue.main.async { MainActor.assumeIsolated { stream?.closed() } }
            }
        )
    }

    /// beatCatalogStreams drops each hub's stale subscribers and pings the rest.
    public func beatCatalogStreams() {
        for hub in catalogHubs { hub.heartbeat() }
        for stream in catalogStreams { stream.beat() }
    }

    public func shutdownCatalogStreams() {
        for stream in catalogStreams { stream.shutdown() }
        catalogHeartbeat?.cancel()
        catalogHeartbeat = nil
    }

    private func startCatalogHeartbeat() {
        guard catalogHeartbeat == nil else { return }
        catalogHeartbeat = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: CatalogStream.heartbeatSeconds * 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard !self.catalogStreams.isEmpty else {
                    self.catalogHeartbeat = nil
                    return
                }
                self.beatCatalogStreams()
            }
        }
    }
}
