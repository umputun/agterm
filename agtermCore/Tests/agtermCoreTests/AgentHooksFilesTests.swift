import Foundation
import Testing
@testable import agtermCore

struct AgentHooksFilesTests {
    private let toolPath = "/opt/agterm/bin/agtermctl"

    private var scripts: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("agterm/Resources/agent-status")
    }

    private func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("agent-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    private func read(_ home: URL, _ relative: String) throws -> String {
        try String(contentsOf: home.appendingPathComponent(relative), encoding: .utf8)
    }

    @Test(arguments: [("2.1.335 (Claude Code)", false), ("2.1.100 (Claude Code)", true), (nil, true)] as [(String?, Bool)])
    func installGatesTheInterruptHookOnClaudeVersion(version: String?, skipped: Bool) throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let files = AgentHooksFiles(source: scripts, home: home, toolPath: toolPath)

        let outcome = try files.install(claudeVersion: version)

        #expect(outcome.interruptSkipped == skipped)
        #expect(!outcome.isWarning)
        #expect(try read(home, ".claude/settings.json").contains("\"Interrupt\"") == !skipped)
        #expect(outcome.claudeText.contains("interrupt hook was not added") == skipped)
        #expect(!outcome.claudeText.contains("\n"))
    }

    @Test func installKeepsWhatTheUserHadAndASecondChangesNothing() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        for agent in [".pi/agent", ".copilot", ".gemini/config"] {
            try FileManager.default.createDirectory(at: home.appendingPathComponent(agent), withIntermediateDirectories: true)
        }
        let own = [".zshrc": "export EDITOR=vim", ".claude/settings.json": #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "mine.sh"}]}]}}"#,
                   ".codex/config.toml": #"model = "mine.sh""#]
        for (name, text) in own {
            let file = home.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        let files = AgentHooksFiles(source: scripts, home: home, toolPath: toolPath)
        _ = try files.install()
        #expect(try read(home, ".zshrc").contains("export EDITOR=vim"))
        #expect(try read(home, ".claude/settings.json").contains("mine.sh"))
        #expect(try read(home, ".codex/config.toml").contains(#"model = "mine.sh""#))
        let written = [".zshrc", ".bashrc", ".claude/settings.json", ".codex/config.toml", ".gemini/config/hooks.json",
                       ".copilot/hooks/\(AgentHooksInstall.Copilot.fileName)", ".pi/agent/extensions/\(AgentHooksInstall.piExtensionName)"]
        let before = try written.map { try read(home, $0) }

        let outcome = try files.install()

        #expect(outcome.codex == .alreadyConfigured)
        #expect(!outcome.isWarning)
        #expect(try written.map { try read(home, $0) } == before)

        try "mine".write(to: home.appendingPathComponent(written[6]), atomically: true, encoding: .utf8)
        #expect(try files.install().pi == .userOwned)
        #expect(try read(home, written[6]) == "mine")
    }

    @Test func anUnreadableShellRCIsLeftAloneAndReported() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let zshrc = home.appendingPathComponent(".zshrc")
        let latin1 = Data("alias caf\u{e9}=ls\n".unicodeScalars.map { UInt8($0.value) })
        try latin1.write(to: zshrc)

        let outcome = try AgentHooksFiles(source: scripts, home: home, toolPath: toolPath).install()

        #expect(try Data(contentsOf: zshrc) == latin1)
        #expect(try read(home, ".bashrc").contains(AgentHooksInstall.rcMarkerBegin))
        #expect(outcome.isWarning)
        #expect(outcome.rcSkipped == [".zshrc"])
        #expect(outcome.rcText.contains("~/.zshrc") && !outcome.rcText.contains("~/.bashrc"))
    }

    @Test func appendingKeepsShellRCMode() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let bashrc = home.appendingPathComponent(".bashrc")
        try "export EDITOR=vim\n".write(to: bashrc, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: bashrc.path)
        let files = AgentHooksFiles(source: scripts, home: home, toolPath: toolPath)

        _ = try files.install()

        #expect(AgentHooksInstall.posixMode(ofFile: bashrc.path)?.intValue == 0o600)
        #expect(try read(home, ".bashrc").contains(files.destination.appendingPathComponent(AgentHooksInstall.integrationRelativePath).path))
    }

    @Test func bakingPreservesWrapperModesAcrossReinstall() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let source = home.appendingPathComponent("resources/agent-status")
        try FileManager.default.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try DirectoryCopy.copy(scripts, to: source)
        let wrappers = [(AgentHooksInstall.wrapperName, 0o700), (AgentHooksInstall.codexWrapperName, 0o750),
                        (AgentHooksInstall.claudeQuestionName, 0o755)]
        for (name, mode) in wrappers {
            try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: mode)], ofItemAtPath: source.appendingPathComponent(name).path)
        }
        let files = AgentHooksFiles(source: source, home: home, toolPath: toolPath)

        for installation in 1...2 {
            _ = try files.install()
            for (name, mode) in wrappers {
                let wrapper = files.destination.appendingPathComponent(name)
                #expect(AgentHooksInstall.posixMode(ofFile: wrapper.path)?.intValue == mode, "Installation \(installation): \(name)")
                #expect(try String(contentsOf: wrapper, encoding: .utf8).contains(toolPath))
            }
        }
    }

    @Test func invalidClaudeSettingsAreLeftAlone() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        try "{ not json".write(to: claude.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)

        let outcome = try AgentHooksFiles(source: scripts, home: home, toolPath: toolPath).install()

        #expect(outcome.settingsSkipped)
        #expect(try read(home, ".claude/settings.json") == "{ not json")
        #expect(outcome.codex == .noCodex)
    }

    @Test func agyHooksAreWrittenThroughALinkedHooksFile() throws {
        let home = try makeHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let fm = FileManager.default
        let config = home.appendingPathComponent(".gemini/config")
        let dotfiles = home.appendingPathComponent("dotfiles")
        try fm.createDirectory(at: config, withIntermediateDirectories: true)
        try fm.createDirectory(at: dotfiles, withIntermediateDirectories: true)
        let target = dotfiles.appendingPathComponent("hooks.json")
        let original = #"{"chat": {"Stop": [{"type": "command", "command": "chat.py agy-hook"}]}}"#
        try original.write(to: target, atomically: true, encoding: .utf8)
        let link = config.appendingPathComponent("hooks.json")
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        let settingsDir = home.appendingPathComponent(".gemini/antigravity-cli")
        try fm.createDirectory(at: settingsDir, withIntermediateDirectories: true)
        let settings = #"{"statusLine": {"type": "command", "command": "~/line.sh"}}"#
        try settings.write(to: settingsDir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        let files = AgentHooksFiles(source: scripts, home: home, toolPath: toolPath)

        let first = try files.install()
        #expect(first.agy == .merged)
        #expect(first.agyStatusLine == .wrapped)
        #expect(try read(home, ".gemini/antigravity-cli/settings.json.bak") == settings)

        #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == target.path)
        let written = try String(contentsOf: target, encoding: .utf8)
        #expect(written.contains("chat.py agy-hook"))
        #expect(written.contains(files.destination.appendingPathComponent(AgentHooksInstall.Agy.wrapperName).path))
        #expect(try read(home, ".gemini/config/hooks.json.bak") == original)
        #expect(fm.isExecutableFile(atPath: files.destination.appendingPathComponent(AgentHooksInstall.Agy.wrapperName).path))

        let second = try files.install()
        #expect(second.agy == .alreadyConfigured)
        #expect(second.agyStatusLine == .alreadyConfigured)
        #expect(try String(contentsOf: target, encoding: .utf8) == written)
    }
}
