import Foundation
import agtermCore

extension ControlServer {
    func snoozeSession(_ target: String?, window: String?, until: Date?, wake: SnoozeWakeMode?) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            if let refusal = store.applySnooze(id, until: until, mode: wake) { return ControlResponse(ok: false, error: refusal) }
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }

    func unsnoozeSession(_ target: String?, window: String?) -> ControlResponse {
        resolver.resolveSession(target, window: window) { store, id in
            guard store.session(withID: id)?.remoteHost == nil else {
                return ControlResponse(ok: false, error: "an attached session is unsnoozed on the Mac or server it runs on")
            }
            store.unsnooze([id])
            return ControlResponse(ok: true, result: ControlResult(id: id.uuidString))
        }
    }
}
