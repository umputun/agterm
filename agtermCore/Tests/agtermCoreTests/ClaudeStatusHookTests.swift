import Foundation
import Testing
@testable import agtermCore

// Exercises only the Claude adapter shipped by the Help-menu installer. Its guard is a claim about process
// TOPOLOGY, so each case builds a real chain of processes above the script rather than stubbing one out.
struct ClaudeStatusHookTests {
    private static let hook = script("agterm-claude-status.sh")

    private static func script(_ name: String) -> String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("agterm/Resources/agent-status/\(name)")
            .path
    }

    enum HookInput {
        case pipe(String)
        #if canImport(Darwin)
        case terminal(String)
        #endif
    }

    // spawns `chain` as nested processes — outermost first, one process per entry, each carrying that entry
    // as its argv[0] — and runs the adapter under the innermost one with `args`. `host:agent` builds a
    // runtime-hosted process instead: argv[0] is the host, argv[1] a script named after the agent.
    //
    // Every chain names its own boundary, because the adapter stops walking at `login`. Without one the test
    // would inherit whatever ancestry the runner happens to have, and `swift test` run from inside a Claude
    // session — the very thing this adapter exists for — would put a real `claude` above the fixture and turn
    // the owner cases silent. The boundary makes each case depend only on the processes it builds.
    private func run(chain: [String], args: [String], sessionID: String? = "sid", hook: String = hook,
                     extraEnv: [String: String] = [:], input: HookInput = .pipe("")) throws -> (calls: [String], exit: Int32) {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agterm-claude-hook-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        let calls = dir.appendingPathComponent("calls")
        let wrapper = dir.appendingPathComponent("status-wrapper")
        let spawner = dir.appendingPathComponent("spawn-chain.sh")
        try "#!/bin/bash\nprintf '%s\\n' \"$*\" >> '\(calls.path)'\n".writeExecutable(to: wrapper)
        // each level re-enters this script with one fewer name. The subshell is what makes the level a
        // separate process: `exec -a` replaces its own process, so without the fork the whole chain would
        // collapse onto one pid, and the trailing `exit` keeps bash from optimizing that fork away.
        try """
        #!/bin/bash
        set -u
        dir=$(cd "$(dirname "$0")" && pwd)
        levels=()
        while [ "$#" -gt 0 ] && [ "$1" != "--" ]; do levels+=("$1"); shift; done
        shift
        if [ "${#levels[@]}" -eq 0 ]; then
          "$@"
          exit $?
        fi
        first=${levels[0]}
        rest=("${levels[@]:1}")
        case "$first" in
          *:*) ( exec -a "${first%%:*}" /bin/bash "$dir/${first#*:}" ${rest[@]+"${rest[@]}"} -- "$@" ) ;;
          *)   ( exec -a "$first" /bin/bash "$0" ${rest[@]+"${rest[@]}"} -- "$@" ) ;;
        esac
        exit $?
        """.writeExecutable(to: spawner)
        // a hosted level needs the spawner under the agent's own name, so the walk reads it as argv[1]
        for level in chain where level.contains(":") {
            try fm.copyItem(at: spawner, to: dir.appendingPathComponent(String(level.split(separator: ":")[1])))
        }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [spawner.path] + chain + ["--", hook] + args
        var environment = [
            "AGTERM_STATUS_WRAPPER": wrapper.path,
            "AGTERMCTL": wrapper.path,
            "AGTERM_SOCKET": "/tmp/agterm.sock",
            "PATH": "/usr/bin:/bin",
        ]
        environment["AGTERM_SESSION_ID"] = sessionID
        environment.merge(extraEnv) { _, new in new }
        proc.environment = environment
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        #if canImport(Darwin)
        var ptyFD: Int32 = -1
        defer { if ptyFD >= 0 { close(ptyFD) } }
        #endif
        switch input {
        case .pipe(let text):
            let pipe = Pipe()
            try pipe.fileHandleForWriting.write(contentsOf: Data(text.utf8))
            try pipe.fileHandleForWriting.close()
            proc.standardInput = pipe
        #if canImport(Darwin)
        case .terminal(let text):
            ptyFD = posix_openpt(O_RDWR | O_NOCTTY)
            guard ptyFD >= 0, grantpt(ptyFD) == 0, unlockpt(ptyFD) == 0, let name = ptsname(ptyFD) else {
                throw POSIXError(.EIO)
            }
            let ttyFD = open(name, O_RDWR | O_NOCTTY)
            guard ttyFD >= 0 else { throw POSIXError(.EIO) }
            let typed = Array((text + "\n\u{04}").utf8)
            guard write(ptyFD, typed, typed.count) == typed.count else { throw POSIXError(.EIO) }
            proc.standardInput = FileHandle(fileDescriptor: ttyFD, closeOnDealloc: true)
        #endif
        }
        try proc.run()
        proc.waitUntilExit()

        let recorded = ((try? String(contentsOf: calls, encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
        return (recorded, proc.terminationStatus)
    }

    @Test func paneAgentDelegatesWithArgvVerbatim() throws {
        // one agent between the hook and the pane: the firing agent owns the row, so the call goes through
        // with every argument intact — the flags are the wrapper's, and a user may have appended more
        let result = try run(chain: ["login", "claude"], args: ["completed", "--auto-reset", "--pane", "right"])
        #expect(result.calls == ["completed --auto-reset --pane right"])
        #expect(result.exit == 0)
    }

    enum Keys {
        case phone, foreign, missing, noHome
    }

    private func runQuestion(chain: [String] = ["login", "claude"], sessionID: String? = "sid", keys: Keys = .phone,
                             extraEnv: [String: String] = [:]) throws -> (calls: [String], exit: Int32) {
        let home = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agterm-question-home-\(UUID().uuidString)")
        let file = home.appendingPathComponent(".ssh/authorized_keys")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        switch keys {
        case .phone:
            let blob = try PhoneKey.parse(Self.phoneKey).blob
            try AuthorizedPhones.entryLine(AuthorizedPhone(id: UUID(), paired: "2026-12-06", name: "Pocket"), blob: blob).write(to: file)
        case .foreign:
            try Data("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El mine\n".utf8).write(to: file)
        case .missing, .noHome:
            break
        }
        var env = ["AGTERM_PANE_ID": "pid"]
        if keys != .noHome { env["HOME"] = home.path }
        return try run(chain: chain, args: [], sessionID: sessionID, hook: Self.script("agterm-claude-question.sh"),
                       extraEnv: env.merging(extraEnv) { _, new in new })
    }

    private static let phoneKey = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBB0YWn5nI3/jcOIN+av2gXa399urzWd1fBZRbanwNs2n2UVPMidCTr3W5gIQZZTSQXcqNM7FLTukswiL2udTvGI="

    @Test func questionHookRunsTheCommandOnThePanesOwnSocket() throws {
        let result = try runQuestion()
        #expect(result.calls == ["agent-question --socket /tmp/agterm.sock"])
        #expect(result.exit == 0)
        #expect(try runQuestion(extraEnv: ["AGTERM_SOCKET": ""]).calls == ["agent-question"])
    }

    @Test func questionHookOfASpawnedAgentStaysSilent() throws {
        let result = try runQuestion(chain: ["login", "claude", "zsh", "claude"])
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func questionHookOutsideAPaneStaysSilent() throws {
        for result in [try runQuestion(sessionID: nil), try runQuestion(extraEnv: ["AGTERM_PANE_ID": ""])] {
            #expect(result.calls.isEmpty)
            #expect(result.exit == 0)
        }
    }

    @Test(arguments: [Keys.missing, .foreign, .noHome])
    func questionHookWithNoPhonePairedLeavesTheQuestionToClaude(keys: Keys) throws {
        let result = try runQuestion(keys: keys)
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func questionHookWithoutTheCLILeavesTheQuestionToClaude() throws {
        let result = try runQuestion(extraEnv: ["AGTERMCTL": "/nonexistent/agtermctl"])
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func spawnedWorkerStaysSilent() throws {
        // a second agent above ours means another agent spawned this one, so its status belongs to a session
        // that is not the pane's — the row it would repaint is the SPAWNER's
        let result = try run(chain: ["login", "claude", "zsh", "claude"], args: ["completed", "--auto-reset"])
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func workerSpawnedByAgyStaysSilent() throws {
        let result = try run(chain: ["login", "agy", "zsh", "claude"], args: ["completed", "--auto-reset"])
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func workerSpawnedByCopilotStaysSilent() throws {
        let result = try run(chain: ["login", "copilot", "zsh", "claude"], args: ["completed", "--auto-reset"])
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func nonExecLauncherChainCountsAsOneAgent() throws {
        let result = try run(chain: ["login", "claude", "claude", "node:claude"], args: ["active", "--blink"])
        #expect(result.calls == ["active --blink"])
        #expect(result.exit == 0)
    }

    @Test func workerUnderLauncherChainStaysSilent() throws {
        let result = try run(chain: ["login", "claude", "claude", "zsh", "claude", "claude"],
                             args: ["completed", "--auto-reset"])
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func integrationDrivenSpawnerIsCounted() throws {
        // agterm detects agents by two mechanisms — own hooks (claude, codex, …) and the shell
        // integration's AGTERM_AGENT_RE (gemini, cursor-agent, aider, crush, goose). Both are spawners
        // to this walk: a claude worker under gemini must not repaint the gemini pane.
        let result = try run(chain: ["login", "gemini", "claude"], args: ["completed", "--auto-reset"])
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func overriddenAgentRegexExtendsTheSet() throws {
        // integration.sh documents overriding AGTERM_AGENT_RE, and on the bash/zsh path an exported
        // override reaches this process — an agent only the override names is a spawner all the same
        let result = try run(chain: ["login", "my-agent", "claude"], args: ["completed", "--auto-reset"],
                             extraEnv: ["AGTERM_AGENT_RE": "^(my-agent)([[:space:]]|$)"])
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func invalidOverrideRegexFailsOpen() throws {
        // fish and RE_MATCH_PCRE zsh accept PCRE, so an override can be valid in the shell that set it
        // and invalid as the ERE this script matches with — that case must degrade to the literal list
        // (the pane's own agent keeps reporting), never to an error or a false silence
        let result = try run(chain: ["login", "claude"], args: ["completed", "--auto-reset"],
                             extraEnv: ["AGTERM_AGENT_RE": "^(?i)(my-agent)$"])
        #expect(result.calls == ["completed --auto-reset"])
        #expect(result.exit == 0)
    }

    @Test func workerUnderScriptStaysSilent() throws {
        // the topology a tty test gets wrong: script/expect give the worker a fresh pty, so it would
        // look pane-owning by terminal state. The walk reads the chain instead — the intermediate
        // process doesn't hide the spawning agent above it.
        let result = try run(chain: ["login", "claude", "script", "claude"], args: ["completed", "--auto-reset"])
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func exhaustedWalkFailsOpen() throws {
        // more processes above the agent than the 8-hop bound: the walk gives up without reaching a
        // verdict and delegates — a missed guard is the pre-adapter behavior, a false silence is a bug
        // with no symptom
        let deep = ["login", "claude"] + Array(repeating: "sh", count: 8) + ["claude"]
        let result = try run(chain: deep, args: ["completed", "--auto-reset"])
        #expect(result.calls == ["completed --auto-reset"])
        #expect(result.exit == 0)
    }

    @Test func runtimeHostedAgentIsCountedThroughArgv1() throws {
        // a node/bun-hosted CLI presents as `node …/claude`, so argv[0] alone would miss it and the worker
        // would report. Counting it makes this the same two-agent chain as above.
        let result = try run(chain: ["login", "claude", "zsh", "node:claude"], args: ["active", "--blink"])
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }

    @Test func walkStopsAtThePaneBoundary() throws {
        // an agent BEYOND the pane boundary is not this pane's business: the walk stops at `login`, so the
        // outer claude is never counted and the inner one still reads as the pane's own agent
        let result = try run(chain: ["claude", "login", "claude"], args: ["active", "--blink"])
        #expect(result.calls == ["active --blink"])
        #expect(result.exit == 0)
    }

    @Test func isAgentCoversTheShippedDefaultRegexNames() throws {
        // the script's own comment states this invariant in prose and round 1 of #461 shipped it broken:
        // a name added to the default regex and forgotten here stops counting that agent as a spawner
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let integration = try String(contentsOf: root
            .appendingPathComponent("agterm/Resources/agent-status/shell/integration.sh"), encoding: .utf8)
        guard let alternation = integration
            .components(separatedBy: "AGTERM_AGENT_RE:=^(").dropFirst().first?
            .components(separatedBy: ")").first, !alternation.isEmpty else {
            Issue.record("integration.sh must define the default AGTERM_AGENT_RE as an anchored alternation")
            return
        }
        let ownerText = try String(contentsOf: root
            .appendingPathComponent("agterm/Resources/agent-status/agent-owner.sh"), encoding: .utf8)
        guard let arm = ownerText.components(separatedBy: "case \"$1\" in ").dropFirst().first?
            .components(separatedBy: ")").first else {
            Issue.record("agent-owner.sh must classify agents with a `case \"$1\" in ... )` arm")
            return
        }
        let literals = Set(arm.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) })
        // subset, never equality: the arm also carries the hook-driven agents, which the regex must not
        for name in alternation.components(separatedBy: "|") {
            #expect(literals.contains(name), "is_agent must count \(name) from integration.sh's default regex")
        }
    }

    private static func payload(_ event: String, agentID: String? = nil, tasks: String? = nil) -> String {
        var fields = [#""session_id":"s1""#, #""hook_event_name":"\#(event)""#]
        if let agentID { fields.append(#""agent_id":"\#(agentID)""#) }
        if let tasks { fields.append(#""background_tasks":\#(tasks)"#) }
        return "{" + fields.joined(separator: ",") + "}"
    }

    private static let runningSubagent = #"[{"id":"a1","type":"subagent","status":"running","description":"d"}]"#
    private static let runningWorkflow = #"[{"id":"w1","type":"workflow","status":"running","name":"n"}]"#
    private static let runningShell = #"[{"id":"b1","type":"shell","status":"running","description":"d","command":"c"}]"#

    @Test func subagentActiveGainsIfIdle() throws {
        let result = try run(chain: ["login", "claude"], args: ["active", "--blink"],
                             input: .pipe(Self.payload("PostToolUse", agentID: "a1")))
        #expect(result.calls == ["active --blink --if-idle"])
    }

    @Test func mainActivePostsArgv() throws {
        let result = try run(chain: ["login", "claude"], args: ["active", "--blink"], input: .pipe(Self.payload("PostToolUse")))
        #expect(result.calls == ["active --blink"])
    }

    @Test func subagentActiveKeepsItsFlags() throws {
        let result = try run(chain: ["login", "claude"], args: ["active", "--color", "#4A9EFF"],
                             input: .pipe(Self.payload("PreToolUse", agentID: "a1")))
        #expect(result.calls == ["active --color #4A9EFF --if-idle"])
    }

    @Test func subagentBlockedPostsArgv() throws {
        let result = try run(chain: ["login", "claude"], args: ["blocked"],
                             input: .pipe(Self.payload("PermissionRequest", agentID: "a1")))
        #expect(result.calls == ["blocked"])
    }

    @Test func subagentStopCompletedPostsArgv() throws {
        let result = try run(chain: ["login", "claude"], args: ["completed"],
                             input: .pipe(Self.payload("SubagentStop", agentID: "a1", tasks: Self.runningSubagent)))
        #expect(result.calls == ["completed"])
    }

    @Test(arguments: [runningSubagent, runningWorkflow, runningShell])
    func stopWithARunningAgentStaysActive(_ tasks: String) throws {
        let result = try run(chain: ["login", "claude"], args: ["completed", "--auto-reset"],
                             input: .pipe(Self.payload("Stop", tasks: tasks)))
        #expect(result.calls == ["active --blink"])
    }

    @Test func stopWithOnlyAShellCompletesWhenShellsAreIgnored() throws {
        let result = try run(chain: ["login", "claude"], args: ["completed", "--auto-reset"],
                             extraEnv: ["AGTERM_CLAUDE_IGNORE_SHELLS": "1"], input: .pipe(Self.payload("Stop", tasks: Self.runningShell)))
        #expect(result.calls == ["completed --auto-reset"])
    }

    @Test(arguments: [runningSubagent, runningWorkflow])
    func stopWithARunningAgentStaysActiveWhenShellsAreIgnored(_ agent: String) throws {
        let tasks = "[" + Self.runningShell.dropFirst().dropLast() + "," + agent.dropFirst()
        let result = try run(chain: ["login", "claude"], args: ["completed", "--auto-reset"],
                             extraEnv: ["AGTERM_CLAUDE_IGNORE_SHELLS": "1"], input: .pipe(Self.payload("Stop", tasks: tasks)))
        #expect(result.calls == ["active --blink"])
    }

    @Test(arguments: ["", "0", "yes"])
    func stopWithAShellStaysActiveUnlessIgnoreIsOne(_ value: String) throws {
        let result = try run(chain: ["login", "claude"], args: ["completed", "--auto-reset"],
                             extraEnv: ["AGTERM_CLAUDE_IGNORE_SHELLS": value], input: .pipe(Self.payload("Stop", tasks: Self.runningShell)))
        #expect(result.calls == ["active --blink"])
    }

    @Test(arguments: [runningSubagent, runningShell])
    func stopRewriteDropsTheCompletionFlags(_ tasks: String) throws {
        let result = try run(chain: ["login", "claude"],
                             args: ["completed", "--auto-reset", "--sound", "Glass", "--color", "#4A9EFF"],
                             input: .pipe(Self.payload("Stop", tasks: tasks)))
        #expect(result.calls == ["active --blink"])
    }

    @Test(arguments: [
        "[]",
        #"[{"id":"a1","type":"subagent","status":"completed","description":"d"}]"#,
        #"[{"id":"b1","type":"shell","status":"completed","description":"d","command":"c"}]"#,
        #"[{"id":"m1","type":"monitor","status":"running","description":"d"}]"#,
    ])
    func stopWithNoRunningAgentCompletes(_ tasks: String) throws {
        let result = try run(chain: ["login", "claude"], args: ["completed", "--auto-reset"],
                             input: .pipe(Self.payload("Stop", tasks: tasks)))
        #expect(result.calls == ["completed --auto-reset"])
    }

    @Test func stopWithoutBackgroundTasksPostsArgv() throws {
        let result = try run(chain: ["login", "claude"], args: ["completed", "--auto-reset"], input: .pipe(Self.payload("Stop")))
        #expect(result.calls == ["completed --auto-reset"])
    }

    @Test func stopWithAnotherStatePostsArgv() throws {
        let result = try run(chain: ["login", "claude"], args: ["active", "--color", "#4A9EFF", "--shape", "square"],
                             input: .pipe(Self.payload("Stop", tasks: Self.runningSubagent)))
        #expect(result.calls == ["active --color #4A9EFF --shape square"])
    }

    @Test(arguments: ["", "not json", #"{"agent_id":"#])
    func emptyOrUnreadableInputPostsArgv(_ text: String) throws {
        let result = try run(chain: ["login", "claude"], args: ["active", "--blink"], input: .pipe(text))
        #expect(result.calls == ["active --blink"])
        #expect(result.exit == 0)
    }

    #if canImport(Darwin)
    @Test func terminalInputIsNotRead() throws {
        let result = try run(chain: ["login", "claude"], args: ["active"],
                             input: .terminal(Self.payload("PostToolUse", agentID: "a1")))
        #expect(result.calls == ["active"])
        #expect(result.exit == 0)
    }
    #endif

    @Test func linuxReadsThePayloadWithJq() throws {
        // regression: a GNUstep /usr/bin/plutil, which rejects -extract raw, must not shadow jq on linux
        let fm = FileManager.default
        let bin = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agterm-jq-\(UUID().uuidString)")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: bin) }
        try "#!/bin/sh\ncat >/dev/null\necho a1\n".writeExecutable(to: bin.appendingPathComponent("jq"))

        let result = try run(chain: ["login", "claude"], args: ["active"], extraEnv: ["OSTYPE": "linux-gnu", "PATH": "\(bin.path):/usr/bin:/bin"],
                             input: .pipe(Self.payload("PostToolUse")))

        #expect(result.calls == ["active --if-idle"])
    }

    @Test func noParserPostsArgv() throws {
        let fm = FileManager.default
        let bin = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agterm-nojq-\(UUID().uuidString)")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: bin) }
        for tool in ["ps", "dirname"] {
            let path = try #require(["/bin/\(tool)", "/usr/bin/\(tool)"].first { fm.fileExists(atPath: $0) })
            try fm.createSymbolicLink(at: bin.appendingPathComponent(tool), withDestinationURL: URL(fileURLWithPath: path))
        }
        try fm.createSymbolicLink(at: bin.appendingPathComponent("bash"), withDestinationURL: URL(fileURLWithPath: "/bin/bash"))

        let result = try run(chain: ["login", "claude"], args: ["active"], extraEnv: ["OSTYPE": "linux-gnu", "PATH": bin.path],
                             input: .pipe(Self.payload("PostToolUse", agentID: "a1")))

        #expect(result.calls == ["active"])
    }

    @Test func outsideAgtermExitsSilently() throws {
        // no session id: nothing to address, and a hook must never fail the turn it fired from
        let result = try run(chain: ["login", "claude"], args: ["completed", "--auto-reset"], sessionID: nil)
        #expect(result.calls.isEmpty)
        #expect(result.exit == 0)
    }
}
