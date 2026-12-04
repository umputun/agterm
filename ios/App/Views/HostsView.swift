import SwiftUI

/// HostsView is the host picker: one row per paired host with how its connection stands.
struct HostsView: View {
    let model: HostsModel
    @State private var adding = false
    @State private var mismatch: Host?
    @State private var opened: Host?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(model.store.hosts) { host in
                        if let link = model.links[host.id] {
                            HostRow(host: host, link: link, summary: model.sessions[host.id]?.summary) { tapped(host, link) }
                                .swipeActions {
                                    Button("Remove", role: .destructive) { remove(host) }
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
            .sheet(isPresented: $adding) {
                AddHostView(model: model) { adding = false }
            }
            .navigationDestination(item: $opened) { host in
                if let link = model.links[host.id], let sessions = model.sessions[host.id] {
                    SessionsView(host: host, link: link, sessions: sessions)
                }
            }
            .navigationDestination(item: $mismatch) { host in
                HostKeyMismatchView(host: host, link: model.links[host.id]) {
                    remove(host)
                    mismatch = nil
                }
            }
        }
    }

    private func tapped(_ host: Host, _ link: HostLink) {
        switch link.state {
        case .stopped(.hostKeyChanged):
            mismatch = host
        case .stopped, .unreachable:
            link.retry()
        case .idle, .connecting, .connected, .reconnecting:
            opened = host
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
                Text(link.state == .connecting ? "connecting…" : "reconnecting…").font(.caption).foregroundStyle(.secondary)
            }
        case .unreachable:
            Text(Self.unreachable(lastSeen: host.lastSeen)).font(.caption).foregroundStyle(.secondary)
        case .stopped(let reason):
            Text(Self.stopped(reason)).font(.caption).foregroundStyle(.orange)
        }
    }

    static func unreachable(lastSeen: Date?, now: Date = Date()) -> String {
        guard let lastSeen else { return "not reachable" }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .short
        return "not reachable · last seen \(formatter.localizedString(for: lastSeen, relativeTo: now))"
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
            if let worst = summary.worst { StatusMark(state: worst) }
        }
        .accessibilityIdentifier("hosts-summary")
    }

    static func text(_ summary: HostSessions.Summary) -> String? {
        let count = summary.windows.map { $0 == 1 ? "1 window" : "\($0) windows" }
        guard summary.partial else { return count }
        return [count, "incomplete"].compactMap { $0 }.joined(separator: " · ")
    }
}
