import Foundation

private let pageServeLog = CoreLog(category: "RemotePage")

/// HtmlPageResource is one resource a page source answers: its MIME type and its body in chunks.
public struct HtmlPageResource: Sendable {
    public let mimeType: String
    public let chunks: AsyncThrowingStream<Data, Error>

    public init(mimeType: String, chunks: AsyncThrowingStream<Data, Error>) {
        self.mimeType = mimeType
        self.chunks = chunks
    }
}

/// PageServeTransport carries a page channel's lines to and from the origin. It delivers each inbound line on the main
/// actor and stops delivering once it holds as many lines as its bound until `lineHandled` gives one back; `onClose`
/// runs once when the connection ends by itself.
@MainActor
public protocol PageServeTransport: AnyObject {
    func start(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor () -> Void)
    /// send writes one encoded line; false when the connection no longer takes it.
    func send(_ line: Data) -> Bool
    func lineHandled()
    func close()
}

/// PageServeClient is a viewer's end of a page's channel to the origin that opened it: page files are fetched and
/// bridge requests relayed through it. At most `PageServeStream.resourceLimit` resource requests are in flight, the
/// rest wait here; a request's slot is freed only by its terminal frame, which a cancel also produces. Bridge calls
/// have slots of their own. A line holds its transport's bound until handled, a file chunk until the page takes it.
@MainActor
public final class PageServeClient {
    public enum Failure: Error, LocalizedError, Equatable {
        case closed
        case tooLarge
        case refused(String)

        public var errorDescription: String? {
            switch self {
            case .closed: return "page channel closed"
            case .tooLarge: return "request too large for the page channel"
            case .refused(let reason): return reason
            }
        }
    }

    private enum Head {
        case resource(mimeType: String)
        case log(stamp: BoundedFile.FileStamp, offset: Int)
        case unchanged
    }

    private final class Transfer {
        let revision: @MainActor () -> Bool
        var head: CheckedContinuation<Head, Error>?
        var buffer: [Data] = []
        var pull: CheckedContinuation<Data?, Error>?
        var terminal: Result<Void, Error>?
        var cancelled = false

        init(revision: @escaping @MainActor () -> Bool) { self.revision = revision }
    }

    private enum Kind: Sendable { case resource, bridge }

    private struct Slots {
        let limit: Int
        var used = 0
        var waiting: [(id: Int, continuation: CheckedContinuation<Void, Error>)] = []
    }

    /// onClose runs once when the channel ends, whichever side ended it.
    public var onClose: (@MainActor () -> Void)?
    /// onReviewPush is told what the origin says about the review this channel shows.
    var onReviewPush: (@MainActor (ReviewPush) -> Void)?
    private var transport: PageServeTransport?
    private var nextID = 1
    private var transfers: [Int: Transfer] = [:]
    private var bridges: [Int: CheckedContinuation<String, Error>] = [:]
    private var slots: [Kind: Slots] = [.resource: Slots(limit: PageServeStream.resourceLimit),
                                        .bridge: Slots(limit: PageServeStream.bridgeLimit)]
    public private(set) var closed = false
    /// startWaiters hold loads waiting for a catalog row's pooled connection.
    private var startWaiters: [CheckedContinuation<Void, Error>] = []

    public init() {}

    /// start reads and writes through `transport`; requests made before it wait for it.
    public func start(_ transport: PageServeTransport) {
        guard !closed else { return transport.close() }
        self.transport = transport
        transport.start(
            onLine: { [weak self, weak transport] line in
                guard let self else { return transport?.lineHandled() ?? () }
                self.receive(line)
            },
            onClose: { [weak self] in self?.close("channel ended") })
        let waiters = startWaiters
        startWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    private func started() async throws {
        guard !closed else { throw Failure.closed }
        guard transport == nil else { return }
        try await withCheckedThrowingContinuation { startWaiters.append($0) }
    }

    /// fetch asks for the file at `path` on the origin. `current` says whether the page still shows the load
    /// that asked, and an answer for one it no longer shows is dropped. The returned chunks are pulled one at
    /// a time, so a chunk's inbound permit is held until the page takes it.
    public func fetch(_ path: String, current: @escaping @MainActor () -> Bool) async throws -> HtmlPageResource {
        let (id, head) = try await request(.resource(id: 0, path: path), current: current)
        guard case .resource(let mimeType) = head else {
            cancel(id)
            throw Failure.refused("not a file answer")
        }
        return HtmlPageResource(mimeType: mimeType, chunks: chunks(id))
    }

    /// logTail reads a log page's file end from the origin: nil when the file still has `stamp`, otherwise the raw
    /// bytes with their offset and the file's new stamp, for `TextProbe.LogRead` to build the page's snapshot.
    public func logTail(since stamp: BoundedFile.FileStamp?) async throws -> BoundedFile.TailRead? {
        let (id, head) = try await request(.logTail(id: 0, stamp: stamp), current: { true })
        switch head {
        case .unchanged:
            // the same frame ended the transfer, so nothing remains to pull
            transfers[id] = nil
            return nil
        case .resource:
            cancel(id)
            throw Failure.refused("not a log answer")
        case .log(let fresh, let offset):
            var data = Data()
            for try await chunk in chunks(id) { data.append(chunk) }
            return BoundedFile.TailRead(data: data, offset: offset, stamp: fresh)
        }
    }

    /// folder asks the machine a Files page's folder is on.
    public func folder(_ request: FolderRequest) async throws -> FolderAnswer {
        let (id, head) = try await self.request(.folder(id: 0, data: try JSONEncoder().encode(request)), current: { true })
        guard case .resource = head else {
            cancel(id)
            throw Failure.refused("not a folder answer")
        }
        var data = Data()
        for try await chunk in chunks(id) { data.append(chunk) }
        try Task.checkCancellation()
        return try await Self.answer(data)
    }

    // a large listing or diff takes a while to read
    @concurrent
    private nonisolated static func answer(_ data: Data) async throws -> FolderAnswer {
        try JSONDecoder().decode(FolderAnswer.self, from: data)
    }

    private func request(_ frame: PageServeFrame, current: @escaping @MainActor () -> Bool) async throws -> (Int, Head) {
        try await started()
        let id = allocate()
        try await admit(id, into: .resource)
        guard !Task.isCancelled else {
            release(.resource)
            throw CancellationError()
        }
        do {
            switch frame {
            case .logTail(_, let stamp): try send(.logTail(id: id, stamp: stamp))
            case .resource(_, let path): try send(.resource(id: id, path: path))
            case .folder(_, let data): try send(.folder(id: id, data: data))
            default: throw Failure.refused("not a resource request")
            }
        } catch {
            if !closed { release(.resource) }
            throw error
        }
        let transfer = Transfer(revision: current)
        transfers[id] = transfer
        do {
            let head = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Head, Error>) in transfer.head = waiter }
            } onCancel: {
                DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.cancel(id) } }
            }
            return (id, head)
        } catch {
            // a cancelled transfer stays until the origin's terminal frame frees its slot; any other ends here
            if transfers[id] === transfer, transfer.terminal != nil || !transfer.cancelled { transfers[id] = nil }
            throw error
        }
    }

    private func chunks(_ id: Int) -> AsyncThrowingStream<Data, Error> {
        let handle = TransferHandle(id: id, channel: self)
        return AsyncThrowingStream<Data, Error>(unfolding: { [weak self] in
            guard let self else { throw Failure.closed }
            return try await self.pull(handle.id)
        })
    }

    // a resource dropped before its last chunk was read, by a page that stopped the request before reading or
    // part way, cancels its transfer, or what it buffered would hold the transport's bound for good
    private final class TransferHandle: Sendable {
        let id: Int
        private weak let channel: PageServeClient?

        init(id: Int, channel: PageServeClient) {
            self.id = id
            self.channel = channel
        }

        deinit {
            let id = id, channel = channel
            DispatchQueue.main.async { MainActor.assumeIsolated { channel?.cancel(id) } }
        }
    }

    /// bridge relays a page's request and returns the origin's reply as the JSON text it sent.
    public func bridge(_ request: Data) async throws -> String {
        try await call { .bridge(id: $0, request: String(decoding: request, as: UTF8.self)) }
    }

    /// review sends a `ReviewRequest` and returns the origin's `ReviewReceipt`, both encoded.
    func review(_ request: Data) async throws -> String {
        try await call { .review(id: $0, data: request) }
    }

    private func call(_ frame: (Int) -> PageServeFrame) async throws -> String {
        try await started()
        let id = allocate()
        try await admit(id, into: .bridge)
        do {
            try send(frame(id))
        } catch {
            if !closed { release(.bridge) }
            throw error
        }
        return try await withCheckedThrowingContinuation { bridges[id] = $0 }
    }

    /// close ends the channel once: the transport is closed and every waiter fails.
    public func close(_ reason: String) {
        guard !closed else { return }
        closed = true
        pageServeLog.notice("page channel closed: \(reason)")
        transport?.close()
        for (_, transfer) in transfers { finish(transfer, with: .failure(Failure.closed)) }
        transfers.removeAll()
        for (_, waiter) in bridges { waiter.resume(throwing: Failure.closed) }
        bridges.removeAll()
        for waiter in startWaiters { waiter.resume(throwing: Failure.closed) }
        startWaiters.removeAll()
        for kind in [Kind.resource, .bridge] {
            for entry in slots[kind]?.waiting ?? [] { entry.continuation.resume(throwing: Failure.closed) }
            slots[kind]?.waiting.removeAll()
        }
        onClose?()
        onClose = nil
    }

    private func allocate() -> Int {
        defer { nextID += 1 }
        return nextID
    }

    private func admit(_ id: Int, into kind: Kind) async throws {
        guard !closed, var entry = slots[kind] else { throw Failure.closed }
        if entry.used < entry.limit {
            entry.used += 1
            slots[kind] = entry
            return
        }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                slots[kind]?.waiting.append((id, waiter))
            }
        } onCancel: {
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.leaveQueue(id, kind) } }
        }
    }

    // a request cancelled while it waits here was never sent, so it leaves without a trace on the origin
    private func leaveQueue(_ id: Int, _ kind: Kind) {
        guard let index = slots[kind]?.waiting.firstIndex(where: { $0.id == id }),
              let entry = slots[kind]?.waiting.remove(at: index) else { return }
        entry.continuation.resume(throwing: CancellationError())
    }

    // a freed slot passes straight to the first request waiting for one
    private func release(_ kind: Kind) {
        guard let next = slots[kind]?.waiting.first else {
            slots[kind]?.used -= 1
            return
        }
        slots[kind]?.waiting.removeFirst()
        next.continuation.resume()
    }

    private func pull(_ id: Int) async throws -> Data? {
        guard let transfer = transfers[id] else { throw Failure.closed }
        if transfer.cancelled { throw CancellationError() }
        guard transfer.revision() else {
            cancel(id)
            throw CancellationError()
        }
        if !transfer.buffer.isEmpty {
            handled()
            return transfer.buffer.removeFirst()
        }
        if let terminal = transfer.terminal {
            transfers[id] = nil
            try terminal.get()
            return nil
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Data?, Error>) in transfer.pull = waiter }
        } onCancel: {
            DispatchQueue.main.async { MainActor.assumeIsolated { [weak self] in self?.cancel(id) } }
        }
    }

    // a cancelled transfer keeps its slot until the origin's terminal frame; what it buffered is dropped now,
    // handing those lines back so the transport can reach that frame
    private func cancel(_ id: Int) {
        guard let transfer = transfers[id], !transfer.cancelled else { return }
        transfer.cancelled = true
        if transfer.terminal == nil { try? send(.cancel(id: id)) }
        drop(transfer.buffer)
        transfer.buffer.removeAll()
        transfer.head?.resume(throwing: CancellationError())
        transfer.head = nil
        transfer.pull?.resume(throwing: CancellationError())
        transfer.pull = nil
        if transfer.terminal != nil { transfers[id] = nil }
    }

    private func receive(_ line: Data) {
        guard !closed else { return handled() }
        guard let frame = try? PageServeCodec.decode(line) else {
            handled()
            return close("a malformed frame")
        }
        switch frame {
        case .head(let id, let mimeType):
            defer { handled() }
            guard let transfer = live(id) else { return }
            transfer.head?.resume(returning: .resource(mimeType: mimeType))
            transfer.head = nil
        case .logHead(let id, let stamp, let offset):
            defer { handled() }
            guard let transfer = live(id) else { return }
            transfer.head?.resume(returning: .log(stamp: stamp, offset: offset))
            transfer.head = nil
        case .reviewPush(let data):
            defer { handled() }
            guard let push = try? JSONDecoder().decode(ReviewPush.self, from: data) else { return close("a malformed frame") }
            onReviewPush?(push)
        case .logUnchanged(let id):
            defer { handled() }
            if let transfer = live(id) {
                transfer.head?.resume(returning: .unchanged)
                transfer.head = nil
            }
            end(id, .success(()))
        case .chunk(let id, let data):
            guard let transfer = live(id) else { return handled() }
            if let waiter = transfer.pull {
                transfer.pull = nil
                handled()
                waiter.resume(returning: data)
            } else {
                transfer.buffer.append(data)
            }
        case .end(let id):
            defer { handled() }
            end(id, .success(()))
        case .failure(let id, let error):
            defer { handled() }
            if let waiter = bridges.removeValue(forKey: id) {
                release(.bridge)
                return waiter.resume(throwing: Failure.refused(error))
            }
            end(id, .failure(Failure.refused(error)))
        case .reply(let id, let response):
            defer { handled() }
            guard let waiter = bridges.removeValue(forKey: id) else { return }
            release(.bridge)
            waiter.resume(returning: response)
        case .resource, .cancel, .bridge, .logTail, .review, .folder:
            handled()
            close("a frame only a viewer sends")
        }
    }

    // a transfer whose answer the page still wants; one for a load the page left is cancelled here
    private func live(_ id: Int) -> Transfer? {
        guard let transfer = transfers[id], !transfer.cancelled else { return nil }
        guard transfer.revision() else {
            cancel(id)
            return nil
        }
        return transfer
    }

    private func end(_ id: Int, _ result: Result<Void, Error>) {
        guard let transfer = transfers[id], transfer.terminal == nil else { return }
        release(.resource)
        if transfer.cancelled {
            transfers[id] = nil
            return
        }
        finish(transfer, with: result)
    }

    private func finish(_ transfer: Transfer, with result: Result<Void, Error>) {
        transfer.terminal = result
        if let head = transfer.head {
            transfer.head = nil
            switch result {
            case .success: head.resume(throwing: Failure.refused("empty answer"))
            case .failure(let error): head.resume(throwing: error)
            }
        }
        if closed {
            drop(transfer.buffer)
            transfer.buffer.removeAll()
        }
        guard let waiter = transfer.pull, transfer.buffer.isEmpty else { return }
        transfer.pull = nil
        switch result {
        case .success: waiter.resume(returning: nil)
        case .failure(let error): waiter.resume(throwing: error)
        }
    }

    private func drop(_ chunks: [Data]) {
        for _ in chunks { handled() }
    }

    private func handled() { transport?.lineHandled() }

    // a frame over the codec's cap fails that one call; the channel itself stays up
    private func send(_ frame: PageServeFrame) throws {
        guard !closed, let transport else { throw Failure.closed }
        guard let line = try? PageServeCodec.encode(frame) else { throw Failure.tooLarge }
        guard transport.send(line) else {
            close("the channel stopped taking requests")
            throw Failure.closed
        }
    }
}
