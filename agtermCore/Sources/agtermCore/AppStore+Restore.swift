import Foundation

// MARK: - Per-session restore-command override

/// The persisted per-pane restore-command override behind the control channel's `session.restore`. Split out
/// of the main `AppStore` body for the file-size budget, like `AppStore+Status.swift`; the stored state lives
/// on `Session` and this operates over it.
extension AppStore {
    /// Sets a pane's persisted `session.restore` pin (`Session.restoreCommand`), the control channel's single
    /// mutation point. Saves at once, so a hook's write survives a SIGKILL; an unchanged value skips the save.
    ///
    /// A write never arms a line in this run. A restored pane whose shell has not started, such as a hidden
    /// split, gets a pending `""`, so neither the replaced line nor its capture or creation command runs.
    ///
    /// Returns whether the value is now on disk: a false "cleared" would leave the old command running on every
    /// launch. A failed save is rolled back in memory, or the unchanged-value guard would swallow the retry.
    /// Also false for an unknown id, the scratch pane and a right pane that does not exist.
    @discardableResult
    public func setRestoreCommand(_ value: String?, pane: StatusPane, forSession id: UUID) -> Bool {
        guard let session = session(withID: id), pane != .right || session.splitTerminal != nil else { return false }
        let field: ReferenceWritableKeyPath<Session, String?>
        let pending: ReferenceWritableKeyPath<Session, String?>
        let surface: (any TerminalSurface)?
        switch pane {
        case .left: (field, pending, surface) = (\.restoreCommand, \.pendingRestoreCommand, session.surface)
        case .right: (field, pending, surface) = (\.splitRestoreCommand, \.pendingSplitRestoreCommand, session.splitSurface)
        case .scratch: return false
        }
        let previous = session[keyPath: field]
        guard previous != value else { return true }
        session[keyPath: field] = value
        guard saveChecked() else {
            session[keyPath: field] = previous
            return false
        }
        let notStarted = session.wasRestored && surface?.isRealized != true
        if notStarted || session[keyPath: pending] != nil { session[keyPath: pending] = "" }
        return true
    }
}
