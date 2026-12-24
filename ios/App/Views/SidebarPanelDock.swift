import agtermCore
import SwiftUI

/// SidebarPanelDock is pinned under the session list, as the Mac pins a window's sidebar panel above its footer; it
/// holds one tab per Mac window with a panel, and its header folds it on this phone only.
struct SidebarPanelDock: View {
    struct Tab: Equatable {
        let window: UUID
        let name: String
        let panel: CatalogPanel
    }

    /// maxShare caps the page at the share of the screen the Mac allows of its sidebar column.
    static let maxShare = SidebarPanel.maxShare

    let tabs: [Tab]
    let shown: Tab
    /// named heads the panel with its window's name, which a segment may cut short.
    let named: Bool
    let page: PageSession?
    let maxHeight: CGFloat
    let folded: Bool
    /// acting is whether the list can ask the Mac for a change now.
    let acting: Bool
    let choose: (UUID) -> Void
    let toggle: () -> Void
    /// command runs the shown Mac panel's own `reload` or `close`.
    let command: (String) -> Void
    /// searching gives the list the whole screen while it is searched; the page stays loaded.
    @Environment(\.isSearching) private var searching

    var body: some View {
        if !searching { dock }
    }

    private var dock: some View {
        VStack(spacing: 0) {
            Divider()
            if tabs.count > 1 {
                Picker("Window", selection: Binding(get: { shown.window }, set: { choose($0) })) {
                    ForEach(tabs, id: \.window) { Text($0.name).tag($0.window) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.top, 8)
                .accessibilityIdentifier("sessions-panel-tabs")
            }
            header
            if !folded {
                content
                    .frame(height: maxHeight > 0 ? min(CGFloat(shown.panel.height), maxHeight) : CGFloat(shown.panel.height))
                    .onChange(of: SystemAppearance.shared.dark, initial: true) { page?.applyTheme() }
                    .accessibilityIdentifier("sessions-panel-page")
                    .overlay(alignment: .bottom) { refusal }
            }
        }
        .background(.bar)
    }

    @ViewBuilder private var refusal: some View {
        if let reason = page?.refusal {
            Label(reason, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                // a panel shorter than the text would cut it
                .fixedSize(horizontal: false, vertical: true)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial)
                .contentShape(Rectangle())
                .onTapGesture { page?.clearRefusal() }
                .accessibilityIdentifier("sessions-panel-refusal")
        }
    }

    /// title is the phone page's own once it loaded, since a link followed here or on the Mac moves only that page.
    private var title: String { page?.shownTitle ?? shown.panel.title }

    private var header: some View {
        HStack(spacing: 6) {
            Button(action: toggle) {
                HStack(spacing: 6) {
                    Text(named ? "\(shown.name) · \(title)" : title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(folded ? "collapsed" : "expanded")
            .accessibilityIdentifier("sessions-panel")
            Menu {
                Button("Reload", systemImage: "arrow.clockwise") { command("reload") }
                Button("Close", systemImage: "xmark", role: .destructive) { command("close") }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            // Menu takes the accent tint over its label's style; the header's marks are secondary gray
            .tint(.secondary)
            .disabled(!acting)
            .opacity(acting ? 1 : 0.4)
            .accessibilityLabel("Panel actions")
            .accessibilityIdentifier("sessions-panel-menu")
            // a disabled menu takes no touch, and the fold button beside it would
            .background { Color.clear.contentShape(Rectangle()).onTapGesture {} }
            FoldChevron(folded: folded).onTapGesture(perform: toggle)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.secondary)
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    @ViewBuilder private var content: some View {
        if let error = shown.panel.error {
            failure(error)
        } else if let page {
            ZStack {
                PageLayer(pages: page.pages, interactive: page.phase == .live, loads: page.phase == .live && acting,
                          reload: { command("reload") }, theme: page.theme(background:))
                switch page.phase {
                case .opening, .reconnecting: ProgressView()
                case .failed(let reason): failure(reason, retry: page.open)
                default: EmptyView()
                }
            }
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
