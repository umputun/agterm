import Foundation
import agtermCore

/// The workspace commands agterm-server serves.
extension ServerActions {
    public func createWorkspace(window: String?, name: String?, collapsed: Bool) -> ControlResponse {
        createWorkspace(ControlWorkspaceCreateOptions(window: window, name: name, collapsed: collapsed))
    }

    public func createWorkspace(_ options: ControlWorkspaceCreateOptions) -> ControlResponse {
        windowRefusal(options.window) ?? store.createWorkspace(options, revealNewWorkspace: false)
    }

    public func renameWorkspace(_ target: String?, window: String?, name: String) -> ControlResponse {
        withNamedWorkspace(target, window: window) { id in
            store.renameWorkspace(id, to: name)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    public func deleteWorkspace(_ target: String?, window: String?) -> ControlResponse {
        withNamedWorkspace(target, window: window) { id in
            store.removeWorkspace(id)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    public func moveWorkspace(_ target: String?, window: String?, direction: ReorderDirection) -> ControlResponse {
        withNamedWorkspace(target, window: window) { id in
            store.reorderWorkspace(id, direction)
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    func withNamedWorkspace(_ target: String?, window: String?, _ body: (UUID) -> ControlResponse) -> ControlResponse {
        withWorkspace(target, window: window) { id in store.rootRefusal(id) ?? body(id) }
    }

    func withWorkspace(_ target: String?, window: String?, _ body: (UUID) -> ControlResponse) -> ControlResponse {
        if let refusal = windowRefusal(window) { return refusal }
        switch resolveWorkspace(target) {
        case .success(let id): return body(id)
        case .failure(let refusal): return refusal.response
        }
    }

    /// resolveWorkspace resolves a workspace id, prefix or `active`, the store's current workspace.
    func resolveWorkspace(_ target: String?) -> Result<UUID, ActionRefusal> {
        let target = target ?? "active"
        let resolution = store.resolveWorkspaceTarget(target)
        guard case .resolved(let id) = resolution else {
            return .refused(ControlResponse(ok: false, error: ControlResolve.errorMessage(noun: "workspace", target: target,
                                                                                          resolution: resolution)))
        }
        return .success(id)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
