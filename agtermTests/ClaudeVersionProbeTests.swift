import Foundation
import XCTest
import agtermCore
@testable import agterm

@MainActor
final class ClaudeVersionProbeTests: XCTestCase {
    func testVersionComesFromTheLoginShellPathWithoutOpenCode() async throws {
        let output = try await probe(claude: "[ \"$1\" = --version ] || exit 2\nprintf '2.1.335 (Claude Code)\\n'",
                                     startup: "printf 'startup noise\\n'")
        XCTAssertEqual(output, "2.1.335 (Claude Code)\n")
    }

    func testFailingCommandReadsAsUnknownEvenWithOutput() async throws {
        let output = try await probe(claude: "printf '2.1.335 (Claude Code)\\n'; exit 1")
        XCTAssertNil(output)
    }

    func testMissingCommandReadsAsUnknown() async throws {
        let output = try await probe(claude: nil)
        XCTAssertNil(output)
    }

    func testTimeoutKillsAHungCommand() async throws {
        let probe = try await timedProbe(claude: "trap '' TERM\nwhile :; do :; done", timeout: 0.1)
        XCTAssertNil(probe.output)
        XCTAssertLessThan(probe.elapsed, .seconds(2))
    }

    private func probe(claude script: String?, startup: String = "", timeout: TimeInterval = 3) async throws -> String? {
        try await timedProbe(claude: script, startup: startup, timeout: timeout).output
    }

    private func timedProbe(claude script: String?, startup: String = "",
                            timeout: TimeInterval = 3) async throws -> (output: String?, elapsed: Duration) {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("claude-probe-\(UUID().uuidString)")
        let inheritedBin = directory.appendingPathComponent("inherited-bin")
        try fm.createDirectory(at: inheritedBin, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: directory) }
        if let script {
            let executable = directory.appendingPathComponent("claude")
            try ("#!/bin/sh\n" + script + "\n").write(to: executable, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        let rc = "export PATH=\(CommandRestore.shellQuotedLine([directory.path]))\n" + startup + "\n"
        try rc.write(to: directory.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        let environment = ["PATH": inheritedBin.path, "HOME": directory.path, "ZDOTDIR": directory.path, "SHELL": "/bin/zsh"]
        return await Task.detached {
            let clock = ContinuousClock()
            let start = clock.now
            let output = await ClaudeVersionProbe.detect(environment: environment, timeout: timeout)
            return (output, clock.now - start)
        }.value
    }
}
