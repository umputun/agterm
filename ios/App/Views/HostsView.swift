import SwiftUI

/// HostsView is the host picker: one row per paired host with how its connection stands.
struct HostsView: View {
    let model: HostsModel
    @State private var adding = false
    @State private var settings = false
    @State private var path: [Route]
    @State private var failure: String?
    @State private var renaming: Host?
    @State private var newName = ""
    @AppStorage(PhoneLook.key) private var look = PhoneLook.system

    /// Route is a screen pushed over the host list.
    enum Route: Hashable {
        case host(Host.ID)
        case mismatch(Host.ID)
        case pane(Host.ID, PaneSession)
        case page(Host.ID, PageSession)
    }

    init(model: HostsModel) {
        self.model = model
        // an only host opens at launch; an empty path is the host list
        let hosts = model.store.hosts
        _path = State(initialValue: hosts.count == 1 ? [.host(hosts[0].id)] : [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(model.store.hosts) { host in
                        if let link = model.links[host.id] {
                            HostRow(host: host, link: link, summary: model.sessions[host.id]?.summary) { tapped(host, link) }
                                .swipeActions {
                                    Button("Remove", role: .destructive) { remove(host) }
                                }
                                .contextMenu {
                                    Button("Rename…", systemImage: "pencil") {
                                        newName = host.name
                                        renaming = host
                                    }
                                    Button("Remove", systemImage: "trash", role: .destructive) { remove(host) }
                                }
                        }
                    }
                    Button("Add a host", systemImage: "plus") { adding = true }
                        .accessibilityIdentifier("hosts-add")
                } footer: {
                    Text("Each host is reached over ssh with this iPhone's own key. "
                         + "A host shows its worst status so a blocked agent is visible from here.")
                }
                if let failure {
                    Section { Text(failure).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Hosts")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") { settings = true }
                        .accessibilityIdentifier("hosts-settings")
                }
            }
            .sheet(isPresented: $adding) {
                AddHostView(model: model, rename: rename) { adding = false }
            }
            .alert("Rename \(renaming?.name ?? "")", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }),
                   presenting: renaming) { host in
                TextField("Name", text: $newName)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Rename") { rename(host, to: newName) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("An empty name restores the automatic one.")
            }
            .sheet(isPresented: $settings) {
                SettingsView { settings = false }
            }
            .navigationDestination(for: Route.self) { destination($0) }
            .onChange(of: path) { _, path in
                model.showing = switch path.last {
                case .pane(let host, let pane): (host, pane.sessionID)
                case .page(let host, let page): (host, page.sessionID)
                default: nil
                }
            }
            .onChange(of: model.opening, initial: true) { _, id in
                guard let id else { return }
                model.opening = nil
                guard model.store.hosts.contains(where: { $0.id == id }) else { return }
                adding = false
                settings = false
                if case .host(let shown)? = path.first {
                    // before its pane goes, or the list it leaves keeps a notice of the lost paste
                    model.sessions[shown]?.pane?.cancelPaste()
                    if shown != id { model.sessions[shown]?.notice = nil }
                }
                // the alert's pane follows within a moment, and a host push still animating then takes it back when it ends
                var instant = Transaction()
                instant.disablesAnimations = true
                withTransaction(instant) { path = [.host(id)] }
            }
        }
        .preferredColorScheme(scheme)
    }

    private var scheme: ColorScheme? {
        if case .pane(_, let pane) = path.last, let dark = pane.screen.hostDark { return dark ? .dark : .light }
        return look.scheme
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case .host(let id):
            if let host = host(id), let link = model.links[id], let sessions = model.sessions[id] {
                SessionsView(host: host, link: link, sessions: sessions) { show($0, on: id) }
            }
        case .mismatch(let id):
            if let host = host(id) {
                HostKeyMismatchView(host: host, link: model.links[id]) {
                    remove(host)
                    path.removeAll { $0 == route }
                }
            }
        case .pane(let id, let pane):
            if let sessions = model.sessions[id] { PaneView(pane: pane, sessions: sessions) }
        case .page(let id, let page):
            if let sessions = model.sessions[id] { PageView(page: page, sessions: sessions) }
        }
    }

    /// show pushes a session's screen over its host's list, only while that list is the screen under it.
    private func show(_ opened: HostSessions.Opened, on id: Host.ID) {
        guard path.first == .host(id) else { return }
        let screen: Route = switch opened {
        case .pane(let pane): .pane(id, pane)
        case .page(let page): .page(id, page)
        }
        let next: [Route] = [.host(id), screen]
        if path != next { path = next }
    }

    private func host(_ id: Host.ID) -> Host? {
        model.store.hosts.first { $0.id == id }
    }

    private func tapped(_ host: Host, _ link: HostLink) {
        switch link.state {
        case .stopped(.hostKeyChanged):
            path.append(.mismatch(host.id))
        case .stopped, .unreachable:
            link.retry()
        case .idle, .connecting, .connected, .reconnecting:
            path.append(.host(host.id))
        }
    }

    private func rename(_ host: Host, to name: String) {
        do {
            try model.store.rename(host.id, to: name)
            failure = nil
        } catch {
            failure = "Could not rename \(host.name): \(error.localizedDescription)"
        }
    }

    private func remove(_ host: Host) {
        do {
            try model.remove(host)
            failure = nil
        } catch {
            failure = "Could not remove \(host.name): \(error.localizedDescription)"
        }
    }
}

/// HostRow shows one host: what it is and how its connection stands.
struct HostRow: View {
    let host: Host
    let link: HostLink
    let summary: HostSessions.Summary?
    let tap: () -> Void

    var body: some View {
        Button(action: tap) {
            HStack(spacing: 12) {
                Image(systemName: host.kind == .server ? "server.rack" : "laptopcomputer")
                    .font(.title2)
                    .frame(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(host.name).font(.body.weight(.semibold))
                        if let kind = host.kind {
                            Text(kind == .mac ? "Mac" : "server").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    status
                }
                Spacer()
                if let summary, link.state == .connected {
                    HostSummary(summary: summary)
                }
            }
            .opacity(link.state == .unreachable ? 0.5 : 1)
        }
        .foregroundStyle(.primary)
        .accessibilityIdentifier("hosts-row-\(host.name)")
    }

    @ViewBuilder private var status: some View {
        switch link.state {
        case .connected:
            Text("connected over ssh").font(.caption).foregroundStyle(.secondary)
        case .connecting, .reconnecting, .idle:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text(link.state == .connecting ? "connecting…" : Self.reconnecting(link.failure)).font(.caption).foregroundStyle(.secondary)
            }
        case .unreachable:
            Text(Self.unreachable(lastSeen: host.lastSeen, reason: link.failure)).font(.caption).foregroundStyle(.secondary)
        case .stopped(let reason):
            Text(Self.stopped(reason)).font(.caption).foregroundStyle(.orange)
        }
    }

    static func unreachable(lastSeen: Date?, reason: String?, now: Date = Date()) -> String {
        var parts = ["not reachable"] + [reason].compactMap { $0 }
        if let lastSeen {
            let formatter = RelativeDateTimeFormatter()
            formatter.unitsStyle = .short
            parts.append("last seen \(formatter.localizedString(for: lastSeen, relativeTo: now))")
        }
        return parts.joined(separator: " · ")
    }

    static func reconnecting(_ reason: String?) -> String {
        (["reconnecting…"] + [reason].compactMap { $0 }).joined(separator: " · ")
    }

    static func stopped(_ reason: LinkError) -> String {
        switch reason {
        case .hostKeyChanged: "the host's identity changed · tap for details"
        case .keyRefused: "the host refused this iPhone's key · tap to retry"
        case .presenceNeeded: "locked · tap to unlock"
        default: "stopped · tap to retry"
        }
    }
}

/// HostSummary is a host's window count and the worst status over its current catalogs; while some catalog is not
/// current (loading, reached again, or refused) it says so, since a blocked session may be in that one.
struct HostSummary: View {
    let summary: HostSessions.Summary

    var body: some View {
        HStack(spacing: 6) {
            if let text = Self.text(summary) {
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
            if let worst = summary.worst { StatusMark(status: worst) }
        }
        .accessibilityIdentifier("hosts-summary")
    }

    static func text(_ summary: HostSessions.Summary) -> String? {
        let count = summary.windows.map { $0 == 1 ? "1 window" : "\($0) windows" }
        guard summary.partial else { return count }
        return [count, "incomplete"].compactMap { $0 }.joined(separator: " · ")
    }
}
