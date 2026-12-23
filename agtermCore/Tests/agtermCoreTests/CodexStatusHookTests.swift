#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing

// Exercises only the Codex hook shipped by the Help-menu installer. Codex-specific lifecycle and
// terminal-output knowledge belongs to this installed hook, not to agterm's runtime status engine.
struct CodexStatusHookTests {
    private static var hook: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("agterm/Resources/agent-status/agterm-codex-status.sh")
            .path
    }

    // the login boundary keeps the test runner's agent from being counted as a spawner
    private static func spawnArguments(in dir: URL, chain: [String] = ["login"], command: [String]) throws -> [String] {
        let spawner = dir.appendingPathComponent("spawn-chain.sh")
        try """
        #!/bin/bash
        levels=()
        while [ "$1" != "--" ]; do levels+=("$1"); shift; done
        shift
        [ "${#levels[@]}" -eq 0 ] && { "$@"; exit $?; }
        ( exec -a "${levels[0]}" /bin/bash "$0" "${levels[@]:1}" -- "$@" )
        exit $?
        """.writeExecutable(to: spawner)
        return [spawner.path] + chain + ["--", "/bin/bash"] + command
    }

    private func run(_ action: String, screen: String = "", screens: [String] = [], worker: Bool = false,
                     watchToken: String? = "token\n", watchMaxChecks: Int? = nil,
                     supersedeTokenOnRead: Int? = nil, chain: [String] = ["login"],
                     input: String = "") throws -> HookRun {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agterm-codex-hook-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let statuses = dir.appendingPathComponent("statuses")
        let controls = dir.appendingPathComponent("controls")
        let counter = dir.appendingPathComponent("read-count")
        let tokenFile = dir.appendingPathComponent("watch-token")
        let statusWrapper = dir.appendingPathComponent("status-wrapper")
        let agtermctl = dir.appendingPathComponent("agtermctl")
        // the mock serves one frame per `session text` call (screen.0, screen.1, …), clamping to the
        // last frame once exhausted, so a worker run can be driven through a sequence of screens.
        let frames = screens.isEmpty ? [screen] : screens
        for (i, frame) in frames.enumerated() {
            try frame.write(to: dir.appendingPathComponent("screen.\(i)"), atomically: true, encoding: .utf8)
        }
        if let watchToken {
            try watchToken.write(to: tokenFile, atomically: true, encoding: .utf8)
        }
        try "#!/bin/bash\nprintf '%s\\n' \"$*\" >> '\(statuses.path)'\n".writeExecutable(to: statusWrapper)
        try """
        #!/bin/bash
        printf '%s\n' "$*" >> '\(controls.path)'
        if [ "$1" = "session" ] && [ "$2" = "text" ]; then
          n=$(cat '\(counter.path)' 2>/dev/null || echo 0)
          if [ -n "${SUPERSEDE_ON_READ:-}" ] && [ "$n" = "$SUPERSEDE_ON_READ" ]; then echo superseded > '\(tokenFile.path)'; fi
          f='\(dir.path)/screen.'"$n"
          [ -f "$f" ] || f='\(dir.path)/screen.\(frames.count - 1)'
          cat "$f"
          echo "$(( n + 1 ))" > '\(counter.path)'
        fi
        """.writeExecutable(to: agtermctl)

        let effectiveChecks = watchMaxChecks ?? (worker ? frames.count : 0)
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        let hookArgs = worker ? [Self.hook, "__watch-blocked", "token", tokenFile.path] : [Self.hook, action]
        proc.arguments = try Self.spawnArguments(in: dir, chain: chain, command: hookArgs)
        var environment = [
            "AGTERMCTL": agtermctl.path,
            "AGTERM_STATUS_WRAPPER": statusWrapper.path,
            "AGTERM_SESSION_ID": "sid",
            "AGTERM_SOCKET": "/tmp/agterm.sock",
            "AGTERM_PANE": "right",
            "AGTERM_PANE_ID": "stable-token",
            "AGTERM_CODEX_WATCH_FILE": tokenFile.path,
            "AGTERM_CODEX_WATCH_MAX_CHECKS": String(effectiveChecks),
            "AGTERM_CODEX_WATCH_INTERVAL": "0",
            "PATH": "/usr/bin:/bin",
        ]
        if let supersedeTokenOnRead { environment["SUPERSEDE_ON_READ"] = String(supersedeTokenOnRead) }
        proc.environment = environment
        let standardInput = Pipe()
        proc.standardInput = standardInput
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try standardInput.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try standardInput.fileHandleForWriting.close()
        try proc.run()
        proc.waitUntilExit()

        if !worker && effectiveChecks > 0 {
            let deadline = Date().addingTimeInterval(30.0)
            var finished = false
            while Date() < deadline {
                let count = Int(((try? String(contentsOf: counter, encoding: .utf8)) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
                let tokenCleared = ((try? String(contentsOf: tokenFile, encoding: .utf8)) ?? "").isEmpty
                if count >= effectiveChecks && tokenCleared {
                    finished = true
                    break
                }
                usleep(5_000)
            }
            #expect(finished)
        }

        func lines(_ url: URL) -> [String] {
            ((try? String(contentsOf: url, encoding: .utf8)) ?? "")
                .split(separator: "\n").map(String.init)
        }
        return HookRun(statusCalls: lines(statuses), controlCalls: lines(controls), exit: proc.terminationStatus,
                       token: try? String(contentsOf: tokenFile, encoding: .utf8))
    }

    private struct HookRun {
        let statusCalls: [String]
        let controlCalls: [String]
        let exit: Int32
        let token: String?
    }

    @Test(arguments: ["session-start", "user-prompt-submit", "permission-request", "stop"])
    func workerSpawnedByAnotherAgentLeavesStatusAndWatcherAlone(action: String) throws {
        let input = #"{"hook_event_name":"x","transcript_path":"/tmp/rollout.jsonl"}"#
        let result = try run(action, chain: ["login", "claude", "bash", "codex"], input: input)
        #expect(result.statusCalls.isEmpty)
        #expect(result.token == "token\n")
        #expect(result.exit == 0)
    }

    // codex's memory consolidation thread reaches these user hooks but no user Stop, leaving the pane active
    @Test(arguments: ["session-start", "user-prompt-submit", "pre-tool-use", "post-tool-use"])
    func eventWithoutTranscriptLeavesStatusAndWatcherAlone(action: String) throws {
        let result = try run(action, input: #"{"hook_event_name":"x","transcript_path":null}"#)
        #expect(result.statusCalls.isEmpty)
        #expect(result.token == "token\n")
        #expect(result.exit == 0)
    }

    @Test(arguments: [#"Did he say \"yes\"? I need to know."#, "The footer shows “? for shortcuts”. Should I keep it?"])
    func stopReportsBlockedWhenRealQuestionSitsNearQuotedText(message: String) throws {
        let input = #"{"hook_event_name":"Stop","last_assistant_message":""# + message + #""}"#
        #expect(try run("stop", input: input).statusCalls == ["blocked"])
    }

    @Test(arguments: [
        (#"Done.\n````md\n```\nContinue?\n```\n````\nAll set."#, "completed --auto-reset"),
        (#"Done.\n~~~\nContinue?\n~~~\nAll set."#, "completed --auto-reset"),
        (#"Done.\n````md\n```\nx\n```\n````\nContinue?"#, "blocked"),
        (#"Pick:\n```make a```\n```make b```\nWhich one?"#, "blocked"),
    ])
    func stopReadsOnlyQuestionsOutsideCodeBlocks(message: String, status: String) throws {
        let input = #"{"hook_event_name":"Stop","last_assistant_message":""# + message + #""}"#
        #expect(try run("stop", input: input).statusCalls == [status])
    }

    @Test func watcherReportsBlockedOncePerAppearanceThenRestoresActive() throws {
        let prompt = "Would you like to run this command?\nPress Enter to confirm or Esc to cancel\n"
        let cleared = "Working (12s · esc to interrupt)\n"
        let result = try run("", screens: [prompt, prompt, cleared], worker: true)
        #expect(result.statusCalls == ["blocked", "active --blink"])
        #expect(result.token == "")
    }

    @Test(arguments: ["session-start", "user-prompt-submit", "pre-tool-use", "post-tool-use", "stop"])
    func subagentEventLeavesStatusAndWatcherAlone(action: String) throws {
        let input = #"{"hook_event_name":"PostToolUse","agent_id":"sub-1","transcript_path":"/tmp/sub.jsonl","last_assistant_message":"Done."}"#
        let result = try run(action, input: input)
        #expect(result.statusCalls.isEmpty)
        #expect(result.token == "token\n")
        #expect(result.exit == 0)
    }

    @Test func subagentPermissionRequestAfterMainStopBlocksThenCompletes() throws {
        let prompt = "Would you like to run this command?\nPress Enter to confirm or Esc to cancel\n"
        let cleared = "Working (12s · esc to interrupt)\n"
        let input = #"{"hook_event_name":"PermissionRequest","agent_id":"sub-1","transcript_path":"/tmp/sub.jsonl"}"#
        let result = try run("permission-request", screens: [prompt, cleared],
                             watchToken: nil, watchMaxChecks: 2, input: input)
        #expect(result.statusCalls == ["blocked", "completed --auto-reset"])
        #expect(result.token == nil)
        #expect(result.exit == 0)
    }

    @Test func subagentPermissionRequestAfterNormalWatcherExitBlocksThenRestoresActive() throws {
        let prompt = "Would you like to run this command?\nPress Enter to confirm or Esc to cancel\n"
        let cleared = "Working (12s · esc to interrupt)\n"
        let input = #"{"hook_event_name":"PermissionRequest","agent_id":"sub-1","transcript_path":"/tmp/sub.jsonl"}"#
        let result = try run("permission-request", screens: [prompt, cleared],
                             watchToken: "", watchMaxChecks: 2, input: input)
        #expect(result.statusCalls == ["blocked", "active --blink"])
        #expect(result.token == "")
        #expect(result.exit == 0)
    }

    @Test func subagentPermissionRequestLeavesActiveWatcherAlone() throws {
        let input = #"{"hook_event_name":"PermissionRequest","agent_id":"sub-1","transcript_path":"/tmp/sub.jsonl"}"#
        let result = try run("permission-request", watchToken: "token\n", input: input)
        #expect(result.statusCalls.isEmpty)
        #expect(result.token == "token\n")
        #expect(result.exit == 0)
    }

    @Test func sessionStartCompactLeavesStatusAndWatcherAlone() throws {
        let input = #"{"hook_event_name":"SessionStart","source":"compact","transcript_path":"/tmp/main.jsonl"}"#
        let result = try run("session-start", input: input)
        #expect(result.statusCalls.isEmpty)
        #expect(result.token == "token\n")
        #expect(result.exit == 0)
    }

    @Test func mainToolEventCreatesEmptyTokenFileWhenMissingAndPreservesLiveToken() throws {
        let input = #"{"hook_event_name":"PreToolUse","transcript_path":"/tmp/main.jsonl"}"#
        let afterMissing = try run("pre-tool-use", watchToken: nil, input: input)
        #expect(afterMissing.statusCalls == ["active --blink"])
        #expect(afterMissing.token == "")
        #expect(afterMissing.exit == 0)

        let withLive = try run("post-tool-use", watchToken: "token\n", input: input)
        #expect(withLive.statusCalls == ["active --blink"])
        #expect(withLive.token == "token\n")
        #expect(withLive.exit == 0)

        let prompt = "Would you like to run this command?\nPress Enter to confirm or Esc to cancel\n"
        let cleared = "Working (12s · esc to interrupt)\n"
        let promoted = try run("pre-tool-use", screens: [prompt, cleared],
                               watchToken: "completed-1-2\n", watchMaxChecks: 2, input: input)
        #expect(promoted.statusCalls.count == 3)
        #expect(promoted.statusCalls.contains("blocked"))
        #expect(promoted.statusCalls.last == "active --blink")
        #expect(!promoted.statusCalls.contains("completed --auto-reset"))
        #expect(promoted.token == "")
        #expect(promoted.exit == 0)
    }

    @Test func watcherReChecksTokenAfterScreenReadForBothBranches() throws {
        let prompt = "Would you like to run this command?\nPress Enter to confirm or Esc to cancel\n"
        let cleared = "Working (12s · esc to interrupt)\n"
        let blocked = try run("", screens: [prompt], worker: true, supersedeTokenOnRead: 0)
        #expect(blocked.statusCalls.isEmpty)
        let afterClear = try run("", screens: [prompt, cleared], worker: true, supersedeTokenOnRead: 1)
        #expect(afterClear.statusCalls == ["blocked"])
    }
}
