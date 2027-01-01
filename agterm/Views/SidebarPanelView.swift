import SwiftUI
import agtermCore

struct SidebarPanelView: View {
    let store: AppStore
    let panel: SidebarPanel
    /// room is what the sidebar has left for the panel, header included, after the footer and the session list's minimum.
    let room: CGFloat
    let tint: Color
    let toolTipsShown: Bool

    @State private var chromeHeight: CGFloat = 0
    /// dragStart is the page height on screen when a drag began, and dragHeight the height it has reached; the store
    /// hears of it once, on release.
    @State private var dragStart: CGFloat?
    @State private var dragHeight: CGFloat?
    @State private var handleHovered = false

    private var shownHeight: CGFloat {
        dragHeight ?? SidebarPanel.shownHeight(Double(panel.height), room: room - chromeHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 0) {
                topLine
                header
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { chromeHeight = $0 }
            page
                .background(RoundedRectangle(cornerRadius: 6).fill(tint.opacity(0.05)))
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .padding([.horizontal, .bottom], 6)
                // a collapsed page stays mounted at no height, so expanding shows it again without a reload
                .frame(height: panel.collapsed ? 0 : shownHeight)
                .opacity(panel.collapsed ? 0 : 1)
                .allowsHitTesting(!panel.collapsed)
        }
        .onChange(of: panel.collapsed) { handleRemoved() }
        .onChange(of: panel.overlay.id) { handleRemoved() }
    }

    // the line and its grab strip are a row of their own, above the header, so a click on the header still folds
    private var topLine: some View {
        Rectangle()
            .fill(tint.opacity(0.1))
            .frame(height: 1)
            .overlay { if !panel.collapsed { resizeHandle } }
            .zIndex(1)
    }

    private var resizeHandle: some View {
        Color.clear
            .frame(height: 8)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    handleHovered = true
                    NSCursor.resizeUpDown.set()
                case .ended:
                    handleHovered = false
                    // at either limit the line stops under a pointer that keeps going; the drag owns the cursor
                    if dragStart == nil { NSCursor.arrow.set() }
                }
            }
            .gesture(
                // global, since the strip moves with the height and its own coordinates would feed back
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = dragStart ?? shownHeight
                        guard let height = SidebarPanel.draggedHeight(from: start, rise: -value.translation.height,
                                                                      room: room - chromeHeight) else { return }
                        dragStart = start
                        dragHeight = CGFloat(height)
                        NSCursor.resizeUpDown.set()
                    }
                    .onEnded { _ in endDrag(save: true) }
            )
            .id(panel.overlay.id)
    }

    private func endDrag(save: Bool) {
        guard let start = dragStart else { return }
        if save, let dragHeight, Int(dragHeight) != Int(start) { store.setSidebarPanelHeight(Int(dragHeight)) }
        dragStart = nil
        dragHeight = nil
        if !handleHovered { NSCursor.arrow.set() }
    }

    // the handle leaves without a hover or drag end when the panel folds or is replaced under the pointer
    private func handleRemoved() {
        if handleHovered { NSCursor.arrow.set() }
        handleHovered = false
        endDrag(save: false)
    }

    // without the focus switch a page could take the keyboard, so a restored panel never loads
    @ViewBuilder private var page: some View {
        if let reason = AppStore.sidebarPanelUnavailable {
            failure(reason)
        } else {
            let failed = panel.overlay.loadState == .failed
            // a failed reload leaves the old document loaded, so it is hidden rather than covered; kept mounted for
            // the next Reload
            SidebarPanelWebHost(store: store, overlay: panel.overlay, visible: !panel.collapsed,
                                toolTipsShown: toolTipsShown && !panel.collapsed && !failed)
                .id(panel.overlay.id)
                .opacity(failed ? 0 : 1)
                .allowsHitTesting(!failed)
                .overlay { if failed { failure(panel.overlay.loadError) } }
        }
    }

    // a tap target rather than a button, so nothing in the panel can hold the keyboard
    private var header: some View {
        HStack(spacing: 6) {
            Image(systemName: "chevron.right")
                .font(.system(size: 9, weight: .semibold))
                .rotationEffect(.degrees(panel.collapsed ? 0 : 90))
                .frame(width: 10)
            Text(panel.title)
                .lineLimit(1)
                .truncationMode(.tail)
                .textCase(.uppercase)
            Spacer(minLength: 0)
        }
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(tint.opacity(0.6))
        .padding(.horizontal, 10)
        .padding(.top, 5)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .onTapGesture { store.setSidebarPanelCollapsed(!panel.collapsed) }
        .contextMenu {
            Button("Reload") { HtmlOverlayRegistry.shared.reloadPanel(in: store) }
                .disabled(AppStore.sidebarPanelUnavailable != nil)
            Button("Close") { store.closeSidebarPanel() }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { store.setSidebarPanelCollapsed(!panel.collapsed) }
        .accessibilityValue(panel.collapsed ? "collapsed" : "expanded")
        .accessibilityIdentifier("sidebarPanel.header")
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
    let toolTipsShown: Bool

    func makeNSView(context _: Context) -> HtmlOverlayWebView {
        HtmlOverlayRegistry.shared.panelPage(for: overlay, store: store).webView
    }

    func updateNSView(_ view: HtmlOverlayWebView, context _: Context) {
        let page = HtmlOverlayRegistry.shared.existingWeb(overlay.id)
        page?.apply(overlay)
        // a panel takes no text, so a drop never lands in one of its fields
        view.setDropsEnabled(false)
        view.toolTipsShown = toolTipsShown
        view.takesPointer = toolTipsShown
        page?.setOnScreen(visible)
    }

    static func dismantleNSView(_ view: HtmlOverlayWebView, coordinator _: ()) {
        // a hidden sidebar unmounts the page while the registry keeps it
        if let id = view.pageID { HtmlOverlayRegistry.shared.existingWeb(id)?.setOnScreen(false) }
    }
}
