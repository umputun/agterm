import agtermCore
import AppKit

extension agtermApp {
    /// wireProgress hands the surface's OSC 9;4 reports to the store showing its session. A report is dropped while
    /// `progress-style` is off, and from a surface that no longer holds one of the session's slots or whose session left
    /// every open window's tree, so a retired or soft-closed surface cannot bring a cleared report back.
    @MainActor
    static func wireProgress(_ view: GhosttySurfaceView, sessionID: UUID, library: WindowLibrary) {
        view.onProgress = { [weak view] report in
            guard let view, GhosttyApp.shared.progressStyle,
                  let store = library.store(forSession: sessionID), let session = store.session(withID: sessionID),
                  session.surface === view || session.splitSurface === view || session.scratchSurface === view
            else { return }
            store.reportProgress(report, token: view.paneToken, session: session)
        }
    }
}
