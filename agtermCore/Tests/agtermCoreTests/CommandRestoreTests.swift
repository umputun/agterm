import Foundation
import Testing
@testable import agtermCore

struct CommandRestoreTests {
    @Test func groupDescentCandidatesKeepOnlyTheLeadersChildren() {
        func m(_ pid: Int32, _ ppid: Int32) -> CommandRestore.ProcessGroupMember { .init(pid: pid, ppid: ppid) }
        #expect(CommandRestore.groupDescentCandidates(pgid: 100, members: [m(100, 9), m(102, 100), m(101, 100)])
            == [101, 102])
        #expect(CommandRestore.groupDescentCandidates(pgid: 100, members: [m(100, 9)]).isEmpty)
        #expect(CommandRestore.groupDescentCandidates(pgid: 100, members: []).isEmpty)
        #expect(CommandRestore.groupDescentCandidates(pgid: 100, members: [m(0, 100), m(-1, 100), m(101, 100)])
            == [101])
        // a pipeline parents every element to the SHELL while the group leads on the first, so a sibling of
        // the setuid leader is not the pane's foreground.
        #expect(CommandRestore.groupDescentCandidates(pgid: 100, members: [m(100, 9), m(101, 9)]).isEmpty)
        // a grandchild that took a low pid after the 99999 wrap must not outrank its own parent.
        #expect(CommandRestore.groupDescentCandidates(pgid: 100, members: [m(100, 9), m(99500, 100), m(500, 99500)])
            == [99500])
        // a reaped leader (`cat f | less`) leaves nothing to check parentage against, so survivors qualify.
        #expect(CommandRestore.groupDescentCandidates(pgid: 100, members: [m(101, 9)]) == [101])
        #expect(CommandRestore.groupDescentCandidates(pgid: 100, members: [m(102, 9), m(101, 9)]) == [101, 102])
    }

    @Test func isIdleShellSkipsBarePromptButNotScripts() {
        #expect(CommandRestore.isIdleShell(argv: ["-zsh"]))
        #expect(CommandRestore.isIdleShell(argv: ["/bin/zsh"]))
        #expect(CommandRestore.isIdleShell(argv: ["-/bin/zsh"]))
        #expect(CommandRestore.isIdleShell(argv: ["zsh", "-i", "-l"]))            // only option flags
        #expect(CommandRestore.isIdleShell(argv: ["bash"], extra: "bash"))
        // a shell running a script or -c is NOT idle — the real-world `cld` launcher bug.
        #expect(!CommandRestore.isIdleShell(argv: ["/bin/sh", "/usr/local/bin/cld"]))
        #expect(!CommandRestore.isIdleShell(argv: ["/bin/sh", "/usr/local/bin/cld", "--flag"]))
        #expect(!CommandRestore.isIdleShell(argv: ["bash", "-c", "echo hi"]))
        #expect(!CommandRestore.isIdleShell(argv: ["htop"]))
        #expect(!CommandRestore.isIdleShell(argv: []))
    }

    private static let pane = "agterm-0123456789abcdef0123456789abcdef"
    private static let scratch = "agterm-scratch-0123456789abcdef0123456789abcdef"

    @Test(arguments: [
        ["/Applications/agterm.app/Contents/MacOS/zmx", "attach", "--detached", pane, "/bin/sh", "-c", "codex"],
        ["/usr/local/lib/agterm-server/zmx", "attach", "--detached", scratch],
        ["/opt/zmx-dev", "attach", "--detached", pane, "-zsh"],
    ])
    func aChildZmxHoldsBeforeItsCommandHasNoForeground(argv: [String]) {
        #expect(CommandRestore.isHeldCreation(argv))
        #expect(CommandRestore.paneForeground(argv: argv) == nil)
    }

    @Test func shouldRestoreSkipsDenylistByBasename() {
        let denylist: Set<String> = ["vim", "tmux", "hx"]
        #expect(CommandRestore.shouldRestore(argv: ["ssh", "gate"], denylist: denylist))
        #expect(CommandRestore.shouldRestore(argv: ["top"], denylist: denylist))
        // interpreters / servers are NOT denied (not in the list): usually scripts or servers worth restoring.
        #expect(CommandRestore.shouldRestore(argv: ["python3", "worker.py"], denylist: denylist))
        #expect(CommandRestore.shouldRestore(argv: ["node", "server.js"], denylist: denylist))
        #expect(!CommandRestore.shouldRestore(argv: ["/usr/bin/vim", "file"], denylist: denylist))
        #expect(!CommandRestore.shouldRestore(argv: ["tmux"], denylist: denylist))
        #expect(!CommandRestore.shouldRestore(argv: ["/opt/homebrew/bin/hx", "."], denylist: denylist))
        #expect(CommandRestore.shouldRestore(argv: ["vim", "x"], denylist: []))
        #expect(!CommandRestore.shouldRestore(argv: [], denylist: denylist))
        #expect(!CommandRestore.shouldRestore(argv: [""], denylist: denylist))
    }

    @Test func shouldRestoreRefusesControlCharacters() {
        // #454: the rendered line is typed, so a control byte reaches the line editor as an editing
        // command — 0x15 kills the line and runs whatever follows it.
        #expect(!CommandRestore.shouldRestore(argv: ["sed", "s/\u{1B}//"], denylist: []))
        #expect(!CommandRestore.shouldRestore(argv: ["awk", "-F", "\u{09}", "{print $2}"], denylist: []))
        #expect(!CommandRestore.shouldRestore(argv: ["grep", "a\u{15}b"], denylist: []))
        #expect(!CommandRestore.shouldRestore(argv: ["grep", "a\u{0A}rm -rf x"], denylist: []))
        #expect(!CommandRestore.shouldRestore(argv: ["less", "note\u{7F}.txt"], denylist: []))
        // argv[0] carries the byte, so the basename check alone would let it through.
        #expect(!CommandRestore.shouldRestore(argv: ["od\u{1B}d"], denylist: []))
        // the boundary: 0x20 and printable high scalars are ordinary argument bytes.
        #expect(CommandRestore.shouldRestore(argv: ["echo", "a b"], denylist: []))
        #expect(CommandRestore.shouldRestore(argv: ["echo", "naïve — ✓"], denylist: []))
    }

    @Test func shouldRestoreRefusesLossilyDecodedArguments() {
        // the argument bytes must be RAW, not a Swift literal: "\u{FFFD}" encodes as valid UTF-8, which
        // would pin the genuine-U+FFFD case while proving nothing about lossy decoding.
        var raw = withUnsafeBytes(of: Int32(2)) { Data($0) }
        raw.append(Data("/usr/bin/grep".utf8)); raw.append(0)
        raw.append(Data("grep".utf8)); raw.append(0)
        raw.append(Data([0x63, 0x61, 0x66, 0xE9])); raw.append(0) // "caf" + a lone Latin-1 é
        let argv = CommandRestore.parseProcArgs(raw)
        #expect(argv == ["grep", "caf\u{FFFD}"])
        #expect(!CommandRestore.shouldRestore(argv: argv ?? [], denylist: []))
        // a genuine U+FFFD is refused with it, indistinguishable once decoded.
        #expect(!CommandRestore.shouldRestore(argv: ["grep", "caf\u{FFFD}"], denylist: []))
        #expect(!CommandRestore.shouldRestore(argv: ["\u{FFFD}bin", "x"], denylist: []))
    }

    @Test func restoreInputRefusesOverrideCarryingControlCharacters() {
        // the dispatcher rejects these on write, but a pin loaded from a snapshot never passed that check.
        #expect(CommandRestore.restoreInput(restoreEnabled: true, restoreOverride: "tail -f\u{1B}x",
                                            capturedInput: "'top'\n") == nil)
        #expect(CommandRestore.restoreInput(restoreEnabled: true, restoreOverride: "a\u{0A}rm -rf x",
                                            capturedInput: nil) == nil)
        #expect(CommandRestore.restoreInput(restoreEnabled: true, restoreOverride: "cd x && claude",
                                            capturedInput: nil) == "cd x && claude\n")
    }

    // a canonical search skipped an apostrophe fused with a combining mark, which then closed the quote.
    @Test(arguments: ["/bin/sh", "/bin/bash", "/bin/zsh"])
    func shellQuotedLineRoundTripsApostrophesFusedWithMarks(shell: String) throws {
        let arguments = ["it's", "it'\u{301}s; echo INJECTED", "x'\u{FE0F}", "y'\u{1F3FB}"]
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-c", CommandRestore.shellQuotedLine(["/usr/bin/printf", "%s\\0"] + arguments)]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        #expect(process.terminationStatus == 0)
        #expect(data == Data((arguments.joined(separator: "\0") + "\0").utf8))
    }

    // MARK: - restorePlan (the surface-seed gate/precedence)

    @Test func restoredCommandSessionRunsCommandOnlyWhenEnabled() {
        let on = CommandRestore.restorePlan(.init(wasRestored: true, restoreEnabled: true, hadForeground: false,
                                                  foregroundInput: nil, initialCommand: "ssh host", restoreOverride: nil))
        #expect(on == CommandRestore.RestorePlan(command: "ssh host", initialInput: nil))
        let off = CommandRestore.restorePlan(.init(wasRestored: true, restoreEnabled: false, hadForeground: false,
                                                   foregroundInput: nil, initialCommand: "ssh host", restoreOverride: nil))
        #expect(off == CommandRestore.RestorePlan(command: nil, initialInput: nil)) // opt-out → plain shell
    }

    // MARK: - restoreInput (the pinned-override precedence)

    @Test func restoreInputRunsPinnedCommandOnlyWhenEnabled() {
        // a pinned command is typed verbatim with a newline, never re-quoted
        #expect(CommandRestore.restoreInput(restoreEnabled: true, restoreOverride: "cd x && claude --resume y",
                                            capturedInput: "top\n") == "cd x && claude --resume y\n")
        #expect(CommandRestore.restoreInput(restoreEnabled: false, restoreOverride: "claude --resume y",
                                            capturedInput: "top\n") == nil)
    }

    @Test func overrideNeverTakesExecPathAndBeatsInitialCommand() {
        let fresh = CommandRestore.restorePlan(.init(wasRestored: false, restoreEnabled: true, hadForeground: false,
                                                     foregroundInput: nil, initialCommand: "ssh host",
                                                     restoreOverride: "claude --resume y"))
        #expect(fresh == CommandRestore.RestorePlan(command: nil, initialInput: "claude --resume y\n"))
        let captured = CommandRestore.restorePlan(.init(wasRestored: true, restoreEnabled: true, hadForeground: true,
                                                        foregroundInput: "top\n", initialCommand: nil,
                                                        restoreOverride: "claude --resume y"))
        #expect(captured == CommandRestore.RestorePlan(command: nil, initialInput: "claude --resume y\n"))
    }

    @Test func emptyOverrideSuppressesInitialCommandAndCapture() {
        // "" pins the pane to nothing: neither the creation command nor the captured foreground runs
        let withInitial = CommandRestore.restorePlan(.init(wasRestored: false, restoreEnabled: true, hadForeground: false,
                                                           foregroundInput: nil, initialCommand: "ssh host",
                                                           restoreOverride: ""))
        #expect(withInitial == CommandRestore.RestorePlan(command: nil, initialInput: nil))
        let withCapture = CommandRestore.restorePlan(.init(wasRestored: true, restoreEnabled: true, hadForeground: true,
                                                           foregroundInput: "top\n", initialCommand: "ssh host",
                                                           restoreOverride: ""))
        #expect(withCapture == CommandRestore.RestorePlan(command: nil, initialInput: nil))
    }
}
