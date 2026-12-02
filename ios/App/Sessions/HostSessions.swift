import agtermCore
import Foundation
import Observation

/// HostSessions is what one host serves to the session list: agterm-server's one catalog, or a Mac's open windows
/// with a catalog feed for at most five of them. The selected window always has one, the most recently selected keep
/// theirs, and the rest go in the Mac's window order.
@MainActor
@Observable
final class HostSessions {
    enum Availability: Equatable {
        case waiting
        case serving
        case noOpenWindows
        case cannotServe(String)
        /// unanswered is a host that did not say what it serves; a refresh or the next connection asks again.
        case unanswered
    }

    struct Window: Identifiable, Equatable {
        let id: UUID
        let name: String
    }

    /// Summary is screen 1's line for the host: worst status over the catalogs watched right now.
    struct Summary: Equatable {
        /// windows is a Mac's open window count, nil for agterm-server.
        var windows: Int?
        var worst: AgentStatus?
        /// partial is set when some catalog is not watched or not current, so `worst` may miss one.
        var partial: Bool
    }

    /// maxFeeds is the catalog share of one connection's channels.
    static let maxFeeds = 5

    let hostID: Host.ID
    private(set) var availability = Availability.waiting
    private(set) var kind: Host.Kind?
    private(set) var windows: [Window] = []
    private(set) var selected: UUID?
    private(set) var feeds: [CatalogFeed] = []
    /// folded are the collapsed workspaces of the catalog shown.
    private(set) var folded: Set<UUID> = []
    /// listFailed is a Mac whose windows were listed before but not the last time; the old list stays.
    private(set) var listFailed = false

    @ObservationIgnored private let link: HostLink
    @ObservationIgnored private let store: HostStore
    @ObservationIgnored private let folds: UserDefaults
    @ObservationIgnored private let sleep: RemoteCatalogClient.Sleep
    @ObservationIgnored private var recent: [UUID] = []
    @ObservationIgnored private var loading: Task<Void, Never>?

    init(hostID: Host.ID, link: HostLink, store: HostStore, folds: UserDefaults = .standard,
         sleep: @escaping RemoteCatalogClient.Sleep = { try? await Task.sleep(for: .seconds($0)) }) {
        self.hostID = hostID
        self.link = link
        self.store = store
        self.folds = folds
        self.sleep = sleep
        kind = store.hosts.first { $0.id == hostID }?.kind
    }

    /// feed is the catalog the list shows: the selected window's, or agterm-server's.
    var feed: CatalogFeed? { feeds.first { $0.window == selected } }

    var summary: Summary {
        let watched = feeds.filter(\.fresh)
        let worst = watched.compactMap { $0.snapshot.flatMap(SessionList.worst) }.min { $0.attentionRank < $1.attentionRank }
        let listed = kind == .mac && !listFailed && (availability == .serving || availability == .noOpenWindows)
        let total = kind == .mac ? windows.count : 1
        return Summary(windows: listed ? windows.count : nil, worst: worst,
                       partial: listFailed || (availability == .serving && watched.count < total))
    }

    /// connected loads what the host serves after its connection came up, and starts every feed over.
    func connected() {
        load(restart: true)
    }

    /// reload lists a Mac's windows again, keeping the feeds that still apply.
    func reload() {
        load(restart: false)
    }

    /// pause ends every stream and retry, as a backgrounded app needs; the last catalogs stay.
    func pause() {
        loading?.cancel()
        loading = nil
        for feed in feeds { feed.close() }
    }

    func select(_ window: UUID) {
        guard windows.contains(where: { $0.id == window }) else { return }
        selected = window
        recent.removeAll { $0 == window }
        recent.insert(window, at: 0)
        assign(restart: false)
        folded = loadFolds(window)
    }

    func toggleFold(_ workspace: UUID) {
        if folded.remove(workspace) == nil { folded.insert(workspace) }
        saveFolds(folded, selected)
    }

    /// forget drops what the phone keeps for a removed host.
    func forget() {
        pause()
        let prefix = Self.foldPrefix(hostID)
        for key in folds.dictionaryRepresentation().keys where key.hasPrefix(prefix) { folds.removeObject(forKey: key) }
    }

    private func load(restart: Bool) {
        loading?.cancel()
        loading = Task { [weak self] in await self?.loadServed(restart: restart) }
    }

    private func loadServed(restart: Bool) async {
        guard let host = store.hosts.first(where: { $0.id == hostID }) else { return }
        if kind == nil {
            guard let argv = try? RemoteSession.controlCommand(host: host.address, arguments: ["version"]) else { return }
            let result = await link.run(argv)
            guard !Task.isCancelled else { return }
            switch Host.Kind.probe(status: result.status, stdout: result.stdout) {
            case .serves(let probed):
                kind = probed
                try? store.update(hostID) { $0.kind = probed }
            case .cannotServe:
                availability = .cannotServe("\(host.name) cannot serve its sessions; update agterm there or run agterm-server")
                return
            case .noAnswer:
                if availability == .waiting { availability = .unanswered }
                return
            }
        }
        if kind == .server {
            availability = .serving
            assign(restart: restart)
            return
        }
        let listed = await listWindows(host)
        guard !Task.isCancelled else { return }
        guard let listed else {
            if windows.isEmpty {
                availability = .unanswered
                return
            }
            listFailed = true
            if restart { assign(restart: true) }
            return
        }
        listFailed = false
        windows = listed
        if listed.isEmpty {
            availability = .noOpenWindows
            selected = nil
            assign(restart: restart)
            return
        }
        availability = .serving
        recent.removeAll { id in !listed.contains { $0.id == id } }
        if let selected, listed.contains(where: { $0.id == selected }) {
            assign(restart: restart)
            return
        }
        selected = listed[0].id
        folded = loadFolds(selected)
        assign(restart: restart)
    }

    /// listWindows lists a Mac's open windows of its own; a closed or mirrored one cannot be subscribed to.
    private func listWindows(_ host: Host) async -> [Window]? {
        guard let argv = try? RemoteSession.controlCommand(host: host.address, arguments: ["window", "list"]) else { return nil }
        let result = await link.run(argv)
        guard result.status == 0, let response = try? JSONDecoder().decode(ControlResponse.self, from: Data(result.stdout.utf8)),
              response.ok, let nodes = response.result?.windows else { return nil }
        return nodes.filter { $0.open && $0.remote == nil }.compactMap { node in
            UUID(uuidString: node.id).map { Window(id: $0, name: node.name) }
        }
    }

    /// assign keeps a feed for each wanted catalog, closing the rest; restart reopens the kept ones too, and a kept
    /// feed that nothing would reopen (closed by a refusal or a pause) opens either way.
    private func assign(restart: Bool) {
        let wanted = wantedWindows()
        for feed in feeds where !wanted.contains(feed.window) { feed.close() }
        let kept = feeds.filter { wanted.contains($0.window) }
        for feed in kept where restart || feed.idle { feed.connected() }
        var next = kept
        for window in wanted where !kept.contains(where: { $0.window == window }) {
            let feed = makeFeed(window)
            next.append(feed)
            feed.connected()
        }
        feeds = wanted.compactMap { window in next.first { $0.window == window } }
    }

    private func wantedWindows() -> [UUID?] {
        guard kind == .mac else { return availability == .serving ? [nil] : [] }
        guard let selected else { return [] }
        var wanted = [selected] + recent.filter { $0 != selected }
        for window in windows where !wanted.contains(window.id) { wanted.append(window.id) }
        return Array(wanted.prefix(Self.maxFeeds))
    }

    private func makeFeed(_ window: UUID?) -> CatalogFeed {
        let address = store.hosts.first { $0.id == hostID }?.address ?? ""
        return CatalogFeed(window: window, host: address, transport: link.transport(.catalog), sleep: sleep,
                           events: .init(windowClosed: { [weak self] in self?.reload() },
                                         snapshot: { [weak self] snapshot in self?.prune(window, snapshot) }))
    }

    /// prune drops fold entries for workspaces a fresh snapshot of that same catalog no longer has.
    private func prune(_ window: UUID?, _ snapshot: CatalogSnapshot) {
        let present = Set(snapshot.workspaces.map(\.id))
        let stored = loadFolds(window)
        let kept = stored.intersection(present)
        if kept != stored { saveFolds(kept, window) }
        if window == selected { folded = kept }
    }

    private static func foldPrefix(_ host: Host.ID) -> String { "folded.\(host.uuidString)." }

    private func foldKey(_ window: UUID?) -> String { Self.foldPrefix(hostID) + (window?.uuidString ?? "server") }

    private func loadFolds(_ window: UUID?) -> Set<UUID> {
        Set((folds.stringArray(forKey: foldKey(window)) ?? []).compactMap(UUID.init(uuidString:)))
    }

    private func saveFolds(_ folded: Set<UUID>, _ window: UUID?) {
        folds.set(folded.map(\.uuidString).sorted(), forKey: foldKey(window))
    }
}
