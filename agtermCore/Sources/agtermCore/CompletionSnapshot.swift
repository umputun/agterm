import Foundation

/// CompletionSnapshot is a saved completion and the daemon it belongs to: `leader` is the shell of the pane's own
/// daemon when it was written, so another shell under the same pane identity, a reused pid included, never takes it.
struct CompletionSnapshot: Codable, Equatable, Sendable {
    let pane: UUID
    let leader: DaemonShell
    let indicator: AgentIndicator
    let changedAt: Date?
    let since: Date?
}

extension Session {
    /// The completion to save: an unsettled one stays on disk until its daemon check runs. Only one bound to its
    /// pane's daemon (`completionLeader`) saves.
    var completionSnapshot: CompletionSnapshot? {
        if let unsettledCompletion { return unsettledCompletion }
        guard reportedIndicator.status == .completed, let leader = completionLeader,
              let pane = completionPaneIdentity(reportedIndicator.statusPane ?? .left) else { return nil }
        return CompletionSnapshot(pane: pane, leader: leader, indicator: reportedIndicator,
                                  changedAt: reportedTimes.changedAt, since: reportedTimes.since)
    }

    /// Show the saved glyph without publishing a status event or taking a visit or input action. False when its
    /// pane is no longer one of this session's.
    func restoreCompletion(_ saved: CompletionSnapshot) -> Bool {
        guard saved.indicator.status == .completed,
              let role = StatusPane.allCases.first(where: { completionPaneIdentity($0) == saved.pane }) else { return false }
        var indicator = saved.indicator
        if indicator.statusPane != nil || role != .left { indicator.statusPane = role }
        reportedIndicator = indicator
        statusChangedAt = saved.changedAt
        statusSince = saved.since
        statusRestored = true
        completionLeader = saved.leader
        return true
    }

    private func completionPaneIdentity(_ role: StatusPane) -> UUID? {
        guard remoteHost == nil, content == .terminal, !ended, role != .scratch, role == .left || hasSplit else { return nil }
        return paneIdentity(for: role)
    }
}

extension AppStore {
    /// settleRestoredCompletions shows each completion a launch read from disk whose pane still runs the daemon that
    /// wrote it and drops the rest, saving the drop so a later daemon under the same pane cannot bring it back. An
    /// `unknown` daemon leaves the completion for a later call. A restore is silent, so it announces only a tree change,
    /// which `session wait` reads.
    public func settleRestoredCompletions(daemon: (UUID) -> DaemonProbe) {
        var dropped = false
        var restored = false
        for session in workspaces.flatMap(\.sessions) {
            guard let saved = session.unsettledCompletion else { continue }
            let probe = daemon(saved.pane)
            guard probe != .unknown else { continue }
            session.unsettledCompletion = nil
            if probe == .running(leader: saved.leader), session.restoreCompletion(saved) {
                publishStatus(of: session)
                restored = true
            } else {
                dropped = true
            }
        }
        if dropped { save() }
        if restored { scheduleTreeChanged() }
    }

    /// paneAttached clears the completion `pane` shows once its attach finds another daemon than the one that completed
    /// it: a hidden pane whose shell ended before its first attach gets a new daemon under the same identity.
    func paneAttached(_ pane: UUID) {
        clearCompletion(ofPane: pane) { session in
            guard let leader = session.completionLeader, case .running(let running) = daemonProbe?(pane) else { return false }
            return running != leader
        }
    }

    /// clearCompletion clears the completion `pane` shows when `stale` says its daemon is gone.
    func clearCompletion(ofPane pane: UUID, if stale: (Session) -> Bool) {
        for session in workspaces.flatMap(\.sessions) {
            guard session.reportedIndicator.status == .completed,
                  let role = StatusPane.allCases.first(where: { $0 != .scratch && session.paneIdentity(for: $0) == pane }),
                  (session.reportedIndicator.statusPane ?? .left) == role, stale(session) else { continue }
            clearPaneStatus(role, of: session)
        }
    }
}
