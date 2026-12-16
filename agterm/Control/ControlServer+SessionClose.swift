import Foundation
import agtermCore

extension ControlServer {
    func closeSession(_ target: String?, window: String?) -> ControlResponse {
        closeSession(target, window: window, undoable: false)
    }

    func closeSessions(_ targets: [String], window: String?) -> ControlResponse {
        closeSessions(targets, window: window, undoable: false)
    }

    func closeSession(_ target: String?, window: String?, undoable: Bool) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            closeResolvedSession(id, in: store, undoable: undoable)
        }
    }

    func closeSessionChecked(_ target: UUID, window: UUID, expectCompanions: Set<UUID>) -> Result<CheckedSessionClose, CheckedSessionClose.Refusal> {
        guard let info = library.windows.first(where: { $0.id == window }) else { return .failure(.windowNotFound(window)) }
        guard let store = library.store(for: window) else { return .failure(.windowNotOpen) }
        guard !info.isRemote else { return .failure(.remoteSession) }
        return store.closeSessionChecked(target, expectCompanions: expectCompanions)
    }

    func closeSessions(_ targets: [String], window: String?, undoable: Bool) -> ControlResponse {
        resolveBatchSessions(targets, window: window) { store, ids in
            guard ids.count > 1 else {
                guard let id = ids.first else { return ControlResponse(ok: false, error: "session.close requires at least one --target") }
                return closeResolvedSession(id, in: store, undoable: undoable)
            }
            let grace = closeUndoGrace
            let closing = closingGroup(ids, in: store)
            let closed: [UUID]
            if let grace {
                // one grouped grace record is the batch behavior scripts cannot reproduce by looping.
                closed = store.softCloseSessions(ids, grace: grace) ? closing : []
            } else {
                // match the GUI's immediate batch-close path when grace undo is disabled.
                for id in closeRoots(ids, in: store) where store.session(withID: id) != nil { store.closeSession(id) }
                closed = closing.filter { store.session(withID: $0) == nil }
            }
            // `ok` with the count (0 included) mirrors `placeSessions` — every id resolved, so no error arm.
            let soft = grace != nil && !closed.isEmpty
            let undoID = soft ? closed.first.flatMap(store.pendingCloseID(ofSession:)) : nil
            return ControlResponse(ok: true, result: ControlResult(affected: closed.count,
                                                                   undoable: undoable ? soft : nil,
                                                                   closed: closed.map(\.uuidString),
                                                                   undoID: undoable ? undoID?.uuidString : nil,
                                                                   undoSeconds: undoable && soft ? grace : nil))
        }
    }

    // a parent's group count rides `affected`; a lone session keeps the bare receipt
    private func closeResolvedSession(_ id: UUID, in store: AppStore, undoable: Bool) -> ControlResponse {
        let closing = closingGroup([id], in: store)
        let group = closing.count > 1 ? closing.count : nil
        if undoable, let grace = closeUndoGrace {
            guard store.softCloseSession(id, grace: grace) else { return ControlResponse(ok: false, error: "could not close session") }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, affected: group, undoable: true,
                                                                   closed: closing.map(\.uuidString),
                                                                   recentID: store.pendingRecentID(ofClosedSession: id)?.uuidString,
                                                                   undoID: store.pendingCloseID(ofSession: id)?.uuidString,
                                                                   undoSeconds: grace))
        }
        let recent = store.closeSession(id)
        let closed = closing.filter { store.session(withID: $0) == nil }
        return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, affected: group,
                                                               undoable: undoable ? false : nil,
                                                               closed: closed.map(\.uuidString), recentID: recent?.uuidString))
    }

    /// terminateSessions closes rows that run here; `attachedRoute` sends any row attached from another host to its
    /// origin first, so one reaching this is refused rather than detached.
    func terminateSessions(_ targets: [String], window: String?, undoable: Bool) -> ControlResponse {
        let attached = targets.contains { target in
            guard case .success(let (store, id)) = resolver.resolveSessionTarget(target, window: window),
                  let row = store.session(withID: id) else { return false }
            return AttachedOrigin(row) != nil
        }
        if attached { return ControlResponse(ok: false, error: "session.terminate on an attached session must run on its origin") }
        return targets.count == 1 ? closeSession(targets[0], window: window, undoable: undoable)
            : closeSessions(targets, window: window, undoable: undoable)
    }

    /// undoClose undoes the pending close `undoID` in whichever window holds it; one already final is refused.
    func undoClose(_ undoID: String) -> ControlResponse {
        guard let id = UUID(uuidString: undoID) else { return ControlResponse(ok: false, error: "invalid undo id: \(undoID)") }
        guard library.undoPendingClose(id, recordsHistory: false) else { return ControlResponse(ok: false, error: AppStore.closeNoLongerUndoable) }
        return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
    }

    private var closeUndoGrace: TimeInterval? {
        settingsModel.settings.effectiveCloseGraceUndoSeconds.map(TimeInterval.init)
    }
}
