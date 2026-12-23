import agtermCore
import SwiftUI
import WebKit

/// PageLayer draws the pages an origin handed the phone, and the one a link opened here, over the terminal, the newest on
/// top. A hidden page stays mounted
/// at zero opacity; the pane screen's own bars carry each page's name and controls, `PageBar` builds them.
struct PageLayer: View {
    let pages: PanePages
    /// interactive is whether the top page takes touches and keys.
    let interactive: Bool
    /// loads is whether a failed page can be loaded again now.
    var loads = true
    /// reload replaces the failure screen's own reload, which loads the page again on this phone only.
    var reload: (() -> Void)?
    /// switchPane is the terminal's: a sideways swipe on a page moves to the split pane beside it. Nil without a split.
    var switchPane: ((_ step: Int) -> Void)?
    let theme: (String?) -> HtmlOverlayTheme

    var body: some View {
        let top = pages.covering
        ZStack {
            ForEach(pages.shown) { page in
                PageContent(page: page, pages: pages, interactive: interactive && page === top, loads: loads, reload: reload, switchPane: switchPane,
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
    // hidden newer one would stay out of reach of a single button, so several hidden pages get a menu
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
                    Button("\(page.slot): \(page.overlay.identity)") { pages.setHidden(page, false) }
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
    let reload: (() -> Void)?
    let switchPane: ((Int) -> Void)?
    let theme: HtmlOverlayTheme

    /// pulled is how far a swipe over the loading or failure screen moved it.
    @State private var pulled: CGFloat = 0

    private var overlay: HtmlOverlay { page.overlay }
    private var foreground: Color { Color(uiColor: UIColor(agtermHex: theme.foreground) ?? .white) }
    private var background: Color { Color(uiColor: UIColor(agtermHex: theme.background) ?? .black) }

    var body: some View {
        ZStack {
            background
            if let view = page.view {
                PageWebView(page: view, interactive: interactive, switchPane: switchPane)
            }
            if overlay.loadState == .failed {
                failure
            } else if overlay.awaitsFirstContent || page.view == nil {
                loading
            }
        }
    }

    private var backdrop: some View {
        PageBackdrop(color: UIColor(background), switchPane: interactive ? switchPane : nil) { x in
            withAnimation(x == 0 ? .easeOut(duration: 0.2) : nil) { pulled = x }
        }
    }

    private var failure: some View {
        VStack(spacing: 10) {
            Group {
                Image(systemName: "exclamationmark.triangle").font(.title2)
                Text("The page could not be loaded").font(.headline)
            }
            .allowsHitTesting(false)
            if let error = overlay.loadError {
                Text(error).font(.footnote).multilineTextAlignment(.center).textSelection(.enabled)
            }
            if !overlay.loadFailurePinned {
                Button("Reload") { if let reload { reload() } else { pages.reload(page) } }.disabled(!interactive || !loads)
            }
        }
        .foregroundStyle(foreground)
        .padding(24)
        .offset(x: pulled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(backdrop)
        .accessibilityIdentifier("page-error")
    }

    private var loading: some View {
        HStack(spacing: 8) {
            ProgressView()
            Text("Loading \(overlay.identity)").font(.footnote).lineLimit(1).truncationMode(.middle)
        }
        .foregroundStyle(foreground.opacity(0.7))
        .allowsHitTesting(false)
        .offset(x: pulled)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(backdrop)
        .accessibilityIdentifier("page-loading")
    }
}

/// PageWebView mounts a page's web view; a touch on it lets a page that a declined prompt silenced ask again, as a native
/// click does on the Mac. In a split a sideways swipe switches panes, unless what is under it scrolls that way.
private struct PageWebView: UIViewRepresentable {
    let page: HtmlOverlayPage
    let interactive: Bool
    let switchPane: ((Int) -> Void)?

    func makeUIView(context: Context) -> WKWebView {
        let touch = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.touched))
        touch.cancelsTouchesInView = false
        touch.delegate = context.coordinator
        page.webView.addGestureRecognizer(touch)
        context.coordinator.swipe.attach(to: page.webView)
        page.webView.accessibilityIdentifier = "page-web"
        return page.webView
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.page = page
        context.coordinator.swipe.switchPane = switchPane
        view.isUserInteractionEnabled = interactive
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.gestureRecognizers?.filter { $0.delegate === coordinator || $0.delegate === coordinator.swipe }
            .forEach(view.removeGestureRecognizer)
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var page: HtmlOverlayPage
        let swipe = PageSwipe { view, x in view.layer.sublayerTransform = CATransform3DMakeTranslation(x, 0, 0) }

        init(page: HtmlOverlayPage) {
            self.page = page
        }

        @objc func touched() {
            MainActor.assumeIsolated { page.promptsSilenced = false }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
    }
}

/// PageBackdrop is the ground under a page's loading and failure screens, which cover the web view and its swipe.
private struct PageBackdrop: UIViewRepresentable {
    let color: UIColor
    let switchPane: ((Int) -> Void)?
    let pull: (CGFloat) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        view.backgroundColor = color
        context.coordinator.switchPane = switchPane
    }

    func makeCoordinator() -> PageSwipe { PageSwipe { [pull] _, x in pull(x) } }
}

/// PageSwipe is the sideways swipe over a page that moves to the split pane beside it. `pull` moves what the finger drags.
@MainActor
final class PageSwipe: NSObject, UIGestureRecognizerDelegate {
    var switchPane: ((Int) -> Void)?
    private let pull: (UIView, CGFloat) -> Void
    private var touchDown = CGPoint.zero

    init(pull: @escaping (UIView, CGFloat) -> Void) {
        self.pull = pull
    }

    func attach(to view: UIView) {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(swiped(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    @objc private func swiped(_ pan: UIPanGestureRecognizer) {
        guard let view = pan.view else { return }
        let pulled = pan.translation(in: view).x
        switch pan.state {
        case .changed:
            pull(view, pulled / 2)
        case .ended, .cancelled, .failed:
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.pull(view, 0) }
            guard pan.state == .ended,
                  let step = PaneSwipe.step(pulled: pulled, flick: pan.velocity(in: view).x, width: view.bounds.width) else { return }
            switchPane?(step)
        default:
            break
        }
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        touchDown = touch.location(in: recognizer.view)
        return true
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
        let velocity = pan.velocity(in: view)
        return switchPane != nil && PaneSwipe.starts(velocity) && !Self.scrolls(view, at: touchDown, by: velocity.x)
    }

    /// scrolls is whether the page, or a wide table or code block in it, has more to show for a drag going `dx`.
    static func scrolls(_ page: UIView, at point: CGPoint, by dx: CGFloat) -> Bool {
        var next = page.hitTest(point, with: nil)
        while let view = next {
            if let scroll = view as? UIScrollView, scroll.isScrollEnabled {
                let left = scroll.contentOffset.x + scroll.adjustedContentInset.left
                let right = scroll.contentSize.width + scroll.adjustedContentInset.right - scroll.bounds.width - scroll.contentOffset.x
                if (dx > 0 ? left : right) > 1 { return true }
            }
            if view === page { return false }
            next = view.superview
        }
        return false
    }

    // iOS takes a drag to the right anywhere on a screen as Back, and the page's own scrolling would take any other. The
    // screen edge's pan is left alone, as it is over the terminal, and so are the page's text selection handles
    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard other is UIPanGestureRecognizer, !(other is UIScreenEdgePanGestureRecognizer), let page = recognizer.view,
              let view = other.view else { return false }
        return view is UIScrollView || !view.isDescendant(of: page)
    }
}
