import SwiftUI
import agtermCore

struct SidebarPanelView: View {
    let store: AppStore
    let panel: SidebarPanel
    let maxHeight: CGFloat
    let tint: Color

    var body: some View {
        VStack(spacing: 0) {
            header
            page
                .background(RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.05)))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding([.horizontal, .bottom], 6)
                // a collapsed page stays mounted at no height, so expanding shows it again without a reload
                .frame(height: panel.collapsed ? 0 : min(CGFloat(panel.height), maxHeight))
                .opacity(panel.collapsed ? 0 : 1)
                .allowsHitTesting(!panel.collapsed)
        }
    }

    // without the focus switch a page could take the keyboard, so a restored panel never loads
    @ViewBuilder private var page: some View {
        if HtmlOverlayWebView.canSuppressFocusRequests {
            let failed = panel.overlay.loadState == .failed
            // a failed reload leaves the old document loaded, so it is hidden rather than covered; kept mounted for
            // the next Reload
            SidebarPanelWebHost(store: store, overlay: panel.overlay, visible: !panel.collapsed)
                .id(panel.overlay.id)
                .opacity(failed ? 0 : 1)
                .allowsHitTesting(!failed)
                .overlay { if failed { failure(panel.overlay.loadError) } }
        } else {
            failure(HtmlOverlayWebView.focusSuppressionUnavailable)
        }
    }

    // a tap target rather than a button, so nothing in the panel can hold the keyboard
    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .rotationEffect(.degrees(panel.collapsed ? 0 : 90))
                .frame(width: 10)
            Text(title)
                .lineLimit(1)
                .truncationMode(.tail)
                .textCase(.uppercase)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(tint.opacity(0.6))
        .padding(.horizontal, 10)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .overlay(alignment: .top) { Rectangle().fill(tint.opacity(0.1)).frame(height: 1) }
        .contentShape(Rectangle())
        .onTapGesture { store.setSidebarPanelCollapsed(!panel.collapsed) }
        .contextMenu {
            Button("Reload") { HtmlOverlayRegistry.shared.reloadPanel(in: store) }
                .disabled(!HtmlOverlayWebView.canSuppressFocusRequests)
            Button("Close") { store.closeSidebarPanel() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(panel.collapsed ? "collapsed" : "expanded")
        .accessibilityIdentifier("sidebarPanel.header")
    }

    private var title: String {
        if let title = panel.overlay.current?.title, !title.isEmpty { return title }
        guard case .file(let path, _) = panel.overlay.source else { return "" }
        return URL(fileURLWithPath: path).lastPathComponent
    }

    private func failure(_ message: String?) -> some View {
        Text(message ?? "The page could not be loaded")
            .font(.system(size: 11))
            .foregroundStyle(tint.opacity(0.7))
            .multilineTextAlignment(.center)
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityIdentifier("sidebarPanel.error")
    }
}

/// SidebarPanelWebHost mounts the registry's panel page; the page leaves only through `HtmlOverlayReleases`.
struct SidebarPanelWebHost: NSViewRepresentable {
    let store: AppStore
    let overlay: HtmlOverlay
    let visible: Bool

    func makeNSView(context _: Context) -> HtmlOverlayWebView {
        HtmlOverlayRegistry.shared.panelPage(for: overlay, store: store).webView
    }

    func updateNSView(_ view: HtmlOverlayWebView, context _: Context) {
        let page = HtmlOverlayRegistry.shared.existing(overlay.id)
        page?.apply(overlay)
        // a panel takes no text, so a drop never lands in one of its fields
        view.setDropsEnabled(false)
        page?.setOnScreen(visible)
    }

    static func dismantleNSView(_ view: HtmlOverlayWebView, coordinator _: ()) {
        // a hidden sidebar unmounts the page while the registry keeps it
        if let id = view.pageID { HtmlOverlayRegistry.shared.existing(id)?.setOnScreen(false) }
    }
}
