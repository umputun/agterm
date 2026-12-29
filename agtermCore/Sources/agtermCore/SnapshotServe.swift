import Foundation

/// SnapshotCandidate is a clicked file an `open` selector took or a click asked to save, checked and measured on the
/// origin. It holds the file open, so the copy is of the file it measured.
public struct SnapshotCandidate: Sendable {
    public let name: String
    let file: BoundedFile.OpenFile
    public var size: Int { file.size }

    /// find is the file a resolved route names when a selector takes its name and it is a regular file within
    /// `LinkPolicy.snapshotBytes`; nil sends the click on to its page. The viewer asks only for a click a rule may take,
    /// so any local file qualifies. It reads nothing but the descriptor, so an origin runs it off the main actor and
    /// before its page check.
    public static func find(_ route: LinkPolicy.Route, selectors: [OpenerSelector]) -> SnapshotCandidate? {
        guard !selectors.isEmpty, let file = route.localFile else { return nil }
        let name = file.lastPathComponent
        guard selectors.contains(where: { $0.matches(name) }),
              case .success(let held) = BoundedFile.hold(path: file.path(percentEncoded: false),
                                                         maxBytes: LinkPolicy.snapshotBytes(forFileName: name)) else { return nil }
        return SnapshotCandidate(name: name, file: held)
    }

    /// save is the file a resolved route names for a click asking to save it: any regular file within
    /// `LinkPolicy.saveBytes`, else why not. It runs off the main actor, as `find` does.
    public static func save(_ route: LinkPolicy.Route) -> Result<SnapshotCandidate, RemoteLinkRefusal> {
        guard let file = route.localFile else { return .failure(.unreadable) }
        switch BoundedFile.hold(path: file.path(percentEncoded: false), maxBytes: LinkPolicy.saveBytes) {
        case .success(let held): return .success(SnapshotCandidate(name: file.lastPathComponent, file: held))
        case .failure(.tooLarge): return .failure(.tooLarge)
        case .failure(.unreadable): return .failure(.unreadable)
        }
    }
}

extension PresentationHub {
    /// snapshotSelectors are the selectors a click asks a snapshot for, empty unless its viewer listed `link.snapshot`:
    /// a viewer that cannot take a snapshot would lose the click to one.
    public func snapshotSelectors(_ click: PresentationLinkClick, from sender: Int) -> [OpenerSelector] {
        supports(Self.linkSnapshotKind, owner: sender) ? click.selectors : []
    }

    /// offerSnapshot answers click `click` from viewer `sender` with a one-time claim on `candidate` from `book`.
    public func offerSnapshot(_ candidate: SnapshotCandidate, click: UUID, book: SnapshotOfferBook, to sender: Int) {
        let token = book.offer(candidate)
        send(.linkSnapshot(PresentationLinkSnapshot(click: click, token: token, name: candidate.name, size: candidate.size)),
             toOwner: sender)
    }

    /// answerSave answers a click asking to save its file with that file, or with why it cannot be saved.
    public func answerSave(_ file: Result<SnapshotCandidate, RemoteLinkRefusal>, click: UUID, book: SnapshotOfferBook, to sender: Int) {
        switch file {
        case .success(let candidate): offerSnapshot(candidate, click: click, book: book, to: sender)
        case .failure(let reason): send(.linkRefused(PresentationLinkRefusal(reason: reason, click: click)), toOwner: sender)
        }
    }
}

/// SnapshotOfferBook holds the files this host offered for viewers' `open` rules and saves. A claim travels through
/// `session.overlay.page.serve` but never takes part in page ownership: no reservation, reoffer or page loss.
/// An offered file stays open, which keeps its volume from ejecting, so an offer nobody claims and a channel that never
/// asks for the file each end by a timer.
@MainActor
public final class SnapshotOfferBook {
    private struct Offer {
        let candidate: SnapshotCandidate
        let created: Date
    }

    private var offers: [String: Offer] = [:]
    private var claimed: [UUID: Offer] = [:]
    private var streams: [UUID: SnapshotServeStream] = [:]
    private let clock: () -> Date

    public init(clock: @escaping () -> Date = Date.init) {
        self.clock = clock
    }

    /// offer registers `candidate` and returns the token that claims it.
    public func offer(_ candidate: SnapshotCandidate) -> String {
        prune()
        let token = UUID().uuidString
        offers[token] = Offer(candidate: candidate, created: clock())
        afterClaimWindow { [weak self] in
            // the clock can be set back meanwhile, and prune could then keep this offer indefinitely
            self?.offers[token] = nil
            self?.prune()
        }
        return token
    }

    /// claim admits `token` once within `AppStore.pageClaimWindow` of its offer; the id names the claim to adopt.
    public func claim(_ token: String) -> UUID? {
        prune()
        guard let offer = offers.removeValue(forKey: token) else { return nil }
        let claim = UUID()
        claimed[claim] = offer
        return claim
    }

    /// adopt starts the channel of `claim` on `descriptor`; false for a claim this book does not hold.
    public func adopt(descriptor: Int32, claim: UUID) -> Bool {
        guard let offer = claimed.removeValue(forKey: claim) else { return false }
        let stream = SnapshotServeStream(descriptor: descriptor, candidate: offer.candidate) { [weak self] in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.streams[claim] = nil } }
        }
        streams[claim] = stream
        stream.start()
        afterClaimWindow { [weak stream] in stream?.endUnasked() }
        return true
    }

    /// drop forgets a claim whose reply never reached its helper; false for one this book does not hold.
    public func drop(claim: UUID) -> Bool {
        claimed.removeValue(forKey: claim) != nil
    }

    /// shutdown closes every channel and forgets every offer, for a host that stops serving.
    public func shutdown() {
        offers.removeAll()
        claimed.removeAll()
        for stream in streams.values { stream.shutdown() }
        streams.removeAll()
    }

    private func afterClaimWindow(_ end: @escaping @MainActor () -> Void) {
        Task {
            try? await Task.sleep(for: .seconds(AppStore.pageClaimWindow + 0.1))
            end()
        }
    }

    var isIdle: Bool { offers.isEmpty && claimed.isEmpty && streams.isEmpty }

    private func prune() {
        let cutoff = clock().addingTimeInterval(-AppStore.pageClaimWindow)
        offers = offers.filter { $0.value.created >= cutoff }
        claimed = claimed.filter { $0.value.created >= cutoff }
    }
}

/// SnapshotServeStream answers exactly one read of the offered file, requested by its offered name, and refuses every
/// other request by id. The reader thread never waits: a cancel applies at once and the file is read and sent on a
/// queue of its own. The viewer closes the channel once it has drained the read; a frame no viewer sends closes it.
public final class SnapshotServeStream: Sendable {
    private struct State {
        /// file is held only until its one read, so a slow viewer does not keep it open.
        var file: BoundedFile.OpenFile?
        var served = false
        var active: Int?
        var cancelled = false
    }

    private let owner: ControlStreamOwner
    private let name: String
    private let onClose: @Sendable () -> Void
    private let state: Locked<State>
    private let queue = DispatchQueue(label: "com.umputun.agterm.snapshot.serve")

    @MainActor
    init(descriptor: Int32, candidate: SnapshotCandidate, onClose: @escaping @Sendable () -> Void) {
        owner = ControlStreamOwner(descriptor: descriptor, limits: PageServeStream.limits)
        name = candidate.name
        state = Locked(State(file: candidate.file))
        self.onClose = onClose
    }

    func start() {
        owner.start(onLine: { [weak self] line in self?.take(Data(line)) }, onClose: onClose)
    }

    func shutdown() {
        owner.shutdown()
    }

    func endUnasked() {
        if state.withLock({ !$0.served }) { owner.shutdown() }
    }

    private func take(_ line: Data) {
        guard let frame = try? PageServeCodec.decode(line) else { return owner.shutdown() }
        switch frame {
        case .cancel(let id):
            state.withLock { if $0.active == id { $0.cancelled = true } }
        case .resource(let id, let path):
            let admitted = state.withLock { state -> Bool in
                guard !state.served, path == name else { return false }
                state.served = true
                state.active = id
                return true
            }
            guard admitted else { return refuse(id) }
            queue.async { [self] in transfer(id) }
        case .bridge(let id, _), .logTail(let id, _), .folder(let id, _):
            refuse(id)
        case .head, .chunk, .end, .failure, .reply, .logHead, .logUnchanged, .review, .reviewPush:
            owner.shutdown()
        }
    }

    // a viewer past the writer queue while asking for what was never offered is not reading its answers
    private func refuse(_ id: Int) {
        guard let line = try? PageServeCodec.encode(.failure(id: id, error: "not offered")), owner.send(line) else {
            return owner.shutdown()
        }
    }

    private func readFile() -> Data? {
        let file = state.withLock { state in
            defer { state.file = nil }
            return state.file
        }
        return file?.read()
    }

    private func transfer(_ id: Int) {
        let cancelled = { [state] in state.withLock { $0.cancelled } }
        let send = { [owner] (frame: PageServeFrame) -> Bool in
            guard let line = try? PageServeCodec.encode(frame) else { return false }
            return owner.sendWaiting(line)
        }
        guard let data = readFile() else { return _ = send(.failure(id: id, error: "file could not be read in full")) }
        guard !cancelled() else { return _ = send(.failure(id: id, error: PageServeFrame.cancelled)) }
        guard send(.head(id: id, mimeType: "application/octet-stream")) else { return }
        for start in stride(from: 0, to: data.count, by: PageServeCodec.maxChunkBytes) {
            guard !cancelled() else { return _ = send(.failure(id: id, error: PageServeFrame.cancelled)) }
            guard send(.chunk(id: id, data: data.subdata(in: start..<min(start + PageServeCodec.maxChunkBytes, data.count)))) else {
                return
            }
        }
        _ = send(.end(id: id))
    }
}
