import Foundation

// MARK: - Per-session restore-command override

/// The persisted per-pane restore-command override behind the control channel's `session.restore`. Split out
/// of the main `AppStore` body for the file-size budget, like `AppStore+Status.swift`; the stored state lives
/// on `Session` and this operates over it.
extension AppStore {
    /// Sets a pane's PERSISTED restore-command override, the single mutation point for the control channel's
    /// `session.restore`. Tri-state `value`: nil = no override (auto-capture), `""` = pinned to nothing (a
    /// plain shell), `"cmd"` = run that shell line on the next launch or Recent Closed reopen. Persists immediately — the override
    /// must survive a SIGKILL, or a hook's write is lost before the next launch reads it. Idempotent like
    /// `setFlag`: an unchanged value writes nothing and skips the save. No-op for an unknown id.
    ///
    /// It never arms a pending slot: a write must not execute in the session it was made for. Only an
    /// app-bootstrap restore and a Recent Closed reopen copy the persisted value into `pendingRestoreCommand`
    /// (see `Session.armRestorePins()`), which is what the surface factories consume. A pin already armed for
    /// a pane with no surface yet, such as a hidden split, is replaced by `""` once the save lands, so the
    /// line this write replaced cannot run and the pane opens a plain shell.
    /// `.scratch` is rejected at the command layer (the scratch terminal is never restored), so it is not handled here.
    ///
    /// Returns whether the requested value is now on disk, so a caller can refuse to acknowledge a write
    /// that never landed — unlike the rest of the store, which mutates and lets `save()` swallow the error.
    /// The payload is an arbitrary shell line re-typed on every launch, so a false "cleared" would leave the
    /// OLD command running forever. A failed save is ROLLED BACK in memory, keeping the value matching disk
    /// and stopping the unchanged-value guard from swallowing the retry. `false` also covers the two
    /// nothing-to-write cases the command layer already rejects (an unknown id, the scratch pane).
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
