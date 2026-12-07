import Foundation
import Testing
@testable import agtermCore

struct RemoteSessionTests {
    @Test func aForwardOfItsOwnSwitchesMultiplexingOffAndFailsOnABusyPort() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH(exitCode: 0, config: "serveraliveinterval 15")
        let command = try RemoteSession.forwardCommand(host: "box", spec: "localhost:5001:localhost:3000")
        #expect(command.prefix(2) == ["/bin/sh", "-c"])
        _ = try fake.runShell(command[2])

        #expect(try fake.sshCalls().last == [
            "-T", "-N", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "-o", "ControlMaster=no", "-o", "ControlPath=none",
            "-o", "ExitOnForwardFailure=yes", "-L", "localhost:5001:localhost:3000", "box",
        ])
        #expect(throws: (any Error).self) { try RemoteSession.forwardCommand(host: "-oProxyCommand=x", spec: "a") }
    }

    // regression: a forward of its own with no keepalive outlives a half-open link with the page's port dead
    @Test(arguments: zip(["serveraliveinterval 0", "serveraliveinterval 15", ""], [true, false, false]))
    func aForwardOfItsOwnGetsKeepAliveOnlyWhenTheUsersConfigSetsNone(config: String, added: Bool) throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH(exitCode: 0, config: config)
        let command = try RemoteSession.forwardCommand(host: "box", spec: "localhost:5001:localhost:3000")
        _ = try fake.runShell(command[2])

        let calls = try fake.sshCalls()
        #expect(calls.count == 2)
        #expect(calls.first?.prefix(3) == ["-G", "-T", "-N"], "the check sees the forward's own options")
        #expect((calls.last ?? []).contains("ServerAliveInterval=5") == added)
        #expect(calls.last?.suffix(3) == ["-L", "localhost:5001:localhost:3000", "box"])
    }

    @Test func aPooledForwardIsAddedCancelledAndCheckedThroughItsControlSocket() throws {
        #expect(try RemoteSession.forwardControlCommand("forward", host: "box", controlPath: "/tmp/m", spec: "s") ==
            ["ssh", "-O", "forward", "-o", "ControlPath=/tmp/m", "-L", "s", "box"])
        #expect(try RemoteSession.forwardControlCommand("check", host: "box", controlPath: "/tmp/m") ==
            ["ssh", "-O", "check", "-o", "ControlPath=/tmp/m", "box"])
    }

    @Test func theConnectionsPidIsReadFromItsCheck() {
        #expect(RemoteSession.connectionPID("Master running (pid=4242)\r\n") == 4242)
        #expect(RemoteSession.connectionPID("Control socket connect(/tmp/m): No such file or directory") == nil)
    }

    private let daemon = ZmxSupport.daemonName(for: UUID())
    private let endpoint = ControlZmxEndpoint(executable: "/Applications/agterm.app/Contents/Resources/zmx/zmx",
                                              socketDirectory: "/tmp/agterm-zmx-abc123")

    // MARK: - ssh options

    @Test func treeIsNonInteractiveAndBounded() throws {
        let argv = try RemoteSession.treeCommand(host: "buildbox", connectTimeout: 12)
        #expect(argv.prefix(7) == ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=12", "buildbox"])
        #expect(argv.count == 8)
    }

    @Test func theFarSidePathReachesACLIInstalledUnderTheUsersHome() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-path-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try "#!/bin/sh\n".writeExecutable(to: bin.appendingPathComponent("agterm-path-probe"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", RemoteSession.cliPathPrefix + "; command -v agterm-path-probe; printf '%s' \"$PATH\""]
        process.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()

        let lines = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).split(separator: "\n")
        #expect(lines.first.map(String.init) == bin.appendingPathComponent("agterm-path-probe").path)
        #expect(lines.last.map(String.init) == "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin:\(home.path)/.local/bin")
    }

    @Test(arguments: [nil, "/tmp/p-0"] as [String?])
    func everyRemoteCommandReadsBackFromItsArgv(pool: String?) throws {
        let host = "buildbox"
        let plain = [try RemoteSession.treeCommand(host: host, controlPath: pool),
                     try RemoteSession.presentCommand(host: host, session: "0F1E2D3C", controlPath: pool),
                     try RemoteSession.catalogCommand(host: host, controlPath: pool),
                     try RemoteSession.pageServeCommand(host: host, token: "t1", controlPath: pool),
                     try RemoteSession.pasteReceiveCommand(host: host, controlPath: pool),
                     try RemoteSession.phonePushCommand(host: host, key: "ecdsa-sha2-nistp256 AAAA", clear: false, controlPath: pool),
                     try RemoteSession.controlCommand(host: host, arguments: ["version"], controlPath: pool),
                     try RemoteSession.probeCommand(host: host, controlPath: pool)]
        let terminals = [try RemoteSession.runJobCommand(host: host, job: "j1", controlPath: pool),
                         try RemoteSession.attachCommand(host: host, endpoint: endpoint, daemon: daemon,
                                                         lead: ZmxLeadAttachment(claim: true), controlPath: pool)]

        for argv in plain + terminals {
            let command = try #require(RemoteCommand(argv: argv))
            #expect(command.line == argv.last)
            #expect(argv.dropLast().last == host)
        }
        #expect(plain.allSatisfy { RemoteCommand(argv: $0)?.pty == false })
        #expect(terminals.allSatisfy { RemoteCommand(argv: $0)?.pty == true })
    }

    @Test func anArgvWithNoRemoteCommandReadsAsNone() throws {
        #expect(RemoteCommand(argv: try RemoteSession.forwardCommand(host: "buildbox", spec: "1:localhost:2")) == nil)
        #expect(RemoteCommand(argv: try RemoteSession.forwardControlCommand("check", host: "buildbox", controlPath: "/tmp/p-0")) == nil)
        #expect(RemoteCommand(argv: []) == nil)
    }

    @Test func aPooledCommandRidesItsConnectionAndAnUnpooledOneIsUnchanged() throws {
        let pooled = try RemoteSession.presentCommand(host: "buildbox", session: "0F1E2D3C", controlPath: "/tmp/p-0")
        let plain = try RemoteSession.presentCommand(host: "buildbox", session: "0F1E2D3C")

        #expect(pooled.prefix(13) == ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
                                      "-o", "ControlMaster=auto", "-o", "ControlPath=/tmp/p-0", "-o", "ControlPersist=60",
                                      "buildbox"])
        #expect(Array(pooled.suffix(1)) == Array(plain.suffix(1)))
    }

    @Test func aPooledPaneAttachesOnceItsConnectionAnswers() throws {
        let bin = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-ssh-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: bin) }
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try """
        #!/bin/sh
        case "$*" in *"-O check"*) exit 0;; *" -G "*) exit 0;; esac
        echo attached; exit 0
        """.writeExecutable(to: bin.appendingPathComponent("ssh"))
        let line = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint, daemon: daemon, session: "s",
                                                       pane: .left, lead: ZmxLeadAttachment(claim: false),
                                                       controlPath: "/tmp/p-0")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", line]
        process.environment = ["PATH": bin.path + ":/usr/bin:/bin"]
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        process.waitUntilExit()

        #expect(String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("attached"))
        #expect(process.terminationStatus == 0)
        #expect(line.contains("if agterm_connection_wait; then"))
        #expect(line.contains("else status=255; fi"), "no master is a lost connection, which takes the reconnect path")
    }

    @Test func anUnpooledPaneScriptHasNoConnectionWait() throws {
        let line = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint, daemon: daemon, session: "s",
                                                       pane: .left, lead: ZmxLeadAttachment(claim: false))

        #expect(!line.contains("agterm_connection_wait"))
        #expect(!line.contains("ControlPath"))
    }

    @Test func aJobHelperWaitsForItsConnectionOrSaysThereIsNone() {
        let line = RemoteSession.waitingForConnection("'ssh' 'job'", host: "buildbox", controlPath: "/tmp/p-0")

        #expect(line.contains("agterm_connection_wait || {"))
        #expect(line.contains("no connection to buildbox"))
        #expect(line.contains("exit 255"))
    }

    @Test func presentIsNonInteractiveAndRunsTheBridgeForThatSession() throws {
        let argv = try RemoteSession.presentCommand(host: "buildbox", session: "0F1E2D3C")

        #expect(argv.prefix(7) == ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "buildbox"])
        #expect(argv.count == 8)
        #expect(argv[7].contains(RemoteSession.cliPathPrefix), "sshd's PATH does not reach an installed CLI")
    }

    @Test func presentRunsTheBridgeForExactlyThatSession() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [0])

        let run = try fake.runRemote(RemoteSession.presentCommand(host: "buildbox", session: "s1;rm"))

        #expect(run.status == 0)
        #expect(try fake.calls() == [["zmx", "present", "s1;rm"]],
                "a shell metacharacter in the id reaches the bridge as one argument and runs nothing")
    }

    @Test(arguments: ["", "s 1", "s1\u{1B}[31m"])
    func presentRefusesASessionThatIsNotAPlainToken(_ session: String) {
        #expect(throws: RemoteSession.InvocationError.invalidSession) {
            try RemoteSession.presentCommand(host: "buildbox", session: session)
        }
    }

    @Test func presentRefusesAHostileHost() {
        #expect(throws: RemoteSession.InvocationError.invalidHost) {
            try RemoteSession.presentCommand(host: "-oProxyCommand=touch /tmp/pwned", session: "s1")
        }
    }

    @Test func runJobForcesAPtyAndReachesTheInstalledCli() throws {
        let argv = try RemoteSession.runJobCommand(host: "buildbox", job: "job-1")

        #expect(argv.prefix(7) == ["ssh", "-tt", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "buildbox"])
        #expect(argv.count == 8)
        #expect(argv[7].contains(RemoteSession.cliPathPrefix))
    }

    @Test func runJobRunsTheHelperForExactlyThatJob() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [0])

        let run = try fake.runRemote(RemoteSession.runJobCommand(host: "buildbox", job: "j1;rm"))

        #expect(run.status == 0)
        #expect(try fake.calls() == [["session", "overlay", "run-job", "j1;rm"]])
    }

    @Test func runJobPassesTheOfferTokenAndRefusesAnUnplainOne() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [0])

        let run = try fake.runRemote(RemoteSession.runJobCommand(host: "buildbox", job: "j1", token: "t-1"))

        #expect(run.status == 0)
        #expect(try fake.calls() == [["session", "overlay", "run-job", "j1", "--token", "t-1"]])
        #expect(throws: RemoteSession.InvocationError.invalidSession) {
            try RemoteSession.runJobCommand(host: "buildbox", job: "j1", token: "t 1")
        }
    }

    @Test(arguments: ["", "j 1", "j1\u{1B}[31m"])
    func runJobRefusesAJobThatIsNotAPlainToken(_ job: String) {
        #expect(throws: RemoteSession.InvocationError.invalidSession) {
            try RemoteSession.runJobCommand(host: "buildbox", job: job)
        }
    }

    @Test func pageServeUsesPlainStdioAndReachesTheInstalledCli() throws {
        let argv = try RemoteSession.pageServeCommand(host: "buildbox", token: "tok-1")

        #expect(argv.prefix(7) == ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "buildbox"])
        #expect(argv.count == 8)
        #expect(argv[7].contains(RemoteSession.cliPathPrefix))
    }

    @Test func pageServeRunsTheHelperForExactlyThatToken() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [0])

        let run = try fake.runRemote(RemoteSession.pageServeCommand(host: "buildbox", token: "t1;rm"))

        #expect(run.status == 0)
        #expect(try fake.calls() == [["session", "overlay", "page-serve", "t1;rm"]])
    }

    @Test(arguments: ["", "t 1", "t1\u{1B}[31m"])
    func pageServeRefusesATokenThatIsNotAPlainToken(_ token: String) {
        #expect(throws: RemoteSession.InvocationError.invalidSession) {
            try RemoteSession.pageServeCommand(host: "buildbox", token: token)
        }
    }

    @Test func pageServeRefusesAnInvalidHost() {
        #expect(throws: (any Error).self) { try RemoteSession.pageServeCommand(host: "-oProxyCommand=x", token: "t1") }
    }

    @Test func phonePushCarriesTheKeyLineAsOneArgumentToTheInstalledCli() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [0, 0])
        let key = "ecdsa-sha2-nistp256 AAAA'b $(x) iphone"

        _ = try fake.runRemote(try RemoteSession.phonePushCommand(host: "buildbox", key: key, clear: false))
        _ = try fake.runRemote(try RemoteSession.phonePushCommand(host: "buildbox", key: key, clear: true))

        #expect(try fake.calls() == [["phone", "push", "--key", key], ["phone", "push", "--key", key, "--clear"]])
        #expect(throws: (any Error).self) { try RemoteSession.phonePushCommand(host: "-oProxyCommand=x", key: key, clear: false) }
    }

    @Test func pasteReceiveUsesPlainStdioAndReachesTheInstalledCli() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [0])

        let argv = try RemoteSession.pasteReceiveCommand(host: "buildbox", controlPath: "/tmp/m")
        let run = try fake.runRemote(argv)

        #expect(argv.prefix(2) == ["ssh", "-T"])
        #expect(argv.contains("ControlPath=/tmp/m"))
        #expect(argv.last?.contains(RemoteSession.cliPathPrefix) == true)
        #expect(run.status == 0)
        #expect(try fake.calls() == [["paste", "receive"]])
        #expect(throws: (any Error).self) { try RemoteSession.pasteReceiveCommand(host: "-oProxyCommand=x") }
    }

    @Test func attachForcesAPtyAndNeverBoundsItsLifetime() throws {
        let argv = try RemoteSession.attachCommand(host: "buildbox", endpoint: endpoint, daemon: daemon)
        #expect(argv.prefix(9) == ["ssh", "-tt", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5",
                                   "-o", "LogLevel=ERROR", "buildbox"])
        #expect(!argv.contains { $0.hasPrefix("ServerAlive") })
    }

    @Test func attachPutsTheLeadWordsAheadOfTheExecutableAndOmitsThemByDefault() throws {
        let lead = ZmxLeadAttachment(nonce: "abc123", claim: true)
        let managed = try #require(try RemoteSession.attachCommand(host: "buildbox", endpoint: endpoint,
                                                                   daemon: daemon, lead: lead).last)
        let plain = try #require(try RemoteSession.attachCommand(host: "buildbox", endpoint: endpoint,
                                                                 daemon: daemon).last)

        let words = "'ZMX_MANAGED=abc123' 'ZMX_MANAGED_CLAIM=1' "
        #expect(managed == plain.replacingOccurrences(of: "'" + endpoint.executable + "'",
                                                       with: words + "'" + endpoint.executable + "'"))
        #expect(!plain.contains("ZMX_MANAGED"))
        let pane = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint, daemon: daemon,
                                                       session: "work", pane: .left, lead: lead)
        #expect(pane.contains("ZMX_MANAGED=abc123"))
    }

    @Test func theProbeOnlyAsksTheHostToAnswer() throws {
        #expect(try RemoteSession.probeCommand(host: "buildbox")
            == ["ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "buildbox", "true"])
        #expect(throws: RemoteSession.InvocationError.invalidHost) {
            try RemoteSession.probeCommand(host: "-oProxyCommand=touch /tmp/pwned")
        }
    }

    // MARK: - what the remote shell actually runs

    @Test func treeRunsTheFarSidesOwnBareForm() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [0])

        let run = try fake.runRemote(RemoteSession.treeCommand(host: "buildbox"))

        #expect(run.status == 0)
        #expect(try fake.calls() == [["zmx", "tree", "--json"]],
                "one command: the far side does the whole join and answers with one document")
    }

    @Test(arguments: ["/bin/sh", "/bin/zsh", "/bin/tcsh", "/opt/homebrew/bin/fish", "/usr/local/bin/fish"]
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

    @Test func operandsFollowADoubleDashAfterTheOptions() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [0])

        let run = try fake.runRemote(RemoteSession.controlCommand(host: "buildbox", arguments: ["session", "rename", "--target", "s1"],
                                                                  operands: ["-x it's"]))

        #expect(run.status == 0)
        #expect(try fake.calls() == [["session", "rename", "--target", "s1", "--json", "--", "-x it's"]])
    }

    @Test func treeWidensPathWithEveryDocumentedInstallDirectory() throws {
        let remote = try #require(RemoteSession.treeCommand(host: "buildbox").last)

        // sshd runs a remote command with /usr/bin:/bin:/usr/sbin:/sbin and a non-interactive shell reads
        // no profile, so a CLI installed through the Help action or the cask is otherwise not found. One
        // list, shared with the local widening, or the two drift and an install route stops working.
        #expect(remote.contains(RemoteSession.cliPathPrefix))
        for directory in CommandPath.standardDirectories {
            #expect(remote.contains(directory))
        }
    }

    @Test func theRemoteCommandIsOneOrdinaryCommandEvenUnderANonPosixLoginShell() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [0])

        // sshd runs it through the ACCOUNT's shell, and a bare VAR=value assignment is a syntax error in
        // tcsh; unwrapped, the whole read fails before the first agtermctl
        let run = try fake.runRemote(RemoteSession.treeCommand(host: "buildbox"), shell: "/bin/tcsh")

        #expect(run.status == 0)
        #expect(try fake.calls() == [["zmx", "tree", "--json"]])
    }

    @Test func thePathPrefixAppendsSoAUsersOwnCliStillWins() {
        #expect(RemoteSession.cliPathPrefix.hasPrefix("PATH=\"$PATH:"))
        #expect(!RemoteSession.cliPathPrefix.contains(":$PATH\""))
    }

    // the far side prints a not-ok JSON response to stdout and exits nonzero, so the caller must read the
    // status before the output rather than trusting a well-formed-looking document
    @Test func theFarSidesFailureReachesTheCallerAsANonzeroExit() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installAgtermctl(exitCodes: [3])

        let run = try fake.runRemote(RemoteSession.treeCommand(host: "buildbox"))

        #expect(run.status != 0)
        #expect(try fake.calls() == [["zmx", "tree", "--json"]])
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

    @Test func attachSurvivesABundlePathWithASpace() throws {
        let fake = try FakeRemote(directoryName: "fake remote \(UUID().uuidString)")
        defer { fake.cleanUp() }
        let zmx = try fake.installZmx()
        #expect(zmx.contains(" "), "the fixture must actually exercise the quoting")
        let endpoint = ControlZmxEndpoint(executable: zmx, socketDirectory: "/tmp/agterm-zmx-abc")

        let run = try fake.runRemote(RemoteSession.attachCommand(host: "buildbox", endpoint: endpoint,
                                                                daemon: daemon))

        #expect(run.status == 0)
        #expect(try fake.calls().first?.first == "attach")
    }

    // MARK: - the pane command

    private static let modeReset = "\u{1B}[0m\u{1B}[?1000l\u{1B}[?1002l\u{1B}[?1003l\u{1B}[?1006l\u{1B}[?1004l\u{1B}[?2004l\u{1B}[?2031l\u{1B}[?2048l"
        + "\u{1B}[=0u"

    @Test func thePaneCommandPrintsOnlyTheModeResetAfterTheAttachExits() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH()
        let zmx = try fake.installZmx()
        let endpoint = ControlZmxEndpoint(executable: zmx, socketDirectory: "/tmp/z")

        let command = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint,
                                                          daemon: daemon, session: "build", pane: .right)
        let run = try fake.runShell(command)

        #expect(run.stdout == Self.modeReset)
        #expect(try fake.calls().first?.first == "attach", "the reset runs AFTER the attach")
    }

    private static let keepAlive = ["-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2"]

    @Test(arguments: zip(["serveraliveinterval 0", "serveraliveinterval 15", ""], [true, false, false]))
    func keepAliveIsAddedOnlyWhenTheUsersConfigSetsNone(config: String, added: Bool) throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH(exitCode: 23, config: config)
        let command = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint, daemon: daemon,
                                                          session: "build", pane: .left)
        let run = try fake.runShell(command)

        let plain = Array(try RemoteSession.attachCommand(host: "buildbox", endpoint: endpoint, daemon: daemon).dropFirst())
        let calls = try fake.sshCalls()
        #expect(calls.count == 2)
        #expect(calls.first == ["-G"] + plain, "the check sees the arguments the attach runs with, a Match block included")
        let withKeepAlive = Array(plain.dropLast(2)) + Self.keepAlive + plain.suffix(2)
        #expect(calls.last == (added ? withKeepAlive : plain), "a check that printed nothing adds nothing")
        #expect(run.status == 23)
    }

    @Test func aReconnectingPaneAlsoGetsTheKeepAlive() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH(exitCode: 23, config: "serveraliveinterval 0")
        let lead = ZmxLeadAttachment(nonce: "n1", claim: false)
        let command = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint, daemon: daemon,
                                                          session: "build", pane: .left, lead: lead)
        _ = try fake.runShell(command)

        let plain = Array(try RemoteSession.attachCommand(host: "buildbox", endpoint: endpoint, daemon: daemon, lead: lead).dropFirst())
        #expect(try fake.sshCalls().last == Array(plain.dropLast(2)) + Self.keepAlive + plain.suffix(2))
    }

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

    @Test func thePaneCommandKeepsTheSshExitStatusRatherThanPrintfsZero() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH(exitCode: 23)
        let endpoint = ControlZmxEndpoint(executable: "/bin/true", socketDirectory: "/tmp/z")

        let command = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint,
                                                          daemon: daemon, session: "build", pane: .left)
        let run = try fake.runShell(command)

        #expect(run.status == 23, "a failed connection must not read as a clean exit")
    }

    @Test func aHostileSessionNameCannotEscapeTheDiagnosticLine() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH()
        let zmx = try fake.installZmx()
        let endpoint = ControlZmxEndpoint(executable: zmx, socketDirectory: "/tmp/z")
        let marker = fake.root.appendingPathComponent("pwned").path

        let command = try RemoteSession.attachPaneCommand(
            host: "buildbox", endpoint: endpoint, daemon: daemon,
            session: "build'; touch \(marker); echo '", pane: .left)
        _ = try fake.runShell(command)

        #expect(!FileManager.default.fileExists(atPath: marker), "the name is data, never shell syntax")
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

    @Test func anAttachWithALinkNonceAndNoLeadWaitsUnderThatNonce() async throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH(exitCode: 255)
        let command = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint, daemon: daemon,
                                                          session: "scratch", pane: .left, linkNonce: "s1")

        #expect(!command.contains(ZmxLeadAttachment.nonceVariable))
        let run = try fake.startShell(command)
        try await Task.sleep(for: .milliseconds(300))
        #expect(run.process.isRunning)
        try run.input.fileHandleForWriting.close()
        for await _ in run.exited {}
        let text = String(decoding: run.output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)

        #expect(text.contains("\u{1B}]2;agterm-remote;s1:lost\u{07}"))
    }

    @Test(arguments: [0, 1, 23] as [Int32])
    func anyOtherExitPrintsOnlyTheModeResetAndKeepsItsStatus(_ code: Int32) throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH(exitCode: code)
        let command = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint, daemon: daemon,
                                                          session: "build", pane: .left,
                                                          lead: ZmxLeadAttachment(nonce: "n1", claim: true))
        let run = try fake.runShell(command)

        #expect(run.stdout == Self.modeReset)
        #expect(run.status == code)
    }

    @Test func withoutALeadNonceALostConnectionExitsWithoutWaiting() throws {
        let fake = try FakeRemote()
        defer { fake.cleanUp() }
        try fake.installSSH(exitCode: 255)
        let command = try RemoteSession.attachPaneCommand(host: "buildbox", endpoint: endpoint, daemon: daemon,
                                                          session: "build", pane: .left)
        let run = try fake.runShell(command)

        #expect(run.stdout == Self.modeReset)
        #expect(run.status == 255)
    }

    // MARK: - validation

    @Test func emptyHostIsRefused() {
        #expect(throws: RemoteSession.InvocationError.emptyHost) {
            try RemoteSession.treeCommand(host: "")
        }
    }

    @Test(arguments: ["build box", "box\nrm -rf /", "box\u{0}", "-oProxyCommand=touch /tmp/pwned"])
    func hostileHostIsRefused(_ host: String) {
        #expect(throws: RemoteSession.InvocationError.self) {
            try RemoteSession.treeCommand(host: host)
        }
    }

    @Test(arguments: ["agterm 42", "agterm\n42", "", "notes", "agterm-nothex"])
    func anythingButAnAgtermDaemonNameIsRefused(_ name: String) {
        #expect(throws: RemoteSession.InvocationError.invalidSession) {
            try RemoteSession.attachCommand(host: "buildbox", endpoint: endpoint, daemon: name)
        }
    }

    @Test func anEndpointPathMaySpaceButNotCarryControlCharacters() throws {
        let spaced = ControlZmxEndpoint(executable: "/Users/me/My Apps/agterm.app/zmx",
                                        socketDirectory: "/tmp/x")
        #expect(throws: Never.self) {
            try RemoteSession.attachCommand(host: "buildbox", endpoint: spaced, daemon: daemon)
        }
        let broken = ControlZmxEndpoint(executable: "/tmp/zmx\n", socketDirectory: "/tmp/x")
        #expect(throws: RemoteSession.InvocationError.invalidEndpoint) {
            try RemoteSession.attachCommand(host: "buildbox", endpoint: broken, daemon: daemon)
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

    /// Every ssh call's arguments, one call per element, so a test can tell four words from one.
    func sshCalls() throws -> [[String]] {
        try Self.calls(in: sshLog)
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
