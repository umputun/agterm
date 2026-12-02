import agtermCore
import SwiftUI

/// SessionsView is screens 2 and 3: one host's sessions, and the last list dimmed while the host is being reached
/// again.
struct SessionsView: View {
    let host: Host
    let link: HostLink
    let sessions: HostSessions
    @State private var shown: PaneSession?

    var body: some View {
        List {
            if let notice = sessions.notice {
                Section { Text(notice).foregroundStyle(.secondary) }
                    .accessibilityIdentifier("sessions-notice")
            }
            if let banner {
                Section {
                    Label(banner, systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(.black)
                        .listRowBackground(Color.orange)
                        .accessibilityIdentifier("sessions-reconnecting")
                }
            }
            if sessions.windows.count > 1 {
                Section { WindowChips(sessions: sessions) }
                    .disabled(link.state != .connected)
            }
            if case .stopped(let reason) = link.state {
                Section {
                    Text(Self.stopped(reason, host: host.name)).foregroundStyle(.secondary)
                    if Self.retryable(reason) {
                        Button("Try again") { link.retry() }
                    }
                }
                .accessibilityIdentifier("sessions-stopped")
            }
            content
        }
        .navigationTitle(host.name)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(host.name).font(.headline)
                    if link.state == .connected {
                        Text("connected over ssh").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .refreshable { sessions.reload() }
        .navigationDestination(item: $shown) { PaneView(pane: $0, sessions: sessions) }
    }

    /// banner says why a list on screen is dimmed while it is being reached again; a refusal or a stopped link is not that.
    private var banner: String? {
        if case .stopped = link.state { return nil }
        if link.state == .connected, sessions.listFailed { return "Could not list \(host.name)'s windows. Pull to try again." }
        guard let feed = sessions.feed, feed.snapshot != nil, feed.refusal == nil, !feed.fresh else { return nil }
        return link.state == .connected ? "Catching up with \(host.name)…" : "Reconnecting… sessions keep running on \(host.name)."
    }

    static func stopped(_ reason: LinkError, host: String) -> String {
        switch reason {
        case .hostKeyChanged: "\(host)'s identity changed. Open it from the hosts list to see what changed."
        case .keyRefused: "\(host) refused this iPhone's key."
        case .presenceNeeded: "Locked. Unlock to see \(host)'s sessions."
        default: "The connection to \(host) stopped."
        }
    }

    /// retryable is a stop a redial can clear; a changed host key needs the user's decision on the hosts list.
    static func retryable(_ reason: LinkError) -> Bool {
        if case .hostKeyChanged = reason { return false }
        return true
    }

    private var stopped: Bool {
        if case .stopped = link.state { return true }
        return false
    }

    @ViewBuilder private var content: some View {
        switch sessions.availability {
        case .cannotServe(let reason):
            Section { Text(reason).foregroundStyle(.secondary) }
        case .unanswered:
            Section { Text("\(host.name) did not say what it serves. Pull to try again.").foregroundStyle(.secondary) }
        case .noOpenWindows:
            ContentUnavailableView("No open windows", systemImage: "macwindow",
                                   description: Text("Open a window on \(host.name) to see its sessions here."))
        case .waiting, .serving:
            if let refusal = sessions.feed?.refusal {
                Section { Text(refusal).foregroundStyle(.secondary) }
                    .accessibilityIdentifier("sessions-refusal")
            }
            if let feed = sessions.feed, let snapshot = feed.snapshot {
                SessionTree(list: SessionList.build(snapshot), sessions: sessions) { shown = sessions.openPane($0) }
                    .opacity(feed.fresh && link.state == .connected ? 1 : 0.5)
                    .disabled(!feed.fresh || link.state != .connected)
            } else if sessions.feed?.refusal == nil, !stopped {
                Section { ProgressView("Loading sessions…") }
            }
        }
    }
}

/// SessionTree lists the sessions that need the user, then each workspace with its sessions.
private struct SessionTree: View {
    let list: SessionList
    let sessions: HostSessions
    let open: (UUID) -> Void

    var body: some View {
        if !list.needsYou.isEmpty {
            Section {
                ForEach(list.needsYou) { SessionRow(row: $0, open: open) }
            } header: {
                Text("NEEDS YOU").foregroundStyle(.orange)
            }
            .listRowBackground(Color.orange.opacity(0.15))
        }
        ForEach(list.workspaces) { workspace in
            if workspace.root {
                Section { ForEach(workspace.rows) { SessionRow(row: $0, open: open) } }
            } else {
                Section {
                    if !sessions.folded.contains(workspace.id) {
                        ForEach(workspace.rows) { SessionRow(row: $0, open: open) }
                    }
                } header: {
                    WorkspaceHeader(workspace: workspace, folded: sessions.folded.contains(workspace.id)) {
                        sessions.toggleFold(workspace.id)
                    }
                }
            }
        }
    }
}

private struct WorkspaceHeader: View {
    let workspace: SessionList.Workspace
    let folded: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .rotationEffect(.degrees(folded ? 0 : 90))
                if let tint = workspace.tint.flatMap(CatalogColor.color) {
                    Circle().fill(tint).frame(width: 8, height: 8)
                }
                Text(workspace.name)
            }
        }
        .foregroundStyle(.secondary)
        .accessibilityIdentifier("sessions-workspace-\(workspace.name)")
    }
}

private struct SessionRow: View {
    let row: SessionList.Row
    let open: (UUID) -> Void

    var body: some View {
        Button { open(row.id) } label: { label }
            .disabled(row.ended)
            .accessibilityIdentifier("sessions-row-\(row.name)")
    }

    private var label: some View {
        HStack(spacing: 8) {
            Group {
                if let status = row.status, status.state != .idle {
                    StatusMark(state: status.state, color: status.color)
                } else {
                    Color.clear
                }
            }
            .frame(width: 12)
            if let tint = row.tint.flatMap(CatalogColor.color) {
                Circle().fill(tint).frame(width: 8, height: 8)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name)
                    .foregroundStyle(row.ended ? .secondary : .primary)
                if let context = row.context {
                    Text(context).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.leading, CGFloat(row.depth) * 20)
        .foregroundStyle(.primary)
    }
}

/// WindowChips switches between a Mac's open windows, each with the worst status of its catalog when watched.
private struct WindowChips: View {
    let sessions: HostSessions

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(sessions.windows) { window in
                    let selected = window.id == sessions.selected
                    Button {
                        sessions.select(window.id)
                    } label: {
                        HStack(spacing: 4) {
                            if let worst = worst(window.id) { StatusMark(state: worst) }
                            Text(window.name).lineLimit(1)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(selected ? Color.accentColor.opacity(0.3) : Color.secondary.opacity(0.15), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("sessions-window-\(window.name)")
                }
            }
        }
    }

    private func worst(_ window: UUID) -> AgentStatus? {
        guard let feed = sessions.feeds.first(where: { $0.window == window }), feed.fresh, let snapshot = feed.snapshot else { return nil }
        return SessionList.worst(snapshot)
    }
}
