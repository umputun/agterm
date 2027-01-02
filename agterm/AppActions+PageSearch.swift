import AppKit
import agtermCore

extension AppActions {
    /// coverTakesSearch is true when what sits on top owns ⌘F, so the terminal behind it never opens or closes its
    /// search: the quick terminal holding the keys, or a shown page or program overlay over the pane the user is in,
    /// full or floating. A native text or markdown page opens or closes its own Find, a Files page the filter of its tree or
    /// the Find of its file; every other cover keeps the key and does nothing with it.
    func coverTakesSearch() -> Bool {
        if quickTerminal.holdsKey { return true }
        guard let session = store?.activeSession, session.visibleCover != nil else { return false }
        if let page = session.searchablePage { HtmlOverlayRegistry.shared.existing(page.id)?.toggleSearch() }
        return true
    }

    /// replaceOffScreenSearch ends the active session's open search for one about to start on `target`. The new owner is
    /// pinned first, so the old surface's END, which lands a turn later, cannot clear the search that replaced it.
    func replaceOffScreenSearch(with target: GhosttySurfaceView) {
        guard let session = store?.activeSession, session.searchActive, target.isRealized else { return }
        let old = session.searchSurface as? GhosttySurfaceView
        session.clearSearch()
        session.searchSurface = target
        old?.endSearch()
    }
}
