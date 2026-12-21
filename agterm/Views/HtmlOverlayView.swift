import SwiftUI
import agtermCore

/// HtmlOverlayView is an HTML overlay's panel content: the page under an app-drawn strip naming its source,
/// which the page cannot cover, with navigation buttons for `--navigation`; a chromeless page has no strip.
struct HtmlOverlayView: View {
    let store: AppStore
    let session: Session
    let overlay: HtmlOverlay
    /// backgroundColor is the overlay's `--background-color`; nil keeps the theme background.
    let backgroundColor: String?
    /// isActive lets the page take first responder when it mounts; false for a background session or an
    /// unfocused pane, which must not steal the keyboard.
    let isActive: Bool
    /// visible is whether the page is on screen, which decides drop registration apart from focus.
    let visible: Bool
    /// toolTipsShown is `visible` minus what covers the strip without hiding the page: a window modal or an ask.
    let toolTipsShown: Bool
    /// hideShown follows the title-bar overlays button; without it nothing on screen shows how to get a hidden page back.
    let hideShown: Bool
    /// onClose replaces the strip's close for a page companion, whose close is the session's own.
    var onClose: (() -> Void)?
    let foreground: Color
    let background: Color
    @State private var controlsBelow = false
    @State private var controlsWidth: CGFloat = 0
    @State private var leftWidth: CGFloat = 0
    @State private var rightWidth: CGFloat = 0
    @State private var stripWidth: CGFloat = 0
    @State private var rowWidth: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            if !overlay.chromeless {
                let native = nativePage
                strip(native)
                Rectangle().fill(foreground.opacity(0.1)).frame(height: 1)
                if let native, controlsBelow, NativeTextControls.shown(native.bar) {
                    controlsRow(native)
                    Rectangle().fill(foreground.opacity(0.1)).frame(height: 1)
                }
            }
            HtmlWebViewHost(store: store, session: session, overlay: overlay, backgroundColor: backgroundColor,
                            isActive: isActive, visible: visible)
                .background(backgroundColor.flatMap { NSColor(agtermHex: $0) }.map { Color(nsColor: $0) } ?? background)
                .overlay {
                    if overlay.loadState == .failed { failure }
                    if overlay.awaitsFirstContent { loading }
                }
        }
        .onChange(of: toolTipsShown, initial: true) { _, shown in nativePage?.bar.toolTipsShown = shown }
    }

    // a native text page's controls sit in the strip; the page is built here if no view asked for it yet
    private var nativePage: NativeTextPage? {
        guard NativeTextPage.shows(overlay) else { return nil }
        return HtmlOverlayRegistry.shared.page(for: overlay, store: store, backgroundColor: backgroundColor) as? NativeTextPage
    }

    private func strip(_ native: NativeTextPage?) -> some View {
        let registry = HtmlOverlayRegistry.shared
        return StripLayout(centered: native != nil) {
            HStack(spacing: 10) {
                if overlay.navigation {
                    button("chevron.left", "Back", "htmlOverlay.back", enabled: overlay.current?.canGoBack == true) {
                        _ = registry.navigate(overlay.id, .back)
                    }
                    button("chevron.right", "Forward", "htmlOverlay.forward", enabled: overlay.current?.canGoForward == true) {
                        _ = registry.navigate(overlay.id, .forward)
                    }
                    button("arrow.clockwise", "Reload", "htmlOverlay.reload", enabled: true) {
                        registry.reload(overlay.id, target: .current, store: store)
                    }
                }
                if let native, !controlsBelow, NativeTextControls.shown(native.bar) {
                    NativeTextControls(model: native.bar, toolTipsShown: toolTipsShown)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self, of: \.size.width) { controlsWidth = $0; fitControls() }
                }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { leftWidth = $0; fitControls() }
            label
            HStack(spacing: 10) {
                if overlay.navigation {
                    switch overlay.source {
                    case .file:
                        browserButton
                        button("arrow.up.forward.app", "Show in Finder", "htmlOverlay.finder", enabled: true) {
                            _ = registry.navigate(overlay.id, .finder)
                        }
                    case .url:
                        browserButton
                        button("link", "Copy Link", "htmlOverlay.copy", enabled: true) {
                            registry.copyLink(overlay.id)
                        }
                    case .replica, .image, .markdown, .text, .document, .pdf, .unreadable:
                        EmptyView()
                    }
                }
                if hideShown {
                    button("minus", "Hide", "htmlOverlay.hide", enabled: true) {
                        store.hideHtmlOverlay(overlay.id)
                    }
                }
                button("xmark", "Close", "htmlOverlay.close", enabled: true) {
                    if let onClose { onClose() } else { store.closeHtmlOverlay(overlay.id) }
                }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { rightWidth = $0; fitControls() }
        }
        .font(.system(size: 12))
        .foregroundStyle(foreground)
        .padding(.horizontal, 10)
        .frame(height: HtmlOverlay.stripHeight)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { stripWidth = $0 - 20; fitControls() }
        .background(foreground.opacity(0.06))
        .background(background)
        .coordinateSpace(.named(NativeTextControls.space))
    }

    private func controlsRow(_ native: NativeTextPage) -> some View {
        HStack(spacing: 0) {
            NativeTextControls(model: native.bar, toolTipsShown: toolTipsShown)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { measureBelow($0) }
            Spacer(minLength: 0)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { rowWidth = $0 }
        .padding(.horizontal, 10)
        .frame(height: HtmlOverlay.stripHeight)
        .background(foreground.opacity(0.06))
        .background(background)
        .coordinateSpace(.named(NativeTextControls.space))
    }

    // the controls leave the strip for a row of their own when the title, centered on the strip, would get less
    // than 80 points between the wider side and its mirror. Their width is measured where nothing squeezes them and
    // counted back in while they sit below, so both layouts give the same answer and the choice never flips.
    private func fitControls() {
        guard NativeTextPage.shows(overlay) else { return }
        let left = controlsBelow ? leftWidth + controlsWidth + (leftWidth > 0 ? 10 : 0) : leftWidth
        let below = stripWidth - 2 * (max(left, rightWidth) + StripLayout.spacing) < 80
        if below != controlsBelow { controlsBelow = below }
    }

    // below, the controls report their full width only while the row has room to spare; a squeezed row keeps the
    // width last measured, so controls that shrank (a shorter heading) can still move back up
    private func measureBelow(_ width: CGFloat) {
        guard controlsBelow, width < rowWidth - 21 else { return }
        controlsWidth = width
        fitControls()
    }

    // the title is the page's own text, so it stays a separate dimmed view that gives up width before the
    // source does and cannot pass for part of the app-drawn identity
    private var label: some View {
        HStack(spacing: 6) {
            Text(overlay.identity)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
                .toolTip(overlay.current?.page ?? sourceText, isShown: toolTipsShown)
                .accessibilityIdentifier("htmlOverlay.identity")
            if let title = overlay.current?.title {
                Text("·")
                    .foregroundStyle(foreground.opacity(0.4))
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(foreground.opacity(0.55))
                    .toolTip(title, isShown: toolTipsShown)
                    .accessibilityIdentifier("htmlOverlay.title")
            }
        }
    }

    // over the page so a failed load never reads as a blank one; its reload is the only retry a page without
    // `--navigation` has, and replaces it with the loading state
    private var failure: some View {
        VStack(spacing: 8) {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 24))
                Text("The page could not be loaded")
                    .font(.headline)
                if let error = overlay.loadError {
                    Text(error)
                        .font(.system(size: 12))
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("htmlOverlay.error")
            button("arrow.clockwise", "Reload", "htmlOverlay.failureReload", enabled: true) {
                HtmlOverlayRegistry.shared.reload(overlay.id, target: .current, store: store)
            }
        }
        .foregroundStyle(foreground)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(backgroundColor.flatMap { NSColor(agtermHex: $0) }.map { Color(nsColor: $0) } ?? background)
    }

    // a slow remote load must not look like an ignored click
    private var loading: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(session.remoteHost.map { "Loading \(overlay.identity) from \($0)" } ?? "Loading \(overlay.identity)")
                .font(.system(size: 12))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("htmlOverlay.loading")
        .foregroundStyle(foreground.opacity(0.7))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(backgroundColor.flatMap { NSColor(agtermHex: $0) }.map { Color(nsColor: $0) } ?? background)
    }

    private var sourceText: String {
        switch overlay.source {
        case .file(let path, _), .replica(let path, _), .image(let path), .markdown(let path), .text(let path, _), .document(let path), .pdf(let path): path
        case .url(let url): url.absoluteString
        case .unreadable(let reason): reason
        }
    }

    private var browserButton: some View {
        button("safari", "Open in Browser", "htmlOverlay.browser", enabled: true) {
            _ = HtmlOverlayRegistry.shared.navigate(overlay.id, .browser)
        }
    }

    private func button(_ symbol: String, _ label: String, _ identifier: String, enabled: Bool,
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
        }
        .buttonStyle(HtmlToolbarButtonStyle(tint: foreground))
        .disabled(!enabled)
        .toolTip(label, isShown: toolTipsShown)
        .accessibilityLabel(label)
        .accessibilityIdentifier(identifier)
    }
}

/// HtmlToolbarButtonStyle draws the page panel's buttons in the theme's text color, which a plain borderless
/// style would keep at full strength whether disabled or pressed: it dims a disabled button, darkens a pressed
/// one and marks the hovered one.
private struct HtmlToolbarButtonStyle: ButtonStyle {
    let tint: Color

    func makeBody(configuration: Configuration) -> some View {
        HtmlToolbarButton(configuration: configuration, tint: tint)
    }
}

private struct HtmlToolbarButton: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        configuration.label
            .foregroundStyle(tint.opacity(isEnabled ? (configuration.isPressed ? 0.55 : 1) : 0.3))
            .frame(width: 22, height: 20)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(tint.opacity(configuration.isPressed ? 0.22 : hovered && isEnabled ? 0.1 : 0)))
            .contentShape(Rectangle())
            .onHover { hovered = $0 }
    }
}

/// HtmlWebViewHost mounts the registry's view for a page. Like `TerminalView` it never owns the view:
/// dismantling is a no-op, so the page survives remounts and only `HtmlOverlayRegistry.release` ends it.
struct HtmlWebViewHost: NSViewRepresentable {
    let store: AppStore
    let session: Session
    let overlay: HtmlOverlay
    let backgroundColor: String?
    let isActive: Bool
    let visible: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context _: Context) -> NSView {
        HtmlOverlayRegistry.shared.page(for: overlay, store: store, backgroundColor: backgroundColor).view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let page = HtmlOverlayRegistry.shared.existing(overlay.id) else { return }
        page.apply(overlay)
        page.setDropsEnabled(visible)
        page.setOnScreen(visible)
        guard isActive else {
            context.coordinator.didFocus = false
            if page.holdsFocus { view.window?.makeFirstResponder(nil) }
            return
        }
        // focus once per activation and never over a text field editor, as `TerminalSurfaceHost.focusIfNeeded` does
        guard let window = view.window, !context.coordinator.didFocus, !page.holdsFocus,
              !(window.firstResponder is NSText), !page.deferFocusToAsk(in: session) else { return }
        context.coordinator.didFocus = true
        window.makeFirstResponder(page.focusView)
    }

    static func dismantleNSView(_: NSView, coordinator _: Coordinator) {}

    final class Coordinator {
        var didFocus = false
    }
}

/// StripLayout lays out an overlay strip's left buttons, title and right buttons: the title centered on the strip
/// like a window title. A web page's title slides toward the wider side when a button group would reach it and is cut
/// short only when the gap between the groups is narrower than it; a native page's stays centered, cut to the room
/// the wider group leaves on both sides, since its controls move to a row of their own before that room gets small.
private struct StripLayout: Layout {
    static let spacing: CGFloat = 10
    let centered: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let height = subviews.map { $0.sizeThatFits(.unspecified).height }.max() ?? 0
        return CGSize(width: proposal.width ?? subviews.reduce(0) { $0 + $1.sizeThatFits(.unspecified).width }, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let (left, title, right) = (subviews[0], subviews[1], subviews[2])
        let leftWidth = left.sizeThatFits(.unspecified).width
        let rightWidth = right.sizeThatFits(.unspecified).width
        left.place(at: CGPoint(x: bounds.minX, y: bounds.midY), anchor: .leading, proposal: .unspecified)
        right.place(at: CGPoint(x: bounds.maxX, y: bounds.midY), anchor: .trailing, proposal: .unspecified)
        if centered {
            let room = max(0, bounds.width - 2 * (max(leftWidth, rightWidth) + Self.spacing))
            let width = min(title.sizeThatFits(ProposedViewSize(width: room, height: bounds.height)).width, room)
            title.place(at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center,
                        proposal: ProposedViewSize(width: width, height: bounds.height))
            return
        }
        let low = bounds.minX + leftWidth + (leftWidth > 0 ? Self.spacing : 0)
        let high = bounds.maxX - rightWidth - (rightWidth > 0 ? Self.spacing : 0)
        let gap = max(0, high - low)
        let width = min(title.sizeThatFits(ProposedViewSize(width: gap, height: bounds.height)).width, gap)
        let x = min(max(bounds.midX - width / 2, low), high - width)
        title.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}
