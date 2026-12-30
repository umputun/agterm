import AppKit
import Observation
import agtermCore

/// Installs the agterm-hub program when this Mac has none, then has it open its page over the selected session. The hub's own page
/// asks before it sets anything up. The search, the download and its checks are `agtermCore.HubInstall`; this owns the progress panel
/// and the alerts. It has no control command, as the other Install items have none.
@MainActor @Observable
final class HubInstaller {
    static let shared = HubInstaller()

    private(set) var isRunning = false

    func run(runner: ActionRunner, actions: AppActions) {
        guard !isRunning else { return }
        isRunning = true
        Task {
            let problem = await perform(runner: runner, actions: actions)
            isRunning = false
            guard let problem else { return }
            // outside the serial main queue, where the dialog's own loop would hold up every terminal and the control socket
            RunLoop.main.perform { MainActor.assumeIsolated { self.present(problem) } }
        }
    }

    private struct Problem {
        let title: String
        let text: String
        var style = NSAlert.Style.warning
    }

    private func perform(runner: ActionRunner, actions: AppActions) async -> Problem? {
        let hub = HubInstall(home: FileManager.default.homeDirectoryForCurrentUser, environment: ProcessInfo.processInfo.environment)
        let program: String
        if let installed = hub.installed() {
            program = installed
        } else {
            let progress = progressPanel(actions)
            progress?.progress("installing…")
            let result = await Self.offMain { try hub.install() }
            // before the hub opens: its page takes the slot this panel holds
            progress?.close()
            switch result {
            case .success(let path): program = path
            case .failure(let error): return Problem(title: "Hub Not Installed", text: Self.text(error))
            }
        }
        // read after the install, which takes long enough to select another session or close them all
        guard let environment = runner.localSessionEnvironment() else {
            return Problem(title: "Hub Is Installed",
                           text: "It opens over a session of this Mac, and none is selected. Select one or open a new one, "
                               + "then choose Help ▸ Install Hub… again.", style: .informational)
        }
        if case .failure(let error) = await Self.offMain({ try hub.open(program, environment: environment) }) {
            return Problem(title: "Hub Did Not Open", text: Self.text(error))
        }
        return nil
    }

    private func progressPanel(_ actions: AppActions) -> RemoteAttachHud? {
        guard let attacher = actions.remoteAttacher, let window = actions.library.activeWindowID,
              let session = actions.library.activeStore?.activeSession else { return nil }
        return RemoteAttachHud(attacher: attacher, session: session.id.uuidString, window: window.uuidString, action: "Hub",
                               progressSeconds: HubInstall.installLimit)
    }

    private static func offMain<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async -> Result<T, Error> {
        await withCheckedContinuation { continuation in
            let block: @Sendable () -> Void = { continuation.resume(returning: Result { try work() }) }
            Thread.detachNewThread(block)
        }
    }

    private static func text(_ error: Error) -> String {
        (error as? HubInstall.Failure)?.message ?? error.localizedDescription
    }

    private func present(_ problem: Problem) {
        let alert = NSAlert()
        alert.alertStyle = problem.style
        alert.messageText = problem.title
        alert.informativeText = problem.text
        alert.runModal()
    }
}
