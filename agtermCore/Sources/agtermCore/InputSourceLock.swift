/// InputSourceLock decides when the keyboard input source is switched to the configured one and when the
/// earlier one comes back. It holds the source that was selected when the lock engaged; the app target
/// feeds it the system's state and performs the selection it returns.
public struct InputSourceLock: Equatable, Sendable {
    /// baseline is the source to restore when agterm loses the keyboard, non-nil exactly while one is owed,
    /// including after a refused selection in switch-on-focus mode.
    public private(set) var baseline: String?
    /// engagedTarget is the target already selected, or attempted, while agterm has had the keyboard.
    /// Non-nil only together with `baseline`.
    private(set) var engagedTarget: String?
    /// mode decides whether a switch away from the target while agterm has the keyboard is reverted.
    public var mode: InputSourceMode = .lock

    public init() {}

    /// reconcile returns the next source to select, or nil if no change is needed. A target outside
    /// `enabled` releases an existing override and cannot engage a new one.
    public mutating func reconcile(terminalFocused: Bool, target: String?, enabled: Set<String>,
                                   current: String) -> String? {
        guard terminalFocused, let target, enabled.contains(target) else { return release(current: current) }
        if mode == .switchOnFocus, engagedTarget == target { return nil }
        if baseline == nil { baseline = current }
        engagedTarget = target
        return current == target ? nil : target
    }

    /// release ends the override and returns the source to restore, nil when none is held or it is
    /// already selected.
    public mutating func release(current: String) -> String? {
        engagedTarget = nil
        guard let held = baseline else { return nil }
        baseline = nil
        return held == current ? nil : held
    }

    /// selectionFailed drops a lock override whose selection macOS refused, leaving nothing to restore.
    /// Switch on focus keeps it: the earlier source may already have been replaced in this span, and it
    /// is still owed on leave.
    public mutating func selectionFailed() {
        guard mode == .lock else { return }
        baseline = nil
        engagedTarget = nil
    }
}
