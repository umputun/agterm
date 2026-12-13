import Foundation
import agtermCore

/// ForegroundAutosave saves the panes' running commands while agterm runs, for the exit that never reaches the quit
/// capture: a crash, a power loss, a machine reset.
@MainActor
final class ForegroundAutosave {
    static let interval: Duration = .seconds(300)

    private let library: WindowLibrary
    private let restoreMode: () -> RestoreMode
    private let zmxForeground: ZmxDaemonForeground?

    init(library: WindowLibrary, zmxForeground: ZmxDaemonForeground?, restoreMode: @escaping () -> RestoreMode) {
        self.library = library
        self.zmxForeground = zmxForeground
        self.restoreMode = restoreMode
    }

    /// start saves every `interval` until the app exits; the task is what keeps this object alive.
    func start() {
        Task {
            while true {
                try? await Task.sleep(for: Self.interval, tolerance: .seconds(15))
                await saveRunningCommands()
            }
        }
    }

    func saveRunningCommands() async {
        let shell = ProcessInfo.processInfo.environment["SHELL"].map(CommandRestore.basename)
        for id in library.openIDs() {
            guard let store = library.store(for: id) else { continue }
            var changed = store.snapshotUnsaved
            for session in store.workspaces.flatMap(\.sessions) where session.isPersistable {
                // lets input through between panes, however many are open
                await Task.yield()
                // the quit capture has already written these slots
                guard !library.isTerminating else { return }
                for pane in [StatusPane.left, .right] where record(session, pane: pane, shell: shell) { changed = true }
            }
            if changed, library.store(for: id) === store { store.save() }
        }
    }

    private func record(_ session: Session, pane: StatusPane, shell: String?) -> Bool {
        guard GhosttyApp.capturesForegroundOnExit(mode: restoreMode()) else {
            return session.hasForegroundSample(pane) && session.recordForegroundSample(nil, pane: pane)
        }
        guard let directory = session.savedDirectory(of: pane) else { return session.recordForegroundSample(nil, pane: pane) }
        let surface = pane == .left ? session.surface : session.splitSurface
        let pid: pid_t?
        if let view = surface as? GhosttySurfaceView, !view.backedByZmx {
            // the quit capture leaves a hidden split out too
            guard pane == .left || session.isSplit else { return session.recordForegroundSample(nil, pane: pane) }
            pid = view.foregroundPid()
        } else {
            // by daemon, since a split hidden since the launch has no view while its program keeps running
            let identity = pane == .left ? session.paneIdentity : session.splitPaneIdentity
            pid = identity.flatMap { zmxForeground?.foregroundPID(ZmxSupport.daemonName(for: $0)) }
        }
        // a failed lookup says nothing about what the pane runs
        guard let pid else { return false }
        return session.recordForegroundSample(
            ForegroundProcess.program(of: pid, in: directory, shellBasename: shell), pane: pane)
    }
}
