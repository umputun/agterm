import Foundation

extension ControlDispatcher {
    /// `session.progress` checks the arguments' syntax before any action; a percent out of range is refused, not
    /// clamped as OSC 9;4 is, since a caller, unlike a terminal, can be told.
    func dispatchSessionProgress(_ request: ControlRequest) -> ControlResponse {
        switch Self.progressWrite(request.args) {
        case .success(let write): actions.setSessionProgress(request.target, window: request.args?.window, write: write)
        case .failure(let rejection): ControlResponse(ok: false, error: "session.progress: \(rejection.message)")
        }
    }

    static func progressWrite(_ args: ControlArgs?) -> Result<ControlProgressWrite, ArgumentRejection> {
        let mode = args?.mode ?? ""
        let percent = args?.percent
        if let percent, !(0...100).contains(percent) {
            return .failure(ArgumentRejection(message: "percent must be 0...100"))
        }
        let report: ProgressReport
        switch mode {
        case "set":
            guard let percent else { return .failure(ArgumentRejection(message: "set requires a percent")) }
            report = .update(PaneProgress(state: .set, percent: percent))
        case "pause", "error":
            report = .update(PaneProgress(state: mode == "pause" ? .pause : .error, percent: percent))
        case "indeterminate", "clear":
            guard percent == nil else { return .failure(ArgumentRejection(message: "\(mode) takes no percent")) }
            report = mode == "clear" ? .remove : .update(PaneProgress(state: .indeterminate, percent: nil))
        default:
            return .failure(ArgumentRejection(message: "invalid mode: \(mode) (set|pause|error|indeterminate|clear)"))
        }
        let pane = args?.pane ?? TerminalZoomSurface.primary.rawValue
        guard let slot = TerminalZoomSurface(controlName: pane) else {
            return .failure(ArgumentRejection(message: "invalid pane: \(pane) (left|right|scratch|overlay|overlay-left|overlay-right|overlay-scratch)"))
        }
        let paneID = args?.paneID.flatMap { $0.isEmpty ? nil : $0 }
        return .success(ControlProgressWrite(report: report, pane: slot, paneID: paneID))
    }
}
