import agtermCore
import SwiftUI

/// PaneView is screens 4 to 9: a session's pane opening, live, taken back on the Mac, switched between split panes and
/// reconnecting. Leaving the screen hands the pane back. A session that never opened goes back to the list with the
/// reason.
struct PaneView: View {
    let pane: PaneSession
    let sessions: HostSessions
    @State private var keyboard = false
    @State private var compose: ComposeDraft?
    @State private var composeRefusal: String?
    @AppStorage(ComposeSends.key) private var composeSends = true
    @AppStorage(ComposeAtBottom.key) private var composeAtBottom = false
    @AppStorage(HideSplitSwitch.key) private var hideSwitch = false
    @State private var keyRowHeight: CGFloat = 0
    @State private var composeHeight: CGFloat = 0
    @State private var copiedPane: UUID?
    @State private var stoppedPane: UUID?
    @State private var commands = false
    @State private var link: URL?
    @Environment(\.dismiss) private var dismiss

    private var reconnectingBanner: some View {
        ReconnectingBanner(text: "Reconnecting… input paused.").accessibilityIdentifier("pane-reconnecting")
    }

    var body: some View {
        VStack(spacing: 0) {
            if pane.panes.count > 1, !hideSwitch { switcher.disabled(compose != nil) }
            ZStack {
                ZStack {
                    // the terminal keeps its size under a page, so hiding or showing one never resizes the pty
                    VStack(spacing: 0) {
                        ZStack {
                            TerminalView(screen: pane.screen, keyboard: keyboard && pane.inputOpen && compose == nil && !commands && link == nil,
                                         covered: terminalCovered, hidesCursor: compose != nil,
                                         bottomCover: compose != nil && composeAtBottom ? max(0, composeHeight - keyRowHeight) : 0,
                                         showKeyboard: { if pane.inputOpen { keyboard = true } }, openLink: { link = $0 }, switchPane: switchPane,
                                         zoomable: { pane.resizable }, fixed: pane.fixed.map { KeptGrid(grid: $0, pane: pane.pane.identity) }, grid: { pane.grid(cols: $0, rows: $1) })
                            .opacity(pane.ask == nil && (pane.phase == .live || pane.reconnecting) ? 1 : 0.35)
                            .allowsHitTesting(compose == nil)
                            .offset(y: compose != nil && !composeAtBottom ? keyRowHeight : 0)
                            if pane.showsOpeningIndicator { ProgressView().controlSize(.large) }
                        }
                        .anchorPreference(key: TerminalArea.self, value: .bounds) { $0 }
                        .accessibilityHidden(pageBar.covering != nil)
                        // hidden rather than removed: taking it out of the layout would resize the pane
                        KeyRow(screen: pane.screen, keyboard: $keyboard, compose: startCompose, composable: composable,
                               draftWaiting: draftWaiting, covered: compose != nil || pageBar.covering != nil, reconnecting: pane.reconnecting,
                               copying: pane.pasting, pasteImage: { pane.paste($0.load) }, pasteFailure: pasteFailure)
                            .opacity(compose == nil ? 1 : 0)
                            .allowsHitTesting(compose == nil)
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { keyRowHeight = $0 }
                            .overlay(alignment: .bottom) {
                                if pane.reconnecting, compose == nil, pageBar.covering == nil {
                                    reconnectingBanner.minimumScaleFactor(0.5).frame(height: keyRowHeight / 2)
                                }
                            }
                    }
                    .allowsHitTesting(pageBar.covering == nil)
                    VStack(spacing: 0) {
                        PageLayer(pages: pane.pages, interactive: pane.pageInput, switchPane: switchPane, paneBefore: (shownIndex ?? 0) > 0) { pane.screen.pageTheme(background: $0) }
                        pageBar.navigation
                    }
                }
                .overlay(alignment: .bottom) {
                    if pane.reconnecting, pageBar.covering != nil { reconnectingBanner }
                }
                // the HUD sits above pane pages, as on the Mac, but stays clear of the key bar
                .overlayPreferenceValue(TerminalArea.self) { area in
                    if let area, let hud = pane.hud {
                        GeometryReader { proxy in
                            let rect = proxy[area]
                            HudPanel(spec: hud.spec, theme: pane.screen.pageTheme(background: nil),
                                     fontSize: TerminalFontSize.stored(in: .standard))
                                .frame(width: rect.width, height: rect.height)
                                .offset(x: rect.minX, y: rect.minY)
                        }
                        .allowsHitTesting(false)
                    }
                }
                // compose sits above a HUD, which would otherwise hide the draft, and below cards and asks
                .overlayPreferenceValue(TerminalArea.self) { area in
                    if let area, compose != nil {
                        GeometryReader { proxy in
                            let rect = proxy[area]
                            composePanel(room: rect.height + keyRowHeight).padding(8)
                                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composeHeight = $0 }
                                .frame(width: rect.width, height: rect.height + keyRowHeight, alignment: composeAtBottom ? .bottom : .top)
                                .offset(x: rect.minX, y: rect.minY)
                        }
                    }
                }
            }
            .overlay { cards }
        }
        .background(background)
        .onChange(of: SystemAppearance.shared.dark, initial: true) { pane.screen.systemDark = $1 }
        // while the host's look sets the scheme no flip of the iPhone's own reaches SystemAppearanceSync
        .onChange(of: pane.screen.hostDark) { SystemAppearance.shared.refresh() }
        .onDisappear { SystemAppearance.shared.refresh() }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(compose != nil)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if let page = pageBar.covering, !page.overlay.isUntitledDiff {
                    pageBar.title
                } else {
                    VStack(spacing: 0) {
                        Text(pane.name).font(.headline)
                        subtitle.font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) { pageBar.pageButton.disabled(compose != nil) }
            if commandWindow != nil, pageBar.covering == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    CustomCommandsButton(shown: $commands).disabled(!commandsUsable || compose != nil)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if pageBar.covering != nil {
                    pageBar.close
                } else {
                    composeButton
                }
            }
        }
        .onChange(of: compose?.text) { composeRefusal = nil }
        .onChange(of: composeDelivered) { if composeDelivered { compose = nil } }
        // a side that ended hands the screen to the other one, which the open draft was not written for
        .onChange(of: pane.pane.identity) { compose = nil }
        // a card or page's buttons are the way out, so compose gives way to it and keeps the draft
        .onChange(of: covered) { _, covered in
            guard covered else { return }
            compose = nil
            commands = false
        }
        .onChange(of: terminalCovered) { if $1 { pane.cancelPaste() } }
        .modifier(LinkAlert(link: $link, pages: pane.pages, pane: pane.pane.identity))
        .modifier(DraftAlerts(sessions: sessions, stranded: stranded, stopped: $stoppedPane))
        .onChange(of: commandsUsable) { _, usable in if !usable { commands = false } }
        .modifier(CustomCommands(shown: $commands, sessions: sessions, id: pane.sessionID, window: commandWindow,
                                 pane: commandPane, host: pane.host.name))
        .onChange(of: pane.phase) { _, phase in
            guard !pane.reachedLive, let reason = Self.openFailure(phase, pane: pane) else { return }
            // the list cannot open an ended session again, so its card has to offer the draft
            guard phase != .gone || draftCopy == nil else { return }
            sessions.notice = reason
            dismiss()
        }
        .onDisappear { [pane, sessions] in Task { await sessions.closePane(pane) } }
    }

    private var commandWindow: UUID? { sessions.kind == .mac ? pane.window : nil }

    /// commandPane names the shown pane only in a split session: a Mac predating `keymap run --pane-id` refuses the
    /// option, and with one pane its focused pane is the shown one.
    private var commandPane: UUID? { pane.panes.count > 1 ? pane.pane.identity : nil }

    /// commandsUsable also needs this window's catalog fresh: a stale one can hide a split the Mac just made, and an
    /// unpinned run then lands in its focused pane.
    private var commandsUsable: Bool { pane.inputOpen && catalogFresh }

    private var catalogFresh: Bool { sessions.catalogs.first { $0.window == pane.window }?.fresh == true }

    private var covered: Bool { pane.ask != nil || card != nil || pane.pages.covering != nil }

    private var terminalCovered: Bool { covered || compose != nil || prompted }

    /// prompted is whether a sheet or an alert the user opened is up; no other alert can show over it.
    private var prompted: Bool { commands || link != nil || stoppedPane != nil }

    private var pasteFailure: Binding<String?> {
        Binding(get: { prompted ? nil : pane.pasteFailure }, set: { pane.pasteFailure = $0 })
    }

    private var pageBar: PageBar { PageBar(pages: pane.pages, interactive: pane.pageInput) }

    /// composable is the terminal on screen with nothing over it, whether or not it takes typing now.
    private var composable: Bool {
        compose == nil && !covered && !pane.isLeaving && (pane.phase == .live || pane.phase == .reconnecting)
    }

    private var draftWaiting: Bool { compose == nil && sessions.drafts.text(for: pane.pane.identity) != nil }

    /// stranded is an ended side of this split that still holds text, once the remaining side has settled and nothing
    /// else is up; a take-back card stays under it, since copying needs no lead.
    private var stranded: UUID? {
        guard pane.phase == .live || pane.phase == .takenBack, catalogFresh, compose == nil, !prompted,
              !pane.pasting, pane.pasteFailure == nil, pane.ask == nil, pane.pages.covering == nil else { return nil }
        return sessions.drafts.stranded(session: pane.sessionID, shown: pane.pane.identity, panes: pane.panes)
    }

    private func startCompose() {
        guard composable else { return }
        pane.cancelPaste()
        let id = pane.pane.identity
        compose = ComposeDraft(pane: id, text: sessions.drafts.text(for: id) ?? "")
        composeRefusal = nil
        if copiedPane == pane.pane.identity { copiedPane = nil }
    }

    private var composeButton: some View {
        Button(action: startCompose) {
            Image(systemName: "square.and.pencil").overlay(alignment: .topTrailing) { if draftWaiting { DraftDot() } }
        }
        .accessibilityLabel("Compose")
        .accessibilityValue(draftWaiting ? "Draft waiting" : "")
        .accessibilityIdentifier("pane-compose")
        .disabled(!composable)
    }

    @ViewBuilder private func composePanel(room: CGFloat) -> some View {
        if let open = compose {
            let colors = pane.screen.terminal.defaultColors()
            // the terminal's own colors get the same floor its text gets, so a program's background cannot hide the draft
            let foreground = pane.screen.terminal.readable ? ContrastFloor.raise(colors.foreground, on: colors.background) : colors.foreground
            // a late text update must not reopen a closed panel, reach another pane's draft or edit a sent one
            ComposePanel(draft: Binding(get: { compose ?? open }, set: { new in
                guard var draft = compose, draft.id == open.id, !draft.sent else { return }
                draft.text = new.text
                compose = draft
                sessions.drafts.keep(draft, session: pane.sessionID)
            }), reason: composeBlocker ?? composeRefusal, action: composeSends ? "Send" : "Insert", disabled: !composeSubmittable,
                         background: Color(TerminalCanvas.color(colors.background)), foreground: Color(TerminalCanvas.color(foreground)),
                         submit: submitCompose, close: { compose = nil }, delete: { deleteDraft(open.pane) }, atBottom: composeAtBottom,
                         travel: max(0, room - composeHeight),
                         flip: { withAnimation(.snappy) { composeAtBottom.toggle() } })
        }
    }

    private var composeBlocker: String? {
        if pane.reconnecting, compose?.pane == pane.pane.identity { return "Reconnecting… input paused." }
        return compose?.blocker(shown: pane.pane.identity, open: pane.inputOpen)
    }

    private var composeSubmittable: Bool {
        guard let open = compose else { return false }
        return !open.sent && !open.text.isEmpty && composeBlocker == nil
    }

    /// composeDelivered is a sent draft whose Return went out or was dropped, which closes the panel.
    private var composeDelivered: Bool { compose?.sent == true && !pane.sending }

    // the paste mode is the program's and changes without the view hearing of it, so only the paste itself can tell
    private func submitCompose() {
        guard composeSubmittable, var open = compose else { return }
        let outcome = composeSends ? pane.send(open.text, to: open.pane) : pane.screen.input.paste(open.text)
        composeRefusal = ComposeDraft.refusal(outcome)
        guard composeRefusal == nil else { return }
        open.sent = true
        sessions.drafts.keep(open, session: pane.sessionID)
        compose = composeSends ? open : nil
    }

    private func deleteDraft(_ id: UUID) {
        compose = nil
        sessions.drafts.drop(pane: id)
    }

    private var background: Color { Color(uiColor: UIColor(agtermHex: pane.screen.look.background ?? "") ?? .systemBackground) }

    /// cards is what waits for an answer over the dimmed terminal. No swipe switches a split under one, so a hidden switch
    /// comes back above it, in an overlay: space in the layout would resize the pane.
    @ViewBuilder private var cards: some View {
        if card != nil || pane.ask != nil {
            VStack(spacing: 0) {
                if pane.panes.count > 1, hideSwitch { switcher.background(background) }
                ZStack {
                    if let card { card.padding() }
                    if let ask = pane.ask {
                        AskCard(card: ask, side: shownSide.map { "\($0) pane" }) { pane.answer(ask, buttonAt: $0) }.padding()
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    // one string would lose the status to a long host name before the name itself is cut
    private var subtitle: some View {
        HStack(spacing: 0) {
            if hideSwitch, let shownSide {
                Text("\(shownSide)\(pane.asking == pane.pane.identity ? " ◆" : "") · ").layoutPriority(1)
            }
            Text(pane.host.name).truncationMode(.middle)
            Text(" · \(state)").layoutPriority(1)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private var state: String {
        guard let status = pane.status, status.status != .idle else { return "idle" }
        return status.pane == .scratch ? "in scratch, open on the host" : status.status.rawValue
    }

    private var switcher: some View {
        Picker("Pane", selection: Binding(get: { pane.pane.identity }, set: { show($0) })) {
            ForEach(Array(pane.panes.enumerated()), id: \.element.identity) { index, item in
                Text(label(index, item)).tag(item.identity)
            }
        }
        .pickerStyle(.segmented)
        .padding(6)
        .disabled(pane.isLeaving)
        .accessibilityIdentifier("pane-switch")
    }

    private var switchPane: ((Int) -> Void)? {
        guard pane.panes.count > 1 else { return nil }
        return { [pane] step in
            guard !pane.isLeaving, let index = shownIndex, pane.panes.indices.contains(index + step) else { return }
            show(pane.panes[index + step].identity)
        }
    }

    /// show switches to a split side. A stopped side cannot be opened, so one with a draft offers its text instead.
    private func show(_ id: UUID) {
        if pane.panes.contains(where: { $0.identity == id && $0.held == true }), sessions.drafts.text(for: id) != nil {
            stoppedPane = id
        } else {
            Task { await pane.switchPane(to: id) }
        }
    }

    private func label(_ index: Int, _ item: CatalogPane) -> String {
        let draft = sessions.drafts.text(for: item.identity) == nil ? "" : " ✎"
        if item.held == true { return "\(side(index)) · stopped\(draft)" }
        return side(index) + (pane.asking == item.identity ? " ◆" : "") + draft
    }

    private func side(_ index: Int) -> String {
        pane.axis == "horizontal" ? (index == 0 ? "Top" : "Bottom") : (index == 0 ? "Left" : "Right")
    }

    /// shownSide names the shown pane in a split session.
    private var shownSide: String? {
        guard pane.panes.count > 1, let index = shownIndex else { return nil }
        return side(index)
    }

    private var shownIndex: Int? { pane.panes.firstIndex { $0.identity == pane.pane.identity } }

    private var card: PaneCard? {
        switch pane.phase {
        case .takenBack:
            PaneCard(title: "\(pane.name) is in use on the Mac", action: "Take back", close: close) { pane.takeBack() }
        case .gone:
            PaneCard(title: "\(pane.name) ended on \(pane.host.name)", action: draftCopy, close: close, run: copyDraft)
        case .needsUpdate:
            PaneCard(title: "Update agterm on \(pane.host.name) to use this session from the phone", action: draftCopy, close: close,
                     run: copyDraft)
        case .unknown:
            PaneCard(title: "Could not tell whether \(pane.name) is still running", action: "Retry", close: close) { pane.retry() }
        case .failed(let reason):
            PaneCard(title: reason, action: "Retry", close: close) { pane.retry() }
        case .sizeUnread:
            PaneCard(title: "Could not read the size \(pane.name) has on \(pane.host.name)", action: "Retry", close: close,
                     run: { pane.retrySize() }, other: "Open at phone size", runOther: { pane.openAtPhoneSize() })
        default:
            nil
        }
    }

    // a pane that cannot come back never reopens compose, so its card is the only way to the draft set aside for it
    private var draftCopy: String? {
        let id = pane.pane.identity
        if copiedPane == id { return "Copied" }
        return sessions.drafts.text(for: id) == nil ? nil : "Copy draft"
    }

    private func copyDraft() {
        let id = pane.pane.identity
        guard let text = sessions.drafts.text(for: id) else { return }
        UIPasteboard.general.string = text
        copiedPane = id
    }

    private func close() {
        dismiss()
    }

    /// openFailure is the reason the list shows for a session that never opened.
    static func openFailure(_ phase: PaneSession.Phase, pane: PaneSession) -> String? {
        switch phase {
        case .failed(let reason): reason
        case .gone: "\(pane.name) ended on \(pane.host.name)."
        case .needsUpdate: "Update agterm on \(pane.host.name) to use its sessions from the phone."
        case .unknown: "Could not tell whether \(pane.name) is still running."
        default: nil
        }
    }
}

/// DraftAlerts offers the text written for a split side that cannot be opened. PaneView's body with
/// these alerts inside it is more than Xcode 26.6 can type-check.
private struct DraftAlerts: ViewModifier {
    let sessions: HostSessions
    let stranded: UUID?
    @Binding var stopped: UUID?

    func body(content: Content) -> some View {
        content
            .alert("The other side of this split ended", isPresented: Binding(get: { stranded != nil }, set: { _ in }), presenting: stranded) { id in
                Button("Copy draft") {
                    UIPasteboard.general.string = sessions.drafts.text(for: id)
                    sessions.drafts.drop(pane: id)
                }
                Button("Discard") { sessions.drafts.drop(pane: id) }
            } message: { _ in
                Text("The text you wrote there was not sent.")
            }
            .alert("This side of the split is stopped", isPresented: Binding(get: { stopped != nil }, set: { if !$0 { stopped = nil } }),
                   presenting: stopped) { id in
                Button("Copy draft") { UIPasteboard.general.string = sessions.drafts.text(for: id) }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("The draft you wrote there is kept for when it runs again.")
            }
    }
}

/// LinkAlert shows a link's whole address before it opens, since a program can put any address behind its text. One on the
/// host's own loopback opens as a page over the pane: the phone's browser would look for it on the phone.
private struct LinkAlert: ViewModifier {
    @Binding var link: URL?
    let pages: PanePages
    let pane: UUID
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .background(LinkPrompt(link: $link) { link in
                if let page = ForwardedPage(link.absoluteString) { pages.open(page, at: link, pane: pane) } else { openURL(link) }
            })
            .onChange(of: pane) { link = nil }
    }
}

/// LinkPrompt asks about `link` until it is answered or cleared.
private struct LinkPrompt: UIViewRepresentable {
    @Binding var link: URL?
    let open: (URL) -> Void

    final class Coordinator {
        var asked: URL?
        var dismiss: (() -> Void)?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        let coordinator = context.coordinator
        guard coordinator.asked != link else { return }
        coordinator.asked = link
        coordinator.dismiss?()
        coordinator.dismiss = nil
        guard let asked = link else { return }
        coordinator.dismiss = view.confirm("Open link?", asked) { opens in
            guard coordinator.asked == asked else { return }
            link = nil
            if opens { open(asked) }
        }
    }

    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.asked = nil
        coordinator.dismiss?()
    }
}

struct DraftDot: View {
    var body: some View {
        Circle().fill(.orange).frame(width: 8, height: 8).offset(x: 4, y: -4)
    }
}

struct ReconnectingBanner: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "arrow.triangle.2.circlepath")
            .font(.callout)
            .frame(maxWidth: .infinity)
            .padding(6)
            .background(Color.orange, ignoresSafeAreaEdges: [])
            .foregroundStyle(.black)
    }
}

/// PaneCard says why the pane is not live, with Back and the actions that can change it.
struct PaneCard: View {
    let title: String
    var action: String?
    let close: () -> Void
    var run: () -> Void = {}
    var other: String?
    var runOther: () -> Void = {}

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.headline)
            HStack {
                Button("Back", action: close)
                Spacer()
                if let other { Button(other, action: runOther) }
                if let action { Button(action, action: run).bold() }
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("pane-card")
    }
}

/// TerminalArea is where the terminal sits on the pane screen.
private struct TerminalArea: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) { value = value ?? nextValue() }
}
