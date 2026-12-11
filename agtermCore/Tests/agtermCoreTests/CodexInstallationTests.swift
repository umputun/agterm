import Foundation
import Testing
@testable import agtermCore

struct CodexInstallationTests {
    private let directory: URL
    private var home: URL { directory.appendingPathComponent("home") }
    private var custom: URL { directory.appendingPathComponent("custom codex") }
    private var defaultCodex: URL { home.appendingPathComponent(".codex") }
    private var source: URL { directory.appendingPathComponent("source") }
    private var scripts: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("agterm/Resources/agent-status")
    }

    private func installHooks(codexHome: URL?) throws -> AgentHooksFiles.CodexResult {
        try AgentHooksFiles(source: scripts, home: home, toolPath: nil, codexHome: codexHome).install().codex
    }

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("codex-install-\(UUID().uuidString)")
        for folder in [home, custom, defaultCodex, source] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try "\(SkillInstall.marker)\nbundled skill".write(to: source.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        try "default config".write(to: defaultCodex.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    }

    @Test func customHooksMergeBacksUpPreservesPermissionsAndIsIdempotent() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = custom.appendingPathComponent("config.toml")
        let original = "model = \"test\"\n"
        try original.write(to: config, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        #expect(try installHooks(codexHome: custom) == .merged)
        let backup = URL(fileURLWithPath: AgentHooksInstall.backupPath(for: config.path))
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        #expect(AgentHooksInstall.posixMode(ofFile: config.path)?.intValue == 0o600)
        #expect(AgentHooksInstall.posixMode(ofFile: backup.path)?.intValue == 0o600)
        let merged = try String(contentsOf: config, encoding: .utf8)
        #expect(merged.contains(AgentHooksFiles.destination(home: home).path))
        #expect(merged.contains(original))
        #expect(try installHooks(codexHome: custom) == .alreadyConfigured)
        #expect(try String(contentsOf: backup, encoding: .utf8) == original)
        #expect(try String(contentsOf: config, encoding: .utf8) == merged)
        try assertDefaultUntouched()
    }

    @Test func customHooksPreserveSymlinkAndForeignOrUnreadableConfig() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let config = custom.appendingPathComponent("config.toml")
        let target = directory.appendingPathComponent("linked.toml")
        try "model = \"test\"\n".write(to: target, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: config, withDestinationURL: target)
        #expect(try installHooks(codexHome: custom) == .merged)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: config.path) == target.path)
        for (contents, expected) in [("[[hooks.Stop]]\ncommand = \"mine\"\n", AgentHooksFiles.CodexResult.hooksExist),
                                     ("invalid = [", .unparseable)] {
            try contents.write(to: target, atomically: true, encoding: .utf8)
            #expect(try installHooks(codexHome: custom) == expected)
            #expect(try String(contentsOf: target, encoding: .utf8) == contents)
        }
        try Data([0xff]).write(to: target)
        #expect(try installHooks(codexHome: custom) == .unreadable)
        #expect(try Data(contentsOf: target) == Data([0xff]))
        try assertDefaultUntouched()
    }

    private func assertDefaultUntouched() throws {
        #expect(try String(contentsOf: defaultCodex.appendingPathComponent("config.toml"), encoding: .utf8) == "default config")
        #expect(!FileManager.default.fileExists(atPath: defaultCodex.appendingPathComponent("config.toml.bak").path))
        #expect(!FileManager.default.fileExists(atPath: defaultCodex.appendingPathComponent("skills").path))
    }
}
