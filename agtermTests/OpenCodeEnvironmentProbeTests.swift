import Foundation
import XCTest
import agtermCore
@testable import agterm

@MainActor
final class OpenCodeEnvironmentProbeTests: XCTestCase {
    func testTimeoutBoundsInteractiveShellStartup() async throws {
        let probe = try await timedProbeResult(script: "printf '2.0.12\\n'",
                                               startup: "export CODEX_HOME='/custom/codex'; trap '' TERM\nwhile :; do :; done", timeout: 0.1)
        XCTAssertNil(probe.result)
        XCTAssertLessThan(probe.elapsed, .seconds(2))
    }

    func testExportedCodexHomeIsCapturedFromZshAndBashDespiteStartupNoise() async throws {
        for shell in ["/bin/zsh", "/bin/bash"] {
            let result = try await probeResult(script: "printf '2.0.12\\n'", startup: """
            printf 'startup noise without newline'
            export CODEX_HOME='/custom/codex home'
            """, shell: shell)
            XCTAssertEqual(result?.codexHome, "/custom/codex home")
            XCTAssertEqual(result?.version, .v2)
        }
    }

    private func probe(script: String?, startup: String = "", shell: String = "/bin/zsh", timeout: TimeInterval = 3) async throws -> AgentHooksInstall.OpenCode.Version? {
        try await probeResult(script: script, startup: startup, shell: shell, timeout: timeout)?.version
    }

    private func probeResult(script: String?, startup: String = "", shell: String = "/bin/zsh", timeout: TimeInterval = 3) async throws -> OpenCodeEnvironmentProbe.Result? {
        try await timedProbeResult(script: script, startup: startup, shell: shell, timeout: timeout).result
    }

    private func timedProbeResult(script: String?, startup: String = "", shell: String = "/bin/zsh",
                                  timeout: TimeInterval = 3) async throws -> (result: OpenCodeEnvironmentProbe.Result?, elapsed: Duration) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-probe-\(UUID().uuidString)")
        let inheritedBin = directory.appendingPathComponent("inherited-bin")
        let fm = FileManager.default
        try fm.createDirectory(at: inheritedBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let unavailable = inheritedBin.appendingPathComponent("opencode")
        try "#!/bin/sh\nexit 127\n".write(to: unavailable, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unavailable.path)
        if let script {
            let executable = directory.appendingPathComponent("opencode")
            try ("#!/bin/sh\n" + script + "\n").write(to: executable, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        let rc = "export PATH=\(CommandRestore.shellQuotedLine([directory.path]))\n" + startup + "\n"
        let profile = "export AGTERM_TEST_LOGIN_PROFILE=loaded\n"
        try profile.write(to: directory.appendingPathComponent(".zprofile"), atomically: true, encoding: .utf8)
        try rc.write(to: directory.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        try (profile + rc).write(to: directory.appendingPathComponent(".bash_profile"), atomically: true, encoding: .utf8)
        let fishConfig = directory.appendingPathComponent("fish")
        try fm.createDirectory(at: fishConfig, withIntermediateDirectories: true)
        try ("set -gx PATH \(CommandRestore.shellQuotedLine([directory.path]))\n" + startup + "\n")
            .write(to: fishConfig.appendingPathComponent("config.fish"), atomically: true, encoding: .utf8)
        let environment = [
            "PATH": inheritedBin.path, "HOME": directory.path, "ZDOTDIR": directory.path,
            "XDG_CONFIG_HOME": directory.path, "SHELL": shell, "AGTERM_SESSION_ID": "not-a-live-session",
        ]
        return await Task.detached {
            let clock = ContinuousClock()
            let start = clock.now
            let result = await OpenCodeEnvironmentProbe.detect(environment: environment, timeout: timeout)
            return (result, clock.now - start)
        }.value
    }
}
