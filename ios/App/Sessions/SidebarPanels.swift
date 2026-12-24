import agtermCore
import Foundation
import Observation

/// SidebarPanels is the dock pinned under a host's session list, as the Mac pins each window's panel above its sidebar
/// footer: one tab per window that has a panel, and one fold for the dock, folded until opened on this phone. Only the
/// shown tab's page is loaded, and only while the dock is unfolded; a pane or page opened from the list ends it too. A
/// search hides the page without ending it, so a `--js` panel keeps running.
@MainActor
@Observable
final class SidebarPanels {
    private(set) var page: PageSession?
    private(set) var folded: Bool
    /// chosen is the tab picked on this phone; a window without a panel falls back to the first that has one.
    private(set) var chosen: UUID?

    @ObservationIgnored private var latest: [UUID: CatalogPanel] = [:]
    private var shown: UUID?
    @ObservationIgnored private var loaded: CatalogPanel?
    /// active is the list on screen, so a connection that returns loads the tab again.
    @ObservationIgnored private var active = false
    @ObservationIgnored private var paused = false
    @ObservationIgnored private let make: (CatalogPanel, UUID) -> PageSession?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let foldKey: String
    @ObservationIgnored private let tabKey: String

    init(host: Host.ID, defaults: UserDefaults, make: @escaping (CatalogPanel, UUID) -> PageSession?) {
        self.make = make
        self.defaults = defaults
        foldKey = "panels.folded.\(host.uuidString)"
        tabKey = "panels.tab.\(host.uuidString)"
        folded = defaults.object(forKey: foldKey) as? Bool ?? true
        chosen = defaults.string(forKey: tabKey).flatMap(UUID.init(uuidString:))
    }

    /// page(for:) is `window`'s page, none while the dock is still moving to that tab.
    func page(for window: UUID) -> PageSession? {
        shown == window ? page : nil
    }

    /// follow keeps the shown page in step with its window's panel: a reload on the Mac loads the file again, another
    /// page is claimed afresh, and a closed panel or one the Mac cannot serve ends the page.
    func follow(_ window: UUID, _ panel: CatalogPanel?) {
        latest[window] = panel.flatMap { $0.error == nil ? $0 : nil }
        guard window == shown else { return }
        if let page, let servable = latest[window], let last = loaded, last.page == servable.page {
            if servable.reload != last.reload { page.reloadPanel() }
            loaded = servable
            return
        }
        unload()
        load()
    }

    /// show loads `window`'s page, the tab the dock shows, or ends the page when it shows none.
    func show(_ window: UUID?) {
        active = true
        guard window != shown || page == nil else { return }
        unload()
        shown = window
        load()
    }

    func choose(_ window: UUID) {
        chosen = window
        defaults.set(window.uuidString, forKey: tabKey)
    }

    /// removed forgets a window the Mac no longer lists.
    func removed(_ window: UUID) {
        latest[window] = nil
        if window == shown { unload() }
    }

    /// pause ends the page and keeps the list's place, so the next connection loads it again.
    func pause() {
        paused = true
        drop()
    }

    /// release ends the page when the list leaves for a pane or a page.
    func release() {
        active = false
        unload()
    }

    /// connected waits for the new connection's catalog, whose `follow` loads the page: a panel the Mac reloaded
    /// meanwhile would otherwise load twice.
    func connected() {
        paused = false
        drop()
    }

    func toggleFold() {
        folded.toggle()
        defaults.set(folded, forKey: foldKey)
        if folded { unload() } else { load() }
    }

    /// keepTabs drops the chosen tab once the Mac no longer lists its window.
    func keepTabs(_ windows: Set<UUID>) {
        guard let chosen, !windows.contains(chosen) else { return }
        self.chosen = nil
        defaults.removeObject(forKey: tabKey)
    }

    /// forget drops what a removed host kept.
    func forget() {
        defaults.removeObject(forKey: foldKey)
        defaults.removeObject(forKey: tabKey)
    }

    private func drop() {
        latest = [:]
        unload()
    }

    private func load() {
        guard active, !paused, !folded, page == nil, let shown, let panel = latest[shown], let made = make(panel, shown) else { return }
        page = made
        loaded = panel
        made.open()
    }

    private func unload() {
        loaded = nil
        guard let ended = page else { return }
        page = nil
        ended.close()
    }
}
