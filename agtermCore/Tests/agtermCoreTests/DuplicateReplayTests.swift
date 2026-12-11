import Testing
@testable import agtermCore

struct DuplicateReplayTests {
    private static let htop = "/opt/homebrew/bin/htop"

    private func plan(_ foreground: CommandRestore.PaneForeground?, leader: Bool = false, cwd: String? = "/work",
                      executable: String? = htop, searchPath: String? = "/opt/homebrew/bin",
                      files: [String: String] = [htop: htop],
                      denylist: Set<String> = []) -> Result<DuplicateReplay.Plan, DuplicateReplay.Refusal> {
        let observation = RestartReplay.Observation(foreground: foreground, isDaemonLeader: leader, workingDirectory: cwd,
                                                    executablePath: executable, searchPath: searchPath)
        return DuplicateReplay.resolve(observation, pane: "left", fallbackDirectory: "/fallback", shell: "zsh", denylist: denylist,
                                       resolvedFile: { files[$0] })
    }

    private func refusal(_ reason: DuplicateReplay.Refusal.Reason) -> Result<DuplicateReplay.Plan, DuplicateReplay.Refusal> {
        .failure(DuplicateReplay.Refusal(pane: "left", reason: reason))
    }

    @Test func aPathEntryHoldingAnotherProgramOfThatNameIsPassedOver() {
        let other = "/usr/local/bin/htop"
        #expect(plan(.program(["htop"]), searchPath: "/usr/local/bin:/opt/homebrew/bin", files: [other: other, Self.htop: Self.htop])
            == .success(.program(argv: [Self.htop], workingDirectory: "/work")))
    }

    @Test func aRelativePathIsCopiedFromTheProgramsDirectory() {
        let python = "/usr/local/bin/python3.12"
        #expect(plan(.program(["./venv/bin/python", "x"]), executable: python, files: ["/work/venv/bin/python": python, python: python])
            == .success(.program(argv: ["/work/venv/bin/python", "x"], workingDirectory: "/work")))
        #expect(plan(.program(["../bin/tool"]), executable: "/bin/tool", files: ["/bin/tool": "/bin/tool"])
            == .success(.program(argv: ["/bin/tool"], workingDirectory: "/work")))
        #expect(plan(.program(["./missing"]), files: [Self.htop: Self.htop]) == refusal(.notLocated))
        #expect(plan(.program(["./tool"]), cwd: nil) == refusal(.replay(.noDirectory)))
    }

    @Test func rebindingReplacesEachIdInEveryArgumentAndKeepsLowercaseLowercase() {
        let ids = ["AAAAAAAA-0000-0000-0000-000000000001": "BBBBBBBB-0000-0000-0000-000000000002"]
        let source = DuplicateReplay.Plan.program(
            argv: ["tool", "--id=AAAAAAAA-0000-0000-0000-000000000001", "aaaaaaaa-0000-0000-0000-000000000001",
                   "aaaaAAAA-0000-0000-0000-000000000001", "CCCCCCCC-0000-0000-0000-000000000003"], workingDirectory: "/work")

        #expect(source.rebinding(ids) == .program(
            argv: ["tool", "--id=BBBBBBBB-0000-0000-0000-000000000002", "bbbbbbbb-0000-0000-0000-000000000002",
                   "BBBBBBBB-0000-0000-0000-000000000002", "CCCCCCCC-0000-0000-0000-000000000003"], workingDirectory: "/work"))
        #expect(DuplicateReplay.Plan.shell(workingDirectory: "/work").rebinding(ids) == .shell(workingDirectory: "/work"))
    }
}
