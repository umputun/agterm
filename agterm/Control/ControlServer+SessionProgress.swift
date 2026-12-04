import Foundation
import agtermCore

extension ControlServer {
    func setSessionProgress(_ target: String?, window: String?, write: ControlProgressWrite) -> ControlResponse {
        // the OSC path drops reports silently, which a caller cannot see; it is told instead
        guard progressBarsOn() else {
            return ControlResponse(ok: false, error: "progress bars are off (progress-style = false)")
        }
        return resolver.resolveSession(target, window: window) { store, id in
            guard let session = store.session(withID: id) else {
                return ControlResponse(ok: false, error: "no such session: \(target ?? "active")")
            }
            switch store.writeProgress(write, session: session) {
            case .success(let slot): return ControlResponse(ok: true, result: ControlResult(id: id.uuidString, pane: slot.rawValue))
            case .failure(let refusal): return ControlResponse(ok: false, error: refusal.message)
            }
        }
    }

    /// applyRemoteProgress takes an origin's mirrored write or snapshot entry for row `id`. Off drops it as it drops
    /// OSC, so a frame cannot bring back a bar the setting cleared.
    func applyRemoteProgress(_ progress: PresentationProgress, forSession id: UUID) {
        guard progressBarsOn() else { return }
        library.store(forSession: id)?.applyRemoteProgress(progress, forSession: id)
    }

    func applyRemoteJobProgress(_ progress: PresentationJobProgress, forSession id: UUID) {
        guard progressBarsOn() else { return }
        library.store(forSession: id)?.applyRemoteJobProgress(progress, forSession: id)
    }
}
