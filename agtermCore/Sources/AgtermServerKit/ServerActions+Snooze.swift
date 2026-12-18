import Foundation
import agtermCore

extension ServerActions {
    /// snoozeSession snoozes a server session; a new snooze naming no mode is quiet, the server having no setting.
    public func snoozeSession(_ target: String?, window: String?, until: Date?, wake: SnoozeWakeMode?) -> ControlResponse {
        withSession(target, window: window) { session in
            if let refusal = store.applySnooze(session.id, until: until, mode: wake) { return ControlResponse(ok: false, error: refusal) }
            return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString))
        }
    }

    public func unsnoozeSession(_ target: String?, window: String?) -> ControlResponse {
        withSession(target, window: window) { session in
            store.unsnooze([session.id])
            return ControlResponse(ok: true, result: ControlResult(id: session.id.uuidString))
        }
    }
}
