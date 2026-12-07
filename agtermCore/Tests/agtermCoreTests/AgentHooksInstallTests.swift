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

    @Test func mergeWhenAbsentAddsTheQuestionHook() throws {
        let evts = events(try AgentHooksInstall.mergeClaudeSettings(existing: nil, scriptDir: scriptDir).json)
        let entry = try #require(evts["PreToolUse"]?.first)
        #expect(evts["PreToolUse"]?.count == 1)
        #expect(entry["matcher"] as? String == "AskUserQuestion")
        #expect(command(entry) == "'\(scriptDir)/\(AgentHooksInstall.claudeQuestionName)'")
        #expect((entry["hooks"] as? [[String: Any]])?.first?["timeout"] as? Int == AgentHooksInstall.questionHookTimeout)
    }

    @Test func mergeAddsTheQuestionHookToAnInstallThatPredatesIt() throws {
        var root = object(try AgentHooksInstall.mergeClaudeSettings(existing: nil, scriptDir: scriptDir).json)
        var hooks = try #require(root["hooks"] as? [String: Any])
        hooks["PreToolUse"] = nil
        root["hooks"] = hooks
        let existing = String(decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)

        let result = try AgentHooksInstall.mergeClaudeSettings(existing: existing, scriptDir: scriptDir)

        #expect(result.changed)
        #expect(events(result.json)["PreToolUse"]?.count == 1)
        #expect(events(result.json)["Stop"]?.count == 1)
    }

    @Test func mergeKeepsAUsersEditedQuestionHookAndOtherQuestionHooks() throws {
        let edited = "FOO=1 '\(scriptDir)/\(AgentHooksInstall.claudeQuestionName)'"
        let existing = """
        {"hooks": {"PreToolUse": [
          {"matcher": "AskUserQuestion", "hooks": [{"type": "command", "command": "\(edited)", "timeout": 60}]},
          {"matcher": "AskUserQuestion", "hooks": [{"type": "command", "command": "/usr/bin/mine.sh"}]}
        ]}}
        """
        let evts = events(try AgentHooksInstall.mergeClaudeSettings(existing: existing, scriptDir: scriptDir).json)
        #expect(evts["PreToolUse"]?.compactMap { command($0) } == [edited, "/usr/bin/mine.sh"])
        #expect((evts["PreToolUse"]?.first?["hooks"] as? [[String: Any]])?.first?["timeout"] as? Int == 60)
    }

    @Test func aPreToolUseOfAnotherShapeIsNotOverwritten() {
        #expect(throws: AgentHooksInstall.MergeError.malformedExistingSettings) {
            try AgentHooksInstall.mergeClaudeSettings(existing: #"{"hooks": {"PreToolUse": {"a": 1}}}"#, scriptDir: scriptDir)
        }
    }

    @Test func mergeWhenAbsentAddsEveryHook() throws {
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: nil, scriptDir: scriptDir, writesInterrupt: true)
        #expect(result.changed)
        let evts = events(result.json)
        #expect(evts.count == 7)
        #expect(evts["PreToolUse"]?.count == 1)
        #expect(evts["UserPromptSubmit"]?.count == 1)
        #expect(evts["PostToolUse"]?.count == 1)
        #expect(evts["Stop"]?.count == 1)
        #expect(evts["Interrupt"]?.count == 1)
        #expect(evts["Notification"]?.count == 1)
        #expect(evts["PermissionRequest"]?.count == 1)
        // the entries invoke the Claude adapter, which guards on ownership and forwards to the wrapper
        let adapter = AgentHooksInstall.claudeWrapperPath(scriptDir: scriptDir)
        #expect(command(evts["UserPromptSubmit"]![0]) == "'\(adapter)' active --blink")
        // PostToolUse re-asserts active after every tool, clearing a lingering blocked on resume
        #expect(command(evts["PostToolUse"]![0]) == "'\(adapter)' active --blink")
        // only the Stop hook passes --auto-reset (clear-on-visit); active/blocked stay keep-state
        #expect(command(evts["Stop"]![0]) == "'\(adapter)' completed --auto-reset")
        #expect(command(evts["Interrupt"]?.first ?? [:]) == "'\(adapter)' idle")
        #expect(command(evts["Notification"]![0]) == "'\(adapter)' blocked")
        #expect(command(evts["PermissionRequest"]?.first ?? [:]) == "'\(adapter)' blocked")
        #expect(command(evts["UserPromptSubmit"]![0])?.contains("--auto-reset") == false)
        #expect(command(evts["Notification"]![0])?.contains("--auto-reset") == false)
        #expect(evts["Notification"]![0]["matcher"] as? String == "permission_prompt")
        // unmatched, so it covers every tool that asks, where a tool-name matcher would narrow it
        #expect(evts["PermissionRequest"]?.first?["matcher"] == nil)
        #expect(evts["Interrupt"]?.first?["matcher"] == nil)
        #expect(evts["UserPromptSubmit"]![0]["matcher"] == nil)
        #expect(evts["PostToolUse"]![0]["matcher"] == nil)
    }

    @Test func mergeWhenPresentIsNoOp() throws {
        let first = try AgentHooksInstall.mergeClaudeSettings(existing: nil, scriptDir: scriptDir)
        let second = try AgentHooksInstall.mergeClaudeSettings(existing: first.json, scriptDir: scriptDir)
        #expect(!second.changed)
        #expect(second.json == first.json)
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

    @Test func mergeRemergePreservesUnrelatedAndStaysNoOp() throws {
        let existing = """
        {"hooks": {"UserPromptSubmit": [{"hooks": [{"type": "command", "command": "/usr/bin/other.sh"}]}]}}
        """
        let first = try AgentHooksInstall.mergeClaudeSettings(existing: existing, scriptDir: scriptDir)
        let second = try AgentHooksInstall.mergeClaudeSettings(existing: first.json, scriptDir: scriptDir)
        #expect(!second.changed)
        let commands = events(second.json)["UserPromptSubmit"]!.compactMap { command($0) }
        #expect(commands.contains("/usr/bin/other.sh"))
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

    @Test func mergeAddsPermissionRequestToFourEventInstall() throws {
        let adapter = AgentHooksInstall.claudeWrapperPath(scriptDir: scriptDir)
        let existing = """
        {
          "hooks": {
            "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "'\(adapter)' active --blink"}]}],
            "PostToolUse": [{"hooks": [{"type": "command", "command": "'\(adapter)' active --blink"}]}],
            "Stop": [{"hooks": [{"type": "command", "command": "'\(adapter)' completed --auto-reset"}]}],
            "Notification": [
              {"matcher": "permission_prompt", "hooks": [{"type": "command", "command": "'\(adapter)' blocked"}]}
            ]
          }
        }
        """
        let first = try AgentHooksInstall.mergeClaudeSettings(existing: existing, scriptDir: scriptDir, writesInterrupt: true)
        #expect(first.changed)
        let evts = events(first.json)
        #expect(evts.count == 7)
        for event in ["UserPromptSubmit", "PostToolUse", "Stop", "Interrupt", "Notification", "PermissionRequest", "PreToolUse"] {
            #expect(evts[event]?.count == 1)
        }
        #expect(command(evts["PermissionRequest"]?.first ?? [:]) == "'\(adapter)' blocked")
        #expect(evts["Notification"]?.first?["matcher"] as? String == "permission_prompt")
        let second = try AgentHooksInstall.mergeClaudeSettings(existing: first.json, scriptDir: scriptDir, writesInterrupt: true)
        #expect(!second.changed)
        #expect(second.json == first.json)
    }

    @Test func mergeAddsInterruptToFiveEventInstall() throws {
        let adapter = AgentHooksInstall.claudeWrapperPath(scriptDir: scriptDir)
        let limit = AgentHooksInstall.statusHookTimeout
        let existing = """
        {
          "hooks": {
            "UserPromptSubmit": [{"hooks": [{"type": "command", "command": "'\(adapter)' active --blink", "timeout": \(limit)}]}],
            "PostToolUse": [{"hooks": [{"type": "command", "command": "'\(adapter)' active --blink", "timeout": \(limit)}]}],
            "Stop": [{"hooks": [{"type": "command", "command": "'\(adapter)' completed --auto-reset", "timeout": \(limit)}]}],
            "PermissionRequest": [{"hooks": [{"type": "command", "command": "'\(adapter)' blocked", "timeout": \(limit)}]}],
            "Notification": [
              {"matcher": "permission_prompt", "hooks": [{"type": "command", "command": "'\(adapter)' blocked", "timeout": \(limit)}]}
            ]
          }
        }
        """
        let first = try AgentHooksInstall.mergeClaudeSettings(existing: existing, scriptDir: scriptDir, writesInterrupt: true)
        #expect(first.changed)
        let evts = events(first.json)
        #expect(evts.count == 7)
        for event in ["UserPromptSubmit", "PostToolUse", "Stop", "Interrupt", "Notification", "PermissionRequest", "PreToolUse"] {
            #expect(evts[event]?.count == 1, "\(event)")
        }
        #expect(command(evts["Interrupt"]?.first ?? [:]) == "'\(adapter)' idle")
        #expect(timeout(evts["Interrupt"]?.first ?? [:]) == limit)
        let second = try AgentHooksInstall.mergeClaudeSettings(existing: first.json, scriptDir: scriptDir, writesInterrupt: true)
        #expect(!second.changed)
        #expect(second.json == first.json)
    }

    @Test func mergeWithoutInterruptNeitherAddsNorManagesIt() throws {
        let adapter = AgentHooksInstall.claudeWrapperPath(scriptDir: scriptDir)
        let fresh = try AgentHooksInstall.mergeClaudeSettings(existing: nil, scriptDir: scriptDir)
        #expect(events(fresh.json).count == 6)
        #expect(events(fresh.json)["Interrupt"] == nil)

        let untimed = #"{"hooks": {"Interrupt": [{"hooks": [{"type": "command", "command": "'\#(adapter)' idle"}]}]}}"#
        let merged = try AgentHooksInstall.mergeClaudeSettings(existing: untimed, scriptDir: scriptDir)
        #expect(events(merged.json).count == 7)
        #expect(timeout(events(merged.json)["Interrupt"]?.first ?? [:]) == nil)
        #expect(try !AgentHooksInstall.mergeClaudeSettings(existing: merged.json, scriptDir: scriptDir).changed)

        let wrongShape = try AgentHooksInstall.mergeClaudeSettings(existing: #"{"hooks": {"Interrupt": "nope"}}"#, scriptDir: scriptDir)
        let hooks = (try JSONSerialization.jsonObject(with: Data(wrongShape.json.utf8)) as? [String: Any])?["hooks"] as? [String: Any]
        #expect(hooks?["Interrupt"] as? String == "nope")
    }

    @Test(arguments: [("2.1.335 (Claude Code)", true), ("2.1.101 (Claude Code)", true), ("2.1.101\n", true), ("3.0.0", true),
                      ("2.1.100 (Claude Code)", false), ("1.9.999", false), ("v2.1.335", false), ("2.1", false), ("", false),
                      ("warning\n2.1.335", false)])
    func claudeVersionGate(output: String, reads: Bool) {
        #expect(AgentHooksInstall.claudeReadsUnknownHookEvents(versionOutput: output) == reads)
    }

    @Test func claudeVersionGateRefusesAMissingVersion() {
        #expect(!AgentHooksInstall.claudeReadsUnknownHookEvents(versionOutput: nil))
    }

    @Test(arguments: [("adapter", true), ("wrapper", true), ("/usr/local/bin/notify", false), ("none", false), ("wrong shape", false),
                      ("not json", false)])
    func settingsHoldInterruptOnlyForAnEntryRunningOurHooks(entry: String, holds: Bool) {
        let scriptDir = "/home/u/.config/agterm/agent-status"
        let command: (String) -> String = { #"{"hooks": {"Interrupt": [{"hooks": [{"type": "command", "command": "\#($0) idle"}]}]}}"# }
        let json = switch entry {
        case "adapter": command(AgentHooksInstall.claudeWrapperPath(scriptDir: scriptDir))
        case "wrapper": command(AgentHooksInstall.wrapperPath(scriptDir: scriptDir))
        case "none": #"{"hooks": {"Stop": []}}"#
        case "wrong shape": #"{"hooks": {"Interrupt": "nope"}}"#
        case "not json": "not json"
        default: command(entry)
        }
        #expect(AgentHooksInstall.claudeSettingsHoldInterrupt(json, scriptDir: scriptDir) == holds)
    }

    @Test func mergeMigratesPreBlinkPromptEntry() throws {
        // installs between 17c8a914 and a9e678d9 wrote `active` for UserPromptSubmit — source builds only,
        // no tag carries the bare form. A byte-exact match against only the current `active --blink` left
        // that entry on the unguarded wrapper while entryUsesWrapper reported the event installed, so
        // nothing ever said the hook was unguarded. The historical form migrates like the current one:
        // onto the adapter AND the current state.
        let wrapper = AgentHooksInstall.wrapperPath(scriptDir: scriptDir)
        let existing = """
        {
          "hooks": {
            "UserPromptSubmit": [
              {"hooks": [{"type": "command", "command": "'\(wrapper)' active"}]}
            ]
          }
        }
        """
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: existing, scriptDir: scriptDir)
        #expect(result.changed)
        let evts = events(result.json)
        let adapter = AgentHooksInstall.claudeWrapperPath(scriptDir: scriptDir)
        #expect(evts["UserPromptSubmit"]?.count == 1)
        #expect(command(evts["UserPromptSubmit"]![0]) == "'\(adapter)' active --blink")
    }

    @Test func mergeMigrationIsIdempotent() throws {
        let first = try AgentHooksInstall.mergeClaudeSettings(existing: legacySettings(), scriptDir: scriptDir)
        let second = try AgentHooksInstall.mergeClaudeSettings(existing: first.json, scriptDir: scriptDir)
        #expect(!second.changed)
        #expect(second.json == first.json)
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

    @Test func mergeMigrationLeavesUserHookNamingTheWrapperAlone() throws {
        // a user's own hook that merely mentions the wrapper path is not something the installer wrote
        let wrapper = AgentHooksInstall.wrapperPath(scriptDir: scriptDir)
        let userHook = "my-notifier.sh && '\(wrapper)' active --blink"
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: legacySettings(extraUserHook: userHook),
                                                               scriptDir: scriptDir)
        #expect(result.changed)
        let prompts = events(result.json)["UserPromptSubmit"]!.compactMap { command($0) }
        #expect(prompts.contains(userHook))
        // only the generated sibling moved onto the adapter
        #expect(prompts.contains("'\(AgentHooksInstall.claudeWrapperPath(scriptDir: scriptDir))' active --blink"))
        #expect(prompts.count == 2)
    }

    @Test func mergeRefusesMalformedExisting() {
        // refusing leaves the user's hand-maintained settings.json untouched
        #expect(throws: AgentHooksInstall.MergeError.self) {
            try AgentHooksInstall.mergeClaudeSettings(existing: "{ this is not json", scriptDir: scriptDir)
        }
        #expect(throws: AgentHooksInstall.MergeError.self) {
            try AgentHooksInstall.mergeClaudeSettings(existing: "[1, 2, 3]", scriptDir: scriptDir)
        }
    }

    @Test func mergeRefusesWrongShapedHooksValue() {
        // `as? ... ?? [:]` treated a wrong-typed value as absent and wrote over it, so the merge deleted the
        // very key it could not read; the .bak made that recoverable, not safe
        #expect(throws: AgentHooksInstall.MergeError.self) {
            try AgentHooksInstall.mergeClaudeSettings(existing: #"{"hooks": "nope"}"#, scriptDir: scriptDir)
        }
        #expect(throws: AgentHooksInstall.MergeError.self) {
            try AgentHooksInstall.mergeClaudeSettings(existing: #"{"hooks": [1, 2]}"#, scriptDir: scriptDir)
        }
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

    @Test func mergeWhitespaceOnlyStartsFresh() throws {
        // a whitespace-only file has no content to lose, so it starts fresh like an empty file
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: "   \n\t\n", scriptDir: scriptDir, writesInterrupt: true)
        #expect(result.changed)
        #expect(events(result.json).count == 7)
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

    @Test func mergeGivesEveryGeneratedEntryTheStatusHookTimeout() throws {
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: nil, scriptDir: scriptDir, writesInterrupt: true)
        let evts = events(result.json)
        #expect(evts.count == 7)
        for (event, entries) in evts {
            #expect(entries.map(timeout) == [expectedTimeout(event)], "\(event)")
        }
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

    @Test func mergeKeepsATimeoutTheUserSet() throws {
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: untimedAdapterSettings(stopExtra: #", "timeout": 30"#),
                                                               scriptDir: scriptDir)
        let evts = events(result.json)
        #expect(evts["Stop"]?.map(timeout) == [30])
        #expect(evts["PostToolUse"]?.map(timeout) == [AgentHooksInstall.statusHookTimeout])
    }

    @Test func mergeLeavesAUserHookWithoutATimeout() throws {
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: legacySettings(extraUserHook: "/usr/bin/other.sh"),
                                                               scriptDir: scriptDir)
        let prompt = events(result.json)["UserPromptSubmit"] ?? []
        let user = prompt.first { command($0) == "/usr/bin/other.sh" }
        #expect(user != nil)
        #expect(user.flatMap(timeout) == nil)
        #expect(prompt.compactMap(timeout) == [AgentHooksInstall.statusHookTimeout], "the migrated entry gets the timeout")
    }

    @Test func mergeHandlesEmptyExisting() throws {
        let result = try AgentHooksInstall.mergeClaudeSettings(existing: "", scriptDir: scriptDir, writesInterrupt: true)
        #expect(result.changed)
        #expect(events(result.json).count == 7)
    }

    @Test func codexHooksBlockContainsAllSixEvents() {
        let block = AgentHooksInstall.codexHooksBlock(scriptDir: scriptDir)
        for event in ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop"] {
            #expect(block.contains("[[hooks.\(event)]]"))
            #expect(block.contains("[[hooks.\(event).hooks]]"))
        }
        #expect(block.contains("type = \"command\""))
    }

    @Test func codexHooksBlockBoundsEveryHook() {
        let block = AgentHooksInstall.codexHooksBlock(scriptDir: scriptDir)
        let lines = block.components(separatedBy: "\n")
        #expect(lines.filter { $0 == "timeout = \(AgentHooksInstall.statusHookTimeout)" }.count == 6)
        #expect(lines.filter { $0.hasPrefix("command = ") }.count == 6)
    }

    @Test func codexHooksBlockMapsActionsAndBakesWrapperPath() {
        let block = AgentHooksInstall.codexHooksBlock(scriptDir: scriptDir)
        let hook = scriptDir + "/agterm-codex-status.sh"
        // Codex-specific behavior stays in the installed adapter; agterm only generates the six
        // lifecycle entries.
        #expect(block.contains("command = \"'\(hook)' session-start\""))
        #expect(block.contains("command = \"'\(hook)' user-prompt-submit\""))
        #expect(block.contains("command = \"'\(hook)' pre-tool-use\""))
        #expect(block.contains("command = \"'\(hook)' post-tool-use\""))
        #expect(block.contains("command = \"'\(hook)' permission-request\""))
        #expect(block.contains("command = \"'\(hook)' stop\""))
        #expect(!block.contains("command = \"'\(AgentHooksInstall.wrapperPath(scriptDir: scriptDir))' blocked\""))
    }

    @Test func codexHooksBlockShellQuotesPathWithSpace() {
        let dir = "/Users/my name/.config/agterm/agent-status"
        let block = AgentHooksInstall.codexHooksBlock(scriptDir: dir)
        // the path keeps its space as ONE shell token via single-quoting inside the TOML value
        #expect(block.contains("command = \"'\(dir)/agterm-codex-status.sh' session-start\""))
    }

    @Test func codexHooksBlockEscapesApostropheInPath() {
        // a username with an apostrophe: shellQuote emits '\'' (a backslash), which the TOML basic
        // string must escape as \\ so the parsed value is a valid /bin/sh command again
        let block = AgentHooksInstall.codexHooksBlock(scriptDir: "/Users/O'Brien/agent-status")
        #expect(block.contains("'/Users/O'\\\\''Brien/agent-status/agterm-codex-status.sh' session-start"))
    }

    private func mergedContents(_ outcome: AgentHooksInstall.CodexMergeOutcome) -> String {
        guard case .merged(let contents) = outcome else {
            Issue.record("expected .merged, got \(outcome)")
            return ""
        }
        return contents
    }

    @Test func mergeCodexConfigAppendsHooksToEmpty() {
        let contents = mergedContents(AgentHooksInstall.mergeCodexConfig(existing: "", scriptDir: scriptDir))
        #expect(contents.contains(AgentHooksInstall.rcMarkerBegin))
        #expect(contents.contains(AgentHooksInstall.rcMarkerEnd))
        for event in ["SessionStart", "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop"] {
            #expect(contents.contains("[[hooks.\(event)]]"))
        }
    }

    @Test func mergeCodexConfigIsIdempotent() {
        let first = mergedContents(AgentHooksInstall.mergeCodexConfig(existing: "model = \"gpt-5\"\n", scriptDir: scriptDir))
        // second run sees our marker → .unchanged (checked before the hooks-present probe)
        #expect(AgentHooksInstall.mergeCodexConfig(existing: first, scriptDir: scriptDir) == .unchanged)
        #expect(first.components(separatedBy: AgentHooksInstall.rcMarkerBegin).count - 1 == 1)
    }

    @Test func mergeCodexConfigUpgradesManagedHooksAndPreservesTrustState() {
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
        #expect(contents.contains("trusted_hash = \"sha256:stale-but-preserved\""))
        #expect(contents.components(separatedBy: AgentHooksInstall.rcMarkerBegin).count - 1 == 1)
    }

    @Test func mergeCodexConfigDoesNotReplaceForeignMarkerBlock() {
        let existing = """
        \(AgentHooksInstall.rcMarkerBegin)
        # user content that happens to use the same generic markers
        model = "gpt-5"
        \(AgentHooksInstall.rcMarkerEnd)
        """
        #expect(AgentHooksInstall.mergeCodexConfig(existing: existing, scriptDir: scriptDir) == .unchanged)
    }

    @Test func mergeCodexConfigStripsLegacyNotifyLine() {
        let existing = "notify = [\"/Users/me/.config/agterm/agent-status/codex-notify.sh\"]\n"
        let contents = mergedContents(AgentHooksInstall.mergeCodexConfig(existing: existing, scriptDir: scriptDir))
        #expect(!contents.contains("codex-notify.sh"))
        #expect(contents.contains("[[hooks.Stop]]"))
    }

    @Test func mergeCodexConfigPreservesCommentsAndOtherNotify() {
        let existing = """
        # my codex config
        model = "gpt-5"
        notify = ["/home/me/my-own-notify.sh"]
        """
        let contents = mergedContents(AgentHooksInstall.mergeCodexConfig(existing: existing, scriptDir: scriptDir))
        #expect(contents.contains("# my codex config")) // surgical append, no reserialize
        #expect(contents.contains("model = \"gpt-5\""))
        #expect(contents.contains("notify = [\"/home/me/my-own-notify.sh\"]"))
        #expect(contents.contains("[[hooks.PermissionRequest]]"))
        #expect(contents.contains("my-own-notify.sh\"]\n\n\(AgentHooksInstall.rcMarkerBegin)"))
    }

    @Test func mergeCodexConfigKeepsNotifyWhenCodexNameOnlyInComment() {
        // over-match guard: codex-notify.sh appears only in a COMMENT, so the parsed value never names it
        let existing = "notify = [\"/home/me/custom.sh\"] # replaces codex-notify.sh\n"
        let contents = mergedContents(AgentHooksInstall.mergeCodexConfig(existing: existing, scriptDir: scriptDir))
        #expect(contents.contains("notify = [\"/home/me/custom.sh\"]"))
    }

    @Test func mergeCodexConfigSkipsWhenUserHasOwnHooks() {
        // appending to a config that already defines hooks would duplicate/break them
        let existing = """
        [[hooks.Stop]]
        [[hooks.Stop.hooks]]
        type = "command"
        command = "echo done"
        """
        #expect(AgentHooksInstall.mergeCodexConfig(existing: existing, scriptDir: scriptDir) == .hooksExist)
    }

    @Test func mergeCodexConfigReportsUnparseable() {
        #expect(AgentHooksInstall.mergeCodexConfig(existing: "this = is = not = toml\n", scriptDir: scriptDir) == .unparseable)
    }

    @Test func appendShellRCAddsLineAndMarkersOnce() {
        let result = AgentHooksInstall.appendShellRC(existing: "export FOO=1\n", scriptDir: scriptDir)
        #expect(result.changed)
        #expect(result.contents.contains(AgentHooksInstall.rcMarkerBegin))
        #expect(result.contents.contains(AgentHooksInstall.rcMarkerEnd))
        #expect(result.contents.contains("source '\(scriptDir)/shell/integration.sh'"))
        #expect(result.contents.hasPrefix("export FOO=1\n"))
    }

    @Test func appendShellRCSecondCallIsNoOp() {
        let first = AgentHooksInstall.appendShellRC(existing: "export FOO=1\n", scriptDir: scriptDir)
        let second = AgentHooksInstall.appendShellRC(existing: first.contents, scriptDir: scriptDir)
        #expect(!second.changed)
        #expect(second.contents == first.contents)
        let count = first.contents.components(separatedBy: AgentHooksInstall.rcMarkerBegin).count - 1
        #expect(count == 1)
    }

    @Test func appendShellRCToEmptyFile() {
        let result = AgentHooksInstall.appendShellRC(existing: "", scriptDir: scriptDir)
        #expect(result.changed)
        #expect(result.contents.hasPrefix(AgentHooksInstall.rcMarkerBegin))
    }

    @Test func appendShellRCWithCustomScriptName() {
        let result = AgentHooksInstall.appendShellRC(existing: "export FOO=1\n", scriptDir: scriptDir, scriptName: "shell/integration.fish")
        #expect(result.changed)
        #expect(result.contents.contains("source '\(scriptDir)/shell/integration.fish'"))
    }

    @Test func piExtensionPathsUsePiGlobalExtensionsDirectory() {
        #expect(AgentHooksInstall.piExtensionDirectory(home: "/Users/me") == "/Users/me/.pi/agent/extensions")
        #expect(AgentHooksInstall.piExtensionPath(home: "/Users/me") == "/Users/me/.pi/agent/extensions/agterm-status.ts")
    }

    @Test func piExtensionOwnershipProtectsUserExtension() {
        #expect(AgentHooksInstall.mayOverwritePiExtension(fileExists: false, existingContents: nil))
        #expect(AgentHooksInstall.mayOverwritePiExtension(
            fileExists: true,
            existingContents: "// agterm-pi-status-extension\nexport default () => {}\n"
        ))
        #expect(!AgentHooksInstall.mayOverwritePiExtension(fileExists: true, existingContents: "export default () => {}\n"))
        #expect(!AgentHooksInstall.mayOverwritePiExtension(fileExists: true, existingContents: nil))
    }

    @Test func opencodePluginPathsUseOpenCodePluginsDirectory() {
        #expect(AgentHooksInstall.OpenCode.configurationDirectory(home: "/Users/me") == "/Users/me/.config/opencode")
        #expect(AgentHooksInstall.OpenCode.configurationDirectory(home: "~") == "~/.config/opencode")
        #expect(AgentHooksInstall.OpenCode.pluginPath(configurationDirectory: "/Users/me/.config/opencode", version: .v1)
                == "/Users/me/.config/opencode/plugins/agterm-status.js")
        #expect(AgentHooksInstall.opencodePluginPath(home: "/Users/me")
                == "/Users/me/.config/opencode/plugins/agterm-status.js")
        #expect(AgentHooksInstall.opencodePluginPath(home: "~") == "~/.config/opencode/plugins/agterm-status.js")
        #expect(AgentHooksInstall.opencodePluginRelativePath == "opencode/agterm-status.js")
        #expect(AgentHooksInstall.opencodePluginMarker == "// agterm-opencode-status-plugin")
    }

    @Test func opencodePluginOwnershipProtectsUserPlugin() {
        #expect(AgentHooksInstall.mayOverwriteOpenCodePlugin(fileExists: false, existingContents: nil))
        #expect(AgentHooksInstall.mayOverwriteOpenCodePlugin(
            fileExists: true,
            existingContents: "// agterm-opencode-status-plugin\nexport const AgtermStatusPlugin = async () => ({})\n"
        ))
        #expect(!AgentHooksInstall.mayOverwriteOpenCodePlugin(
            fileExists: true,
            existingContents: "export const Other = async () => ({})\n"
        ))
        #expect(!AgentHooksInstall.mayOverwriteOpenCodePlugin(fileExists: true, existingContents: nil))
    }

    @Test func opencodeV2UsesASeparateTUIEntrypointAndOwnershipMarker() throws {
        let version = AgentHooksInstall.OpenCode.Version.v2
        #expect(AgentHooksInstall.opencodePluginPath(home: "/Users/me", version: version) == "/Users/me/.config/opencode/plugins/agterm-v2/tui.js")
        #expect(AgentHooksInstall.mayOverwriteOpenCodePlugin(fileExists: true, existingContents: "// agterm-opencode-v2-status-plugin\n", version: version))
        #expect(!AgentHooksInstall.mayOverwriteOpenCodePlugin(fileExists: true, existingContents: AgentHooksInstall.opencodePluginMarker, version: version))
        #expect(AgentHooksInstall.OpenCode.pluginPath(configurationDirectory: "/Users/me/.config/opencode", version: version)
                == "/Users/me/.config/opencode/plugins/agterm-v2/tui.js")
        #expect(AgentHooksInstall.OpenCode.relativePath(version: version) == "opencode/agterm-v2/tui.js")
        #expect(AgentHooksInstall.OpenCode.marker(version: version) == "// agterm-opencode-v2-status-plugin")
        #expect(AgentHooksInstall.OpenCode.mayOverwrite(fileExists: false, existingContents: nil, version: version))
        #expect(!AgentHooksInstall.OpenCode.mayOverwrite(fileExists: true, existingContents: nil, version: version))
        #expect(!AgentHooksInstall.OpenCode.mayOverwrite(fileExists: true, existingContents: AgentHooksInstall.opencodePluginMarker, version: version))
        #expect(!AgentHooksInstall.OpenCode.mayOverwrite(fileExists: true, existingContents: "export default { id: 'user' }", version: version))
        #expect(AgentHooksInstall.OpenCode.mayOverwrite(fileExists: true, existingContents: "// agterm-opencode-v2-status-plugin\n", version: version))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let bundled = root.appendingPathComponent("agterm/Resources/agent-status/" + AgentHooksInstall.OpenCode.relativePath(version: version))
        #expect(try String(contentsOf: bundled, encoding: .utf8).contains(AgentHooksInstall.OpenCode.marker(version: version)))
    }

    @Test func opencodeV2ConfigHonorsOverrideBeforeXDG() {
        let resolve = AgentHooksInstall.OpenCode.configurationDirectory
        #expect(resolve("/home/user", "/chosen", "/xdg", "/work") == "/chosen")
        #expect(resolve("/home/user", nil, "/xdg", "/work") == "/xdg/opencode")
        #expect(resolve("/home/user", nil, "", "/work") == "/home/user/.config/opencode")
        #expect(resolve("/home/user", "", "/xdg", "/work") == nil)
        #expect(resolve("/home/user", "relative", nil, "/work") == "/work/relative")
        #expect(resolve("/home/user", "~/literal", nil, "/work") == "/work/~/literal")
    }

    @Test(arguments: [
        (String?.none, "/work", String?.none),
        ("", "/work", nil),
        ("/custom/codex", "/work", "/custom/codex"),
        ("/custom/../codex/", "/work", "/codex"),
        ("relative", "/work", "/work/relative"),
        ("~/literal $HOME", "/work", "/work/~/literal $HOME"),
        ("/custom/codex", "", nil),
        ("relative", "work", nil),
    ])
    func codexHomeResolvesLikeTheShellWouldReadIt(value: String?, workingDirectory: String, expected: String?) {
        #expect(AgentHooksInstall.Codex.home(codexHome: value, workingDirectory: workingDirectory) == expected)
    }

    @Test func opencodeMajorVersionAcceptsReleaseAndPrereleaseOutput() {
        let outputs: [(String, AgentHooksInstall.OpenCode.Version)] = [
            ("1.18.31\n", .v1), ("2.0.12\n", .v2), (" v2.0.12 \n", .v2),
            ("2.1.0-beta.3+build.7", .v2), ("1.19.0-dev", .v1),
            ("opencode v2.0.12\n", .v2), ("opencode 2.0.12\n", .v2),
        ]
        for (output, expected) in outputs {
            #expect(AgentHooksInstall.OpenCode.Version(versionOutput: output) == expected)
        }
    }

    @Test func opencodeMajorVersionRequiresUnambiguousSupportedVersion() {
        for output in ["", "3.0.0", "0.0.0-dev", "2", "2.0", "2.x.1", "opencode version 2.0.12", "warning\n2.0.12", "1.18.31\n2.0.12"] {
            #expect(AgentHooksInstall.OpenCode.Version(versionOutput: output) == nil)
        }
    }

    @Test func fishIntegrationExportsAnExistingAgentRegexOverride() throws {
        // asserting the re-export line alone passes with the guard inverted, which silently swaps the two
        // branches and replaces a user's override with the default, so pin the polarity and the order too
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let fish = root.appendingPathComponent("agterm/Resources/agent-status/shell/integration.fish")
        let text = try String(contentsOf: fish, encoding: .utf8)
        let code = text.split(separator: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        guard let guardIndex = code.firstIndex(of: "if set -q AGTERM_AGENT_RE") else {
            Issue.record("integration.fish must guard the regex block with `if set -q AGTERM_AGENT_RE`")
            return
        }
        let block = Array(code[guardIndex...].prefix(5))
        #expect(block.count == 5)
        #expect(block[1] == "set -gx AGTERM_AGENT_RE $AGTERM_AGENT_RE",
                "the set branch must re-export the override the user set before sourcing")
        #expect(block[2] == "else")
        #expect(block[3].hasPrefix("set -gx AGTERM_AGENT_RE '^("),
                "the else branch must export the default")
        #expect(block[4] == "end")
    }

    @Test func shippedShellIntegrationsOmitLifecycleAgentsFromDefaultRegex() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        // Keep local to the test — no production constant; shell scripts are the source of truth.
        let expected = "^(gemini|cursor-agent|aider|crush|goose)([[:space:]]|$)"
        let lifecycleAgents = ["opencode", "claude", "codex"]
        for relative in ["agterm/Resources/agent-status/shell/integration.sh",
                         "agterm/Resources/agent-status/shell/integration.fish"] {
            let text = try String(contentsOf: root.appendingPathComponent(relative), encoding: .utf8)
            #expect(text.contains(expected), "\(relative) must embed the default agent regex")
            // Match only the default assignment — keyed on the default's literal regex, because an
            // assignment prefix alone also matches fish's re-export of an existing override (which
            // carries no regex literal), and commented override examples are excluded either way.
            let defaultLines = text.split(separator: "\n").filter { line in
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("#") { return false }
                guard trimmed.contains("AGTERM_AGENT_RE:=")
                    || trimmed.hasPrefix("set -g AGTERM_AGENT_RE ")
                    || trimmed.hasPrefix("set -gx AGTERM_AGENT_RE ") else { return false }
                return trimmed.contains(expected)
            }
            #expect(defaultLines.count == 1, "\(relative) must have exactly one default AGTERM_AGENT_RE")
            for line in defaultLines {
                #expect(String(line).contains(expected))
                for name in lifecycleAgents {
                    #expect(
                        !String(line).contains(name),
                        "\(relative) default must not include \(name)"
                    )
                }
                // "pi" is a substring of other tokens; require a command-name boundary match.
                #expect(
                    line.range(of: #"(^|[|(])pi([)|[:space:]]|$)"#, options: .regularExpression) == nil,
                    "\(relative) default must not include pi as an agent name"
                )
            }
        }
    }

    @Test func backupPathAppendsBak() {
        #expect(AgentHooksInstall.backupPath(for: "/home/me/.claude/settings.json") == "/home/me/.claude/settings.json.bak")
    }

    @Test func backupPathHandlesPathWithoutExtension() {
        #expect(AgentHooksInstall.backupPath(for: "/home/me/.zshrc") == "/home/me/.zshrc.bak")
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test func writeFilePreservesPosixMode() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("settings.json").path
        try "old contents".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: path)
        let mode = AgentHooksInstall.posixMode(ofFile: path)
        try AgentHooksInstall.writeFile("new contents", toPath: path, posixMode: mode)
        #expect(AgentHooksInstall.posixMode(ofFile: path)?.intValue == 0o600)
        #expect((try? String(contentsOfFile: path, encoding: .utf8)) == "new contents")
    }

    @Test func writeFileWithNilModeCreatesFile() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("fresh.json").path
        try AgentHooksInstall.writeFile("hello", toPath: path, posixMode: nil)
        #expect(FileManager.default.fileExists(atPath: path))
        #expect((try? String(contentsOfFile: path, encoding: .utf8)) == "hello")
        #expect(AgentHooksInstall.posixMode(ofFile: path) != nil)
    }

    @Test func posixModeReturnsModeAndNilForAbsent() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("secret").path
        try "x".write(toFile: path, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: path)
        #expect(AgentHooksInstall.posixMode(ofFile: path)?.intValue == 0o600)
        #expect(AgentHooksInstall.posixMode(ofFile: dir.appendingPathComponent("nope").path) == nil)
    }

    // MARK: - agtermctl path baking

    private let wrapperStub = """
    #!/usr/bin/env bash
    set -u
    "${AGTERMCTL:-agtermctl}" session status "$1"
    """

    @Test func bakeInsertsTheBlockAfterTheShebang() {
        let baked = AgentHooksInstall.bakeAgtermctlPath(into: wrapperStub, toolPath: "/Applications/agterm.app/Contents/MacOS/agtermctl")
        let lines = baked.components(separatedBy: "\n")
        #expect(lines.first == "#!/usr/bin/env bash")
        #expect(lines[1] == AgentHooksInstall.agtermctlMarker)
        #expect(lines.contains("  AGTERMCTL='/Applications/agterm.app/Contents/MacOS/agtermctl'"))
        #expect(baked.hasSuffix(wrapperStub.components(separatedBy: "\n").dropFirst().joined(separator: "\n")))
    }

    @Test func bakedBlockFallsBackToPathWhenTheBakedBundleIsGone() {
        // pins #472: the wrapper swallows the failure, so the block has to test the path before committing
        let baked = AgentHooksInstall.bakeAgtermctlPath(into: wrapperStub, toolPath: "/Volumes/agterm/agterm.app/Contents/MacOS/agtermctl")
        #expect(baked.contains(#"  [ -x "$AGTERMCTL" ] || AGTERMCTL="$(command -v agtermctl || true)""#))
        #expect(baked.contains(#"if [ -z "${AGTERMCTL:-}" ]; then"#))
    }

    @Test func rebakingReplacesTheBlockInsteadOfStackingIt() {
        let dmg = AgentHooksInstall.bakeAgtermctlPath(into: wrapperStub, toolPath: "/Volumes/agterm/agterm.app/Contents/MacOS/agtermctl")
        let moved = AgentHooksInstall.bakeAgtermctlPath(into: dmg, toolPath: "/Applications/agterm.app/Contents/MacOS/agtermctl")
        let lines = moved.components(separatedBy: "\n")
        #expect(lines.filter { $0 == AgentHooksInstall.agtermctlMarker }.count == 1)
        #expect(lines.filter { $0.contains("command -v agtermctl") }.count == 1)
        #expect(!moved.contains("/Volumes/agterm"))
        #expect(moved == AgentHooksInstall.bakeAgtermctlPath(into: wrapperStub, toolPath: "/Applications/agterm.app/Contents/MacOS/agtermctl"))
    }

    private static let agyChatBlock = """
      "chat": {
        "Stop": [{"type": "command", "command": "~/.gemini/config/skills/chat/scripts/chat.py agy-hook", "timeout": 10}]
      }
    """

    private static let agyCookbookBlock = """
      "agterm-status": {
        "PreInvocation": [{"type": "command", "command": "\\"$HOME/.config/agterm/hooks/agy/agy-status-hook.sh\\" invocation", "timeout": 5}],
        "PostToolUse": [{"matcher": "", "hooks": [{"type": "command", "command": "\\"$HOME/.config/agterm/hooks/agy/agy-status-hook.sh\\" tool-done"}]}]
      }
    """

    private func agyMerged(_ existing: String?) throws -> String {
        guard case .merged(let contents) = AgentHooksInstall.Agy.mergeHooks(existing: existing, scriptDir: scriptDir) else {
            Issue.record("expected a merge")
            return ""
        }
        return contents
    }

    @Test func agyMergeWhenAbsentWritesTheNamedHook() throws {
        let contents = try agyMerged(nil)
        let block = object(contents)["agterm-status"] as? [String: Any] ?? [:]
        #expect(Set(block.keys) == ["PreInvocation", "PreToolUse", "Stop"])
        let tool = (block["PreToolUse"] as? [[String: Any]])?.first
        #expect(tool?["matcher"] as? String == "ask_question|ask_permission")
        #expect(command(tool ?? [:]) == "'\(scriptDir)/agterm-agy-status.sh' ask")
        #expect((block["Stop"] as? [[String: Any]])?.first?["command"] as? String == "'\(scriptDir)/agterm-agy-status.sh' stop")
        #expect(!contents.contains("\\/"))
    }

    @Test func agyMergeReplacesTheCookbookBlockAndKeepsOtherHooks() throws {
        let existing = "{\n" + Self.agyChatBlock + ",\n" + Self.agyCookbookBlock + "\n}\n"
        let contents = try agyMerged(existing)
        let root = object(contents)
        #expect(NSDictionary(dictionary: root["chat"] as? [String: Any] ?? [:]).isEqual(object(existing)["chat"]))
        #expect(!contents.contains("agy-status-hook.sh"))
        #expect(contents.contains("agterm-agy-status.sh"))
    }

    @Test func agyMergeOfItsOwnOutputChangesNothing() throws {
        let contents = try agyMerged("{\n" + Self.agyChatBlock + "\n}\n")
        #expect(AgentHooksInstall.Agy.mergeHooks(existing: contents, scriptDir: scriptDir) == .unchanged)
    }

    @Test func agyMergeRewritesAnOwnBlockForAnotherScriptDirectory() throws {
        let contents = try agyMerged(nil)
        let moved = AgentHooksInstall.Agy.mergeHooks(existing: contents, scriptDir: "/Users/other/.config/agterm/agent-status")
        guard case .merged(let rewritten) = moved else {
            Issue.record("expected a merge")
            return
        }
        #expect(rewritten.contains("/Users/other/.config/agterm/agent-status/agterm-agy-status.sh"))
    }

    @Test(arguments: [
        #"{"agterm-status": {"Stop": [{"type": "command", "command": "/usr/local/bin/my-status stop"}]}}"#,
        #"{"agterm-status": {"Stop": [{"command": "agy-status-hook.sh stop"}, {"command": "notify-send done"}]}}"#,
        #"{"agterm-status": {}}"#,
        #"{"agterm-status": "off"}"#,
        #"{"agterm-status": {"enabled": false, "Stop": [{"command": "'/x/agterm-agy-status.sh' stop"}]}}"#,
        #"{"agterm-status": {"Stop": [{"command": "'/x/agterm-agy-status.sh' stop"}, {"type": "http", "url": "https://x"}]}}"#,
        #"{"agterm-status": {"PreToolUse": [{"matcher": "x", "hooks": "agterm-agy-status.sh"}]}}"#,
        #"{"agterm-status": {"Stop": [{"command": "\"$HOME/.config/agterm/hooks/agy/agy-status-hook.sh\" stop; terminal-notifier -message done"}]}}"#,
        #"{"agterm-status": {"Stop": [{"command": "'/x/agterm-agy-status.sh' stop && say done"}]}}"#,
        #"{"agterm-status": {"Stop": [{"command": "$(cat /x)/agterm-agy-status.sh stop"}]}}"#,
        #"{"agterm-status": {"Stop": [{"command": "/x/agterm-agy-status.sh finish"}]}}"#,
        #"{"agterm-status": {"Stop": [{"command": "AGTERM_AGY_IGNORE_BACKGROUND=1 /x/agterm-agy-status.sh stop"}]}}"#,
        #"{"agterm-status": {"Stop": [{"command": "timeout 2 /x/agy-status-hook.sh stop"}]}}"#,
    ])
    func agyMergeLeavesAForeignNamedHookAlone(_ existing: String) {
        #expect(AgentHooksInstall.Agy.mergeHooks(existing: existing, scriptDir: scriptDir) == .userOwned)
    }

    @Test(arguments: [
        #""$HOME/.config/agterm/hooks/agy/agy-status-hook.sh" tool-done"#,
        "'/Users/me/my dir/agterm-agy-status.sh' ask",
        "/opt/agterm/agterm-agy-status.sh invocation",
    ])
    func agyAdapterCommandAcceptsEachQuoting(_ command: String) {
        #expect(AgentHooksInstall.Agy.isAdapterCommand(command))
    }

    @Test(arguments: ["not json", "[1, 2]"])
    func agyMergeRefusesAFileThatIsNotAJSONObject(_ existing: String) {
        #expect(AgentHooksInstall.Agy.mergeHooks(existing: existing, scriptDir: scriptDir) == .unparseable)
    }

    // the cookbook recipe's hooks file as published (copilot-agent-status, agterm 0.7.1)
    static let copilotCookbookFile = """
    {
      "version": 1,
      "hooks": {
        "userPromptSubmitted": [
          {"type": "command", "bash": "$HOME/.config/agterm/agent-status/agterm-agent-status.sh active --blink", "timeoutSec": 5}
        ],
        "postToolUse": [
          {"type": "command", "bash": "$HOME/.config/agterm/agent-status/agterm-agent-status.sh active --blink", "timeoutSec": 5}
        ],
        "agentStop": [
          {"type": "command", "bash": "$HOME/.config/agterm/agent-status/agterm-agent-status.sh completed --auto-reset", "timeoutSec": 5}
        ],
        "notification": [
          {"matcher": "permission_prompt", "type": "command", "bash": "$HOME/.config/agterm/agent-status/agterm-agent-status.sh blocked", "timeoutSec": 5}
        ]
      }
    }
    """

    private func copilotMerged(_ existing: String?) -> String {
        guard case .merged(let contents) = AgentHooksInstall.Copilot.mergeHooks(existing: existing, scriptDir: scriptDir) else {
            Issue.record("expected a merge")
            return ""
        }
        return contents
    }

    @Test func copilotMergeWhenAbsentWritesEveryEvent() {
        let contents = copilotMerged(nil)
        let root = object(contents)
        #expect(contents.contains("\"version\" : 1"))
        let hooks = root["hooks"] as? [String: Any] ?? [:]
        #expect(Set(hooks.keys) == ["userPromptSubmitted", "postToolUse", "postToolUseFailure", "notification", "agentStop",
                                    "sessionEnd"])
        let notification = (hooks["notification"] as? [[String: Any]])?.first
        #expect(notification?["matcher"] as? String == "permission_prompt")
        #expect(notification?["bash"] as? String == "'\(scriptDir)/agterm-copilot-status.sh' ask")
        #expect((hooks["sessionEnd"] as? [[String: Any]])?.first?["bash"] as? String == "'\(scriptDir)/agterm-copilot-status.sh' end")
        #expect(!contents.contains("\\/"))
    }

    @Test func copilotMergeOfItsOwnOutputChangesNothing() {
        let contents = copilotMerged(nil)
        #expect(AgentHooksInstall.Copilot.mergeHooks(existing: contents, scriptDir: scriptDir) == .unchanged)
    }

    @Test(arguments: ["", " \n"])
    func copilotMergeTreatsABlankFileAsAbsent(_ existing: String) {
        #expect(copilotMerged(existing) == copilotMerged(nil))
    }

    @Test func copilotMergeRewritesAnOwnFileForAnotherScriptDirectory() {
        let moved = AgentHooksInstall.Copilot.mergeHooks(existing: copilotMerged(nil), scriptDir: "/Users/other/.config/agterm/agent-status")
        guard case .merged(let rewritten) = moved else {
            Issue.record("expected a merge")
            return
        }
        #expect(rewritten.contains("/Users/other/.config/agterm/agent-status/agterm-copilot-status.sh"))
    }

    @Test(arguments: [
        #"{"version": 1, "hooks": {"agentStop": [{"type": "command", "bash": "/usr/local/bin/my-status stop"}]}}"#,
        #"{"version": 1, "hooks": {"agentStop": [{"bash": "'/x/agterm-copilot-status.sh' stop"}, {"bash": "say done"}]}}"#,
        #"{"version": 1, "hooks": {}}"#,
        #"{"version": 1, "disableAllHooks": true, "hooks": {"agentStop": [{"bash": "'/x/agterm-copilot-status.sh' stop"}]}}"#,
        #"{"version": 1, "hooks": {"agentStop": [{"bash": "'/x/agterm-copilot-status.sh' stop", "env": {"A": "1"}}]}}"#,
        #"{"version": 1, "hooks": {"agentStop": [{"bash": "'/x/agterm-copilot-status.sh' stop", "command": "say done"}]}}"#,
        #"{"version": 1, "hooks": {"agentStop": [{"type": "http", "url": "https://x"}]}}"#,
        #"{"version": 1, "hooks": {"agentStop": [{"bash": "'/x/agterm-copilot-status.sh' stop && say done"}]}}"#,
        #"{"version": 1, "hooks": {"agentStop": [{"bash": "/x/agterm-copilot-status.sh finish"}]}}"#,
        #"{"version": 1, "hooks": {"agentStop": "'/x/agterm-copilot-status.sh' stop"}}"#,
        #"{"version": 1, "hooks": {"agentStop": [{"bash": "'/x/agterm-copilot-status.sh' stop"}], "sessionEnd": []}}"#,
    ])
    func copilotMergeLeavesAForeignFileAlone(_ existing: String) {
        #expect(AgentHooksInstall.Copilot.mergeHooks(existing: existing, scriptDir: scriptDir) == .userOwned)
    }

    @Test(arguments: ["not json", "[1, 2]"])
    func copilotMergeRefusesAFileThatIsNotAJSONObject(_ existing: String) {
        #expect(AgentHooksInstall.Copilot.mergeHooks(existing: existing, scriptDir: scriptDir) == .unparseable)
    }

    @Test(arguments: [
        (nil, "/w", nil), ("", "/w", nil), ("/opt/copilot/", "/w", "/opt/copilot"), ("cfg/../copilot", "/w", "/w/copilot"),
        ("copilot", "relative", nil),
    ] as [(String?, String, String?)])
    func copilotHomeResolvesLikeCodexHome(_ value: String?, _ workingDirectory: String, _ expected: String?) {
        #expect(AgentHooksInstall.Copilot.home(copilotHome: value, workingDirectory: workingDirectory) == expected)
    }

    @Test func copilotCookbookRecipeFileIsRecognized() {
        #expect(AgentHooksInstall.Copilot.isCookbookFile(Self.copilotCookbookFile))
    }

    @Test(arguments: [
        #"{"version": 1, "hooks": {"agentStop": [{"bash": "$HOME/.config/agterm/agent-status/agterm-agent-status.sh completed --auto-reset; say done"}]}}"#,
        #"{"version": 1, "hooks": {"agentStop": [{"bash": "$HOME/.config/agterm/agent-status/agterm-agent-status.sh completed --sound Glass"}]}}"#,
        #"{"version": 1, "hooks": {"agentStop": [{"bash": "/opt/agterm-agent-status.sh completed --auto-reset"}]}}"#,
        #"{"version": 1, "hooks": {}}"#,
        "not json",
    ])
    func copilotChangedCookbookFileIsNotRecognized(_ text: String) {
        #expect(!AgentHooksInstall.Copilot.isCookbookFile(text))
    }

    @Test(arguments: [
        ("\"timeoutSec\": 5", "\"timeoutSec\": 10"),
        ("\"permission_prompt\"", "\"permission_prompt|elicitation_dialog\""),
        ("\"agentStop\"", "\"subagentStop\""),
    ])
    func copilotAdjustedCookbookRecipeIsNotRecognized(_ change: (String, String)) throws {
        let recipe = Self.copilotCookbookFile
        guard let range = recipe.range(of: change.0) else {
            Issue.record("the recipe has no \(change.0)")
            return
        }
        #expect(!AgentHooksInstall.Copilot.isCookbookFile(recipe.replacingCharacters(in: range, with: change.1)))
    }
}
