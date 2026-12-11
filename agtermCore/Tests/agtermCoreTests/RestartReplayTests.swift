import Testing
@testable import agtermCore

struct RestartReplayTests {
    private func resolve(_ foreground: CommandRestore.PaneForeground?, leader: Bool = false, directory: String? = "/work",
                         shell: String? = nil, denylist: Set<String> = []) -> Result<RestartReplay.Launch, RestartReplay.Refusal> {
        RestartReplay.resolve(.init(foreground: foreground, isDaemonLeader: leader, workingDirectory: directory),
                              shell: shell, denylist: denylist)
    }

    @Test(arguments: [
        (["/bin/zsh", "-lic", "'builtin' 'eval' -- 'read x' ; 'builtin' 'exec' -- '/bin/zsh' -il"], nil as String?, "zsh"),
        (["/bin/sh", "-c", "read x"], nil, "sh"),
        (["/opt/bin/xonsh", "-c", "input()"], "xonsh", "xonsh"),
    ])
    func theRootShellRunningItsOwnLineIsRefused(argv: [String], shell: String?, name: String) {
        #expect(resolve(.program(argv), leader: true, shell: shell) == .failure(.shell(name)))
    }
}
