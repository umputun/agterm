import Foundation

/// Host-free validation and configuration for a zmx-backed terminal surface.
public enum ZmxSupport {
    static let namePrefix = "agterm-"

    public enum LaunchDisposition: Equatable, Sendable {
        case ordinary
        case wrapped(Configuration)
        /// Live was requested but unavailable. Restored panes start plain shells without consuming rerun
        /// state; fresh primary panes still honor their creation command.
        case fallback

        public var backedByZmx: Bool {
            guard case .wrapped = self else { return false }
            return true
        }
    }

    public struct Inputs: Sendable {
        public let zmxExecutablePath: String
        public let passwordDatabaseShell: String?
        public let resourcesDirectory: String?
        public let stateDirectory: String
        public let paneIdentity: UUID
        public let baseEnvironment: [String: String]
        public let inheritedZdotdir: String?
        public let sessionHostExecutablePath: String?
        /// Nil leaves the attach unmanaged, as a zmx without explicit leadership expects.
        public let lead: ZmxLeadAttachment?
        /// The shell `commandShell(fromCommand:)` took from ghostty `command`; it replaces
        /// `passwordDatabaseShell`, nil leaving the login shell in charge.
        public let commandShell: String?

        public init(zmxExecutablePath: String, passwordDatabaseShell: String?, resourcesDirectory: String?,
                    stateDirectory: String, paneIdentity: UUID, baseEnvironment: [String: String],
                    inheritedZdotdir: String?, sessionHostExecutablePath: String? = nil,
                    lead: ZmxLeadAttachment? = nil, commandShell: String? = nil) {
            self.zmxExecutablePath = zmxExecutablePath
            self.passwordDatabaseShell = passwordDatabaseShell
            self.resourcesDirectory = resourcesDirectory
            self.stateDirectory = stateDirectory
            self.paneIdentity = paneIdentity
            self.baseEnvironment = baseEnvironment
            self.inheritedZdotdir = inheritedZdotdir
            self.sessionHostExecutablePath = sessionHostExecutablePath
            self.lead = lead
            self.commandShell = commandShell
        }
    }

    public struct Configuration: Equatable, Sendable {
        public let executablePath: String
        public let sessionHostExecutablePath: String?
        public var attachArguments: [String] { [executablePath, "attach", daemonName] }
        public var command: String { CommandRestore.shellQuotedLine(attachArguments) }
        public let environment: [String: String]
        public let daemonName: String
        public let socketDirectory: String
        public let paneID: String
        /// The ghostty `command` shell the attach line re-exports as `SHELL`, which `login` resets to the
        /// password-database shell before zmx reads it; nil for a login-shell pane.
        public let commandShell: String?

        public init(executablePath: String, environment: [String: String], daemonName: String,
                    socketDirectory: String, paneID: String, sessionHostExecutablePath: String? = nil,
                    commandShell: String? = nil) {
            self.executablePath = executablePath
            self.sessionHostExecutablePath = sessionHostExecutablePath
            self.environment = environment
            self.daemonName = daemonName
            self.socketDirectory = socketDirectory
            self.paneID = paneID
            self.commandShell = commandShell
        }
    }

    public enum Rejection: Error, Equatable, Sendable {
        case executablePathNotAbsolute
        case executableUnavailable
        case unsupportedLoginShell
        case missingZshIntegration
        case missingFishIntegration

        public var message: String {
            switch self {
            case .executablePathNotAbsolute: "the zmx executable path is not absolute"
            case .executableUnavailable: "the zmx executable is unavailable"
            case .unsupportedLoginShell: "the password-database login shell is not zsh or fish, and the ghostty command setting names neither"
            case .missingZshIntegration: "the bundled zsh integration is unavailable"
            case .missingFishIntegration: "the bundled fish integration is unavailable"
            }
        }
    }

    public static func configuration(for inputs: Inputs) -> Result<Configuration, Rejection> {
        guard (inputs.zmxExecutablePath as NSString).isAbsolutePath else {
            return .failure(.executablePathNotAbsolute)
        }
        let executable = URL(fileURLWithPath: inputs.zmxExecutablePath).standardizedFileURL.path
        guard FileManager.default.isExecutableFile(atPath: executable) else {
            return .failure(.executableUnavailable)
        }
        guard let shell = inputs.commandShell ?? inputs.passwordDatabaseShell, let shellKind = shellKind(for: shell) else {
            return .failure(.unsupportedLoginShell)
        }
        guard let resources = inputs.resourcesDirectory else {
            return .failure(shellKind.missingIntegrationRejection)
        }

        let daemonName = daemonName(for: inputs.paneIdentity)
        let socketDirectory = socketDirectory(forStateDirectory: inputs.stateDirectory)

        let paneID = inputs.paneIdentity.uuidString
        var environment = inputs.baseEnvironment
        environment["AGTERM_PANE_ID"] = paneID
        environment["SHELL"] = shell
        switch shellKind {
        case .zsh:
            let integrationDirectory = URL(fileURLWithPath: resources)
                .standardizedFileURL.appending(path: "shell-integration/zsh").path
            guard FileManager.default.fileExists(atPath: integrationDirectory + "/.zshenv") else {
                return .failure(.missingZshIntegration)
            }
            environment["ZDOTDIR"] = integrationDirectory
            if let inheritedZdotdir = inputs.inheritedZdotdir {
                environment["GHOSTTY_ZSH_ZDOTDIR"] = inheritedZdotdir
            }
        case .fish:
            let integrationRoot = URL(fileURLWithPath: resources)
                .standardizedFileURL.appending(path: "shell-integration").path
            let marker = integrationRoot + "/fish/vendor_conf.d/ghostty-shell-integration.fish"
            guard FileManager.default.fileExists(atPath: marker) else {
                return .failure(.missingFishIntegration)
            }
            environment["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"] = integrationRoot
        }
        environment["ZMX_DIR"] = socketDirectory
        environment["ZMX_SESSION"] = ""
        environment["ZMX_SESSION_PREFIX"] = ""
        environment["ZMX_NO_DETACH_KEY"] = "1"
        // a stale value inherited from the app's own environment would opt the client in under a
        // nonce no pane expects
        environment[ZmxLeadAttachment.nonceVariable] = nil
        environment[ZmxLeadAttachment.claimVariable] = nil
        environment[ZmxLeadAttachment.reclaimVariable] = nil
        environment.merge(inputs.lead?.environment ?? [:]) { _, new in new }

        let host = inputs.sessionHostExecutablePath.flatMap { path -> String? in
            guard (path as NSString).isAbsolutePath, FileManager.default.isExecutableFile(atPath: path) else { return nil }
            return URL(fileURLWithPath: path).standardizedFileURL.path
        }

        return .success(Configuration(
            executablePath: executable,
            environment: environment,
            daemonName: daemonName,
            socketDirectory: socketDirectory,
            paneID: paneID,
            sessionHostExecutablePath: host,
            commandShell: inputs.commandShell
        ))
    }

    public static func launchDisposition(requested: RestoreMode, active: RestoreMode,
                                         configuration: Configuration?) -> LaunchDisposition {
        guard requested == .live else { return .ordinary }
        guard active == .live, let configuration else { return .fallback }
        return .wrapped(configuration)
    }

    /// attachCommand builds a pane's zmx attach line. A captured `argv` wins over either command. `creationCommand`
    /// runs and then becomes a login shell (`session restart --command`); `paneCommand` is the pane's own
    /// creation command and the pane ends with it (`session new --command`).
    public static func attachCommand(_ configuration: Configuration, replaying argv: [String]?,
                                     creationCommand: String? = nil, paneCommand: String? = nil,
                                     denylist: Set<String>) -> String {
        let creation = paneCommand.map(Creation.endingPane) ?? creationCommand.map(Creation.returningToShell)
        let payload = creationArguments(configuration, replaying: argv, creation: creation, denylist: denylist)
        var arguments = configuration.attachArguments + payload
        if let host = configuration.sessionHostExecutablePath {
            let endsPane = argv == nil && paneCommand != nil && !payload.isEmpty
            arguments = [host, "client", configuration.daemonName] + (endsPane ? ["--ends-pane"] : []) + ["--"] + arguments
        }
        var wrapper: [String] = []
        if let shell = configuration.environment["SHELL"], shellKind(for: shell) == .fish,
           let integrationRoot = configuration.environment["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"] {
            wrapper = ["/bin/sh", "-c", fishXDGDataDirectoriesScript, "sh", integrationRoot]
        }
        let assignments = configuration.commandShell.map { ["SHELL=\($0)"] } ?? []
        if !wrapper.isEmpty || !assignments.isEmpty {
            arguments = ["/usr/bin/env"] + assignments + wrapper + arguments
        }
        return CommandRestore.shellQuotedLine(arguments)
    }

    /// commandShell is the shell a ghostty `command` value names when Live can run it in place of the login
    /// shell: an absolute zsh or fish path after an optional `direct:` or `shell:` prefix, followed only by
    /// flags Live applies anyway. Anything else is nil, since Live starts the shell itself and cannot honor
    /// other programs or arguments.
    public static func commandShell(fromCommand command: String) -> String? {
        let words = commandWords(command)
        guard let shell = words.first, (shell as NSString).isAbsolutePath, shellKind(for: shell) != nil,
              words.dropFirst().allSatisfy(liveShellFlags.contains) else { return nil }
        return shell
    }

    /// commandProgram is the program a ghostty `command` value starts, nil for a blank value.
    public static func commandProgram(fromCommand command: String) -> String? {
        commandWords(command).first
    }

    private static func commandWords(_ command: String) -> [String] {
        var value = command
        for prefix in ["direct:", "shell:"] where value.hasPrefix(prefix) {
            value = String(value.dropFirst(prefix.count))
        }
        return value.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    private static let liveShellFlags: Set<String> = ["-l", "--login", "-i", "--interactive", "-il", "-li"]

    /// Merged at launch because a surface `XDG_DATA_DIRS` would replace a `ghostty.conf` `env` entry.
    static let fishXDGDataDirectoriesScript = [
        "root=$1", "shift", "set -f", "merged=$root", "IFS=:",
        "for entry in ${XDG_DATA_DIRS:-/usr/local/share:/usr/share}; do"
            + " if [ -n \"$entry\" ] && [ \"$entry\" != \"$root\" ]; then merged=$merged:$entry; fi; done",
        "unset IFS", "XDG_DATA_DIRS=$merged", "export XDG_DATA_DIRS", "exec \"$@\"",
    ].joined(separator: "; ")

    private enum Creation {
        case returningToShell(String)
        case endingPane(String)
    }

    private static func creationArguments(_ configuration: Configuration, replaying argv: [String]?,
                                          creation: Creation?, denylist: Set<String>) -> [String] {
        guard let shell = configuration.environment["SHELL"], let shellKind = shellKind(for: shell) else {
            return []
        }
        let script: String
        switch shellKind {
        case .zsh:
            guard let integrationDirectory = configuration.environment["ZDOTDIR"] else { return [] }
            let inheritedZdotdir = configuration.environment["GHOSTTY_ZSH_ZDOTDIR"]
            if let argv {
                guard CommandRestore.shouldRestore(argv: argv, denylist: denylist) else {
                    return []
                }
                script = ZmxReplayScript.render(
                    argv: argv, integrationDirectory: integrationDirectory,
                    inheritedZdotdir: inheritedZdotdir, shell: shell
                )
            } else if case .returningToShell(let line) = creation {
                script = ZmxReplayScript.render(
                    commandLine: line, integrationDirectory: integrationDirectory,
                    inheritedZdotdir: inheritedZdotdir, shell: shell
                )
            } else if case .endingPane(let line) = creation {
                script = ZmxReplayScript.renderEnding(commandLine: line)
            } else {
                return []
            }
        case .fish:
            guard let integrationRoot = configuration.environment["GHOSTTY_SHELL_INTEGRATION_XDG_DIR"] else {
                return []
            }
            if let argv {
                guard CommandRestore.shouldRestore(argv: argv, denylist: denylist) else {
                    return []
                }
                script = ZmxReplayScript.renderFish(argv: argv, integrationRoot: integrationRoot, shell: shell)
            } else if case .returningToShell(let line) = creation {
                script = ZmxReplayScript.renderFish(commandLine: line, integrationRoot: integrationRoot, shell: shell)
            } else if case .endingPane(let line) = creation {
                script = ZmxReplayScript.renderFishEnding(commandLine: line)
            } else {
                return []
            }
        }
        return [shell, "-lic", script]
    }

    private enum ShellKind {
        case zsh
        case fish

        var missingIntegrationRejection: Rejection {
            switch self {
            case .zsh: .missingZshIntegration
            case .fish: .missingFishIntegration
            }
        }
    }

    private static func shellKind(for shell: String) -> ShellKind? {
        switch CommandRestore.basename(shell) {
        case "zsh": .zsh
        case "fish": .fish
        default: nil
        }
    }

    public static func socketDirectory(forStateDirectory stateDirectory: String) -> String {
        "/tmp/agterm-zmx-\(stateHash(stateDirectory))"
    }

    /// socketDirectory under `runtimeDirectory` is agterm-server's: `XDG_RUNTIME_DIR` is kept for a lingering
    /// user, while a distribution's tmp cleanup can empty `/tmp` under a live daemon.
    public static func socketDirectory(forStateDirectory stateDirectory: String, runtimeDirectory: String) -> String {
        (runtimeDirectory as NSString).appendingPathComponent("agterm-zmx-\(stateHash(stateDirectory))")
    }

    private static func stateHash(_ stateDirectory: String) -> String {
        let canonical = URL(fileURLWithPath: stateDirectory, isDirectory: true)
            .standardizedFileURL.resolvingSymlinksInPath().path
        return stableHash(canonical)
    }

    public static func daemonName(for paneIdentity: UUID) -> String {
        namePrefix + compactUUID(paneIdentity)
    }

    /// The pane identity `daemonName(for:)` built `name` from, nil for any other name.
    public static func paneIdentity(fromDaemonName name: String) -> UUID? {
        guard isDaemonName(name) else { return nil }
        let hex = Array(name.dropFirst(namePrefix.count))
        let groups = [hex[0..<8], hex[8..<12], hex[12..<16], hex[16..<20], hex[20..<32]]
        return UUID(uuidString: groups.map { String($0) }.joined(separator: "-"))
    }

    /// Whether `name` is one of OUR daemons: the exact shape `daemonName(for:)` emits. A prefix test is
    /// not enough — the namespace is a shared /tmp directory, so a user session called `agterm-notes`
    /// would otherwise read as an unclaimed app daemon and be pruned.
    public static func isDaemonName(_ name: String) -> Bool {
        guard name.hasPrefix(namePrefix) else { return false }
        // ASCII bytes, not `Character.isHexDigit`, which is Unicode-aware: 32 fullwidth digits satisfy it
        // and are neither uppercase nor anything `daemonName(for:)` can emit.
        let body = name.utf8.dropFirst(namePrefix.utf8.count)
        return body.count == 32 && body.allSatisfy {
            ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) ||
                ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
        }
    }

    static let scratchNamePrefix = "agterm-scratch-"

    /// scratchDaemonName names agterm-server's daemon behind a session's scratch. It is never `isDaemonName`, so
    /// nothing that adopts, maps or prunes pane daemons ever claims one.
    public static func scratchDaemonName(for identity: UUID) -> String {
        scratchNamePrefix + compactUUID(identity)
    }

    /// isScratchDaemonName reports whether `name` is exactly the shape `scratchDaemonName(for:)` emits.
    public static func isScratchDaemonName(_ name: String) -> Bool {
        guard name.hasPrefix(scratchNamePrefix) else { return false }
        let body = name.utf8.dropFirst(scratchNamePrefix.utf8.count)
        return body.count == 32 && body.allSatisfy {
            ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9")) || ($0 >= UInt8(ascii: "a") && $0 <= UInt8(ascii: "f"))
        }
    }

    private static func compactUUID(_ id: UUID) -> String {
        id.uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    }

    private static func stableHash(_ value: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(format: "%016llx", hash)
    }
}

/// DaemonShell is a daemon's shell by pid and start (`ProcessRecord.started`): a shell given a reused pid is another one.
public struct DaemonShell: Codable, Hashable, Sendable {
    public let pid: Int32
    public let started: Int64

    public init(pid: Int32, started: Int64) {
        self.pid = pid
        self.started = started
    }
}

/// DaemonProbe is what the kernel shows of a pane's Live daemon: `absent` is no socket at the pane's name, the
/// one answer acted on as an end; `unknown`, a socket with no leader found or a failed lookup, proves nothing.
public enum DaemonProbe: Equatable, Sendable {
    case running(leader: DaemonShell)
    case absent
    case unknown
}
