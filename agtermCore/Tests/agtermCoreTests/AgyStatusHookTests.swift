import Foundation
import Testing

// Exercises the agy adapter shipped by the Help-menu installer, run under a real process chain that ends at
// `login`, so the owner walk never reaches the agents running the test suite itself.
struct AgyStatusHookTests {
    private static var hook: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("agterm/Resources/agent-status/agterm-agy-status.sh")
            .path
    }

    private static func makeDir() throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agterm-agy-hook-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func run(_ args: [String], payload: String = "", chain: [String] = ["login", "agy"], sessionID: String? = "sid",
                     extraEnv: [String: String] = [:], dir shared: URL? = nil) throws -> (stdout: String, calls: [String], status: Int32) {
        let fm = FileManager.default
        let dir = try shared ?? Self.makeDir()
        defer { if shared == nil { try? fm.removeItem(at: dir) } }

        let calls = dir.appendingPathComponent("calls")
        let wrapper = dir.appendingPathComponent("status-wrapper")
        let spawner = dir.appendingPathComponent("spawn-chain.sh")
        try "#!/bin/bash\nprintf '%s\\n' \"$*\" >> '\(calls.path)'\necho noise\n".writeExecutable(to: wrapper)
        try """
        #!/bin/bash
        levels=()
        while [ "$1" != "--" ]; do levels+=("$1"); shift; done
        shift
        if [ "${#levels[@]}" -eq 0 ]; then
          "$@"
          exit $?
        fi
        ( exec -a "${levels[0]}" /bin/bash "$0" "${levels[@]:1}" -- "$@" )
        exit $?
        """.writeExecutable(to: spawner)

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/bash")
        proc.arguments = [spawner.path] + chain + ["--", Self.hook] + args
        var environment = ["AGTERM_STATUS_WRAPPER": wrapper.path, "PATH": "/usr/bin:/bin", "TMPDIR": dir.path]
        environment["AGTERM_SESSION_ID"] = sessionID
        environment.merge(extraEnv) { _, new in new }
        proc.environment = environment
        let input = Pipe()
        let output = Pipe()
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = Pipe()
        try input.fileHandleForWriting.write(contentsOf: Data(payload.utf8))
        try input.fileHandleForWriting.close()
        try proc.run()
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        proc.waitUntilExit()

        let recorded = ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        return (stdout, recorded, proc.terminationStatus)
    }

    @Test(arguments: [#"{"hookEventName":"PreInvocation","lastUserInput":"","invocationNum":0}"#,
                      #"{"hookEventName":"PreInvocation","lastUserInput" : "","invocationNum":1}"#])
    func subagentInvocationPostsActiveOnlyWhileIdle(_ payload: String) throws {
        let result = try run(["invocation"], payload: payload)
        #expect(result.stdout == "{}\n")
        #expect(result.calls == ["active --blink --if-idle"])
    }

    @Test(arguments: ["ask_question", "ask_permission"])
    func askAllowsTheToolAndPostsBlocked(_ tool: String) throws {
        let result = try run(["ask"], payload: #"{"hookEventName":"PreToolUse","toolCall":{"name":"\#(tool)"}}"#)
        #expect(result.stdout == "{\"decision\":\"allow\"}\n")
        #expect(result.calls == ["blocked"])
    }

    private static let dialog = #"{"agent_state":"tool_use","tool_confirmation_pending":true}"#
    private static let working = #"{"agent_state":"working"}"#
    private static let idle = #"{"agent_state":"idle"}"#

    @Test(arguments: [
        ([dialog, dialog, working, idle], ["blocked", "active --blink", "idle"]),
        ([dialog, idle, idle], ["blocked", "idle"]),
        ([working, idle], []),
    ])
    func statusLineReportsTheApprovalDialogUntilItCloses(_ samples: [String], _ expected: [String]) throws {
        let dir = try Self.makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        for sample in samples {
            #expect(try run(["statusline"], payload: sample, dir: dir).stdout.isEmpty)
        }
        #expect(try run(["invocation"], payload: #"{"lastUserInput":"x"}"#, dir: dir).calls == expected + ["active --blink"])
    }

    @Test(arguments: [#"{"lastUserInput":"x","fullyIdle":true}"#, #"{"lastUserInput":"","fullyIdle":true}"#])
    func turnEndOutlivesTheStatusLinesIdle(_ finalStop: String) throws {
        let dir = try Self.makeDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        _ = try run(["statusline"], payload: Self.dialog, dir: dir)
        _ = try run(["stop"], payload: #"{"lastUserInput":"","fullyIdle":true}"#, dir: dir)
        _ = try run(["statusline"], payload: Self.working, dir: dir)
        _ = try run(["statusline"], payload: #"{"agent_state":"reviewing"}"#, dir: dir)
        _ = try run(["stop"], payload: finalStop, dir: dir)
        let result = try run(["statusline"], payload: Self.idle, dir: dir)
        #expect(result.calls == ["blocked", "active --blink", "completed --auto-reset"])
    }

    @Test func statusLineRunsTheUsersCommandWithItsInput() throws {
        let result = try run(["statusline", "cat; exit 3"], payload: Self.dialog, sessionID: nil)
        #expect(result.stdout == Self.dialog)
        #expect(result.status == 3)
        #expect(result.calls.isEmpty)
    }
}
