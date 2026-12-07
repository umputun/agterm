import Foundation

extension ControlDispatcher {
    /// dispatchQuestionCommand answers a phone's held-question commands against the host's book.
    func dispatchQuestionCommand(_ request: ControlRequest) -> ControlResponse {
        let args = request.args
        guard let held = actions.heldQuestions else {
            return ControlResponse(ok: false, error: "\(request.cmd.rawValue) is not served by this agterm")
        }
        guard let pane = args?.paneID.flatMap(UUID.init(uuidString:)) else {
            return ControlResponse(ok: false, error: "\(request.cmd.rawValue) requires a pane id")
        }
        switch request.cmd {
        case .questionAnswer:
            guard let id = args?.question, let button = args?.button else {
                return ControlResponse(ok: false, error: "question.answer requires a question and a button")
            }
            guard held.question(id)?.pane == pane else { return ControlResponse(ok: false, error: "question ended") }
            switch held.answer(id, button: button, text: args?.text, selected: args?.selected) {
            case .accepted: return ControlResponse(ok: true)
            case .ended: return ControlResponse(ok: false, error: "question ended")
            case .invalid: return ControlResponse(ok: false, error: "answer does not fit the question")
            }
        case .questionPresence:
            guard let viewer = args?.viewer, !viewer.isEmpty else {
                return ControlResponse(ok: false, error: "question.presence requires a viewer")
            }
            guard args?.close != true else {
                held.close(viewer: viewer)
                return ControlResponse(ok: true)
            }
            return held.open(viewer: viewer, pane: pane) ? ControlResponse(ok: true)
                : ControlResponse(ok: false, error: "viewer closed")
        default:
            preconditionFailure("dispatchQuestionCommand called for \(request.cmd.rawValue)")
        }
    }
}
