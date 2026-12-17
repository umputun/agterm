import Foundation
import agtermCore

// a remote window's panel is this Mac's, so these never reach its server
extension ControlServer {
    func openSidebarPanel(_ options: ControlSidebarPanelOpenOptions, window: String?) -> ControlResponse {
        guard HtmlOverlayWebView.canSuppressFocusRequests else {
            return ControlResponse(ok: false, error: HtmlOverlayWebView.focusSuppressionUnavailable)
        }
        return resolver.resolveOpenPlacementStore(window) { store in
            let overlay = HtmlOverlay(source: .file(path: options.html, grantRoot: options.cwd), javascript: options.javascript)
            store.openSidebarPanel(SidebarPanel(overlay: overlay, height: options.height))
            return ControlResponse(ok: true, result: ControlResult(pageID: overlay.id.uuidString))
        }
    }

    func closeSidebarPanel(window: String?) -> ControlResponse {
        resolver.resolveOpenPlacementStore(window) { store in
            store.closeSidebarPanel() ? ControlResponse(ok: true) : ControlResponse(ok: false, error: AppStore.noSidebarPanel)
        }
    }
}
