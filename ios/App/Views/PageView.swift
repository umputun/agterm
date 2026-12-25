import agtermCore
import SwiftUI

/// PageView is a page session's screen. It has no close button, which would read as closing the session on the host.
struct PageView: View {
    let page: PageSession
    let sessions: HostSessions
    @State private var commands = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if page.phase == .reconnecting {
                ReconnectingBanner(text: "Reconnecting…").accessibilityIdentifier("page-reconnecting")
            }
            ZStack {
                PageLayer(pages: page.pages, interactive: interactive, loads: page.phase == .live, theme: page.theme(background:))
                if page.phase == .opening { ProgressView().controlSize(.large) }
                if let card { card.padding() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bar.navigation
        }
        .background(Color(uiColor: .systemBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                // a web page can leave the site the session is named after, so its bar shows the page's own heading
                if case .url? = bar.covering?.overlay.source {
                    bar.title
                } else {
                    VStack(spacing: 0) {
                        Text(page.name).font(.headline).lineLimit(1)
                        Text(page.host.name).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            if commandWindow != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    CustomCommandsButton(shown: $commands).disabled(page.phase != .live)
                }
            }
        }
        .modifier(CustomCommands(shown: $commands, sessions: sessions, id: page.sessionID, window: commandWindow,
                                 pane: nil, host: page.host.name))
        .onChange(of: SystemAppearance.shared.dark) { page.applyTheme() }
        .onChange(of: page.phase) { _, phase in
            if phase != .live { commands = false }
            if phase == .closed { dismiss() }
        }
        .onDisappear { [page, sessions] in sessions.closePage(page) }
    }

    // its buttons load through the channel, so while that is gone they would only replace the page with an error
    private var bar: PageBar { PageBar(pages: page.pages, interactive: page.phase == .live) }

    private var commandWindow: UUID? { sessions.kind == .mac ? page.window : nil }

    private var interactive: Bool { page.phase == .live || page.phase == .reconnecting }

    private var card: PaneCard? {
        switch page.phase {
        case .gone: PaneCard(title: "\(page.name) ended on \(page.host.name)", close: { dismiss() })
        case .failed(let reason): PaneCard(title: reason, action: "Retry", close: { dismiss() }, run: { page.open() })
        default: nil
        }
    }
}
