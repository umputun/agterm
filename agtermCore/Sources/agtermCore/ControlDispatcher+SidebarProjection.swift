import Foundation

extension ControlDispatcher {
    func dispatchSidebarProjectionCommand(_ request: ControlRequest) -> ControlResponse {
        let window = request.args?.window
        guard let name = request.args?.name?.trimmedOrNil, name.count <= ProjectionError.nameLimit else {
            return ControlResponse(ok: false, error: ProjectionError.invalidName.message)
        }
        switch request.cmd {
        case .sidebarProjectionSet:
            guard let sessions = request.args?.sessions else {
                return ControlResponse(ok: false, error: "sidebar.projection.set requires sessions; an empty list is a valid set")
            }
            return actions.setSidebarProjection(name, sessions: sessions, window: window)
        case .sidebarProjectionShow:
            return actions.showSidebarProjection(name, window: window)
        case .sidebarProjectionDelete:
            return actions.deleteSidebarProjection(name, window: window)
        default:
            preconditionFailure("unexpected sidebar projection command: \(request.cmd.rawValue)")
        }
    }
}
