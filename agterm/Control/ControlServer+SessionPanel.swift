import agtermCore
import Foundation

extension ControlServer {
    func openSessionPanel(_ target: String?, window: String?, options: ControlSessionPanelOpenOptions) -> ControlResponse {
        resolver.resolveSession(options.session, window: nil) { shownStore, shown in
            self.resolver.resolveSession(target, window: window) { store, id in
                guard id != shown else { return ControlResponse(ok: false, error: SessionPanelError.itself) }
                guard store.session(withID: id)?.overlayHidden(nil) != true else {
                    return ControlResponse(ok: false, error: OverlayVisibilityError.hidden)
                }
                guard var panel = shownStore.panel(showing: shown) else {
                    return ControlResponse(ok: false, error: SessionPanelError.noPanes)
                }
                panel.titleBar = options.titleBar
                guard store.session(withID: id)?.remoteOverlays.slot(nil) == nil,
                      store.openSessionPanel(id, panel: panel, sizePercent: options.sizePercent, points: options.points) else {
                    return ControlResponse(ok: false, error: "overlay already open")
                }
                if options.follow { store.followSession(id) }
                return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
            }
        }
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
