import Foundation

/// One row of a cross-window session list, attention or snoozed: a session and the open window it lives in.
public struct AttentionEntry: Identifiable {
    public let window: WindowInfo
    public let session: Session

    public var id: UUID { session.id }
}

/// The cross-window attention feed behind the titlebar bell and the `.attention` palette, split out of
/// `WindowLibrary.swift` for the file-length limit.
extension WindowLibrary {
    /// Every open window's non-idle sessions in one `AppStore.attentionPrecedes` order, each paired with
    /// its window. Equals the active store's `attentionSessions` with one window open. Reads
    /// `openSetVersion` so an observer re-fires when a background window opens or closes, not only when a
    /// session's status changes.
    public var attentionAcrossWindows: [AttentionEntry] {
        _ = openSetVersion
        return windows
            .compactMap { info in stores[info.id].map { (info, $0) } }
            .flatMap { info, store in store.attentionSessions.map { AttentionEntry(window: info, session: $0) } }
            .sorted { AppStore.attentionPrecedes($0.session, $1.session) }
    }

    /// The next/previous attention target across every open window, for GUI navigation under
    /// `AppStore.attentionNavigationAcrossWindows`. Walks windows in library order and each window's
    /// `navigableSessions` in sidebar order, so every window keeps its own filter and stop rule. Scans
    /// from `source`'s selection, wrapping and excluding it; with no selection it enters at the first
    /// (forward) or last (backward) candidate. `eligible` skips a window under a modal cover without
    /// stopping the scan; `source` always counts, since the caller gates it. Nil when nothing else stops.
    public func attentionStep(from source: UUID, forward: Bool,
                              eligible: (UUID) -> Bool) -> (windowID: UUID, sessionID: UUID)? {
        let candidates = windows.flatMap { info -> [(window: UUID, store: AppStore, session: Session)] in
            guard let store = stores[info.id], info.id == source || eligible(info.id) else { return [] }
            return store.navigableSessions.map { (info.id, store, $0) }
        }
        let count = candidates.count
        guard count > 0 else { return nil }
        let selected = stores[source]?.selectedSessionID
        let current = candidates.firstIndex { $0.window == source && $0.session.id == selected }
        let step = forward ? 1 : -1
        let start = current ?? (forward ? -1 : count)
        for k in 1...count {
            let idx = ((start + step * k) % count + count) % count
            if let current, idx == current { break }
            let candidate = candidates[idx]
            if candidate.store.stopsAttentionNavigation(candidate.session) {
                return (candidate.window, candidate.session.id)
            }
        }
        return nil
    }

    public func attentionLabel(_ entry: AttentionEntry) -> String {
        stores[entry.window.id]?.listLabel(for: entry.session) ?? entry.session.displayName
    }

    /// The row subtitle every attention surface shares: the per-window lists' `listSubtitle`, led by the
    /// window name once more than one window is open, since only then does a row need to say where it lives.
    public func attentionSubtitle(_ entry: AttentionEntry) -> String {
        let detail = entry.session.switcherDetail
        let line = stores[entry.window.id]?.listSubtitle(forSession: entry.session.id, detail: detail) ?? detail
        return openIDs().count > 1 ? "\(entry.window.name) · \(line)" : line
    }
}

extension WindowLibrary {
    /// snoozedAcrossWindows is every open window's snoozed sessions, soonest return first, behind the Snoozed
    /// palette, the title-bar button and Navigate ▸ Snoozed.
    public var snoozedAcrossWindows: [AttentionEntry] {
        _ = openSetVersion
        return windows
            .compactMap { info in stores[info.id].map { (info, $0) } }
            .flatMap { info, store in
                store.snoozedSessions().compactMap { session in
                    store.snoozeReturn(of: session).map { (AttentionEntry(window: info, session: session), $0) }
                }
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)
    }

    /// snoozedSubtitle names where a snoozed row lives and how it comes back: the window once several are open, the
    /// workspace and the wake mode, or "with its parent" for a companion only its parent's snooze hides.
    public func snoozedSubtitle(_ entry: AttentionEntry) -> String {
        guard let store = stores[entry.window.id] else { return "" }
        let workspace = store.workspace(forSession: entry.session.id)?.name ?? ""
        let owner = store.snoozeOwner(of: entry.session)
        let mode = owner.map { $0.id == entry.session.id ? store.snoozeMode(of: $0)?.summary ?? "" : "with its parent" } ?? ""
        let window = openIDs().count > 1 ? entry.window.name : ""
        return [window, workspace, mode].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// snoozedReturn is when a snoozed row comes back, as the lists show it.
    public func snoozedReturn(_ entry: AttentionEntry, now: Date = Date()) -> SnoozeReturnTime? {
        stores[entry.window.id]?.snoozeReturn(of: entry.session).map { SnoozeReturnTime($0, now: now) }
    }
}
