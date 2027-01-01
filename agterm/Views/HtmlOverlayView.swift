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
    /// floatsOverPanes is whether live panes show behind the panel, which must not take a drop aimed at its strip.
    var floatsOverPanes = false
    /// uncovered is `visible` minus what covers the whole page and its strip without hiding them: a window modal, a
    /// floating panel or an ask.
    let uncovered: Bool
    /// asked is whether an ask is over the page, or over a part of it.
    let asked: Bool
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
    @State private var actionsForm = NativeReviewActions.Form.icons
    @State private var actionsWidths: [NativeReviewActions.Form: CGFloat] = [:]

    var body: some View {
        VStack(spacing: 0) {
            if !overlay.chromeless {
                let native = nativePage
                VStack(spacing: 0) {
                    strip(native)
                    Rectangle().fill(foreground.opacity(0.1)).frame(height: 1)
                    if controlsBelow, hasControls(native) {
                        controlsRow(native)
                        Rectangle().fill(foreground.opacity(0.1)).frame(height: 1)
                    }
                    if !isHeld, let reviewed = reviewedPage {
                        NativeReviewProblem(page: reviewed, foreground: foreground, background: background, toolTipsShown: toolTipsShown)
                    }
                }
                .background { if visible, floatsOverPanes { HudClickCover() } }
            }
            HtmlWebViewHost(store: store, session: session, overlay: overlay, backgroundColor: backgroundColor,
                            isActive: isActive, visible: visible,
                            toolTipsShown: toolTipsShown && loaded, takesPointer: uncovered && loaded)
                // opening a held review puts another view in place of the stand-in's
                .id(isHeld)
                .background(pageBackground, ignoresSafeAreaEdges: [])
                .overlay {
                    if overlay.loadState == .failed { failure }
                    if overlay.awaitsFirstContent { loading }
                }
        }
        .environment(\.showsPointer, uncovered)
        .onChange(of: toolTipsShown, initial: true) { _, shown in nativePage?.bar.toolTipsShown = shown }
    }

    private var toolTipsShown: Bool { uncovered && !asked }

    private var loaded: Bool { overlay.loadState != .failed && !overlay.awaitsFirstContent }

    // with the title bar hidden the strip lies in the window's top safe area, and a fill below it that ignores the
    // safe area, as a color background does by default, grows up over the strip
    private var pageBackground: Color {
        backgroundColor.flatMap { NSColor(agtermHex: $0) }.map { Color(nsColor: $0) } ?? background
    }

    // a native text page's controls sit in the strip; the page is built here if no view asked for it yet
    private var nativePage: NativeTextPage? {
        guard NativeTextPage.shows(overlay) else { return nil }
        return HtmlOverlayRegistry.shared.viewPage(for: overlay, store: store, backgroundColor: backgroundColor).nativeText
    }

    private var filesPage: FilesPage? {
        guard overlay.source.folderRoot != nil else { return nil }
        return HtmlOverlayRegistry.shared.viewPage(for: overlay, store: store, backgroundColor: backgroundColor) as? FilesPage
    }

    private var reviewedPage: (any ReviewedPage)? {
        guard overlay.source.reviewID != nil else { return nil }
        return HtmlOverlayRegistry.shared.viewPage(for: overlay, store: store, backgroundColor: backgroundColor).reviewed
    }

    private func strip(_ native: NativeTextPage?) -> some View {
        let registry = HtmlOverlayRegistry.shared
        return StripLayout {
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
                if !controlsBelow, hasControls(native) {
                    controls(native)
                        .fixedSize()
                        .onGeometryChange(for: CGFloat.self, of: \.size.width) { controlsWidth = $0; fitControls() }
                }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { leftWidth = $0; fitControls() }
            label
            HStack(spacing: 0) {
                pageButtons
                    .padding(.trailing, (hideShown || filesPage != nil) && overlay.source.reviewID != nil ? 10 : 0)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) { rightWidth = $0; fitControls() }
                if !isHeld, let reviewed = reviewedPage {
                    NativeReviewActions(page: reviewed, form: actionsForm, hasPanel: hasPanel, foreground: foreground, toolTipsShown: toolTipsShown)
                        .frame(minWidth: reviewed.status.alert == nil ? nil : actionsWidths[actionsForm], alignment: .trailing)
                        .background { measuredActions(reviewed) }
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(foreground)
        .padding(.horizontal, 10)
        .frame(height: HtmlOverlay.stripHeight)
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { stripWidth = $0 - 20; fitControls() }
        .background(background)
        .coordinateSpace(.named(NativeTextControls.space))
    }

    private var pageButtons: some View {
        HStack(spacing: 10) {
            if let filesPage {
                FilesComparison(model: filesPage.model, foreground: foreground, showsBase: hasRoom, toolTipsShown: toolTipsShown)
                FilesBranch(model: filesPage.model, foreground: foreground, showsName: hasRoom, toolTipsShown: toolTipsShown)
            }
            if overlay.navigation {
                switch overlay.source {
                case .file:
                    browserButton
                    button("arrow.up.forward.app", "Show in Finder", "htmlOverlay.finder", enabled: true) {
                        _ = HtmlOverlayRegistry.shared.navigate(overlay.id, .finder)
                    }
                case .url:
                    browserButton
                    button("link", "Copy Link", "htmlOverlay.copy", enabled: true) {
                        HtmlOverlayRegistry.shared.copyLink(overlay.id)
                    }
                case .replica, .image, .markdown, .text, .document, .pdf, .files, .unreadable, .review:
                    EmptyView()
                }
            }
            if hideShown {
                button("minus", "Hide", "htmlOverlay.hide", enabled: true) {
                    store.hideHtmlOverlay(overlay.id)
                }
            }
            if overlay.source.reviewID == nil {
                button("xmark", "Close", "htmlOverlay.close", enabled: true) {
                    if let onClose { onClose() } else { store.closeHtmlOverlay(overlay.id) }
                }
            }
        }
    }

    // counted with a review's buttons at their least, or the names coming and going would move them
    private var hasRoom: Bool { stripWidth - (overlay.source.reviewID == nil ? 0 : actionsWidths[.icons] ?? 0) > 480 }

    private var hasPanel: Bool { stripWidth + 20 >= NativeTextView.panelRoom }

    // each form's width is measured out of sight, so the choice never depends on the form shown; a button asking for a
    // second press leaves the widths as they were, so the strip stays still meanwhile
    private func measuredActions(_ reviewed: any ReviewedPage) -> some View {
        ZStack {
            ForEach(NativeReviewActions.Form.allCases, id: \.self) { form in
                NativeReviewActions(page: reviewed, form: form, hasPanel: hasPanel, foreground: foreground, toolTipsShown: false)
                    .onGeometryChange(for: CGFloat.self, of: \.size.width) {
                        guard reviewed.status.alert == nil else { return }
                        actionsWidths[form] = $0
                        fitControls()
                    }
            }
        }
        .hidden()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func hasControls(_ native: NativeTextPage?) -> Bool {
        native.map { NativeTextControls.shown($0.bar) } ?? (filesPage?.model.isGit == true)
    }

    // beside a file with no text, a folder's Diff switch is the only one
    @ViewBuilder private func controls(_ native: NativeTextPage?) -> some View {
        if let native {
            NativeTextControls(model: native.bar, toolTipsShown: toolTipsShown)
        } else if let filesPage {
            FilesDiffToggle(model: filesPage.model, foreground: foreground, toolTipsShown: toolTipsShown)
                .foregroundStyle(foreground.opacity(0.7))
        }
    }

    private func controlsRow(_ native: NativeTextPage?) -> some View {
        HStack(spacing: 0) {
            controls(native)
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { measureBelow($0) }
            Spacer(minLength: 0)
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { rowWidth = $0 }
        .padding(.horizontal, 10)
        .frame(height: HtmlOverlay.stripHeight)
        .background(background, ignoresSafeAreaEdges: [])
        .coordinateSpace(.named(NativeTextControls.space))
    }

    // the controls leave the strip for a row of their own only when they would leave the title less than 80 points, a
    // review's buttons down to icons by then. Their width is measured where nothing squeezes them and counted back in
    // while they sit below, so both layouts give the same answer and the choice never flips.
    private func fitControls() {
        let bare = controlsBelow ? leftWidth : max(0, leftWidth - controlsWidth - 10)
        let full = controlsBelow ? leftWidth + controlsWidth + (leftWidth > 0 ? 10 : 0) : leftWidth
        let title = overlay.isUntitledDiff ? StripLayout.spacing : 80 + 2 * StripLayout.spacing
        func room(beside left: CGFloat) -> CGFloat { stripWidth - left - rightWidth - title }
        let icons = overlay.source.reviewID == nil ? 0 : actionsWidths[.icons] ?? 0
        let below = (NativeTextPage.shows(overlay) || filesPage != nil) && room(beside: full) < icons
        if below != controlsBelow { controlsBelow = below }
        let rest = room(beside: below ? bare : full)
        let form = NativeReviewActions.Form.allCases.first { (actionsWidths[$0] ?? .infinity) <= rest } ?? .icons
        if form != actionsForm { actionsForm = form }
    }

    // below, the controls report their full width only while the row has room to spare; a squeezed row keeps the
    // width last measured, so controls that shrank (a shorter heading) can still move back up
    private func measureBelow(_ width: CGFloat) {
        guard controlsBelow, width < rowWidth - 21 else { return }
        controlsWidth = width
        fitControls()
    }

    // the page writes its own title, so a source outside the local network always shows beside it, and a long title
    // gives up width first
    private var label: some View {
        HStack(spacing: 6) {
            if let path = filesPage?.model.shownPath {
                fileName(path)
            } else if let title = overlay.current?.title, !title.isEmpty {
                Text(title)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .toolTip(title, isShown: toolTipsShown)
                    .accessibilityIdentifier("htmlOverlay.title")
                if !overlay.isLocalSite {
                    Text("·")
                        .foregroundStyle(foreground.opacity(0.4))
                    source.foregroundStyle(foreground.opacity(0.55))
                }
            } else if !overlay.isUntitledDiff {
                source
            }
        }
    }

    // the folder gives up width first, in whole steps: a folder squeezed to one letter reads as part of the name
    private func fileName(_ path: String) -> some View {
        let name = FileTree.shown((path as NSString).lastPathComponent), folder = FileTree.shown((path as NSString).deletingLastPathComponent)
        func title(_ folder: String) -> some View {
            HStack(spacing: 0) {
                Text(verbatim: folder).foregroundStyle(foreground.opacity(0.5))
                Text(verbatim: name).truncationMode(.middle)
            }
            .lineLimit(1)
        }
        return HStack(spacing: 0) {
            ViewThatFits(in: .horizontal) {
                if !folder.isEmpty { title(folder + "/") }
                if folder.contains("/") { title("…/" + (folder as NSString).lastPathComponent + "/") }
                title("")
            }
            if filesPage?.model.isCopy == true { Text("copy").lineLimit(1).foregroundStyle(foreground.opacity(0.5)).padding(.leading, 6).layoutPriority(2) }
        }
        .toolTip(overlay.current?.page ?? path, isShown: toolTipsShown)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("htmlOverlay.identity")
    }

    private var source: some View {
        Text(overlay.identity)
            .lineLimit(1)
            .truncationMode(.middle)
            .layoutPriority(1)
            .toolTip(overlay.current?.page ?? sourceText, isShown: toolTipsShown)
            .accessibilityIdentifier("htmlOverlay.identity")
    }

    // over the page so a failed load never reads as a blank one; its reload is the only retry a page without
    // `--navigation` has, and replaces it with the loading state
    private var failure: some View {
        VStack(spacing: 8) {
            VStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 24))
                Text(isHeld ? "This review is not shown" : "The page could not be loaded")
                    .font(.headline)
                if let error = overlay.loadError {
                    Text(error)
                        .font(.system(size: 12))
                        .multilineTextAlignment(.center)
                        .textSelection(.enabled)
                }
                if isHeld, let problem = reviewedPage?.status.problem {
                    Text(problem)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("htmlOverlay.error")
            if isHeld {
                HStack(spacing: 8) {
                    Button("Open Again") { HtmlOverlayRegistry.shared.reload(overlay.id, target: .current, store: store) }
                        .accessibilityIdentifier("review.openAgain")
                    Button(reviewedPage?.status.cancelLabel ?? "Cancel") { reviewedPage?.cancel() }
                        .accessibilityIdentifier("review.cancel")
                }
                .buttonStyle(NativeReviewBarButtonStyle(tint: foreground))
                .font(.system(size: 12))
                .focusable(false)
            } else {
                button("arrow.clockwise", "Reload", "htmlOverlay.failureReload", enabled: true) {
                    HtmlOverlayRegistry.shared.reload(overlay.id, target: .current, store: store)
                }
            }
        }
        .foregroundStyle(foreground)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(pageBackground, ignoresSafeAreaEdges: [])
    }

    private var isHeld: Bool { overlay.source.reviewID.map(HtmlOverlayRegistry.shared.heldReviews.held.contains) == true }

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
        .background(pageBackground, ignoresSafeAreaEdges: [])
    }

    private var sourceText: String {
        switch overlay.source {
        case .file(let path, _), .replica(let path, _), .image(let path), .markdown(let path), .text(let path, _), .document(let path), .pdf(let path): path
        case .files(let root): overlay.filesRoot ?? root
        case .url(let url): url.absoluteString
        case .unreadable(let reason): reason
        case .review(_, let title, _): title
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
struct HtmlToolbarButtonStyle: ButtonStyle {
    let tint: Color
    /// width is the button's own, nil to fit its label.
    var width: CGFloat? = 22

    func makeBody(configuration: Configuration) -> some View {
        HtmlToolbarButton(configuration: configuration, tint: tint, width: width)
    }
}

private struct HtmlToolbarButton: View {
    let configuration: ButtonStyleConfiguration
    let tint: Color
    let width: CGFloat?
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    var body: some View {
        configuration.label
            .foregroundStyle(tint.opacity(isEnabled ? (configuration.isPressed ? 0.55 : 1) : 0.3))
            .padding(.horizontal, width == nil ? 6 : 0)
            .frame(width: width).frame(minHeight: 20)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(tint.opacity(configuration.isPressed ? 0.22 : hovered && isEnabled ? 0.1 : 0)))
            .contentShape(Rectangle())
            .pointer(.pointingHand)
            .onHover { hovered = $0 }
    }
}

/// HtmlWebViewHost mounts the registry's view for a page. Like `TerminalView` it never owns the view:
/// dismantling is a no-op, so the page survives remounts and only `HtmlOverlayRegistry` ends it.
struct HtmlWebViewHost: NSViewRepresentable {
    let store: AppStore
    let session: Session
    let overlay: HtmlOverlay
    let backgroundColor: String?
    let isActive: Bool
    let visible: Bool
    let toolTipsShown: Bool
    let takesPointer: Bool

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context _: Context) -> NSView {
        HtmlOverlayRegistry.shared.viewPage(for: overlay, store: store, backgroundColor: backgroundColor).view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let page = HtmlOverlayRegistry.shared.existing(overlay.id) else { return }
        page.apply(overlay)
        page.setDropsEnabled(visible)
        page.setOnScreen(visible)
        (view as? HtmlOverlayWebView)?.toolTipsShown = toolTipsShown
        (view as? HtmlOverlayWebView)?.takesPointer = takesPointer
        (view as? NativeTextView)?.takesPointer = takesPointer
        (page as? FilesPage)?.setPointer(toolTips: toolTipsShown, taken: takesPointer)
        guard isActive else {
            context.coordinator.didFocus = false
            if page.holdsFocus { view.window?.makeFirstResponder(nil) }
            return
        }
        // focus once per activation, never over a text field editor or an open palette
        guard let window = view.window, !context.coordinator.didFocus, !page.holdsFocus,
              !KeyboardMonitor.editsText(window.firstResponder), !GhosttySurfaceView.paletteOwnsFocus(in: window),
              !page.deferFocusToAsk(in: session) else { return }
        context.coordinator.didFocus = true
        window.makeFirstResponder(page.focusView)
    }

    static func dismantleNSView(_: NSView, coordinator _: Coordinator) {}

    final class Coordinator {
        var didFocus = false
    }
}

/// StripLayout lays out an overlay strip's left buttons, title and right buttons: the title centered on the strip
/// like a window title, sliding toward the wider side when a button group would reach it, and cut short only when the
/// gap between the groups is narrower than it.
private struct StripLayout: Layout {
    static let spacing: CGFloat = 10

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
        let low = bounds.minX + leftWidth + (leftWidth > 0 ? Self.spacing : 0)
        let high = bounds.maxX - rightWidth - (rightWidth > 0 ? Self.spacing : 0)
        let gap = max(0, high - low)
        let width = min(title.sizeThatFits(ProposedViewSize(width: gap, height: bounds.height)).width, gap)
        let x = min(max(bounds.midX - width / 2, low), high - width)
        title.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading, proposal: ProposedViewSize(width: width, height: bounds.height))
    }
}
