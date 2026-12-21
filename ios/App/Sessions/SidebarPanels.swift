import agtermCore
import Foundation
import Observation

/// SidebarPanels shows each Mac window's sidebar panel under that window's sessions, folded per window on this phone.
/// A panel's page holds one of the connection's page channels, so it is loaded only while its row is on screen: a pane
/// or page opened from the list, or a panel scrolled away, gives its channel back. Rows on screen past those channels
/// wait, and say so, until one leaves.
@MainActor
@Observable
final class SidebarPanels {
    private(set) var pages: [UUID: PageSession] = [:]
    private(set) var folded: Set<UUID>
    /// waiting are panels on screen that no channel is free for.
    private(set) var waiting: Set<UUID> = []

    @ObservationIgnored private var latest: [UUID: CatalogPanel] = [:]
    @ObservationIgnored private var loaded: [UUID: CatalogPanel] = [:]
    @ObservationIgnored private var visible: Set<UUID> = []
    /// paused holds loads between `pause` and the next `connected`, so a row reported late claims nothing offline.
    @ObservationIgnored private var paused = false
    @ObservationIgnored private let make: (CatalogPanel, UUID) -> PageSession?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let key: String
    @ObservationIgnored private let channels = ChannelBudget.limits[.page, default: 0]

    init(host: Host.ID, defaults: UserDefaults, make: @escaping (CatalogPanel, UUID) -> PageSession?) {
        self.make = make
        self.defaults = defaults
        key = "panels.folded.\(host.uuidString)"
        folded = Set((defaults.stringArray(forKey: key) ?? []).compactMap(UUID.init(uuidString:)))
    }

    /// follow keeps `window`'s page in step with its catalog's panel: a reload on the Mac loads the file again, another
    /// page is claimed afresh, and a closed panel or one the Mac cannot serve ends the page.
    func follow(_ window: UUID, _ panel: CatalogPanel?) {
        let servable = panel.flatMap { $0.error == nil ? $0 : nil }
        latest[window] = servable
        if let page = pages[window], let servable, let last = loaded[window], last.page == servable.page {
            if servable.reload != last.reload { page.reloadPanel() }
            loaded[window] = servable
            return
        }
        if pages[window] != nil { unload(window) }
        load(window)
    }

    /// appear and disappear follow the panel's row on screen.
    func appear(_ window: UUID) {
        visible.insert(window)
        load(window)
    }

    /// A folded panel keeps its page running, as the Mac's does, until the list itself leaves (`releaseHidden`).
    func disappear(_ window: UUID) {
        visible.remove(window)
        if folded.contains(window), pages[window] != nil { return }
        unload(window)
        if waiting.contains(window) { waiting.remove(window) }
    }

    /// removed forgets a window the Mac no longer lists.
    func removed(_ window: UUID) {
        latest[window] = nil
        unload(window)
    }

    /// pause ends every page and keeps which rows are on screen, so the next connection loads them again.
    func pause() {
        paused = true
        release()
    }

    /// release ends every page when the list leaves for a pane or a page; rows report leaving after it, and a folded
    /// panel's row never does.
    func release() {
        let ended = pages
        if !ended.isEmpty { pages = [:] }
        loaded = [:]
        for page in ended.values { page.close() }
    }

    func connected() {
        paused = false
        for page in pages.values { page.connected() }
        for window in visible { load(window) }
    }

    func toggleFold(_ window: UUID) {
        if folded.remove(window) == nil { folded.insert(window) }
        saveFolds()
    }

    /// keepFolds drops the folds of windows the Mac no longer lists.
    func keepFolds(_ windows: Set<UUID>) {
        let kept = folded.intersection(windows)
        guard kept != folded else { return }
        folded = kept
        saveFolds()
    }

    /// forget drops the folds of a removed host.
    func forget() {
        defaults.removeObject(forKey: key)
    }

    private func load(_ window: UUID) {
        guard !paused, visible.contains(window), pages[window] == nil else { return }
        guard let panel = latest[window] else {
            if waiting.contains(window) { waiting.remove(window) }
            return
        }
        // a panel on screen goes before a folded one, which loads again when it unfolds
        if pages.count >= channels, let folded = pages.keys.first(where: { !visible.contains($0) }) {
            loaded[folded] = nil
            pages.removeValue(forKey: folded)?.close()
        }
        guard pages.count < channels else {
            if !waiting.contains(window) { waiting.insert(window) }
            return
        }
        guard let page = make(panel, window) else { return }
        if waiting.contains(window) { waiting.remove(window) }
        pages[window] = page
        loaded[window] = panel
        page.open()
    }

    private func unload(_ window: UUID) {
        loaded[window] = nil
        // removing an absent key still reports a change, which would lay the list out again
        guard pages[window] != nil, let page = pages.removeValue(forKey: window) else { return }
        page.close()
        for next in waiting where next != window {
            load(next)
            if pages[next] != nil { break }
        }
    }

    private func saveFolds() {
        defaults.set(folded.map(\.uuidString).sorted(), forKey: key)
    }
}
