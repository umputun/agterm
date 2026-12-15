import Foundation
import agtermCore

extension ControlServer {
    func attachRemoteGroup(host: String, session: String, window: String?) async -> ControlResponse {
        await attachRemoteGroup(host: host, session: session, window: window, workspace: nil)
    }

    func attachRemoteGroup(host: String, session: String, window: String?, recordsHistory: Bool) async -> ControlResponse {
        await attachRemoteGroup(host: host, session: session, window: window, workspace: nil, recordsHistory: recordsHistory)
    }

    /// attachRemoteGroup attaches a group's parent, selected, then its members unselected; `recordsHistory` makes the
    /// parent a Back/Forward visit.
    func attachRemoteGroup(host: String, session: String, window: String?,
                           workspace target: ControlAttachWorkspace?, recordsHistory: Bool = false) async -> ControlResponse {
        let discovery = await remoteTree(host: host)
        guard discovery.ok, let tree = discovery.result?.remote else { return discovery }
        guard let remote = tree.sessions.first(where: { $0.id == session }) else {
            return ControlResponse(ok: false, error: "no attachable session \(session) on \(host)")
        }
        guard remote.parent == nil else {
            return ControlResponse(ok: false, error: "\(session) is a companion, not a group's parent")
        }
        let store: AppStore
        switch resolveOpenWindow(window) {
        case .failure(let response): return response
        case .success(let (_, resolved)): store = resolved
        }
        let destination: AttachDestination
        switch attachWorkspace(target, in: store) {
        case .failure(let response): return response
        case .success(let resolved): destination = resolved
        }
        let attached: ControlResponse
        if remote.content == "page" {
            attached = await attachRemotePage(remote.id, origin: RemoteBinding.Origin(host: host, endpoint: tree.endpoint, sessionName: remote.name),
                                              presentation: PagePresentation(tree), at: .root(store: store, workspace: destination), select: true,
                                              recordsHistory: recordsHistory, companions: remote.companions?.map(\.id))
        } else {
            guard let workspace = destination.workspace(in: store) else { return Self.workspaceNotCreated }
            attached = attach(remote, from: tree, host: host,
                              placement: RemotePlacement(store: store, workspace: workspace, recordsHistory: recordsHistory))
        }
        guard attached.ok, let parentID = attached.result?.id.flatMap(UUID.init(uuidString:)) else { return attached }

        let known = remote.companions != nil
        let members = remote.companions
            ?? tree.sessions.filter { $0.parent == remote.id }.map { ControlRemoteMember(id: $0.id, name: $0.name) }
        var outcomes: [ControlRemoteGroupMember] = []
        for member in members {
            outcomes.append(await attachMember(member, of: parentID, from: tree, host: host))
        }
        let group = ControlRemoteGroup(membershipKnown: known, companions: outcomes)
        let result = ControlResult(id: parentID.uuidString, remoteGroup: group)
        let missing = zip(members, outcomes).filter { $0.1.id == nil }
        // checked after the last member too: a parent closed during a final page wait has no later member to notice it
        if library.store(forSession: parentID) == nil, !members.isEmpty {
            let names = missing.map(\.0.name).joined(separator: ", ")
            let tail = names.isEmpty ? "" : "; not attached: \(names)"
            return ControlResponse(ok: false, result: result, error: "parent row \(parentID.uuidString) was closed\(tail)")
        }
        guard !missing.isEmpty else { return ControlResponse(ok: true, result: result) }
        let reasons = missing.map { "\($0.0.name) (\($0.1.error ?? "not attached"))" }.joined(separator: ", ")
        let kept = outcomes.count - missing.count
        let hint = missing.contains { $0.1.error == Self.memberUnavailable(on: host) }
            ? "; if a split is hidden there, show it and attach that companion on its own" : ""
        return ControlResponse(ok: false, result: result, error: "kept \(remote.name) (\(parentID.uuidString)) and "
                               + "\(kept) companion(s); not attached: \(reasons)\(hint)")
    }

    private static func memberUnavailable(on host: String) -> String { "unavailable on \(host)" }

    // the parent's store and workspace are read again for every member: a page member's ssh wait lets the row move or close
    private func attachMember(_ member: ControlRemoteMember, of parentID: UUID, from tree: ControlRemoteTree,
                              host: String) async -> ControlRemoteGroupMember {
        guard let store = library.store(forSession: parentID),
              let workspace = store.workspace(forSession: parentID)?.id else {
            return ControlRemoteGroupMember(origin: member.id, error: "parent row was closed")
        }
        guard let row = tree.sessions.first(where: { $0.id == member.id }) else {
            return ControlRemoteGroupMember(origin: member.id, error: Self.memberUnavailable(on: host))
        }
        let reply = row.content == "page"
            ? await attachRemotePage(row.id, origin: RemoteBinding.Origin(host: host, endpoint: tree.endpoint, sessionName: row.name),
                                     presentation: PagePresentation(tree), at: .companion(of: parentID), select: false)
            : attach(row, from: tree, host: host,
                     placement: RemotePlacement(store: store, workspace: workspace, parent: parentID, select: false))
        guard reply.ok, let id = reply.result?.id else {
            return ControlRemoteGroupMember(origin: member.id, error: reply.error ?? "attach failed")
        }
        return ControlRemoteGroupMember(origin: member.id, id: id)
    }
}
