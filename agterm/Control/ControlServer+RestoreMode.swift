import agtermCore
import Foundation

extension ControlServer {
    /// clearRestoreCommands drops every open window's captured commands. in `rerun` and `live` that lasts until the
    /// next `ForegroundAutosave` pass or exit capture.
    ///
    /// also disarms the pending capture slots, where a launch restore parks the argv until each surface
    /// mounts: the socket binds before the later windows' decks do, so a clear arriving in that gap would
    /// answer ok and then watch those windows run the commands anyway. `session.restore` pins stay.
    func clearRestoreCommands() -> ControlResponse {
        for session in library.allOpenSessions() { session.clearCapturedForegroundCommands() }
        // the ack waits on the write for the same reason `restore.capture`'s does: the save IS the clear, and
        // the slots are not readable, so an ok over a failed write leaves a stale capture nothing can detect.
        guard library.saveAllOpenChecked() else {
            return ControlResponse(ok: false, error: "cleared every open pane but at least one window's save "
                + "failed; those windows keep their captured commands on disk until they save successfully")
        }
        return ControlResponse(ok: true)
    }

    /// The restore-mode policy: settings, this launch's request, and what it got.
    func readRestoreMode() -> ControlResponse {
        ControlResponse(ok: true, result: ControlResult(restore: restoreStatus()))
    }

    /// Persist the mode for the NEXT launch; a pane is wrapped or not at creation, so this process keeps
    /// the mode it started with.
    func setRestoreMode(_ mode: RestoreMode) -> ControlResponse {
        guard settingsModel.setRestoreMode(mode) else {
            return ControlResponse(ok: false, error: "could not save the restore mode; settings keep "
                + settingsModel.settings.effectiveRestoreMode.rawValue)
        }
        return ControlResponse(ok: true, result: ControlResult(restore: restoreStatus()))
    }

    func restoreStatus() -> ControlRestoreStatus {
        let decision = GhosttyApp.shared.restoreLaunchDecision
        return ControlRestoreStatus(configured: settingsModel.settings.effectiveRestoreMode,
                                    requestedAtLaunch: decision.requested, active: decision.active,
                                    unavailableReason: decision.liveUnavailableReason)
    }

    /// captureRestoreCommands saves every open window's running commands on demand. unlike a `ForegroundAutosave`
    /// sample, it keeps a program running outside its pane's directory. it refuses unless rerun is configured for
    /// the next launch, where `session.restore` saves policy in every mode, with a note in `none`.
    func captureRestoreCommands() -> ControlResponse {
        let configuredMode = settingsModel.settings.effectiveRestoreMode
        guard configuredMode == .rerun else {
            return ControlResponse(ok: false, error: "restore.capture requires rerun mode; configured restore mode is "
                + configuredMode.rawValue)
        }
        let sessions = library.allOpenSessions()
        let captured = AppDelegate.captureForegroundCommands(
            sessions: sessions, zmxForeground: zmxDaemonForeground)
        // this command's whole claim is that the argv reached disk, so the ack waits on the write and not on
        // the assignment: `saveAllOpen` swallows the result, `saveAllOpenChecked` reports it.
        guard library.saveAllOpenChecked() else {
            return ControlResponse(ok: false, error: "captured \(captured) pane\(captured == 1 ? "" : "s") "
                + "but at least one window's save failed; failed windows keep their argv in memory until they "
                + "save successfully")
        }
        var result = ControlResult(count: captured)
        result.text = "captured \(captured) pane\(captured == 1 ? "" : "s")"
        return ControlResponse(ok: true, result: result)
    }
}
