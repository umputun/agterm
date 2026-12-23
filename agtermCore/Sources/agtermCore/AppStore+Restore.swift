import Foundation

// MARK: - Per-session restore-command override

/// The persisted per-pane restore-command override behind the control channel's `session.restore`. Split out
/// of the main `AppStore` body for the file-size budget, like `AppStore+Status.swift`; the stored state lives
/// on `Session` and this operates over it.
extension AppStore {
    /// Sets a pane's persisted `session.restore` pin (`Session.restoreCommand`), the control channel's single
    /// mutation point. Saves at once, so a hook's write survives a SIGKILL; an unchanged value skips the save.
    ///
    /// A write never arms a pending slot, but turns one already armed into `""`, so the replaced line cannot
    /// run in a pane with no surface yet, such as a hidden split.
    ///
    /// Returns whether the value is now on disk: a false "cleared" would leave the old command running on every
    /// launch. A failed save is rolled back in memory, or the unchanged-value guard would swallow the retry.
    /// Also false for an unknown id and the scratch pane.
    @discardableResult
    public func setRestoreCommand(_ value: String?, pane: StatusPane, forSession id: UUID) -> Bool {
        guard let session = session(withID: id) else { return false }
        let field: ReferenceWritableKeyPath<Session, String?>
        let pending: ReferenceWritableKeyPath<Session, String?>
        switch pane {
        case .left: (field, pending) = (\.restoreCommand, \.pendingRestoreCommand)
        case .right: (field, pending) = (\.splitRestoreCommand, \.pendingSplitRestoreCommand)
        case .scratch: return false
        }
        let previous = session[keyPath: field]
        guard previous != value else { return true }
        session[keyPath: field] = value
        guard saveChecked() else {
            session[keyPath: field] = previous
            return false
        }
        if session[keyPath: pending] != nil { session[keyPath: pending] = "" }
        return true
    }
}
