import Foundation

extension AppStore {
    /// canNavigateHistory is whether Back (`.back`) or Forward (any other direction) has a target in
    /// `navigableSessions` that is not the current session.
    public func canNavigateHistory(_ direction: SessionNavigation) -> Bool {
        historyTarget(forward: direction != .back) != nil
    }

    /// navigateHistory selects the Back or Forward target without recording, then moves the cursor onto it;
    /// nil when there is none.
    func navigateHistory(forward: Bool) -> AgentIndicator? {
        guard let target = historyTarget(forward: forward) else { return nil }
        let indicator = selectSession(target.id, recordsHistory: false)
        navigationHistory.move(to: target.position)
        return indicator
    }

    /// recordingVisit runs `body` and, when `records`, records one move from the selection before it to the
    /// selection after it. A body that selects more than once (an undo then a reselect) still records once,
    /// so it must select with `recordsHistory: false` itself.
    @discardableResult
    public func recordingVisit<T>(_ records: Bool, _ body: () -> T) -> T {
        let origin = selectedSessionID
        let result = body()
        if records { recordVisit(from: origin) }
        return result
    }

    /// recordVisit records one move from `origin` to the current selection, for an action spanning several stores
    /// that captured each one's selection before it began.
    func recordVisit(from origin: UUID?) {
        guard let destination = selectedSessionID else { return }
        navigationHistory.record(to: destination, from: origin)
    }

    func pruneHistory(_ ids: some Sequence<UUID>) {
        navigationHistory.remove(Set(ids))
    }

    private func historyTarget(forward: Bool) -> (id: UUID, position: Int)? {
        let valid = Set(navigableSessions.map(\.id))
        return forward
            ? navigationHistory.forwardTarget(current: selectedSessionID, valid: valid)
            : navigationHistory.backTarget(current: selectedSessionID, valid: valid)
    }
}
