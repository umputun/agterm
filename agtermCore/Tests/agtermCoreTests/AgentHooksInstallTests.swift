import Foundation
import Testing
@testable import agtermCore

struct AgentHooksInstallTests {
    private let scriptDir = "/Users/me/.config/agterm/agent-status"

    private func object(_ json: String) -> [String: Any] {
        let data = json.data(using: .utf8)!
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }

    private func events(_ json: String) -> [String: [[String: Any]]] {
        let hooks = object(json)["hooks"] as? [String: Any] ?? [:]
        var out: [String: [[String: Any]]] = [:]
        for (event, value) in hooks {
            out[event] = value as? [[String: Any]] ?? []
        }
        return out
    }

    private func command(_ entry: [String: Any]) -> String? {
        (entry["hooks"] as? [[String: Any]])?.first?["command"] as? String
    }

    @Test func mergePreservesUnrelatedHooksAndKeys() throws {
        let existing = """
        {
          "model": "opus",
          "hooks": {
            "UserPromptSubmit": [
              {"hooks": [{"type": "command", "command": "/usr/bin/other-hook.sh"}]}
            ],
            "PreToolUse": [
              {"matcher": "Bash", "hooks": [{"type": "command", "command": "/usr/bin/guard.sh"}]}
            ]
          }
        }
        """
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: existing, scriptDir: scriptDir)
        #expect(result.changed)
        let root = object(result.json)
        #expect(root["model"] as? String == "opus")
        let evts = events(result.json)
        #expect(evts["PreToolUse"]?.count == 2)
        #expect(command(evts["PreToolUse"]![0]) == "/usr/bin/guard.sh")
        #expect(evts["UserPromptSubmit"]?.count == 2)
        let commands = evts["UserPromptSubmit"]!.compactMap { command($0) }
        #expect(commands.contains("/usr/bin/other-hook.sh"))
        #expect(commands.contains { $0.hasSuffix("claude-status.sh' active --blink") })
        #expect(evts["PostToolUse"]?.count == 1)
        #expect(evts["Stop"]?.count == 1)
        #expect(evts["Notification"]?.count == 1)
        #expect(evts["PermissionRequest"]?.count == 1)
    }

    // settings.json exactly as an install BEFORE the Claude adapter left it: four entries invoking the
    // generic wrapper directly.
    private func legacySettings(extraUserHook: String? = nil) -> String {
        let wrapper = AgentHooksInstall.wrapperPath(scriptDir: scriptDir)
        var userHook = ""
        if let extraUserHook {
            userHook = """
            ,
                  {"hooks": [{"type": "command", "command": "\(extraUserHook)"}]}
            """
        }
        return """
        {
          "hooks": {
            "UserPromptSubmit": [
              {"hooks": [{"type": "command", "command": "'\(wrapper)' active --blink"}]}\(userHook)
            ],
            "PostToolUse": [
              {"hooks": [{"type": "command", "command": "'\(wrapper)' active --blink"}]}
            ],
            "Stop": [
              {"hooks": [{"type": "command", "command": "'\(wrapper)' completed --auto-reset"}]}
            ],
            "Notification": [
              {"matcher": "permission_prompt", "hooks": [{"type": "command", "command": "'\(wrapper)' blocked"}]}
            ]
          }
        }
        """
    }

    @Test func mergeMigratesEarlierInstallOntoTheAdapter() throws {
        // the guard has to reach an EXISTING install: without the migration the merge would skip all four
        // events as already-installed and leave them pointing at the unguarded wrapper forever
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: legacySettings(), scriptDir: scriptDir)
        #expect(result.changed)
        let evts = events(result.json)
        let adapter = AgentHooksInstall.claudeWrapperPath(scriptDir: scriptDir)
        #expect(evts["UserPromptSubmit"]?.count == 1)
        #expect(evts["PostToolUse"]?.count == 1)
        #expect(evts["Stop"]?.count == 1)
        #expect(evts["Notification"]?.count == 1)
        #expect(command(evts["UserPromptSubmit"]![0]) == "'\(adapter)' active --blink")
        #expect(command(evts["PostToolUse"]![0]) == "'\(adapter)' active --blink")
        #expect(command(evts["Stop"]![0]) == "'\(adapter)' completed --auto-reset")
        #expect(command(evts["Notification"]![0]) == "'\(adapter)' blocked")
        // an install that old never wrote PermissionRequest, so there is nothing to migrate and it is added
        #expect(evts["PermissionRequest"]?.count == 1)
        #expect(command(evts["PermissionRequest"]?.first ?? [:]) == "'\(adapter)' blocked")
        // rewritten in place: the matcher and the entry's other keys are untouched
        #expect(evts["Notification"]![0]["matcher"] as? String == "permission_prompt")
        #expect((evts["Stop"]![0]["hooks"] as? [[String: Any]])?.first?["type"] as? String == "command")
        // migrated, not appended alongside a fresh set
        #expect(!result.json.contains(AgentHooksInstall.wrapperPath(scriptDir: scriptDir) + "'"))
    }

    @Test func mergeMigrationLeavesCustomizedEntryAlone() throws {
        // one hand-edited entry (an appended flag) plus one entry still in generated form: byte-exactness is
        // the whole safety property, so the edited one must come back identical
        let wrapper = AgentHooksInstall.wrapperPath(scriptDir: scriptDir)
        let customized = "'\(wrapper)' active --blink --pane right"
        let existing = """
        {
          "hooks": {
            "UserPromptSubmit": [
              {"hooks": [{"type": "command", "command": "\(customized)"}]}
            ],
            "Stop": [
              {"hooks": [{"type": "command", "command": "'\(wrapper)' completed --auto-reset"}]}
            ]
          }
        }
        """
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: existing, scriptDir: scriptDir)
        #expect(result.changed)
        let evts = events(result.json)
        let adapter = AgentHooksInstall.claudeWrapperPath(scriptDir: scriptDir)
        // the customized entry survives byte-identical AND still counts as installed, so no stock entry is
        // added beside it: two entries would both fire and post the row twice
        #expect(evts["UserPromptSubmit"]?.count == 1)
        #expect(evts["UserPromptSubmit"]!.compactMap { command($0) } == [customized])
        // the entry that WAS in generated form migrated in place rather than gaining a duplicate
        #expect(evts["Stop"]?.count == 1)
        #expect(command(evts["Stop"]![0]) == "'\(adapter)' completed --auto-reset")
    }

    @Test func mergeRefusesWrongShapedEventValue() {
        for malformed in [#"{"hooks": {"Stop": "nope"}}"#,
                          #"{"hooks": {"Interrupt": "nope"}}"#,
                          #"{"hooks": {"Stop": [1, 2]}}"#,
                          #"{"hooks": {"Stop": {"command": "x"}}}"#] {
            #expect(throws: AgentHooksInstall.MergeError.self) {
                try AgentHooksInstall.mergeClaudeSettings(existing: malformed, scriptDir: scriptDir, writesInterrupt: true)
            }
        }
    }

    private func timeout(_ entry: [String: Any]) -> Int? {
        (entry["hooks"] as? [[String: Any]])?.first?["timeout"] as? Int
    }

    private func expectedTimeout(_ event: String) -> Int {
        event == "PreToolUse" ? AgentHooksInstall.questionHookTimeout : AgentHooksInstall.statusHookTimeout
    }

    private func untimedAdapterSettings(stopExtra: String = "") -> String {
        let adapter = AgentHooksInstall.claudeWrapperPath(scriptDir: scriptDir)
        return """
        {
          "hooks": {
            "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "'\(adapter)' active --blink"}]}],
            "PostToolUse": [{"hooks": [{"type": "command", "command": "'\(adapter)' active --blink"}]}],
            "Stop": [{"hooks": [{"type": "command", "command": "'\(adapter)' completed --auto-reset"\(stopExtra)}]}],
            "PermissionRequest": [{"hooks": [{"type": "command", "command": "'\(adapter)' blocked"}]}],
            "Notification": [{"matcher": "permission_prompt", "hooks": [{"type": "command", "command": "'\(adapter)' blocked"}]}]
          }
        }
        """
    }

    @Test func mergeAddsTheTimeoutToAnInstallThatPredatesIt() throws {
        let first = try AgentHooksInstall.mergeClaudeSettings(existing: untimedAdapterSettings(), scriptDir: scriptDir)
        #expect(first.changed)
        let evts = events(first.json)
        #expect(evts.values.allSatisfy { $0.count == 1 }, "the timeout is added in place, not as a second entry")
        for (event, entries) in evts {
            #expect(entries.map(timeout) == [expectedTimeout(event)], "\(event)")
        }
        #expect(evts["Notification"]?.first?["matcher"] as? String == "permission_prompt")

        let second = try AgentHooksInstall.mergeClaudeSettings(existing: first.json, scriptDir: scriptDir)
        #expect(!second.changed)
    }

    @Test func codexHooksBlockBoundsEveryHook() {
        let block = AgentHooksInstall.codexHooksBlock(scriptDir: scriptDir)
        let lines = block.components(separatedBy: "\n")
        #expect(lines.filter { $0 == "timeout = \(AgentHooksInstall.statusHookTimeout)" }.count == 6)
        #expect(lines.filter { $0.hasPrefix("command = ") }.count == 6)
    }

    private func mergedContents(_ outcome: AgentHooksInstall.CodexMergeOutcome) -> String {
        guard case .merged(let contents) = outcome else {
            Issue.record("expected .merged, got \(outcome)")
            return ""
        }
        return contents
    }

    @Test func mergeCodexConfigUpgradesManagedHooksAndPreservesCodexTables() {
        let legacyWrapper = AgentHooksInstall.wrapperPath(scriptDir: scriptDir)
        let existing = """
        model = "gpt-5"

        \(AgentHooksInstall.rcMarkerBegin)
        [[hooks.SessionStart]]
        [[hooks.SessionStart.hooks]]
        type = "command"
        command = "'\(legacyWrapper)' idle"

        [[hooks.PermissionRequest]]
        [[hooks.PermissionRequest.hooks]]
        type = "command"
        command = "'\(legacyWrapper)' blocked"

        [mcp_servers.docs]
        command = "docs-server"

        [hooks.state]

        [hooks.state."/Users/me/.codex/config.toml:session_start:0:0"]
        trusted_hash = "sha256:stale-but-preserved"
        \(AgentHooksInstall.rcMarkerEnd)
        """
        let contents = mergedContents(AgentHooksInstall.mergeCodexConfig(existing: existing, scriptDir: scriptDir))
        let hook = scriptDir + "/agterm-codex-status.sh"
        for action in ["session-start", "user-prompt-submit", "pre-tool-use", "post-tool-use", "permission-request", "stop"] {
            #expect(contents.contains("'\(hook)' \(action)"))
        }
        #expect(!contents.contains("'\(legacyWrapper)' blocked"))
        #expect(contents.contains("[mcp_servers.docs]\ncommand = \"docs-server\"\n"))
        #expect(contents.contains("trusted_hash = \"sha256:stale-but-preserved\""))
        #expect(contents.components(separatedBy: AgentHooksInstall.rcMarkerBegin).count - 1 == 1)
        #expect(AgentHooksInstall.mergeCodexConfig(existing: contents, scriptDir: scriptDir) == .unchanged)
    }

    @Test func appendShellRCAddsLineAndMarkersOnce() {
        let result = AgentHooksInstall.appendShellRC(existing: "export FOO=1\n", scriptDir: scriptDir)
        #expect(result.changed)
        #expect(result.contents.contains(AgentHooksInstall.rcMarkerBegin))
        #expect(result.contents.contains(AgentHooksInstall.rcMarkerEnd))
        #expect(result.contents.contains("source '\(scriptDir)/shell/integration.sh'"))
        #expect(result.contents.hasPrefix("export FOO=1\n"))
    }

    @Test func agyStatusLineWrapsTheUsersCommandOnce() throws {
        let user = #"~/.gemini/config/statusline.sh | sed 's/a/b/'"#
        let existing = #"{"model": "neon", "statusLine": {"type": "command", "command": "\#(user)", "padding": 1}}"#
        guard case .wrapped(let wrapped) = AgentHooksInstall.Agy.mergeStatusLine(existing: existing, scriptDir: scriptDir) else {
            Issue.record("expected the user's command to be wrapped")
            return
        }
        let line = try #require(object(wrapped)["statusLine"] as? [String: Any])
        let command = try #require(line["command"] as? String)
        #expect(AgentHooksInstall.Agy.wrappedOriginal(command) == user)
        #expect(line["padding"] as? Int == 1)
        #expect(object(wrapped)["model"] as? String == "neon")
        #expect(AgentHooksInstall.Agy.mergeStatusLine(existing: wrapped, scriptDir: scriptDir) == .unchanged)

        guard case .merged(let moved) = AgentHooksInstall.Agy.mergeStatusLine(existing: wrapped, scriptDir: "/opt/agent-status") else {
            Issue.record("expected the moved adapter to be regenerated")
            return
        }
        let movedLine = try #require(object(moved)["statusLine"] as? [String: Any])
        let movedCommand = try #require(movedLine["command"] as? String)
        #expect(movedCommand.hasPrefix("'/opt/agent-status/"))
        #expect(AgentHooksInstall.Agy.wrappedOriginal(movedCommand) == user)

        let edited = #"{"statusLine": {"command": "\"$HOME/agterm-agy-status.sh\" statusline 'x'"}}"#
        #expect(AgentHooksInstall.Agy.mergeStatusLine(existing: edited, scriptDir: scriptDir) == .userOwned)
        let disabled = #"{"statusLine": {"command": "~/line.sh", "enabled": false}}"#
        #expect(AgentHooksInstall.Agy.mergeStatusLine(existing: disabled, scriptDir: scriptDir) == .userOwned)
    }
}
