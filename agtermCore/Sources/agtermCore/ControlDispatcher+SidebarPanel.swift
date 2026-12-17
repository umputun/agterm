import Foundation

/// ControlSidebarPanelOpenOptions is a validated `sidebar.panel.open`: the file page, its read grant and the panel height.
public struct ControlSidebarPanelOpenOptions: Equatable, Sendable {
    public let html: String
    public let cwd: String?
    public let javascript: Bool
    public let height: Int

    public init(html: String, cwd: String?, javascript: Bool, height: Int) {
        self.html = html
        self.cwd = cwd
        self.javascript = javascript
        self.height = height
    }
}

extension ControlDispatcher {
    func dispatchSidebarPanelCommand(_ request: ControlRequest) -> ControlResponse {
        let window = request.args?.window
        switch request.cmd {
        case .sidebarPanelOpen:
            guard let html = request.args?.html else {
                return ControlResponse(ok: false, error: "sidebar.panel.open requires an html file")
            }
            if let error = HtmlOverlay.grantError(file: html, grantRoot: request.args?.cwd) {
                return ControlResponse(ok: false, error: "sidebar.panel.open: \(error)")
            }
            let height = request.args?.height ?? SidebarPanel.defaultHeight
            guard height > 0 else { return ControlResponse(ok: false, error: "height must be a positive number of points") }
            let options = ControlSidebarPanelOpenOptions(html: html, cwd: request.args?.cwd,
                                                         javascript: request.args?.javascript == true, height: height)
            return actions.openSidebarPanel(options, window: window)
        case .sidebarPanelClose:
            return actions.closeSidebarPanel(window: window)
        default:
            preconditionFailure("unexpected sidebar panel command: \(request.cmd.rawValue)")
        }
    }
}
