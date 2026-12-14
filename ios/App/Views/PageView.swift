import agtermCore
import SwiftUI

/// PageView is a page session's screen. It has no close button, which would read as closing the session on the host.
struct PageView: View {
    let page: PageSession
    let sessions: HostSessions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if page.phase == .reconnecting {
                ReconnectingBanner(text: "Reconnecting…").accessibilityIdentifier("page-reconnecting")
            }
            ZStack {
                PageLayer(pages: page.pages, interactive: interactive, theme: page.theme(background:))
                if page.phase == .opening { ProgressView().controlSize(.large) }
                if let card { card.padding() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            bar.navigation
        }
        .background(Color.black)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                // a web page can leave the site the session is named after, so its bar always names the site shown
                if case .url? = bar.covering?.overlay.source {
                    bar.title
                } else {
                    VStack(spacing: 0) {
                        Text(page.name).font(.headline).lineLimit(1)
                        Text(page.host.name).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onChange(of: SystemAppearance.shared.dark) { page.applyTheme() }
        .onChange(of: page.phase) { _, phase in if phase == .closed { dismiss() } }
        .onDisappear { [page, sessions] in sessions.closePage(page) }
    }

    private var bar: PageBar { PageBar(pages: page.pages, interactive: interactive) }

    private var interactive: Bool { page.phase == .live || page.phase == .reconnecting }

    private var card: PaneCard? {
        switch page.phase {
        case .gone: PaneCard(title: "\(page.name) ended on \(page.host.name)", close: { dismiss() })
        case .failed(let reason): PaneCard(title: reason, action: "Retry", close: { dismiss() }, run: { page.open() })
        default: nil
        }
    }
}
