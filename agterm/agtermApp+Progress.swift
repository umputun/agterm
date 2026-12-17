import agtermCore
import AppKit

extension agtermApp {
    /// wireProgress hands the surface's OSC 9;4 reports to the store showing its session. A report is dropped while
    /// `progress-style` is off, and from a surface that no longer holds one of the session's terminal slots (panes,
    /// scratch, overlays) or whose session left every open window's tree, so a retired or soft-closed surface cannot
    /// bring a cleared report back.
    @MainActor
    static func wireProgress(_ view: GhosttySurfaceView, sessionID: UUID, library: WindowLibrary) {
        view.onProgress = { [weak view] report in
            guard let view, GhosttyApp.shared.progressStyle else { return }
            // a snapshot from an older build can hold one session id in two windows, so match the slot, not the id
            for windowID in library.openIDs() {
                guard let store = library.store(for: windowID), let session = store.session(withID: sessionID),
                      session.progressSlot(of: view) != nil
                else { continue }
                store.reportProgress(report, token: view.progressToken, session: session)
                return
            }
        }
    }
}
