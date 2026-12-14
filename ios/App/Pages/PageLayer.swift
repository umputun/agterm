import agtermCore
import SwiftUI
import WebKit

/// PageLayer draws the pages an origin handed the phone over the terminal, the newest on top. A hidden page stays mounted
/// at zero opacity; the pane screen's own bars carry each page's name and controls, `PageBar` builds them.
struct PageLayer: View {
    let pages: PanePages
    /// interactive is whether the top page takes touches and keys.
    let interactive: Bool
    /// loads is whether a failed page can be loaded again now.
    var loads = true
    let theme: (String?) -> HtmlOverlayTheme

    var body: some View {
        let top = pages.covering
        ZStack {
            ForEach(pages.shown) { page in
                PageContent(page: page, pages: pages, interactive: interactive && page === top, loads: loads,
                            theme: theme(page.backgroundColor))
                    .opacity(page.hidden ? 0 : 1)
                    .allowsHitTesting(page === top)
                    .accessibilityHidden(page !== top)
            }
        }
    }
}

/// PageBar is what the pane screen's bars show for its pages.
@MainActor
struct PageBar {
    let pages: PanePages
    let interactive: Bool

    var covering: PhonePage? { pages.covering }

    @ViewBuilder var title: some View {
        if let page = covering {
            VStack(spacing: 0) {
                // a narrow title shows a secure address as Safari does, by its host; plain http keeps its scheme as the warning
                Text(page.overlay.identity.replacing(/^https:\/\//, with: "")).font(.headline).lineLimit(1).truncationMode(.middle)
                    .accessibilityIdentifier("page-identity")
                if let title = page.overlay.current?.title, !title.isEmpty {
                    Text(title).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }

    var close: some View {
        Button { if let page = covering { pages.close(page) } } label: { Image(systemName: "xmark") }
            .accessibilityLabel("Close page")
            .disabled(!interactive)
            .accessibilityIdentifier("page-close")
    }

    // the toggle shows where a tap goes: the terminal while a page covers it, the page while it is hidden. a page under a
    // hidden newer one would stay out of reach of a single button, so two hidden pages get a menu
    @ViewBuilder var pageButton: some View {
        let hidden = pages.shown.filter(\.hidden)
        if covering != nil {
            Button { pages.hideAll() } label: { Image(systemName: "apple.terminal") }
                .accessibilityLabel("Show terminal")
                .accessibilityIdentifier("page-toggle")
                .disabled(!interactive)
        } else if hidden.count > 1 {
            Menu {
                ForEach(hidden.reversed()) { page in
                    // two pages can share a name, so each says which slot it fills
                    Button("\(page.pane ? "Pane" : "Session"): \(page.overlay.identity)") { pages.setHidden(page, false) }
                }
            } label: {
                Image(systemName: "doc.on.doc")
            }
            .accessibilityLabel("Show page")
            .accessibilityIdentifier("page-toggle")
            .disabled(!interactive)
        } else if let page = hidden.last {
            Button { pages.setHidden(page, false) } label: { Image(systemName: Self.symbol(page)) }
                .accessibilityLabel("Show page")
                .accessibilityIdentifier("page-toggle")
                .disabled(!interactive)
        }
    }

    private static func symbol(_ page: PhonePage) -> String {
        if case .url = page.overlay.source { return "globe" }
        return "doc.text"
    }

    @ViewBuilder var navigation: some View {
        if let page = covering, page.overlay.navigation {
            HStack {
                Button { pages.navigate(page, .back) } label: { Image(systemName: "chevron.backward") }
                    .disabled(!interactive || page.overlay.current?.canGoBack != true)
                    .accessibilityLabel("Back")
                Spacer()
                Button { pages.navigate(page, .forward) } label: { Image(systemName: "chevron.forward") }
                    .disabled(!interactive || page.overlay.current?.canGoForward != true)
                    .accessibilityLabel("Forward")
                Spacer()
                Button { pages.reload(page) } label: { Image(systemName: "arrow.clockwise") }
                    .disabled(!interactive || page.overlay.loadFailurePinned)
                    .accessibilityLabel("Reload")
            }
            .font(.title3)
            .padding(.horizontal, 32)
            .frame(height: 44)
            .background(.bar)
            .accessibilityIdentifier("page-navigation")
        }
    }
}

/// PageContent is one page over the terminal with its load and failure states drawn over it as the Mac's panel draws them.
private struct PageContent: View {
    let page: PhonePage
    let pages: PanePages
    let interactive: Bool
    let loads: Bool
    let theme: HtmlOverlayTheme

    private var overlay: HtmlOverlay { page.overlay }
    private var foreground: Color { Color(uiColor: UIColor(agtermHex: theme.foreground) ?? .white) }
    private var background: Color { Color(uiColor: UIColor(agtermHex: theme.background) ?? .black) }

    var body: some View {
        ZStack {
            background
            if let view = page.view {
                PageWebView(page: view, interactive: interactive)
            }
            if overlay.loadState == .failed {
                failure
            } else if overlay.awaitsFirstContent || page.view == nil {
                loading
            }
        }
    }

    private var failure: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.title2)
            Text("The page could not be loaded").font(.headline)
            if let error = overlay.loadError {
                Text(error).font(.footnote).multilineTextAlignment(.center).textSelection(.enabled)
            }
            if !overlay.loadFailurePinned {
                Button("Reload") { pages.reload(page) }.disabled(!interactive || !loads)
            }
        }
        .foregroundStyle(foreground)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background)
        .accessibilityIdentifier("page-error")
    }

    private var loading: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text("Loading \(overlay.identity)").font(.footnote).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(foreground.opacity(0.7))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(background)
        .accessibilityIdentifier("page-loading")
    }
}

/// PageWebView mounts a page's web view; a touch on it lets a page that a declined prompt silenced ask again, as a native
/// click does on the Mac.
private struct PageWebView: UIViewRepresentable {
    let page: HtmlOverlayPage
    let interactive: Bool

    func makeUIView(context: Context) -> WKWebView {
        let touch = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.touched))
        touch.cancelsTouchesInView = false
        touch.delegate = context.coordinator
        page.webView.addGestureRecognizer(touch)
        page.webView.accessibilityIdentifier = "page-web"
        return page.webView
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.page = page
        view.isUserInteractionEnabled = interactive
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.gestureRecognizers?.filter { $0.delegate === coordinator }.forEach(view.removeGestureRecognizer)
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var page: HtmlOverlayPage

        init(page: HtmlOverlayPage) {
            self.page = page
        }

        @objc func touched() {
            MainActor.assumeIsolated { page.promptsSilenced = false }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
    }
}
