import agtermCore
import Foundation

extension ControlServer {
    func openSessionPanel(_ target: String?, window: String?, options: ControlSessionPanelOpenOptions) -> ControlResponse {
        resolver.resolveSession(options.session, window: nil) { shownStore, shown in
            self.resolver.resolveSession(target, window: window) { store, id in
                let refusal = store.openPanel(id, showing: shown, in: shownStore, options: options) { [weak self] in self?.panelState(of: $0) }
                if let refusal { return ControlResponse(ok: false, error: refusal) }
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
        }
    }

    private func panelState(of panel: SessionPanel) -> PresentationPanelState? {
        let window = library.windowID(forSession: panel.session).flatMap(library.customWindowName)
        return library.store(forSession: panel.session)?.panelState(of: panel, window: window)
    }

    /// receivePanelTyped applies typing in a panel another Mac shows to the shown session, whichever window holds it.
    func receivePanelTyped(_ typed: PresentationPanelTyped, over sessionID: UUID, in store: AppStore, from sender: Int) {
        guard let shown = store.sessionTyped(typed, over: sessionID, from: sender) else { return }
        library.store(forSession: shown)?.applyPanelTyped(typed, forSession: shown, reset: GhosttyApp.shared.statusReset,
                                                          badgeReset: GhosttyApp.shared.badgeReset)
    }

    /// focusPanel is `session.focus` on a session whose panel is what the user sees.
    func focusPanel(of session: Session, pane: String?) -> ControlResponse {
        guard let panel = session.sessionPanel, panel.panes.count > 1 else {
            return ControlResponse(ok: false, error: SessionPanelError.onePane)
        }
        guard let mode = ControlPaneFocusMode.parse(pane) else {
            return ControlResponse(ok: false, error: "invalid pane: \(pane ?? "other")")
        }
        actions.focusPanelPane(second: mode.wantsSplit(currentSplitFocused: panel.secondFocused), of: session)
        return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString))
    }

    /// resizePanel is `session.resize` on such a session; the shown session keeps its own ratio.
    func resizePanel(of session: Session, resize: ControlSplitResize) -> ControlResponse {
        guard let panel = session.sessionPanel, panel.panes.count > 1 else {
            return ControlResponse(ok: false, error: SessionPanelError.onePane)
        }
        let requested = switch resize {
        case .ratio(let ratio): ratio
        case .delta(let delta): panel.ratio + delta
        }
        let applied = AppStore.clampSplitRatio(requested)
        session.panelRatio = applied
        NotificationCenter.default.post(name: .agtermApplySplitRatio, object: session)
        return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString, ratio: applied))
    }
}
