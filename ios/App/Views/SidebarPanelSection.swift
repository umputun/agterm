import agtermCore
import SwiftUI

/// SidebarPanelSection is a Mac window's sidebar panel at the end of that window's sessions, as the Mac docks it at the
/// bottom of the window's sidebar; its header folds it on this phone only.
struct SidebarPanelSection: View {
    /// maxShare caps the page at the share of the screen the Mac allows of its sidebar column.
    static let maxShare = SidebarPanel.maxShare

    let panel: CatalogPanel
    let page: PageSession?
    let waiting: Bool
    let maxHeight: CGFloat
    let folded: Bool
    let toggle: () -> Void
    /// shown follows the page's row on screen, which alone holds a page channel.
    let shown: (Bool) -> Void
    /// command runs the Mac panel's own `reload` or `close`.
    let command: (String) -> Void

    var body: some View {
        Section {
            if !folded {
                content
                    .frame(height: maxHeight > 0 ? min(CGFloat(panel.height), maxHeight) : CGFloat(panel.height))
                    .listRowInsets(EdgeInsets())
                    .onAppear { shown(true) }
                    .onChange(of: SystemAppearance.shared.dark, initial: true) { page?.applyTheme() }
                    .onDisappear { shown(false) }
                    .accessibilityIdentifier("sessions-panel-page")
            }
        } header: {
            // a tap target rather than a Button, whose own press would take the long press the menu needs
            HStack(spacing: 6) {
                Text(panel.title).lineLimit(1).truncationMode(.tail)
                Spacer(minLength: 0)
                FoldChevron(folded: folded)
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: toggle)
            .contextMenu {
                Button("Reload", systemImage: "arrow.clockwise") { command("reload") }
                Button("Close", systemImage: "xmark", role: .destructive) { command("close") }
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Reload") { command("reload") }
            .accessibilityAction(named: "Close") { command("close") }
            .accessibilityValue(folded ? "collapsed" : "expanded")
            .accessibilityIdentifier("sessions-panel")
        }
    }

    @ViewBuilder private var content: some View {
        if let error = panel.error {
            failure(error)
        } else if let page {
            ZStack {
                PageLayer(pages: page.pages, interactive: page.phase == .live, loads: page.phase == .live, theme: page.theme(background:))
                switch page.phase {
                case .opening, .reconnecting: ProgressView()
                case .failed(let reason): failure(reason, retry: page.open)
                default: EmptyView()
                }
            }
        } else if waiting {
            failure("Shown when another panel scrolls away")
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func failure(_ message: String, retry: (() -> Void)? = nil) -> some View {
        VStack(spacing: 8) {
            Text(message)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if let retry { Button("Retry", action: retry).font(.footnote) }
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
