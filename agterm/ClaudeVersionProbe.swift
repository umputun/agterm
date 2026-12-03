import Foundation

/// ClaudeVersionProbe reads `claude --version` from the login shell for the hooks install, apart from
/// `OpenCodeEnvironmentProbe` so a stalled `claude` cannot cost the other agents' paths.
enum ClaudeVersionProbe {
    /// detect is the command's stdout when it exited 0 within `timeout`, else nil.
    static func detect(environment: [String: String], timeout: TimeInterval = 3, executableURL: URL? = nil) async -> String? {
        await withCheckedContinuation { continuation in
            let runProbe: @Sendable () -> Void = {
                let marker = "agterm-claude-version-\(UUID().uuidString)"
                let output = LoginShellProbe.run(command: "/usr/bin/printf '\\n\(marker)\\n'; exec /usr/bin/env claude --version",
                                                 marker: marker, environment: environment, timeout: timeout,
                                                 executableURL: executableURL)
                continuation.resume(returning: output.flatMap { !$0.timedOut && $0.status == 0 ? $0.text : nil })
            }
            Thread.detachNewThread(runProbe)
        }
    }
}
