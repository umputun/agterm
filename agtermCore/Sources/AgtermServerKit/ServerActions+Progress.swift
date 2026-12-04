import Foundation
import agtermCore

/// `session.progress` on agterm-server: a pane is addressed by its daemon, since the server has no surfaces, and
/// there is no `progress-style` to refuse on.
extension ServerActions {
    public func setSessionProgress(_ target: String?, window: String?, write: ControlProgressWrite) -> ControlResponse {
        withSession(target, window: window) { session in
            switch store.writeProgress(write, session: session) {
            case .success(let slot): ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString, pane: slot.rawValue))
            case .failure(let refusal): ControlResponse(ok: false, error: refusal.message)
            }
        }
    }
}
