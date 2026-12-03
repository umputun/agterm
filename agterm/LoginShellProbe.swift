import Foundation
import agtermCore

/// LoginShellProbe runs one command under the user's interactive login shell, so it sees the PATH and exports a
/// terminal would, and returns what the command printed after its own marker line.
enum LoginShellProbe {
    struct Output: Sendable {
        /// text is stdout after the marker line; startup output before the marker never reaches it.
        let text: String
        let status: Int32
        let timedOut: Bool
    }

    /// run hops through `/bin/sh` so `command` is POSIX whatever the login shell is, and kills it after `timeout`.
    /// nil when the shell could not start or the marker never printed.
    static func run(command: String, marker: String, environment: [String: String], timeout: TimeInterval,
                    executableURL: URL?) -> Output? {
        var environment = environment
        environment["PATH"] = CommandPath.widened(environment["PATH"], bundledCLIDirectory: nil)
        environment.removeValue(forKey: "AGTERM_SESSION_ID")
        let shell = environment["SHELL"].flatMap { $0.isEmpty ? nil : $0 } ?? "/bin/zsh"
        let process = Process()
        process.executableURL = executableURL ?? URL(fileURLWithPath: shell)
        process.arguments = ["-ilc", "exec /bin/sh -c " + CommandRestore.shellQuotedLine([command])]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        guard let capture = try? ProcessOutputCapture(attachingTo: process) else { return nil }
        defer { capture.cancel() }
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { @Sendable _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }
        capture.didLaunch()
        let timedOut = finished.wait(timeout: .now() + timeout) == .timedOut
        if timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + ProcessOutputCapture.terminationGrace) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
            }
        }
        guard let output = capture.collect(until: .now() + ProcessOutputCapture.terminationGrace),
              let boundary = output.stdout.range(of: "\n\(marker)\n") else { return nil }
        return Output(text: String(output.stdout[boundary.upperBound...]), status: process.terminationStatus, timedOut: timedOut)
    }
}
