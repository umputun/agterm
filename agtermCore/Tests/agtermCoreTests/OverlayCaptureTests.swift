import Foundation
import Testing
@testable import agtermCore

struct OverlayCaptureTests {
    // a dash or zsh `/bin/sh` started with a dash on argv[0] ran ~/.profile before the overlay command
    @Test(arguments: [nil, "", #"case "$0" in -*) exit 9 ;; esac; exit 7"#] as [String?])
    func surfaceCommandRequiresAPayloadAndUsesANonLoginShell(_ command: String?) async throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-overlay-surface-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = ["--noprofile", "--norc", "-c", "exec -l \(OverlayCapture.surfaceCommand)"]
        var env = ProcessInfo.processInfo.environment
        env[OverlayCapture.cmdEnvKey] = command
        env[OverlayCapture.codeEnvKey] = tmp.path
        proc.environment = env

        proc.standardError = FileHandle.nullDevice
        try proc.run()
        defer { if proc.isRunning { proc.terminate() } }
        let deadline = ContinuousClock.now + .seconds(60)
        while proc.isRunning, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(!proc.isRunning, "overlay shell did not exit")
        guard command?.isEmpty == false else {
            #expect(proc.terminationStatus != 0)
            #expect(!FileManager.default.fileExists(atPath: tmp.path))
            return
        }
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
