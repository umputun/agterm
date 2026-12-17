import Foundation

/// ControlSidebarPanelNode is a window's sidebar panel as `tree` reports it.
public struct ControlSidebarPanelNode: Codable, Sendable, Equatable {
    /// id is the page id, new at every open.
    public let id: String
    /// file is nil only for a saved panel this build could not read back, which shows `error`.
    public let file: String?
    public let cwd: String?
    public let javascript: Bool?
    /// height is the requested height in points; the panel shows at most `SidebarPanel.maxShare` of the sidebar.
    public let height: Int
    public let collapsed: Bool?
    /// title is the page's own title, untrusted like any page title.
    public let title: String?
    /// state is `HtmlLoadState.rawValue`; `error` says why a failed page failed.
    public let state: String
    public let error: String?

    public init(id: String, file: String?, cwd: String?, javascript: Bool?, height: Int, collapsed: Bool?, title: String?,
                state: String, error: String?) {
        self.id = id
        self.file = file
        self.cwd = cwd
        self.javascript = javascript
        self.height = height
        self.collapsed = collapsed
        self.title = title
        self.state = state
        self.error = error
    }
}
