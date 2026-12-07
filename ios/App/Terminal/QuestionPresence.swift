import agtermCore
import Foundation

/// QuestionPresence tells the host which pane the phone shows, so an agent question there stays in the terminal and one
/// already held for the list is handed back. Each pane shown gets a fresh viewer token, renewed until the phone leaves it.
@MainActor
final class QuestionPresence {
    /// renewal is well inside the host's 30 s lease, so one late command does not let the lease lapse.
    static let renewal: TimeInterval = 10
    static let deadline: TimeInterval = 8
    /// retry is the next try after a call the host did not acknowledge, which keeps typing closed until it does.
    static let retry: TimeInterval = 2

    private let host: String
    private let run: @MainActor (_ argv: [String], _ deadline: TimeInterval) async -> (status: Int32, stdout: String)
    private let sleep: RemoteCatalogClient.Sleep
    private let token: () -> String
    private(set) var shown: (pane: UUID, viewer: String)?
    private var renewing: Task<Void, Never>?
    private var clearing: Task<Void, Never>?

    init(host: String, run: @escaping @MainActor (_ argv: [String], _ deadline: TimeInterval) async -> (status: Int32, stdout: String),
         sleep: @escaping RemoteCatalogClient.Sleep, token: @escaping () -> String = { UUID().uuidString }) {
        self.host = host
        self.run = run
        self.sleep = sleep
        self.token = token
    }

    /// show marks `pane` open, clearing the pane shown before it, and reports through `acknowledged` each change in
    /// whether the host's last answer kept the pane's questions in the terminal. Showing the same pane again changes
    /// nothing.
    func show(_ pane: UUID, acknowledged: @escaping @MainActor (Bool) -> Void = { _ in }) {
        guard shown?.pane != pane else { return }
        stop()
        let viewer = token()
        shown = (pane, viewer)
        renewing = Task { [weak self, sleep] in
            var reported: Bool?
            while !Task.isCancelled {
                guard let kept = await self?.send(pane: pane, viewer: viewer, close: false), !Task.isCancelled else { return }
                if kept != reported {
                    reported = kept
                    acknowledged(kept)
                }
                await sleep(kept ? Self.renewal : Self.retry)
            }
        }
    }

    /// stop clears the shown pane's mark.
    func stop() {
        renewing?.cancel()
        renewing = nil
        guard let shown else { return }
        self.shown = nil
        let earlier = clearing
        clearing = Task {
            await send(pane: shown.pane, viewer: shown.viewer, close: true)
            await earlier?.value
        }
    }

    /// cleared returns once every clear `stop` sent was answered or ran out of time, so closing the link after it
    /// cannot cut one off.
    func cleared() async {
        await clearing?.value
    }

    @discardableResult
    private func send(pane: UUID, viewer: String, close: Bool) async -> Bool {
        let arguments = ["question", "presence", "--pane-id", pane.uuidString, "--viewer", viewer] + (close ? ["--close"] : [])
        guard let argv = try? RemoteSession.controlCommand(host: host, arguments: arguments) else { return false }
        let reply = await run(argv, Self.deadline)
        return Self.kept(status: reply.status, stdout: reply.stdout)
    }

    /// kept is whether a presence reply keeps the pane's questions in the terminal: the host's own ok, or a host that
    /// holds no questions at all. An exit status alone proves nothing: an older CLI on the host's PATH refuses the
    /// command before it reaches the app.
    static func kept(status: Int32, stdout: String) -> Bool {
        guard status >= 0, let line = stdout.split(separator: "\n").last,
              let response = try? JSONDecoder().decode(ControlResponse.self, from: Data(line.utf8)) else { return false }
        if response.ok { return true }
        let error = response.error ?? ""
        return error == "question.presence is not served by this agterm"
            || (error.hasPrefix("invalid request") && error.contains(Command.questionPresence.rawValue))
    }
}
