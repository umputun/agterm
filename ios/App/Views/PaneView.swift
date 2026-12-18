import agtermCore
import SwiftUI

/// PaneView is screens 4 to 9: a session's pane opening, live, taken back on the Mac, switched between split panes and
/// reconnecting. Leaving the screen hands the pane back. A session that never opened goes back to the list with the
/// reason.
struct PaneView: View {
    let pane: PaneSession
    let sessions: HostSessions
    @State private var keyboard = false
    @State private var compose = ComposeSlot()
    @State private var copiedPane: UUID?
    @State private var commands = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            if pane.panes.count > 1 { switcher }
            if pane.phase == .reconnecting {
                ReconnectingBanner(text: "Reconnecting… input paused.").accessibilityIdentifier("pane-reconnecting")
            }
            ZStack {
                ZStack {
                    // the terminal keeps its size under a page, so hiding or showing one never resizes the pty
                    VStack(spacing: 0) {
                        ZStack {
                            TerminalView(screen: pane.screen, keyboard: keyboard && pane.inputOpen && compose.open == nil && !commands,
                                         covered: covered || compose.open != nil || commands,
                                         showKeyboard: { if pane.inputOpen { keyboard = true } },
                                         zoomable: { pane.resizable }, fixed: pane.fixed.map { KeptGrid(grid: $0, pane: pane.pane.identity) }, grid: { pane.grid(cols: $0, rows: $1) })
                            .opacity(pane.phase == .live && pane.ask == nil ? 1 : 0.35)
                            if pane.phase == .opening { ProgressView().controlSize(.large) }
                        }
                        .anchorPreference(key: TerminalArea.self, value: .bounds) { $0 }
                        KeyRow(screen: pane.screen, keyboard: $keyboard, compose: startCompose)
                    }
                    .allowsHitTesting(pageBar.covering == nil)
                    .accessibilityHidden(pageBar.covering != nil)
                    VStack(spacing: 0) {
                        PageLayer(pages: pane.pages, interactive: pane.pageInput) { pane.screen.pageTheme(background: $0) }
                        pageBar.navigation
                    }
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
                if let card { card.padding() }
                if let ask = pane.ask {
                    AskCard(card: ask, side: askSide) { pane.answer(ask, buttonAt: $0) }.padding()
                }
            }
        }
        .background(Color(uiColor: UIColor(agtermHex: pane.screen.look.background ?? "") ?? .systemBackground))
        .onChange(of: SystemAppearance.shared.dark, initial: true) { pane.screen.systemDark = $1 }
        // while the host's look sets the scheme no flip of the iPhone's own reaches SystemAppearanceSync
        .onChange(of: pane.screen.hostDark) { SystemAppearance.shared.refresh() }
        .onDisappear { SystemAppearance.shared.refresh() }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                if pageBar.covering != nil {
                    pageBar.title
                } else {
                    VStack(spacing: 0) {
                        Text(pane.name).font(.headline)
                        Text(subtitle).font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) { pageBar.pageButton }
            if commandWindow != nil, pageBar.covering == nil {
                ToolbarItem(placement: .topBarTrailing) {
                    CustomCommandsButton(shown: $commands).disabled(!commandsUsable)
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
        .sheet(item: $compose.open) { draft in
            // a text update must not reopen a dismissed sheet or reach another pane's draft
            ComposeSheet(draft: Binding(get: { compose.open ?? draft }, set: { new in
                if compose.open?.id == draft.id { compose.open?.text = new.text }
            }), pane: pane)
        }
        // a card or page sits under the sheet and its buttons are the way out, so the sheet gives way and keeps the draft
        .onChange(of: covered) { _, covered in
            guard covered else { return }
            compose.yield()
            commands = false
        }
        .onChange(of: commandsUsable) { _, usable in if !usable { commands = false } }
        .modifier(CustomCommands(shown: $commands, sessions: sessions, id: pane.sessionID, window: commandWindow,
                                 pane: commandPane, host: pane.host.name))
        .onChange(of: pane.phase) { _, phase in
            guard !pane.reachedLive, let reason = Self.openFailure(phase, pane: pane) else { return }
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
    private var commandsUsable: Bool { pane.inputOpen && sessions.catalogs.first { $0.window == pane.window }?.fresh == true }

    private var covered: Bool { pane.ask != nil || card != nil || pane.pages.covering != nil }

    private var pageBar: PageBar { PageBar(pages: pane.pages, interactive: pane.pageInput) }

    private func startCompose() {
        compose.start(pane: pane.pane.identity)
        if copiedPane == pane.pane.identity { copiedPane = nil }
    }

    private var composeButton: some View {
        Button(action: startCompose) {
            Image(systemName: "square.and.pencil")
        }
        .accessibilityLabel("Compose")
        .accessibilityIdentifier("pane-compose")
        .disabled(!pane.inputOpen)
    }

    private var subtitle: String {
        guard let status = pane.status, status.status != .idle else { return "\(pane.host.name) · idle" }
        if status.pane == .scratch { return "\(pane.host.name) · in scratch, open on the host" }
        return "\(pane.host.name) · \(status.status.rawValue)"
    }

    private var switcher: some View {
        Picker("Pane", selection: Binding(get: { pane.pane.identity }, set: { id in Task { await pane.switchPane(to: id) } })) {
            ForEach(Array(pane.panes.enumerated()), id: \.element.identity) { index, item in
                Text(label(index, item)).tag(item.identity)
            }
        }
        .pickerStyle(.segmented)
        .padding(6)
        .disabled(pane.isLeaving)
        .accessibilityIdentifier("pane-switch")
    }

    private func label(_ index: Int, _ item: CatalogPane) -> String {
        let side = side(index)
        if item.held == true { return "\(side) · stopped" }
        return pane.asking == item.identity ? "\(side) ◆" : side
    }

    private func side(_ index: Int) -> String {
        pane.axis == "horizontal" ? (index == 0 ? "Top" : "Bottom") : (index == 0 ? "Left" : "Right")
    }

    /// askSide names the shown pane on an ask's card in a split session.
    private var askSide: String? {
        guard pane.panes.count > 1, let index = pane.panes.firstIndex(where: { $0.identity == pane.pane.identity }) else { return nil }
        return "\(side(index)) pane"
    }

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
                     other: "Open at phone size", runOther: { pane.openAtPhoneSize() }, run: { pane.retrySize() })
        default:
            nil
        }
    }

    // a pane that cannot come back never reopens compose, so its card is the only way to the draft set aside for it
    private var draftCopy: String? {
        guard let draft = compose.saved(for: pane.pane.identity) else { return nil }
        return copiedPane == draft.pane ? "Copied" : "Copy draft"
    }

    private func copyDraft() {
        guard let draft = compose.saved(for: pane.pane.identity) else { return }
        UIPasteboard.general.string = draft.text
        copiedPane = draft.pane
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
    var other: String?
    var runOther: () -> Void = {}
    var run: () -> Void = {}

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
