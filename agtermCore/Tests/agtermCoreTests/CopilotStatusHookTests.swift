import Foundation
import Testing

// Exercises the GitHub Copilot CLI adapter shipped by the Help-menu installer, run under a real process chain that
// ends at `login`, so the owner walk never reaches the agents running the test suite itself.
struct CopilotStatusHookTests {
    private static var hook: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("agterm/Resources/agent-status/agterm-copilot-status.sh")
            .path
    }

    private func run(_ action: String, payload: String = "", chain: [String] = ["login", "copilot"], sessionID: String? = "sid",
                     extraEnv: [String: String] = [:]) throws -> (stdout: String, calls: [String]) {
        let fm = FileManager.default
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("agterm-copilot-hook-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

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
        proc.arguments = [spawner.path] + chain + ["--", Self.hook, action]
        var environment = ["AGTERM_STATUS_WRAPPER": wrapper.path, "PATH": "/usr/bin:/bin"]
        environment["AGTERM_SESSION_ID"] = sessionID
        environment.merge(extraEnv) { _, new in new }
        proc.environment = environment
        let input = Pipe()
        let output = Pipe()
        let errors = Pipe()
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = errors
        try input.fileHandleForWriting.write(contentsOf: Data(payload.utf8))
        try input.fileHandleForWriting.close()
        try proc.run()
        let stdout = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let stderr = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        proc.waitUntilExit()
        #expect(proc.terminationStatus == 0)
        #expect(stderr.isEmpty, "\(stderr)")

        let recorded = ((try? String(contentsOf: calls, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        return (stdout, recorded)
    }

    private static func end(_ reason: String) -> String {
        #"{"sessionId":"s1","timestamp":1,"reason":"\#(reason)"}"#
    }

    @Test(arguments: ["stop", "end"])
    func subagentStopAndEndAreIgnored(_ action: String) throws {
        let payload = #"{"sessionId":"a1","timestamp":1,"stopReason":"end_turn","reason":"user_exit","agentId":"a1"}"#
        let result = try run(action, payload: payload)
        #expect(result.calls.isEmpty)
    }
}
