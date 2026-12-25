import Foundation

/// Sidebar divider geometry: the shared width clamp and the persisting setter behind `sidebar.width`.
/// Visibility and view mode stay in `AppStore.swift` beside the rest of the per-window sidebar state.
extension AppStore {
    /// Clamp a finite width to `sidebarWidthMin...sidebarWidthMax`. The dispatcher rejects non-finite
    /// requests; drag and `restore()` supply finite values.
    public static func clampSidebarWidth(_ width: Double) -> Double {
        min(sidebarWidthMax, max(sidebarWidthMin, width))
    }

    /// Sets this window's sidebar width, clamped to the drag bounds, and persists it; clean no-op when the
    /// clamped value is already current. The divider DRAG does not come through here — it writes every
    /// mouse-move tick and saves once on release, so a per-tick `save()` would be the wrong trade.
    public func setSidebarWidth(_ width: Double) {
        let clamped = AppStore.clampSidebarWidth(width)
        guard sidebarWidth != clamped else { return }
        sidebarWidth = clamped
        save()
    }
}

/// SidebarPanel is a window's page docked at the bottom of its sidebar: a file page that takes clicks and never the
/// keyboard. `height` is the requested height in points; a Mac window shows `shownHeight` of it.
public struct SidebarPanel: Equatable, Sendable {
    public static let defaultHeight = 180
    /// maxShare caps the panel in the iPhone app and the Linux port; a Mac window shows `shownHeight`.
    public static let maxShare = 0.4
    /// minListHeight is what the session list keeps of the sidebar however tall the panel asks to be.
    public static let minListHeight = 160.0
    /// minDragHeight is where a drag stops shrinking the panel; folding hides the page.
    private static let minDragHeight = 40.0

    public internal(set) var overlay: HtmlOverlay
    public internal(set) var height: Int
    public internal(set) var collapsed: Bool

    public init(overlay: HtmlOverlay, height: Int = SidebarPanel.defaultHeight, collapsed: Bool = false) {
        self.overlay = overlay
        self.height = height
        self.collapsed = collapsed
    }
}

extension SidebarPanel {
    /// shownHeight is the page height a Mac window shows: `height`, cut to `room`, what the sidebar has left after the
    /// panel's header, the footer and `minListHeight` for the session list. With no room the list wins and the page gets none.
    public static func shownHeight(_ height: Double, room: Double) -> Double {
        max(0, min(height, room))
    }

    /// draggedHeight is the height a drag asks for, `rise` points up from the height shown when it began; nil while
    /// `room` is under `minDragHeight`, where a drag changes nothing.
    public static func draggedHeight(from shown: Double, rise: Double, room: Double) -> Int? {
        guard room >= minDragHeight else { return nil }
        return Int(min(max(min(shown, minDragHeight), shown + rise), room))
    }

    /// title is the panel header's text on the Mac, and on the phone until its own page has loaded: the page's title, or
    /// its file name without one.
    public var title: String {
        if let title = overlay.current?.title, !title.isEmpty { return title }
        guard case .file(let path, _) = overlay.source else { return "" }
        return URL(fileURLWithPath: path).lastPathComponent
    }
}

/// SidebarPanelSnapshot is a window's saved sidebar panel.
public struct SidebarPanelSnapshot: Codable, Equatable, Sendable {
    public var page: PageSnapshot
    public var height: Int
    public var collapsed: Bool?

    public init(page: PageSnapshot, height: Int, collapsed: Bool? = nil) {
        self.page = page
        self.height = height
        self.collapsed = collapsed
    }

    init?(panel: SidebarPanel) {
        guard let page = PageSnapshot(overlay: panel.overlay, backgroundColor: nil) else { return nil }
        self.init(page: page, height: panel.height, collapsed: panel.collapsed ? true : nil)
    }

    enum CodingKeys: String, CodingKey {
        case page, height, collapsed
    }

    /// makePanel builds the saved panel under a fresh page id; nil for a saved URL or markdown page, so an edited
    /// state file cannot restore a URL panel, and failed when its grant breaks the bounds `sidebar.panel.open` checks.
    func makePanel() -> SidebarPanel? {
        var source = page.source
        switch source {
        case .file(let path, let grantRoot):
            if let error = HtmlOverlay.grantError(file: path, grantRoot: grantRoot) { source = .unreadable(error) }
        case .unreadable: break
        case .url, .markdown: return nil
        }
        let overlay = PageSnapshot(source: source, javascript: page.javascript).makeOverlay()
        return SidebarPanel(overlay: overlay, height: height > 0 ? height : SidebarPanel.defaultHeight, collapsed: collapsed == true)
    }
}

// replace and close release the old page, whose scripts would otherwise keep running
extension AppStore {
    public static let noSidebarPanel = "no sidebar panel"
    /// sidebarPanelUnavailable is why this Mac cannot show a sidebar panel, set by the app at launch; nil when it can.
    /// A panel restored here then reports this failure in `tree` whether or not its sidebar is shown.
    public static var sidebarPanelUnavailable: String?

    /// openSidebarPanel shows `panel` in this window, replacing and releasing any panel it had.
    public func openSidebarPanel(_ panel: SidebarPanel) {
        let old = sidebarPanel?.overlay
        sidebarPanel = panel
        sidebarPanelReleased = false
        HtmlOverlayReleases.shared.release(old)
        scheduleTreeChanged()
        save()
    }

    /// closeSidebarPanel removes and releases this window's panel; false when it has none.
    @discardableResult public func closeSidebarPanel() -> Bool {
        guard let old = sidebarPanel else { return false }
        sidebarPanel = nil
        HtmlOverlayReleases.shared.release(old.overlay)
        scheduleTreeChanged()
        save()
        return true
    }

    /// setSidebarPanelCollapsed folds the panel to its header or opens it again without a reload; false with no panel.
    @discardableResult public func setSidebarPanelCollapsed(_ collapsed: Bool) -> Bool {
        guard sidebarPanel != nil else { return false }
        guard sidebarPanel?.collapsed != collapsed else { return true }
        sidebarPanel?.collapsed = collapsed
        scheduleTreeChanged()
        save()
        return true
    }

    /// setSidebarPanelHeight changes the panel's requested height, keeping its page and fold; false with no panel.
    @discardableResult public func setSidebarPanelHeight(_ height: Int) -> Bool {
        guard sidebarPanel != nil else { return false }
        guard sidebarPanel?.height != height else { return true }
        sidebarPanel?.height = height
        scheduleTreeChanged()
        save()
        return true
    }

    /// reloadSidebarPanel asks the panel's page to load its file again; nil when it will.
    public func reloadSidebarPanel() -> HtmlOverlayCommandFailure? {
        guard sidebarPanel != nil else { return .noOverlay }
        if let reason = AppStore.sidebarPanelUnavailable { return .pinned(reason) }
        return sidebarPanel?.overlay.requestReload(.original)
    }

    var sidebarPanelSnapshot: SidebarPanelSnapshot? { sidebarPanel.flatMap(SidebarPanelSnapshot.init(panel:)) }

    /// catalogPanel is the panel as a phone viewing this window shows it; nil with none.
    var catalogPanel: CatalogPanel? {
        guard let panel = sidebarPanel else { return nil }
        let page = panel.overlay
        let error: String?
        switch page.source {
        case .file: error = nil
        case .unreadable(let reason): error = reason
        default: return nil
        }
        return CatalogPanel(page: page.id, title: Self.bounded(panel.title, bytes: PresentationPageState.maxTitle), height: panel.height,
                            reload: page.reloadRevision, error: error)
    }

    /// bounded cuts `text` to whole characters within `bytes` of UTF-8, since the page writes its title and a catalog delta
    /// is never split.
    static func bounded(_ text: String, bytes: Int) -> String {
        var used = 0
        return String(text.prefix { used += $0.utf8.count; return used <= bytes })
    }

    func sidebarPanelNode() -> ControlSidebarPanelNode? {
        guard let panel = sidebarPanel else { return nil }
        let page = panel.overlay
        var file: String?, cwd: String?
        if case .file(let path, let grantRoot) = page.source { (file, cwd) = (path, grantRoot) }
        let unavailable = AppStore.sidebarPanelUnavailable
        return ControlSidebarPanelNode(id: page.id.uuidString, file: file, cwd: cwd, javascript: page.javascript ? true : nil,
                                       height: panel.height, collapsed: panel.collapsed ? true : nil, title: page.current?.title,
                                       state: unavailable == nil ? page.loadState.rawValue : HtmlLoadState.failed.rawValue,
                                       error: unavailable ?? page.loadError)
    }

    /// releaseSidebarPanel frees the panel's page as its window goes away, keeping `sidebarPanel` and saving nothing:
    /// the window saved before its teardown, and clearing the field there would erase the panel it restores with.
    func releaseSidebarPanel() {
        guard let panel = sidebarPanel, !sidebarPanelReleased else { return }
        sidebarPanelReleased = true
        HtmlOverlayReleases.shared.release(panel.overlay)
    }
}
