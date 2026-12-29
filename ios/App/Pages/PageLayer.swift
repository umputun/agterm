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
    /// paneBefore is whether the split has a pane to the left.
    var paneBefore = false
    let theme: (String?) -> HtmlOverlayTheme

    var body: some View {
        let top = pages.covering
        ZStack {
            ForEach(pages.shown) { page in
                PageContent(page: page, pages: pages, interactive: interactive && page === top, loads: loads, reload: reload, switchPane: switchPane,
                            paneBefore: paneBefore, theme: theme(page.backgroundColor))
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
        if let page = covering, let files = page.files {
            PhoneFilesTitle(files: files, name: page.overlay.identity)
        } else if let page = covering {
            // a narrow bar shows a secure address as Safari does, by its host; plain http keeps its scheme as the warning
            let source = Text(page.overlay.identity.replacing(/^https:\/\//, with: "")).lineLimit(1).truncationMode(.middle)
                .accessibilityIdentifier("page-identity")
            VStack(spacing: 0) {
                // the page writes its own title, so a source outside the local network stays under it to say whose page it is
                if let title = page.overlay.current?.title, !title.isEmpty {
                    Text(title).font(.headline).lineLimit(1)
                    if !page.overlay.isLocalSite { source.font(.caption2).foregroundStyle(.secondary) }
                } else {
                    source.font(.headline)
                }
            }
        }
    }

    var close: some View {
        Button { if let page = covering { pages.close(page) } } label: { Image(systemName: "xmark") }
            .accessibilityLabel(covering?.overlay.source.reviewID == nil ? "Close page" : "Cancel review")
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
        return page.files == nil ? "doc.text" : "folder"
    }

    @ViewBuilder var navigation: some View {
        if let files = covering?.files {
            // the list of a folder outside git has nothing to put there
            if files.isGit || files.front != nil { PhoneFilesBar(files: files, interactive: interactive) }
        } else if let page = covering, page.overlay.navigation {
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
    let paneBefore: Bool
    let theme: HtmlOverlayTheme

    /// pulled is how far a swipe over the loading or failure screen moved it.
    @State private var pulled: CGFloat = 0

    private var overlay: HtmlOverlay { page.overlay }
    private var foreground: Color { Color(uiColor: UIColor(agtermHex: theme.foreground) ?? .white) }
    private var background: Color { Color(uiColor: UIColor(agtermHex: theme.background) ?? .black) }

    /// history is the web view a swipe can go back in. A reload gives a pdf a new address, and the old one serves nothing.
    private var history: WKWebView? { loads && overlay.source.kind != .pdf ? page.view?.webView : nil }

    /// covered is whether the loading or failure screen is over the page.
    private var covered: Bool { overlay.loadState == .failed || overlay.awaitsFirstContent }

    var body: some View {
        ZStack {
            background
            if let files = page.files {
                PhoneFilesView(files: files, review: page.view, interactive: interactive, switchPane: switchPane, paneBefore: paneBefore, theme: theme)
            } else if let view = page.view {
                PageWebView(page: view, interactive: interactive, history: history, switchPane: switchPane, paneBefore: paneBefore)
                    .background(margin(view.webView))
            }
            if overlay.loadState == .failed {
                failure
            } else if overlay.awaitsFirstContent || page.view == nil && page.files == nil {
                loading
            }
        }
    }

    private var backdrop: some View {
        PageBackdrop(color: UIColor(background), switchPane: interactive ? switchPane : nil, paneBefore: paneBefore) { x in
            withAnimation(x == 0 ? .easeOut(duration: 0.2) : nil) { pulled = x }
        }
    }

    /// margin takes a swipe that starts at the screen's edge in landscape, where the page begins further in.
    private func margin(_ web: WKWebView) -> some View {
        let swipes = interactive && !covered
        return PageBackdrop(color: .clear, web: swipes ? history : nil, switchPane: swipes ? switchPane : nil,
                            paneBefore: paneBefore) { [weak web] x in web?.pull(x) }
            .ignoresSafeArea(.container, edges: .leading)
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
            // the bar that asks and answers is part of the page, which is not there
            if let review = page.view?.reviewPage?.strip.status, let said = review.alert?.label ?? review.problem {
                Text(said).font(.footnote.bold()).multilineTextAlignment(.center)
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
/// click does on the Mac.
struct PageWebView: UIViewRepresentable {
    let page: HtmlOverlayPage
    let interactive: Bool
    let history: WKWebView?
    /// back is where a swipe to the right goes in place of the page's history.
    var back: (() -> Void)?
    let switchPane: ((Int) -> Void)?
    let paneBefore: Bool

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
        context.coordinator.swipe.paneBefore = paneBefore
        context.coordinator.swipe.web = history
        context.coordinator.swipe.back = back
        view.isUserInteractionEnabled = interactive
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        coordinator.swipe.detach(from: view)
        view.gestureRecognizers?.filter { $0.delegate === coordinator }.forEach(view.removeGestureRecognizer)
    }

    func makeCoordinator() -> Coordinator { Coordinator(page: page) }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var page: HtmlOverlayPage
        let swipe = PageSwipe { view, x in view.pull(x) }

        init(page: HtmlOverlayPage) {
            self.page = page
        }

        @objc func touched() {
            MainActor.assumeIsolated { page.promptsSilenced = false }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer) -> Bool { true }
    }
}

/// PageBackdrop takes the swipe where the web view does not: under a page's loading and failure screens, and beside it.
struct PageBackdrop: UIViewRepresentable {
    let color: UIColor
    var web: WKWebView?
    var back: (() -> Void)?
    let switchPane: ((Int) -> Void)?
    let paneBefore: Bool
    let pull: (CGFloat) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        context.coordinator.attach(to: view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        view.backgroundColor = color
        context.coordinator.web = web
        context.coordinator.back = back
        context.coordinator.switchPane = switchPane
        context.coordinator.paneBefore = paneBefore
    }

    static func dismantleUIView(_ view: UIView, coordinator: PageSwipe) { coordinator.detach(from: view) }

    func makeCoordinator() -> PageSwipe { PageSwipe { [pull] _, x in pull(x) } }
}

extension UIView {
    func pull(_ x: CGFloat) { layer.sublayerTransform = CATransform3DMakeTranslation(x, 0, 0) }
}

/// PageSwipe is the sideways swipe over a page, back in its history or to the split pane beside it. `pull` moves what the
/// finger drags.
@MainActor
final class PageSwipe: NSObject, UIGestureRecognizerDelegate {
    var switchPane: ((Int) -> Void)?
    /// paneBefore is whether a swipe to the right switches panes; one from the screen's edge never does.
    var paneBefore = false
    /// web is the page a swipe goes back in; nil while it cannot.
    weak var web: WKWebView?
    /// back is where the swipe goes in place of the page's history.
    var back: (() -> Void)?
    private let pull: (UIView, CGFloat) -> Void
    private var touchDown = CGPoint.zero
    private var switches = false
    private var goesBack = false
    /// silenced are iOS's own Back swipes this touch turned off.
    private var silenced: [UIGestureRecognizer] = []
    private static let edge: CGFloat = 20

    init(pull: @escaping (UIView, CGFloat) -> Void) {
        self.pull = pull
    }

    func attach(to view: UIView) {
        let pan = TouchPan(target: self, action: #selector(swiped(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.over = { [weak self] in self?.restoreBack() }
        view.addGestureRecognizer(pan)
    }

    func detach(from view: UIView) {
        restoreBack()
        view.gestureRecognizers?.filter { $0.delegate === self }.forEach(view.removeGestureRecognizer)
    }

    private var previous: WKBackForwardListItem? { web?.backForwardList.backItem }

    @objc private func swiped(_ pan: UIPanGestureRecognizer) {
        guard let view = pan.view else { return }
        let moved = pan.translation(in: view).x
        let pulled = switchPane == nil ? max(0, moved) : moved
        switch pan.state {
        case .changed:
            pull(view, pulled / 2)
        case .ended, .cancelled, .failed:
            UIView.animate(withDuration: 0.2, delay: 0, options: [.curveEaseOut, .allowUserInteraction]) { self.pull(view, 0) }
            guard pan.state == .ended,
                  let step = PaneSwipe.step(pulled: pulled, flick: pan.velocity(in: view).x, width: view.bounds.width) else { return }
            guard step < 0, goesBack else {
                switchPane?(step)
                return
            }
            if let back { return back() }
            // `goBack` can do nothing for an entry the page added with no tap before it
            if let previous { web?.go(to: previous) }
        default:
            break
        }
    }

    func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard recognizer.numberOfTouches == 0 else { return true }
        touchDown = touch.location(in: recognizer.view)
        switches = switchPane != nil && paneBefore && touch.location(in: nil).x >= Self.edge
        goesBack = !switches && (back != nil || previous != nil)
        if goesBack { silenceBack(recognizer.view?.nearestController?.navigationController) }
        return true
    }

    // iOS's Back can win the touch even when told to wait for the page's swipe
    private func silenceBack(_ navigation: UINavigationController?) {
        var back = [navigation?.interactivePopGestureRecognizer]
        if #available(iOS 26.0, *) { back.append(navigation?.interactiveContentPopGestureRecognizer) }
        for swipe in back.compactMap(\.self) where swipe.isEnabled {
            swipe.isEnabled = false
            silenced.append(swipe)
        }
    }

    private func restoreBack() {
        silenced.forEach { $0.isEnabled = true }
        silenced = []
    }

    func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
        guard let pan = recognizer as? UIPanGestureRecognizer, let view = pan.view else { return true }
        let velocity = pan.velocity(in: view)
        let goes = velocity.x > 0 ? switches || goesBack : switchPane != nil
        return goes && PaneSwipe.starts(velocity) && !Self.scrolls(view, at: touchDown, by: velocity.x)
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

/// TouchPan is a pan that reports the end of every attempt, also one it never recognized.
private final class TouchPan: UIPanGestureRecognizer {
    var over: (() -> Void)?

    override func reset() {
        super.reset()
        over?()
    }
}
