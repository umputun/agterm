import AppKit
import XCTest
import agtermCore
@testable import agterm

/// NSAlert sizes itself to fit `informativeText`, with no scroll and no height cap, so any text long enough
/// pushes the buttons off the bottom of the screen. Issue #430: the Codex manual-merge cases embedded the
/// whole 29-line hooks block and did exactly that.
@MainActor
final class AgentHooksInstallerTests: XCTestCase {
    func testCapturedCodexRootControlsBothConfigMergeAndAlertText() throws {
        let fm = FileManager.default
        let directory = fm.temporaryDirectory.appendingPathComponent("hooks-report-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: directory) }
        let home = directory.appendingPathComponent("home")
        let defaultRoot = home.appendingPathComponent(".codex")
        let custom = directory.appendingPathComponent("custom codex")
        let defaultConfig = defaultRoot.appendingPathComponent("config.toml")
        let original = "model = \"default\"\n"
        try fm.createDirectory(at: defaultRoot, withIntermediateDirectories: true)
        try original.write(to: defaultConfig, atomically: true, encoding: .utf8)
        let probe = OpenCodeEnvironmentProbe.Result(version: .v1, v2ConfigurationDirectory: nil, codexHome: custom.path,
                                                    copilotHome: nil)

        for rootExists in [false, true] {
            if rootExists { try fm.createDirectory(at: custom, withIntermediateDirectories: true) }
            let report = try AgentHooksInstaller.install(probe: probe, claudeVersion: "2.1.335 (Claude Code)", home: home)

            XCTAssertFalse(report.isWarning)
            XCTAssertNil(report.docs)
            let config = custom.appendingPathComponent("config.toml")
            if rootExists {
                let contents = try String(contentsOf: config, encoding: .utf8)
                XCTAssertTrue(contents.contains("[[hooks.SessionStart]]"))
                XCTAssertTrue(contents.contains(AgentHooksFiles.destination(home: home).path))
                XCTAssertTrue(report.text.contains("Codex lifecycle hooks merged into \(config.path)"))
            } else {
                XCTAssertFalse(fm.fileExists(atPath: custom.path))
                XCTAssertTrue(report.text.contains("No \(custom.path) found (your CODEX_HOME), so Codex hooks were skipped. "
                    + "Mount or create it, or fix CODEX_HOME, then run this again."))
            }
            XCTAssertEqual(try String(contentsOf: defaultConfig, encoding: .utf8), original)
            XCTAssertFalse(fm.fileExists(atPath: defaultConfig.path + ".bak"))
            XCTAssertFalse(report.text.contains("~/.codex"))
        }
    }
}
