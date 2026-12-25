import Foundation
import Testing
@testable import agtermCore

struct RemoteSessionTests {
    private let daemon = ZmxSupport.daemonName(for: UUID())
    private let endpoint = ControlZmxEndpoint(executable: "/Applications/agterm.app/Contents/Resources/zmx/zmx",
                                              socketDirectory: "/tmp/agterm-zmx-abc123")

    // MARK: - what the remote shell actually runs

    @Test(arguments: ["/bin/sh", "/bin/zsh", "/bin/tcsh", "/opt/homebrew/bin/fish", "/usr/local/bin/fish", "/usr/bin/fish"]
        .filter(FileManager.default.isExecutableFile))
    func controlReachesTheCliWithEveryArgumentIntactUnderAnyLoginShell(shell: String) throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [0])
        let arguments = ["session", "new", "--parent", "p1", "--command", "tail -f 'my log' a\\b \\\\ end\\",
                         "--name", "it's", "--cwd", ""]

        let run = try fake.runRemote(RemoteSession.controlCommand(host: "buildbox", arguments: arguments), shell: shell,
                                     exporting: ["ZDOTDIR": fake.root.path])

        #expect(run.status == 0)
        #expect(try fake.calls() == [arguments + ["--json"]])
    }

    @Test func attachPassesTheEndpointAndGuardAsExactArguments() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        let zmx = try fake.installZmx()
        let endpoint = ControlZmxEndpoint(executable: zmx, socketDirectory: "/tmp/zmx dir")

        let run = try fake.runRemote(RemoteSession.attachCommand(host: "buildbox", endpoint: endpoint,
                                                                daemon: daemon))

        #expect(run.status == 0)
        #expect(try fake.recordedZmxDir() == "/tmp/zmx dir")
        let argv = try #require(try fake.calls().first)
        #expect(argv == ["attach", daemon, "/bin/sh", "-c",
                         "printf '%s\\n' 'agterm: remote session is gone'; exit 1"])
    }

    // attaching first created the daemon with the guard, which could end the origin's new pane too
    @Test func attachWaitsForADaemonThatShowsUpLateAndSaysSo() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        let zmx = try fake.installZmx()
        let socket = fake.root.appendingPathComponent(daemon)
        try fake.installSleep(creating: socket, onCall: 22)

        let run = try fake.runRemote(RemoteSession.attachCommand(
            host: "buildbox", endpoint: ControlZmxEndpoint(executable: zmx, socketDirectory: fake.root.path),
            daemon: daemon, lead: ZmxLeadAttachment(nonce: "n1", claim: false), awaitsDaemon: true))

        #expect(run.status == 0)
        #expect(FileManager.default.fileExists(atPath: socket.path), "it attached before the daemon was up")
        #expect(run.stdout == "\u{1B}]2;agterm-remote;n1:waiting\u{07}\u{1B}]2;agterm-remote;n1:started\u{07}")
        #expect(try fake.calls().map { Array($0.prefix(2)) } == [["attach", daemon]])
    }

    // an inherited ZMX_SESSION made attach switch session instead of attaching, past the create-only guard
    @Test func attachClearsTheAccountsOwnZmxSessionVariables() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        let zmx = try fake.installZmx()
        let endpoint = ControlZmxEndpoint(executable: zmx, socketDirectory: "/tmp/z")

        let run = try fake.runRemote(
            RemoteSession.attachCommand(host: "buildbox", endpoint: endpoint, daemon: daemon),
            exporting: ["ZMX_SESSION_PREFIX": "work-", "ZMX_SESSION": "someone-elses"])

        #expect(run.status == 0)
        #expect(try fake.recordedZmxSessionEnv() == "session=[] prefix=[] nodetach=[1]")
        #expect(try fake.recordedZmxDir() == "/tmp/z", "clearing them must not lose ZMX_DIR")
    }

    @Test func screenReachesZmxWithShellPunctuationIntact() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        let zmx = try fake.installZmx()
        let endpoint = ControlZmxEndpoint(executable: zmx, socketDirectory: "/tmp/z dir;$(touch pwned)'`x`")

        let run = try fake.runRemote(RemoteSession.screenCommand(host: "buildbox", endpoint: endpoint, daemon: daemon),
                                     exporting: ["ZMX_SESSION": "someone-elses"])

        #expect(run.status == 0)
        #expect(try fake.calls() == [["screen", daemon]])
        #expect(try fake.recordedZmxDir() == "/tmp/z dir;$(touch pwned)'`x`")
        #expect(try fake.recordedZmxSessionEnv().hasPrefix("session=[] prefix=[]"))
    }

    @Test func screenRefusesWhatItCannotPassSafely() {
        #expect(throws: RemoteSession.InvocationError.invalidSession) {
            try RemoteSession.screenCommand(host: "buildbox", endpoint: endpoint, daemon: "../other")
        }
        #expect(throws: RemoteSession.InvocationError.invalidEndpoint) {
            try RemoteSession.screenCommand(host: "buildbox", endpoint: ControlZmxEndpoint(executable: "/z\nrm", socketDirectory: "/tmp/z"),
                                            daemon: daemon)
        }
    }

    // MARK: - the pane command

    private static let modeReset = "\u{1B}[0m\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1006l\u{1B}[?1004l\u{1B}[?2004l\u{1B}[?2031l\u{1B}[?2048l"
        + "\u{1B}[=0u"

    @Test func thePaneCommandSurvivesTheExecGhosttyRunsItUnder() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH(exitCode: 23)
        let command = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint, daemon: daemon,
                                                          session: "build", pane: .left)
        // libghostty on macOS runs a surface command as `bash -c "exec -l <command>"`
        let run = try fake.runShell("exec -l " + command, shell: "/bin/bash")

        #expect(run.stdout == Self.modeReset)
        #expect(run.status == 23)
    }

    @Test func aLostConnectionReportsItAndWaitsWithoutPrintingANotice() async throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH(exitCode: 255)
        let command = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint, daemon: daemon,
                                                          session: "build", pane: .left,
                                                          lead: ZmxLeadAttachment(nonce: "n1", claim: true))

        // the fake gives the wrapper a pipe, so stty fails silently there: the command text is what pins it
        #expect(command.contains("stty -echo 2>/dev/null; cat >/dev/null"))
        let run = try fake.startShell(command)
        try await Task.sleep(for: .milliseconds(300))
        #expect(run.process.isRunning, "the pane holds until the app replaces it")
        try run.input.fileHandleForWriting.close()
        for await _ in run.exited {}
        let text = String(decoding: run.output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

        #expect(text == Self.modeReset + "\u{1B}]2;agterm-remote;n1:lost\u{07}\u{1B}[?25l",
                "echo goes off with the cursor, so no lock glyph")
        #expect(run.process.terminationStatus == 255)
    }

    // MARK: - validation

    @Test(arguments: ["build box", "box\nrm -rf /", "box\u{0}", "-oProxyCommand=x"])
    func hostileHostIsRefused(_ host: String) {
        #expect(throws: RemoteSession.InvocationError.self) {
            try RemoteSession.treeCommand(host: host)
        }
    }
}

/// Runs the remote half of an invocation through `/bin/sh` against recording stand-ins, so a quoting or
/// ordering regression fails rather than passing a substring check.
private struct FakeRemote {
    let root: URL
    private let log: URL
    private let zmxDirLog: URL
    private let zmxEnvLog: URL
    private let sshLog: URL

    init(directoryName: String = "fake-remote-\(UUID().uuidString)") throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(directoryName, isDirectory: true)
        log = root.appendingPathComponent("calls.log")
        zmxDirLog = root.appendingPathComponent("zmxdir.log")
        zmxEnvLog = root.appendingPathComponent("zmxenv.log")
        sshLog = root.appendingPathComponent("ssh.log")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        // the command under test appends the REAL install directories to PATH, so a test that forgets
        // `installAgtermctl` would otherwise resolve the machine's own CLI and drive the live terminal.
        // this sentinel makes that fail here instead of reaching outside the fixture.
        try write(name: "agtermctl", script: """
        printf '%s\\n' 'fake-remote: no agtermctl installed for this test' >&2
        exit 99
        """)
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }

    /// Exits with `exitCodes[n]` on its nth call, so a chain can be failed at a chosen stage.
    func installAgtermctl(exitCodes: [Int32]) throws {
        let cases = exitCodes.enumerated()
            .map { "  \($0.offset)) exit \($0.element) ;;" }
            .joined(separator: "\n")
        try write(name: "agtermctl", script: """
        \(recordArguments)
        n=$(grep -c '^\(Self.callSeparator)$' '\(log.path)')
        case $((n - 1)) in
        \(cases)
        esac
        exit 0
        """)
    }

    /// Stands in for ssh by running its LAST argument through a shell, which is what the real one does
    /// with the remote command. `-G` prints `config`, or nothing, and exits 0 like a real ssh dumping its
    /// effective config; it never reaches the remote command.
    func installSSH(exitCode: Int32? = nil, config: String? = nil) throws {
        let body = exitCode.map { "exit \($0)" } ?? #"/bin/sh -c "$last""#
        let dump = "if [ \"$1\" = -G ]; then printf '%s\\n' '\(config ?? "")'; exit 0; fi"
        try write(name: "ssh", script: """
        \(recordArguments(in: sshLog))
        for a in "$@"; do last=$a; done
        \(dump)
        \(body)
        """)
    }

    func installZmx() throws -> String {
        try write(name: "zmx", script: """
        \(recordArguments)
        printf '%s\\n' "$ZMX_DIR" >> '\(zmxDirLog.path)'
        printf 'session=[%s] prefix=[%s] nodetach=[%s]\\n' \\
          "${ZMX_SESSION-MISSING}" "${ZMX_SESSION_PREFIX-MISSING}" "${ZMX_NO_DETACH_KEY-MISSING}" \\
          >> '\(zmxEnvLog.path)'
        """)
        return root.appendingPathComponent("zmx").path
    }

    /// A `sleep` that returns at once and creates `file` on its nth call.
    func installSleep(creating file: URL, onCall count: Int) throws {
        let ticks = root.appendingPathComponent("ticks").path
        try write(name: "sleep", script: """
        n=0; [ ! -e '\(ticks)' ] || read -r n < '\(ticks)'
        n=$((n + 1)); echo $n > '\(ticks)'
        [ $n -lt \(count) ] || : > '\(file.path)'
        [ $n -lt 200 ] || kill $PPID
        """)
    }

    /// One line per argument, so an argument containing spaces stays one argument. `"$*"` would flatten
    /// the guard script into words and let a broken argv pass.
    private var recordArguments: String { recordArguments(in: log) }

    private func recordArguments(in file: URL) -> String {
        """
        for a in "$@"; do printf '%s\\n' "$a" >> '\(file.path)'; done
        printf '%s\\n' '\(Self.callSeparator)' >> '\(file.path)'
        """
    }

    private static let callSeparator = "<<<agterm-call>>>"

    /// `shell` stands in for the far side's login shell, which is what sshd actually runs the remote
    /// command through — not necessarily a POSIX one.
    func runRemote(_ argv: [String], shell: String = "/bin/sh",
                   exporting extra: [String: String] = [:]) throws -> (status: Int32, stdout: String) {
        try runShell(try #require(argv.last), shell: shell, exporting: extra)
    }

    /// The fake's directory goes FIRST, ahead of the real install locations the command under test
    /// appends, so these never resolve the machine's own agtermctl and drive the live terminal.
    func runShell(_ remote: String, shell: String = "/bin/sh",
                  exporting extra: [String: String] = [:]) throws -> (status: Int32, stdout: String) {
        let run = try startShell(remote, shell: shell, exporting: extra)
        try run.input.fileHandleForWriting.close()
        let data = run.output.fileHandleForReading.readDataToEndOfFile()
        run.process.waitUntilExit()
        return (run.process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    struct ShellRun {
        let process: Process
        let input: Pipe
        let output: Pipe
        /// Finishes when the shell ends: `waitUntilExit` from a thread other than the launching one can
        /// miss the exit and hang.
        let exited: AsyncStream<Void>
    }

    /// Starts `remote` with stdin on a pipe, for a command that waits on its terminal.
    func startShell(_ remote: String, shell: String = "/bin/sh",
                    exporting extra: [String: String] = [:]) throws -> ShellRun {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", remote]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = root.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        environment.merge(extra) { _, new in new }
        process.environment = environment
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = Pipe()
        let (exited, exit) = AsyncStream<Void>.makeStream()
        process.terminationHandler = { _ in exit.finish() }
        try process.run()
        return ShellRun(process: process, input: input, output: output, exited: exited)
    }

    func calls() throws -> [[String]] {
        try Self.calls(in: log)
    }

    private static func calls(in file: URL) throws -> [[String]] {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        var calls: [[String]] = []
        var current: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).dropLast() {
            if line == Self.callSeparator {
                calls.append(current)
                current = []
                continue
            }
            current.append(String(line))
        }
        return calls
    }

    func recordedZmxDir() throws -> String {
        try String(contentsOf: zmxDirLog, encoding: .utf8).trimmingCharacters(in: .newlines)
    }

    /// The zmx session variables as the invoked zmx saw them; `MISSING` marks one the argv never set.
    func recordedZmxSessionEnv() throws -> String {
        try String(contentsOf: zmxEnvLog, encoding: .utf8).trimmingCharacters(in: .newlines)
    }

    private func write(name: String, script: String) throws {
        let url = root.appendingPathComponent(name)
        try ("#!/bin/sh\n" + script + "\n").writeExecutable(to: url)
    }
}
