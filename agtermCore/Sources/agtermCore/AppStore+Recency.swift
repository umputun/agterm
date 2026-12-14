import Foundation

extension AppStore {
    /// Up to `limit` most-recently-used terminal session ids across all workspaces, most-recent first, for the
    /// `dashboard --mru` grid. Page sessions are dropped before the limit: counted, they would leave it short.
    public func recentSessions(limit: Int) -> [UUID] {
        let terminals = workspaces.flatMap(\.sessions).filter { $0.content == .terminal }
        return sessionRecency.top(limit, in: Set(terminals.map(\.id)))
    }

    /// The recent-session navigation candidates shared by the title-bar popover and Dock menu: most-recent
    /// first, limited to the visible navigation scope, with the current session removed (selecting it would
    /// not navigate anywhere).
    public func navigableRecentSessions(limit: Int) -> [UUID] {
        var valid = Set(navigableSessions.map(\.id))
        if let activeID = activeSession?.id { valid.remove(activeID) }
        return sessionRecency.top(limit, in: valid)
    }
}
