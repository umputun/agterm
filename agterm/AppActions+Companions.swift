import agtermCore
import Foundation

/// CompanionDuplicating plans and creates Duplicate as Companion, which reads the panes' processes.
@MainActor
protocol CompanionDuplicating: AnyObject {
    func duplicateCompanion(of id: UUID, in store: AppStore, select: Bool,
                            recordsHistory: Bool) -> Result<Session, CompanionDuplicateFailure>
}

/// CompanionDuplicateFailure is why Duplicate as Companion created nothing.
struct CompanionDuplicateFailure: Error {
    let message: String
}

extension AppActions {
    /// Opens a companion of `id`, a sibling when `id` is itself a companion, and selects it unless its parent is
    /// snoozed. Store-scoped like
    /// `duplicateSession(_:in:)`.
    func newCompanion(_ id: UUID, in store: AppStore) {
        if performRemote(.newCompanion(parent: id), in: store, select: true) { return }
        if store.session(withID: id)?.remoteHost != nil {
            return createRemoteCompanion(.terminal(CompanionOptions()), of: id, in: store, action: "New Companion")
        }
        guard case .success(let companion) = store.addCompanion(to: id) else { return }
        guard !store.hasSnoozedParent(companion) else { return }
        store.noteUserActivity()
        store.selectSession(companion.id)
        focusActiveSession()
    }

    /// Persists a parent's fold, then posts the store-scoped notification the live outline follows; false for
    /// a session without companions. The persist does not ride the notification, which a hidden sidebar drops.
    @discardableResult
    func setSessionExpanded(_ id: UUID, expanded: Bool, in store: AppStore) -> Bool {
        guard store.setSessionExpanded(id, expanded: expanded) else { return false }
        NotificationCenter.default.post(
            name: .agtermSetSessionExpanded, object: store,
            userInfo: [WorkspaceSidebar.Coordinator.sessionIDUserInfoKey: id,
                       WorkspaceSidebar.Coordinator.expandedUserInfoKey: expanded])
        return true
    }

    func duplicateAsCompanion(_ id: UUID, in store: AppStore) {
        if performRemote(.duplicateCompanion(id), in: store, select: true) { return }
        if store.session(withID: id)?.remoteHost != nil {
            return createRemoteCompanion(.duplicate, of: id, in: store, action: "Duplicate as Companion")
        }
        guard let companionDuplicator else { return }
        switch companionDuplicator.duplicateCompanion(of: id, in: store, select: true, recordsHistory: true) {
        case .failure(let failure):
            guard let remoteAttacher, let windowID = library.windowID(for: store) else {
                return NotificationManager.shared.notifyCommandFailure(name: "Duplicate as Companion", detail: failure.message)
            }
            RemoteAttachHud(attacher: remoteAttacher, session: id.uuidString, window: windowID.uuidString,
                            action: "Duplicate as Companion").fail(failure.message)
        case .success:
            store.noteUserActivity()
            focusActiveSession()
        }
    }

    /// createRemoteCompanion has the origin of a remote row create the companion and attaches it here, showing the
    /// two ssh waits and a failure in a HUD over the row.
    private func createRemoteCompanion(_ request: RemoteCompanionRequest, of id: UUID, in store: AppStore, action: String) {
        guard let remoteAttacher, let windowID = library.windowID(for: store) else { return }
        let hud = RemoteAttachHud(attacher: remoteAttacher, session: id.uuidString, window: windowID.uuidString, action: action)
        Task {
            let reply = await remoteAttacher.createRemoteCompanion(request, of: id, in: store, selection: .visit) { hud.progress($0) }
            if reply.ok {
                hud.close()
                store.noteUserActivity()
            } else {
                hud.fail(reply.error ?? "the companion was not created")
            }
        }
    }

    /// convertToCompanion shows refusals in a timed HUD, with notification fallback.
    func convertToCompanion(_ id: UUID, in store: AppStore) {
        if performRemote(.convertCompanion(id), in: store) { return }
        if forwardAttached(ControlRequest(cmd: .sessionCompanionConvert, target: id.uuidString), row: id, in: store,
                           action: "Convert to Companion") { return }
        switch store.convertToCompanion(id) {
        case .failure(let refusal):
            showActionRefusal(refusal.message, action: "Convert to Companion", over: id, in: store)
        case .success:
            store.noteUserActivity()
            focusActiveSession()
        }
    }

    /// moveCompanion puts a session under another top-level session for the sidebar drop and the row menu; the
    /// control command calls the store itself, since this reports only through the HUD.
    func moveCompanion(_ id: UUID, under parentID: UUID, at index: Int?, in store: AppStore) {
        if let remote = store.remoteActions {
            // the slot counts the rows shown here; the server's group also holds the rows this window detached
            let visible = store.companions(of: parentID).map(\.id).filter { $0 != id }
            let group = remote.mirror.catalog?.workspaces.flatMap(\.sessions).filter { $0.fields.parent == parentID && $0.id != id }
                .map(\.id) ?? []
            let mapped = RemoteOperation.companionIndex(slot: index, visible: visible, group: group)
            _ = performRemote(.moveCompanion(id, parent: parentID, index: mapped), in: store)
            return
        }
        if forwardAttached(companionMoveRequest(id, under: parentID, at: index), row: id, in: store, action: "Move Companion") { return }
        switch store.moveCompanion(id, under: parentID, at: index) {
        case .failure(let refusal):
            showActionRefusal(refusal.message, action: "Move Companion", over: id, in: store)
        case .success:
            store.noteUserActivity()
        }
    }

    /// moveCompanions makes `ids`, in order, the first companions of `parentID` for a sidebar drop.
    /// A top-level session brings its companions, a companion moves alone.
    /// Remote moves run sequentially and stop at the first failure without rolling back earlier moves.
    func moveCompanions(_ ids: [UUID], under parentID: UUID, in store: AppStore) {
        guard ids.count > 1 else {
            if let id = ids.first { moveCompanion(id, under: parentID, at: 0, in: store) }
            return
        }
        if let remote = store.remoteActions {
            // reversed at one index, each group lands ahead of the last, so the server's group widths, which its catalog
            // can understate, never enter
            let group = remote.mirror.catalog?.workspaces.flatMap(\.sessions).filter { $0.fields.parent == parentID }.map(\.id) ?? []
            let index = RemoteOperation.companionIndex(slot: 0, visible: store.companions(of: parentID).map(\.id), group: group)
            return performRemoteInOrder(ids.reversed().map { .moveCompanion($0, parent: parentID, index: index) }, in: store)
        }
        // a companion already under the parent reorders here, so each row keeps its step, local or forwarded, in order
        let steps = zip(ids, store.nestSlots(ids)).map { id, slot in
            (forward: attachedForwarding(companionMoveRequest(id, under: parentID, at: slot), row: id, in: store, action: "Move Companion"),
             id: id, slot: slot)
        }
        if steps.contains(where: { $0.forward != nil }) {
            Task { @MainActor [weak store] in
                for step in steps {
                    if let forward = step.forward {
                        guard await forward() else { return }
                        continue
                    }
                    guard let store, case .success = store.moveCompanion(step.id, under: parentID, at: step.slot) else { return }
                }
            }
            return
        }
        switch store.moveCompanions(ids, under: parentID) {
        case .failure(let refusal):
            showActionRefusal(refusal.message, action: "Move Companion", over: ids[0], in: store)
        case .success:
            store.noteUserActivity()
        }
    }

    private func companionMoveRequest(_ id: UUID, under parentID: UUID, at index: Int?) -> ControlRequest {
        var args = ControlArgs()
        args.parent = parentID.uuidString
        args.index = index
        return ControlRequest(cmd: .sessionCompanionMove, target: id.uuidString, args: args)
    }

    /// promoteCompanion makes a companion a top-level session for the sidebar drop and the row menu, through the same
    /// server, origin or store path its control command takes.
    func promoteCompanion(_ id: UUID, to promotion: CompanionPromotion, in store: AppStore) {
        let action = "Make Top-Level Session"
        if case .failure(let refusal) = store.canPromoteCompanion(id, to: promotion) {
            return showActionRefusal(refusal.message, action: action, over: id, in: store)
        }
        let placement = store.promotionPlacement(of: id, promotion)
        if store.remoteActions != nil {
            _ = performRemote(.promoteCompanion(id, to: placement), in: store)
            return
        }
        if forwardAttached(companionPromoteRequest(id, placement), row: id, in: store, action: action) { return }
        store.promoteCompanion(id, to: promotion)
        store.noteUserActivity()
    }

    /// promoteCompanions makes companions `ids` top-level sessions of a workspace for a sidebar drop, in order, before its
    /// `slot`th top-level session, nil appending. Remote moves run sequentially and stop at the first failure without
    /// rolling back earlier moves.
    func promoteCompanions(_ ids: [UUID], inWorkspace workspaceID: UUID, slot: Int?, in store: AppStore) {
        guard ids.count > 1 else {
            if let id = ids.first { promoteCompanion(id, to: .workspace(workspaceID, slot: slot), in: store) }
            return
        }
        let action = "Make Top-Level Session"
        if store.remoteActions != nil {
            // the server places by the original slot; repeated inserts after the same anchor reverse the send order
            let placement = store.promotionPlacement(of: ids[0], .workspace(workspaceID, slot: slot))
            var ordered = ids
            if case .after = placement { ordered.reverse() }
            return performRemoteInOrder(ordered.map { .promoteCompanion($0, to: placement) }, in: store)
        }
        let anchored = store.promotionAnchor(inWorkspace: workspaceID, slot: slot)
        // a companion whose parent is not from its origin is promoted here, so each row keeps its step, local or forwarded
        let steps = ids.map { id in
            (forward: attachedForwarding(companionPromoteRequest(id, store.promotionPlacement(of: id, anchored)), row: id, in: store,
                                         action: action), id: id)
        }
        if steps.contains(where: { $0.forward != nil }) {
            Task { @MainActor [weak store] in
                for step in steps {
                    if let forward = step.forward {
                        guard await forward() else { return }
                        continue
                    }
                    guard let store, case .success = store.promoteCompanion(step.id, to: anchored) else { return }
                }
            }
            return
        }
        switch store.promoteCompanions(ids, inWorkspace: workspaceID, slot: slot) {
        case .failure(let refusal):
            showActionRefusal(refusal.message, action: action, over: ids[0], in: store)
        case .success:
            store.noteUserActivity()
        }
    }

    private func companionPromoteRequest(_ id: UUID, _ placement: RemoteSessionPlacement?) -> ControlRequest {
        var args = ControlArgs()
        switch placement {
        case .workspace(let workspace): args.workspace = workspace.uuidString
        case .after(let anchor): args.after = anchor.uuidString
        case .before(let anchor): args.before = anchor.uuidString
        case .step, nil: break
        }
        return ControlRequest(cmd: .sessionCompanionPromote, target: id.uuidString, args: args)
    }

    // a refusal shows in a timed HUD over the session, falling back to a notification when there is no window for it
    func showActionRefusal(_ message: String, action: String, over id: UUID, in store: AppStore) {
        guard let remoteAttacher, let windowID = library.windowID(for: store) else {
            return NotificationManager.shared.notifyCommandFailure(name: action, detail: message)
        }
        RemoteAttachHud(attacher: remoteAttacher, session: id.uuidString, window: windowID.uuidString, action: action).fail(message)
    }

    func convertActiveSessionToCompanion() {
        guard uiActionsEnabled else { return }
        guard let store, let id = store.selectedSessionID else { return }
        convertToCompanion(id, in: store)
    }

    func duplicateActiveSessionAsCompanion() {
        guard uiActionsEnabled else { return }
        guard let store, let id = store.selectedSessionID else { return }
        duplicateAsCompanion(id, in: store)
    }

    func newCompanionOfActiveSession() {
        guard uiActionsEnabled else { return }
        guard let store, let id = store.selectedSessionID else { return }
        newCompanion(id, in: store)
    }
}
