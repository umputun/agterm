import Foundation
import agtermCore

extension ControlServer {
    func listRecentClosed() -> ControlResponse {
        ControlResponse(ok: true, result: ControlResult(recent: ControlRecentItem.merged(library.recentClosedItems,
                                                                                     remote: library.remoteRecentClosedItems)))
    }

    /// The store swallows a failed write, so the reply is decided by the reloaded list, never by the call.
    func clearRecentClosed() -> ControlResponse {
        library.clearRecentClosedItems()
        guard library.recentClosedItems.isEmpty else {
            return ControlResponse(ok: false, error: "could not clear recent items")
        }
        return ControlResponse(ok: true)
    }

    /// The `--window` forms reach here only for a window of this Mac, whose list is the app-global one.
    func listRecentClosed(window: String?) -> ControlResponse {
        resolver.resolveOpenPlacementStore(window) { _ in listRecentClosed() }
    }

    func clearRecentClosed(window: String?) -> ControlResponse {
        resolver.resolveOpenPlacementStore(window) { _ in clearRecentClosed() }
    }

    static let companionWithoutParentError = "parent session is not open or in Recent Closed"

    /// Restores without raising or focusing the window, unlike the menu item: a script names the window
    /// it wants in front with `window select`.
    func openRecentClosed(_ target: String?, window: String?) -> ControlResponse {
        openRecentClosed(target, window: window, attachPending: false)
    }

    func openRecentClosed(_ target: String?, window: String?, attachPending: Bool) -> ControlResponse {
        resolver.resolveOpenPlacementStore(window) { store in
            let items = library.recentClosedItems
            let id: UUID
            switch RecentClosedTarget.resolve(target, in: items) {
            case .failure(let error): return ControlResponse(ok: false, error: error.message)
            case .success(let resolved): id = resolved
            }
            guard !library.recentClosedItemLacksParent(id) else {
                return ControlResponse(ok: false, error: Self.companionWithoutParentError)
            }
            let before = Set(library.allOpenSessions().map(\.id))
            guard let item = items.first(where: { $0.id == id }),
                  let outcome = library.reopenRecentClosedOutcome(id, into: store, recordsHistory: false)
            else { return ControlResponse(ok: false, error: "could not reopen \(id.uuidString)") }
            let open = ControlRecentOpen(item: ControlRecentItem(item), window: outcome.window.uuidString,
                                         complete: outcome.complete)
            if attachPending {
                let sessions = library.allOpenSessions()
                // a reopened companion brings back its closed parent, which the entry does not name
                let restored = sessions.filter { !before.contains($0.id) }
                // another Mac attaches a page only while its parent is attachable, and that parent may already be open
                let pageParents = Set(restored.filter { $0.content == .page }.compactMap(\.parentID))
                startHiddenSplits(of: restored + sessions.filter { pageParents.contains($0.id) })
            }
            return ControlResponse(ok: true, result: ControlResult(recentOpen: open))
        }
    }

    /// startHiddenSplits has the deck start each hidden split's shell unseen, so another Mac can attach it.
    func startHiddenSplits(of sessions: [Session]) {
        guard launchRestoreMode == .live else { return }
        for session in sessions where session.hasSplit && !session.isSplit { session.hiddenSplitToStart = session.splitPaneIdentity }
    }
}
