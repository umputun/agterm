import Foundation
import agtermCore

// a remote window's panel is this Mac's, so these never reach its server
extension ControlServer {
    func openSidebarPanel(_ options: ControlSidebarPanelOpenOptions, window: String?) -> ControlResponse {
        if let reason = AppStore.sidebarPanelUnavailable { return ControlResponse(ok: false, error: reason) }
        let panel = {
            SidebarPanel(overlay: HtmlOverlay(source: .file(path: options.html, grantRoot: options.cwd), javascript: options.javascript),
                         height: options.height)
        }
        guard options.allWindows else {
            return resolver.resolveOpenPlacementStore(window) { store in
                let opened = panel()
                store.openSidebarPanel(opened)
                return ControlResponse(ok: true, result: ControlResult(pageID: opened.overlay.id.uuidString))
            }
        }
        let stores = library.openIDs().compactMap { library.store(for: $0) }
        guard !stores.isEmpty else { return ControlResponse(ok: false, error: "no open window") }
        for store in stores { store.openSidebarPanel(panel()) }
        return ControlResponse(ok: true, result: ControlResult(text: "opened in \(stores.count) window(s)"))
    }

    func closeSidebarPanel(window: String?) -> ControlResponse { closeSidebarPanel(window: window, page: nil) }

    func reloadSidebarPanel(window: String?) -> ControlResponse { reloadSidebarPanel(window: window, page: nil) }

    func closeSidebarPanel(window: String?, page: String?) -> ControlResponse {
        resolver.resolveOpenPlacementStore(window) { store in
            if let refusal = Self.panelRefusal(store, page: page) { return refusal }
            return store.closeSidebarPanel() ? ControlResponse(ok: true) : ControlResponse(ok: false, error: AppStore.noSidebarPanel)
        }
    }

    func reloadSidebarPanel(window: String?, page: String?) -> ControlResponse {
        resolver.resolveOpenPlacementStore(window) { store in
            if let refusal = Self.panelRefusal(store, page: page) { return refusal }
            if let failure = HtmlOverlayRegistry.shared.reloadPanel(in: store) { return ControlResponse(ok: false, error: failure.message) }
            return ControlResponse(ok: true)
        }
    }

    private static func panelRefusal(_ store: AppStore, page: String?) -> ControlResponse? {
        guard let panel = store.sidebarPanel else { return ControlResponse(ok: false, error: AppStore.noSidebarPanel) }
        guard let page, UUID(uuidString: page) != panel.overlay.id else { return nil }
        return ControlResponse(ok: false, error: "the window's sidebar panel changed")
    }

    func setSidebarPanelCollapsed(_ collapsed: Bool, window: String?) -> ControlResponse {
        resolver.resolveOpenPlacementStore(window) { store in
            store.setSidebarPanelCollapsed(collapsed) ? ControlResponse(ok: true) : ControlResponse(ok: false, error: AppStore.noSidebarPanel)
        }
    }

    func setSidebarPanelHeight(_ height: Int, window: String?) -> ControlResponse {
        resolver.resolveOpenPlacementStore(window) { store in
            store.setSidebarPanelHeight(height) ? ControlResponse(ok: true) : ControlResponse(ok: false, error: AppStore.noSidebarPanel)
        }
    }
}
