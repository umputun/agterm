import Foundation
import Testing
@testable import agtermCore

struct OverlayCaptureTests {
    // a dash or zsh `/bin/sh` started with a dash on argv[0] ran ~/.profile before the overlay command
    @Test func surfaceCommandStartsANonLoginShellUnderExecDashL() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-overlay-surface-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["--noprofile", "--norc", "-c", "exec -l \(OverlayCapture.surfaceCommand)"]
        var env = ProcessInfo.processInfo.environment
        env[OverlayCapture.cmdEnvKey] = #"case "$0" in -*) exit 9 ;; esac; exit 7"#
        env[OverlayCapture.codeEnvKey] = tmp.path
        proc.environment = env

        try proc.run()
        proc.waitUntilExit()

        #expect(proc.terminationStatus == 0)
        let text = try String(contentsOf: tmp, encoding: .utf8)
        #expect(OverlayCapture.parseExitCode(text) == 7)
    }

    static let originSession = UUID()
    static let sessionEnvironment = SurfaceEnvironment.session(sessionID: originSession, windowID: UUID(),
                                                               workspaceID: UUID(), socketPath: "/tmp/origin.sock",
                                                               programVersion: "9.9.9")

    @Test func theContextNamesOnlyTheOriginsSessionAndSocket() {
        let context = OverlayLaunchContext(command: "revdiff", cwd: "/work", sessionEnvironment: Self.sessionEnvironment)

        #expect(context.environment["AGTERM_SESSION_ID"] == Self.originSession.uuidString)
        #expect(context.environment["AGTERM_SOCKET"] == "/tmp/origin.sock")
        #expect(context.environment["TERM"] == nil)
        #expect(context.environment[OverlayCapture.codeEnvKey] == nil)
    }
}
