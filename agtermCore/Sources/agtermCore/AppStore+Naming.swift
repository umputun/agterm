import Foundation

// MARK: - Naming

extension AppStore {
    /// Sets a session's custom name, with a blank value restoring its automatic display name.
    public func renameSession(_ sessionID: UUID, to name: String) {
        guard let session = session(withID: sessionID) else { return }
        // customName feeds {AGT_SESSION_NAME}; see TerminalText.
        let renamed = TerminalText.sanitized(name).trimmedOrNil
        guard session.customName != renamed else { return }
        session.customName = renamed
        scheduleTreeChanged()
        save()
        presentationHub?.publish(.name(PresentationRename.wireName(renamed)), session: sessionID)
    }

    /// renameSession(_:to:origin:) renames an attached terminal session through `origin`, its presentation client, and
    /// any other session here. Nil when done, else why it was refused, with nothing changed.
    public func renameSession(_ sessionID: UUID, to name: String, origin: RemotePresentationClient?) async -> String? {
        guard let session = session(withID: sessionID), session.mirrorsOriginName,
              session.remotePresentation?.binding.presentationVersion != nil else {
            renameSession(sessionID, to: name)
            return nil
        }
        // the client goes when the origin ends, while the session can still show until ssh exits
        guard let origin else { return RenameError.notConnected }
        switch await origin.rename(name) {
        case .local:
            renameSession(sessionID, to: name)
            return nil
        case .refused(let reason): return reason
        case .accepted: return nil
        }
    }

    /// applyPresenterRename renames `sessionID` for a viewer's `rename` and answers with the manual name it ends up with,
    /// a same-value rename included, or why it was not applied.
    public func applyPresenterRename(_ rename: PresentationRename, forSession sessionID: UUID) -> PresentationRenameResult {
        guard let session = session(withID: sessionID) else {
            return PresentationRenameResult(id: rename.id, error: RenameError.closing)
        }
        renameSession(sessionID, to: rename.name)
        return PresentationRenameResult(id: rename.id, name: PresentationRename.wireName(session.customName))
    }

    /// Renames a workspace. Blank and same-value names are structural no-ops.
    public func renameWorkspace(_ workspaceID: UUID, to name: String) {
        // the name feeds {AGT_WORKSPACE_NAME}; see TerminalText.
        guard let trimmed = TerminalText.sanitized(name).trimmedOrNil,
              let index = namedWorkspaceIndex(of: workspaceID),
              workspaces[index].name != trimmed else { return }
        workspaces[index].name = trimmed
        scheduleTreeChanged()
        save()
    }

    /// listLabel names a session in a list that drops the tree: `parent › child` for a companion. The
    /// sidebar tree, rename and Copy Name keep the bare `displayName`.
    public func listLabel(for session: Session) -> String {
        guard let parent = parent(of: session) else { return session.displayName }
        return "\(parent.displayName) › \(session.displayName)"
    }

    /// listSubtitle is a flat list's "`workspace` · `detail`" line, the detail alone when the owner has no name, as
    /// the root has none.
    public func listSubtitle(forSession id: UUID, detail: String) -> String {
        let name = workspace(forSession: id)?.name ?? ""
        return name.isEmpty ? detail : "\(name) · \(detail)"
    }

    /// listOrdered sorts `sessions` A-Z by label for a flat list, each parent followed by its companions in
    /// input order, wherever they sit in the input; a companion listed without its parent sorts on its own label.
    public func listOrdered(_ sessions: [Session]) -> [Session] {
        let present = Set(sessions.map(\.id))
        var groups: [(label: String, members: [Session])] = []
        var groupOfParent: [UUID: Int] = [:]
        for session in sessions where session.parentID.map(present.contains) != true {
            groupOfParent[session.id] = groups.count
            groups.append((listLabel(for: session), [session]))
        }
        for session in sessions {
            guard let parentID = session.parentID, let group = groupOfParent[parentID] else { continue }
            groups[group].members.append(session)
        }
        return groups.enumerated().sorted { lhs, rhs in
            let order = lhs.element.label.localizedCaseInsensitiveCompare(rhs.element.label)
            return order == .orderedSame ? lhs.offset < rhs.offset : order == .orderedAscending
        }.flatMap(\.element.members)
    }

    /// The name of `workspaceID`; nil when it is gone, and when it is blank — `renameWorkspace` rejects a
    /// blank one, but `AppStore+PendingClose` rebuilds a `Workspace` from a snapshot without that guard.
    public func workspaceName(_ workspaceID: UUID) -> String? {
        workspaces.first(where: { $0.id == workspaceID })?.name.trimmedOrNil
    }
}
