import agtermCore
import SwiftUI

extension WindowContentView {
    /// sessionPanel draws another session's panes inside the overlay panel of `session`, or in its zoom.
    func sessionPanel(_ panel: SessionPanel, over session: Session, live: Bool, onScreen: Bool) -> some View {
        VStack(spacing: 0) {
            if panel.titleBar {
                panelBar(panel, over: session, live: live)
                    // a split view can rise above its own frame, and must not draw over the bar
                    .zIndex(1)
            }
            TerminalDeck { panelContent(panel, over: session, live: live, onScreen: onScreen) }
        }
    }

    private func panelBar(_ panel: SessionPanel, over session: Session, live: Bool) -> some View {
        SessionPanelBar(title: panelTitle(panel, over: session), toolTipsShown: live && !chromeCovered && !session.askCoversAnyPane,
                        foreground: chromeText, background: terminalColor) { store.closeOverlay(session.id) }
            .background { if live { HudClickCover() } }
    }

    private func panelTitle(_ panel: SessionPanel, over session: Session) -> TitlebarLabel {
        if let sent = panel.handOver?.state.title {
            var label = titleLabel(of: nil, in: store, windowID: nil, mode: .compact, unnamed: panel.name)
            label.handedOver = TitlebarComposition.Parts(workspaceName: sent.workspace, sessionName: sent.session, windowName: sent.window,
                                                         context: sent.context, remoteHost: session.remoteHost)
            return label
        }
        let shownStore = library.store(forSession: panel.session)
        return titleLabel(of: shownStore?.session(withID: panel.session), in: shownStore ?? store,
                          windowID: library.windowID(forSession: panel.session), mode: .compact, unnamed: panel.name)
    }

    @ViewBuilder private func panelContent(_ panel: SessionPanel, over session: Session, live: Bool, onScreen: Bool) -> some View {
        if panel.panes.count > 1 {
            if panel.axis == .topBottom {
                VSplitView { panelPanes(panel, over: session, live: live, onScreen: onScreen) }
            } else {
                HSplitView { panelPanes(panel, over: session, live: live, onScreen: onScreen) }
            }
        } else if let pane = panel.panes.first {
            panelPane(pane, focused: true, over: session, live: live, onScreen: onScreen)
        }
    }

    @ViewBuilder private func panelPanes(_ panel: SessionPanel, over session: Session, live: Bool, onScreen: Bool) -> some View {
        panelPane(panel.panes[0], focused: !panel.secondFocused, over: session, live: live, onScreen: onScreen)
            .background {
                SplitRatioAccessor(session: session, ratio: \.panelRatio, titlebarHeight: titlebarHeight,
                                   dividerColor: splitDividerColor, suspended: false, deckVisible: live, onPersist: {})
            }
        panelPane(panel.panes[1], focused: panel.secondFocused, over: session, live: live, onScreen: onScreen)
    }

    private func panelPane(_ pane: SessionPanel.Pane, focused: Bool, over session: Session, live: Bool, onScreen: Bool) -> some View {
        DeckPaneInset {
            ZStack {
                TerminalView(session: session, surfaceKeyPath: \.[panelPane: pane.id], makeSurface: { makePanelSurface($0, pane) },
                             panelPane: pane.id, isActive: live && focused, deckVisible: live, onScreen: onScreen)
                    .overlay {
                        if !focused { terminalColor.opacity(muteWashOpacity).allowsHitTesting(false) }
                    }
                    .id("\(pane.id.uuidString)-\(pane.hostRevision)")
                PanelPaneCover(session: session, pane: pane.id, background: terminalColor, foreground: chromeText)
            }
        }
    }
}
