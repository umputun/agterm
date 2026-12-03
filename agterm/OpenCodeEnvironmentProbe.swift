import Foundation
import agtermCore

enum OpenCodeEnvironmentProbe {
    struct Result: Sendable {
        let version: AgentHooksInstall.OpenCode.Version?
        let v2ConfigurationDirectory: String?
        let codexHome: String?
        let copilotHome: String?
    }

    static func detect(environment: [String: String], timeout: TimeInterval = 3,
                       executableURL: URL? = nil) async -> Result? {
        await withCheckedContinuation { continuation in
            let runProbe: @Sendable () -> Void = {
                continuation.resume(returning: run(environment: environment, timeout: timeout, executableURL: executableURL))
            }
            Thread.detachNewThread(runProbe)
        }
    }

    private static func run(environment: [String: String], timeout: TimeInterval,
                            executableURL: URL?) -> Result? {
        let marker = "agterm-opencode-version-\(UUID().uuidString)"
        // A POSIX hop reads only exported values, including fish's, before the version command can fail.
        let command = "/usr/bin/printf '\\n\(marker)\\n%s\\000%s\\000%s\\000%s\\000%s\\000%s\\000%s\\000' "
            + "\"$HOME\" \"$PWD\" \"${OPENCODE_CONFIG_DIR+x}\" \"${OPENCODE_CONFIG_DIR-}\" \"${XDG_CONFIG_HOME-}\" \"${CODEX_HOME-}\" "
            + "\"${COPILOT_HOME-}\"; "
            + "exec /usr/bin/env opencode --version"
        guard let output = LoginShellProbe.run(command: command, marker: marker, environment: environment, timeout: timeout,
                                               executableURL: executableURL) else { return nil }
        let timedOut = output.timedOut
        let fields = output.text.split(separator: "\0", maxSplits: 7, omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 8 else { return nil }
        let home = fields[0].isEmpty ? FileManager.default.homeDirectoryForCurrentUser.path : fields[0]
        let codexHome = timedOut ? nil : AgentHooksInstall.Codex.home(codexHome: fields[5], workingDirectory: fields[1])
        let copilotHome = timedOut ? nil : AgentHooksInstall.Copilot.home(copilotHome: fields[6], workingDirectory: fields[1])
        return Result(
            version: !timedOut && output.status == 0 ? AgentHooksInstall.OpenCode.Version(versionOutput: fields[7]) : nil,
            v2ConfigurationDirectory: AgentHooksInstall.OpenCode.configurationDirectory(
                home: home, opencodeConfigDirectory: fields[2].isEmpty ? nil : fields[3],
                xdgConfigHome: fields[4], workingDirectory: fields[1]
            ),
            codexHome: codexHome,
            copilotHome: copilotHome
        )
    }
}
