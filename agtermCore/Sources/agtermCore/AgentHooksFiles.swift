import Foundation

/// AgentHooksFiles installs the agent status hooks from a folder of hook scripts into one home, with `toolPath` baked
/// into the wrappers; the Mac app and agterm-server share it. An unreadable or unparseable config is left alone.
public struct AgentHooksFiles {
    public struct Failure: Error, Equatable {
        public let message: String

        public init(message: String) { self.message = message }
    }

    /// CodexResult is the outcome of the Codex config.toml merge, decided by parsing the existing file.
    public enum CodexResult: Equatable, Sendable {
        case merged, alreadyConfigured, hooksExist, unparseable, unreadable, noCodex
        /// noJq is a skipped merge: the Codex wrapper parses its hook input with jq, which is not installed.
        case noJq

        /// isWarning is an outcome the user must act on: add the block by hand, or fix the config.
        public var isWarning: Bool {
            switch self {
            case .hooksExist, .unparseable, .unreadable, .noJq: true
            case .merged, .alreadyConfigured, .noCodex: false
            }
        }

        /// needsManualMerge is an outcome whose text sends the user to the docs for the block to paste in by hand.
        public var needsManualMerge: Bool {
            switch self {
            case .hooksExist, .unparseable: true
            case .merged, .alreadyConfigured, .unreadable, .noCodex, .noJq: false
            }
        }
    }

    public enum PiResult: Equatable, Sendable {
        case installed, alreadyConfigured, userOwned, unreadable, writeFailed, noPi

        public var isWarning: Bool {
            switch self {
            case .userOwned, .unreadable, .writeFailed: true
            case .installed, .alreadyConfigured, .noPi: false
            }
        }
    }

    /// AgyResult is the outcome of the agy `hooks.json` merge.
    public enum AgyResult: Equatable, Sendable {
        case merged, alreadyConfigured, userOwned, unparseable, unreadable, writeFailed, noAgy

        public var isWarning: Bool {
            switch self {
            case .userOwned, .unparseable, .unreadable, .writeFailed: true
            case .merged, .alreadyConfigured, .noAgy: false
            }
        }
    }

    /// AgyStatusLineResult is the outcome of the `statusLine` merge into agy's `settings.json`.
    public enum AgyStatusLineResult: Equatable, Sendable {
        case installed, wrapped, alreadyConfigured, userOwned, unparseable, unreadable, writeFailed, noSettings
        /// skipped is a status line left alone because agterm's hooks are not in place to end what it reports.
        case skipped

        public var isWarning: Bool {
            switch self {
            case .userOwned, .unparseable, .unreadable, .writeFailed: true
            case .installed, .wrapped, .alreadyConfigured, .noSettings, .skipped: false
            }
        }
    }

    /// CopilotResult is the outcome of writing `~/.copilot/hooks/agterm-status.json`.
    public enum CopilotResult: Equatable, Sendable {
        case installed, alreadyConfigured, userOwned, unparseable, unreadable, writeFailed, noCopilot
        /// replacedCookbook is a set-up hooks file with the cookbook recipe's moved to `.bak`.
        case replacedCookbook
        /// cookbookKept is a set-up hooks file beside a `copilot-status-hooks.json` left in place: it runs agterm's scripts
        /// but differs from the published recipe, or it could not be read, backed up or removed.
        case cookbookKept

        public var isWarning: Bool {
            switch self {
            case .userOwned, .unparseable, .unreadable, .writeFailed, .cookbookKept: true
            case .installed, .alreadyConfigured, .noCopilot, .replacedCookbook: false
            }
        }
    }

    /// OpenCodeResult is the OpenCode plugin's outcome; only version-specific results carry a version.
    public enum OpenCodeResult: Equatable, Sendable {
        case installed(AgentHooksInstall.OpenCode.Version, path: String)
        case alreadyConfigured(AgentHooksInstall.OpenCode.Version, path: String)
        case userOwned(AgentHooksInstall.OpenCode.Version, path: String)
        case unreadable(AgentHooksInstall.OpenCode.Version, path: String)
        case writeFailed(AgentHooksInstall.OpenCode.Version, path: String)
        case noOpenCode(directory: String)
        case skipped, v2ConfigUnavailable
        case v1CleanupUserOwned(path: String), v1CleanupUnreadable(path: String), v1CleanupFailed(path: String)

        public var isWarning: Bool {
            switch self {
            case .userOwned, .unreadable, .writeFailed, .v2ConfigUnavailable, .v1CleanupUserOwned, .v1CleanupUnreadable,
                 .v1CleanupFailed: true
            case .installed, .alreadyConfigured, .noOpenCode, .skipped: false
            }
        }
    }

    /// Outcome is every step's result but OpenCode's, whose version its caller decides.
    public struct Outcome: Equatable, Sendable {
        public let settingsSkipped: Bool
        public let codex: CodexResult
        public let pi: PiResult
        public let agy: AgyResult
        public let agyStatusLine: AgyStatusLineResult
        public let copilot: CopilotResult
        /// interruptSkipped is a merge that left no agterm `Interrupt` entry: no readable version of 2.1.101 or later,
        /// and none from an earlier install.
        public let interruptSkipped: Bool
        /// rcSkipped is the shell config files left alone because they could not be read, relative to the home.
        public let rcSkipped: [String]

        public var isWarning: Bool {
            settingsSkipped || !rcSkipped.isEmpty || codex.isWarning || pi.isWarning || agy.isWarning || agyStatusLine.isWarning
                || copilot.isWarning
        }
    }

    public let source: URL
    public let home: URL
    /// toolPath is the agtermctl baked into the wrappers, nil to leave their PATH fallback.
    public let toolPath: String?

    /// codexHome overrides the default `home/.codex`; a missing override is skipped without fallback.
    public let codexHome: URL?

    /// copilotHome overrides the default `home/.copilot` the same way.
    public let copilotHome: URL?

    public init(source: URL, home: URL, toolPath: String?, codexHome: URL? = nil, copilotHome: URL? = nil) {
        self.source = source
        self.home = home
        self.toolPath = toolPath
        self.codexHome = codexHome
        self.copilotHome = copilotHome
    }

    /// destination is where the scripts are installed and every config points.
    public var destination: URL { Self.destination(home: home) }

    /// destination is where the scripts are installed for `home`.
    public static func destination(home: URL) -> URL { home.appendingPathComponent(".config/agterm/agent-status") }

    /// install runs every step but OpenCode's; each reports its own result, so one refused config never hides another.
    /// `jqAvailable` false skips the Codex merge as `.noJq`; `claudeVersion` is `claude --version`'s output, nil when unread.
    public func install(jqAvailable: Bool = true, claudeVersion: String? = nil) throws -> Outcome {
        try copyScripts()
        try bakeToolPath()
        let writesInterrupt = AgentHooksInstall.claudeReadsUnknownHookEvents(versionOutput: claudeVersion)
        let claude = try mergeClaudeSettings(writesInterrupt: writesInterrupt)
        let rcSkipped = try appendShellRC()
        let codex = try mergeCodexConfig(jqAvailable: jqAvailable)
        let pi = try installPiExtension()
        let agy = mergeAgyHooks()
        let agyStatusLine = mergeAgyStatusLine(after: agy)
        let copilot = installCopilotHooks()
        return Outcome(settingsSkipped: claude.skipped, codex: codex, pi: pi, agy: agy, agyStatusLine: agyStatusLine, copilot: copilot,
                       interruptSkipped: !claude.skipped && !claude.holdsInterrupt, rcSkipped: rcSkipped)
    }

    private func copyScripts() throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: source.path) else { throw Failure(message: "The agent-status scripts are missing at \(source.path).") }
        try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: destination)
        try DirectoryCopy.copy(source, to: destination)
    }

    // the Claude status adapter never calls agtermctl, it execs the generic wrapper, which carries the baked path
    private func bakeToolPath() throws {
        guard let toolPath else { return }
        for name in [AgentHooksInstall.wrapperName, AgentHooksInstall.codexWrapperName, AgentHooksInstall.claudeQuestionName] {
            let wrapper = destination.appendingPathComponent(name)
            let original = try String(contentsOf: wrapper, encoding: .utf8)
            let mode = AgentHooksInstall.posixMode(ofFile: (Self.symlinkTarget(of: wrapper) ?? wrapper).path)
            try writePreservingSymlink(AgentHooksInstall.bakeAgtermctlPath(into: original, toolPath: toolPath), to: wrapper, posixMode: mode)
        }
    }

    // a dotfiles-managed link is written through to its target, since an atomic rename would replace the link with a
    // regular file; `posixMode` applies to that target, so a chmod-600 file is not widened
    private func writePreservingSymlink(_ text: String, to url: URL, posixMode: NSNumber? = nil) throws {
        try AgentHooksInstall.writeFile(text, toPath: (Self.symlinkTarget(of: url) ?? url).path, posixMode: posixMode)
    }

    private static func symlinkTarget(of url: URL) -> URL? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              (attrs[.type] as? FileAttributeType) == .typeSymbolicLink else { return nil }
        return url.resolvingSymlinksInPath()
    }

    private struct UnreadableExisting: Error {}

    // nil when absent, the contents when readable, a throw when it exists but cannot be read, so the caller leaves it
    // untouched rather than clobbering it with no backup
    private static func readExisting(at url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try String(contentsOf: url, encoding: .utf8)
        } catch {
            throw UnreadableExisting()
        }
    }

    /// mergeClaudeSettings reports a skipped merge (unreadable or invalid JSON, the file left alone) and whether the
    /// resulting settings hold an agterm `Interrupt` entry.
    private func mergeClaudeSettings(writesInterrupt: Bool) throws -> (skipped: Bool, holdsInterrupt: Bool) {
        let claudeDir = home.appendingPathComponent(".claude")
        let settings = claudeDir.appendingPathComponent("settings.json")
        let existing: String?
        do { existing = try Self.readExisting(at: settings) } catch { return (true, false) }
        let merged: (json: String, changed: Bool)
        do {
            merged = try AgentHooksInstall.mergeClaudeSettings(existing: existing, scriptDir: destination.path,
                                                               writesInterrupt: writesInterrupt)
        } catch AgentHooksInstall.MergeError.malformedExistingSettings {
            return (true, false)
        }
        let holdsInterrupt = AgentHooksInstall.claudeSettingsHoldInterrupt(merged.json, scriptDir: destination.path)
        guard merged.changed else { return (false, holdsInterrupt) }
        try FileManager.default.createDirectory(at: claudeDir, withIntermediateDirectories: true)
        let mode = AgentHooksInstall.posixMode(ofFile: (Self.symlinkTarget(of: settings) ?? settings).path)
        // the .bak sits beside the link, never inside the dotfiles directory it resolves into
        if let existing { try AgentHooksInstall.writeFile(existing, toPath: AgentHooksInstall.backupPath(for: settings.path), posixMode: mode) }
        try writePreservingSymlink(merged.json, to: settings, posixMode: mode)
        return (false, holdsInterrupt)
    }

    private func appendShellRC() throws -> [String] {
        var skipped: [String] = []
        for name in [".zshrc", ".bashrc", ".config/fish/config.fish"] {
            let rc = home.appendingPathComponent(name)
            let fish = name.hasSuffix(".fish")
            if fish, !FileManager.default.fileExists(atPath: rc.deletingLastPathComponent().path) { continue }
            let existing: String
            do {
                existing = try Self.readExisting(at: rc) ?? ""
            } catch {
                skipped.append(name)
                continue
            }
            let scriptName = fish ? AgentHooksInstall.fishIntegrationRelativePath : AgentHooksInstall.integrationRelativePath
            let result = AgentHooksInstall.appendShellRC(existing: existing, scriptDir: destination.path, scriptName: scriptName)
            guard result.changed else { continue }
            let mode = AgentHooksInstall.posixMode(ofFile: (Self.symlinkTarget(of: rc) ?? rc).path)
            try writePreservingSymlink(result.contents, to: rc, posixMode: mode)
        }
        return skipped
    }

    // an unmarked same-named extension is user-owned and left alone; no backup, the extension carries no user state
    private func installPiExtension() throws -> PiResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: home.appendingPathComponent(".pi/agent").path) else { return .noPi }
        let source = destination.appendingPathComponent(AgentHooksInstall.piExtensionRelativePath)
        guard fm.fileExists(atPath: source.path) else { throw Failure(message: "The Pi status extension is missing from the scripts.") }
        let contents = try String(contentsOf: source, encoding: .utf8)
        guard contents.contains(AgentHooksInstall.piExtensionMarker) else {
            throw Failure(message: "The Pi status extension is missing its ownership marker.")
        }
        let target = URL(fileURLWithPath: AgentHooksInstall.piExtensionPath(home: home.path))
        let existing: String?
        do { existing = try Self.readExisting(at: target) } catch { return .unreadable }
        guard AgentHooksInstall.mayOverwritePiExtension(fileExists: existing != nil, existingContents: existing) else { return .userOwned }
        guard existing != contents else { return .alreadyConfigured }
        do {
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let mode = AgentHooksInstall.posixMode(ofFile: (Self.symlinkTarget(of: target) ?? target).path)
            try writePreservingSymlink(contents, to: target, posixMode: mode)
        } catch {
            return .writeFailed
        }
        return .installed
    }

    // only an existing agy config directory is touched, so a home without agy gets no ~/.gemini tree; a failed write is
    // reported like Pi's, so the installer's later steps still run
    private func mergeAgyHooks() -> AgyResult {
        let configDir = URL(fileURLWithPath: AgentHooksInstall.Agy.configDirectory(home: home.path))
        guard FileManager.default.fileExists(atPath: configDir.path) else { return .noAgy }
        let hooks = configDir.appendingPathComponent("hooks.json")
        let existing: String?
        do { existing = try Self.readExisting(at: hooks) } catch { return .unreadable }
        switch AgentHooksInstall.Agy.mergeHooks(existing: existing, scriptDir: destination.path) {
        case .unchanged: return .alreadyConfigured
        case .userOwned: return .userOwned
        case .unparseable: return .unparseable
        case .merged(let contents):
            do { try writeWithBackup(contents, to: hooks, replacing: existing) } catch { return .writeFailed }
            return .merged
        }
    }

    // only beside agterm's own hooks: the status line reports active once an approval is answered, and only their
    // Stop ends that turn
    private func mergeAgyStatusLine(after hooks: AgyResult) -> AgyStatusLineResult {
        guard hooks == .merged || hooks == .alreadyConfigured else { return .skipped }
        let settings = URL(fileURLWithPath: AgentHooksInstall.Agy.settingsPath(home: home.path))
        guard FileManager.default.fileExists(atPath: settings.deletingLastPathComponent().path) else { return .noSettings }
        let existing: String?
        do { existing = try Self.readExisting(at: settings) } catch { return .unreadable }
        let contents: String
        let result: AgyStatusLineResult
        switch AgentHooksInstall.Agy.mergeStatusLine(existing: existing, scriptDir: destination.path) {
        case .unchanged: return .alreadyConfigured
        case .userOwned: return .userOwned
        case .unparseable: return .unparseable
        case .merged(let merged): (contents, result) = (merged, .installed)
        case .wrapped(let merged): (contents, result) = (merged, .wrapped)
        }
        do { try writeWithBackup(contents, to: settings, replacing: existing) } catch { return .writeFailed }
        return result
    }

    private func writeWithBackup(_ contents: String, to url: URL, replacing existing: String?) throws {
        let mode = AgentHooksInstall.posixMode(ofFile: (Self.symlinkTarget(of: url) ?? url).path)
        if let existing, !existing.isEmpty {
            try AgentHooksInstall.writeFile(existing, toPath: AgentHooksInstall.backupPath(for: url.path), posixMode: mode)
        }
        try writePreservingSymlink(contents, to: url, posixMode: mode)
    }

    // only an existing Copilot root is touched; the file is ours alone, so it gets no backup, and a failed write is
    // reported like agy's so the installer's later steps still run
    private func installCopilotHooks() -> CopilotResult {
        let configDir = copilotHome ?? URL(fileURLWithPath: AgentHooksInstall.Copilot.configDirectory(home: home.path))
        guard FileManager.default.fileExists(atPath: configDir.path) else { return .noCopilot }
        let hooksDir = configDir.appendingPathComponent("hooks")
        let target = hooksDir.appendingPathComponent(AgentHooksInstall.Copilot.fileName)
        let existing: String?
        do { existing = try Self.readExisting(at: target) } catch { return .unreadable }
        let result: CopilotResult
        switch AgentHooksInstall.Copilot.mergeHooks(existing: existing, scriptDir: destination.path) {
        case .unchanged: result = .alreadyConfigured
        case .userOwned: return .userOwned
        case .unparseable: return .unparseable
        case .merged(let contents):
            do {
                try FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
                let mode = AgentHooksInstall.posixMode(ofFile: (Self.symlinkTarget(of: target) ?? target).path)
                try writePreservingSymlink(contents, to: target, posixMode: mode)
            } catch {
                return .writeFailed
            }
            result = .installed
        }
        return removeCopilotCookbookFile(in: hooksDir) ?? result
    }

    // the recipe's file would post every status a second time, past the worker guard; it is removed only while it is the
    // recipe as published, saved beside it as .bak, which Copilot does not load. nil when there is none, or when a file
    // by that name runs nothing of agterm's
    private func removeCopilotCookbookFile(in hooksDir: URL) -> CopilotResult? {
        let cookbook = hooksDir.appendingPathComponent(AgentHooksInstall.Copilot.cookbookFileName)
        let text: String?
        do { text = try Self.readExisting(at: cookbook) } catch { return .cookbookKept }
        guard let text, AgentHooksInstall.Copilot.callsAgtermWrapper(text) else { return nil }
        guard AgentHooksInstall.Copilot.isCookbookFile(text) else { return .cookbookKept }
        do {
            let mode = AgentHooksInstall.posixMode(ofFile: (Self.symlinkTarget(of: cookbook) ?? cookbook).path)
            try AgentHooksInstall.writeFile(text, toPath: AgentHooksInstall.backupPath(for: cookbook.path), posixMode: mode)
            try FileManager.default.removeItem(at: cookbook)
        } catch {
            return .cookbookKept
        }
        return .replacedCookbook
    }

    /// installOpenCodePlugin writes the `version` plugin into `configurationDirectory` from `scriptDirectory`, the
    /// installed scripts unless given, with the same ownership rule as Pi; a v2 install removes a managed v1 plugin.
    public func installOpenCodePlugin(version: AgentHooksInstall.OpenCode.Version, scriptDirectory: URL? = nil,
                                      configurationDirectory: String) throws -> OpenCodeResult {
        let fm = FileManager.default
        guard fm.fileExists(atPath: configurationDirectory) else { return .noOpenCode(directory: configurationDirectory) }
        let source = (scriptDirectory ?? destination).appendingPathComponent(AgentHooksInstall.OpenCode.relativePath(version: version))
        guard fm.fileExists(atPath: source.path) else {
            throw Failure(message: "The OpenCode \(version.rawValue) status plugin is missing from the scripts.")
        }
        let contents = try String(contentsOf: source, encoding: .utf8)
        guard contents.contains(AgentHooksInstall.OpenCode.marker(version: version)) else {
            throw Failure(message: "The OpenCode \(version.rawValue) status plugin is missing its ownership marker.")
        }
        let target = URL(fileURLWithPath: AgentHooksInstall.OpenCode.pluginPath(configurationDirectory: configurationDirectory, version: version))
        let existing: String?
        do { existing = try Self.readExisting(at: target) } catch { return .unreadable(version, path: target.path) }
        guard AgentHooksInstall.OpenCode.mayOverwrite(fileExists: existing != nil, existingContents: existing, version: version) else {
            return .userOwned(version, path: target.path)
        }
        let alreadyConfigured = existing == contents
        if !alreadyConfigured {
            do {
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                let mode = AgentHooksInstall.posixMode(ofFile: (Self.symlinkTarget(of: target) ?? target).path)
                try writePreservingSymlink(contents, to: target, posixMode: mode)
            } catch {
                return .writeFailed(version, path: target.path)
            }
        }
        if version == .v2, let warning = Self.removeManagedV1Plugin(configurationDirectory: configurationDirectory) { return warning }
        return alreadyConfigured ? .alreadyConfigured(version, path: target.path) : .installed(version, path: target.path)
    }

    private static func removeManagedV1Plugin(configurationDirectory: String) -> OpenCodeResult? {
        let path = AgentHooksInstall.OpenCode.pluginPath(configurationDirectory: configurationDirectory, version: .v1)
        var entry = stat()
        guard lstat(path, &entry) == 0 else { return errno == ENOENT ? nil : .v1CleanupUnreadable(path: path) }
        guard let existing = try? String(contentsOfFile: path, encoding: .utf8) else { return .v1CleanupUnreadable(path: path) }
        guard AgentHooksInstall.OpenCode.mayOverwrite(fileExists: true, existingContents: existing, version: .v1) else {
            return .v1CleanupUserOwned(path: path)
        }
        // the plugin entry only, never a symlink target or a directory tree
        guard unlink(path) == 0 else { return .v1CleanupFailed(path: path) }
        return nil
    }

    /// Only touches an existing Codex root, so a missing configured root is not seeded.
    private func mergeCodexConfig(jqAvailable: Bool) throws -> CodexResult {
        let codexDir = codexHome ?? home.appendingPathComponent(".codex")
        guard FileManager.default.fileExists(atPath: codexDir.path) else { return .noCodex }
        guard jqAvailable else { return .noJq }
        let config = codexDir.appendingPathComponent("config.toml")
        let existing: String?
        do { existing = try Self.readExisting(at: config) } catch { return .unreadable }
        switch AgentHooksInstall.mergeCodexConfig(existing: existing ?? "", scriptDir: destination.path) {
        case .unchanged: return .alreadyConfigured
        case .hooksExist: return .hooksExist
        case .unparseable: return .unparseable
        case .merged(let contents):
            let mode = AgentHooksInstall.posixMode(ofFile: (Self.symlinkTarget(of: config) ?? config).path)
            if let existing, !existing.isEmpty {
                try AgentHooksInstall.writeFile(existing, toPath: AgentHooksInstall.backupPath(for: config.path), posixMode: mode)
            }
            try writePreservingSymlink(contents, to: config, posixMode: mode)
            return .merged
        }
    }
}

extension AgentHooksFiles.Outcome {
    /// claudeText is the one-line report of the Claude Code settings merge.
    public var claudeText: String {
        if settingsSkipped {
            return "Your ~/.claude/settings.json couldn't be safely read or merged, so the Claude Code hooks were NOT added "
                + "(the file was left untouched). It is unreadable, not valid JSON, or has a hooks entry in a shape we "
                + "don't recognize. Fix it and run this again, or add the hooks manually."
        }
        guard interruptSkipped else { return "Claude Code hooks merged into ~/.claude/settings.json." }
        return "Claude Code hooks merged into ~/.claude/settings.json; the interrupt hook was not added, since it needs "
            + "Claude Code 2.1.101 or later on your PATH. Run this again after upgrading Claude Code or putting it on PATH."
    }

    /// agyText is the agy report line; with no agy installed, the hooks' line alone says so.
    public var agyText: String {
        agy == .noAgy ? agy.text : agy.text + " " + agyStatusLine.text
    }

    /// rcText is the one-line report of the shell integration's source line.
    public var rcText: String {
        if rcSkipped.isEmpty {
            return "The source line is in ~/.zshrc and ~/.bashrc (and ~/.config/fish/config.fish if ~/.config/fish exists)."
        }
        let names = rcSkipped.map { "~/" + $0 }.joined(separator: ", ")
        return "The source line was NOT added to \(names), which couldn't be read as UTF-8 text and was left untouched. "
            + "Check the file's permissions and encoding, then run this again."
    }
}

extension AgentHooksFiles.CodexResult {
    /// text is the one-line report of this outcome. It embeds no generated block: an NSAlert sizes itself to fit with
    /// no scroll and no cap (#430), so the two manual-merge cases send the user to the docs instead.
    public var text: String { text(codexHome: nil) }

    /// Reports the selected root while preserving default-path wording for existing callers.
    public func text(codexHome: String?) -> String {
        let directory = codexHome ?? "~/.codex"
        let approve = "Run /hooks in Codex to review and approve them before they take effect. "
            + "If status shows on another session or none, start Codex with --no-daemon."
        let manual = "See the Add Codex hooks by hand section of the agterm docs for the block to add, then run /hooks in Codex."
        switch self {
        case .merged:
            return "Codex lifecycle hooks merged into \(directory)/config.toml (any old codex-notify.sh notify line was removed). " + approve
        case .alreadyConfigured:
            return "Codex lifecycle hooks are already present in \(directory)/config.toml. " + approve
        case .hooksExist:
            return "Your \(directory)/config.toml already defines its own hooks, so agterm left it untouched. " + manual
        case .unparseable:
            return "Your \(directory)/config.toml isn't valid TOML, so agterm left it untouched. Fix it and run this again. " + manual
        case .unreadable:
            return "Your \(directory)/config.toml exists but couldn't be read, so agterm left it untouched."
        case .noCodex:
            if codexHome != nil {
                return "No \(directory) found (your CODEX_HOME), so Codex hooks were skipped. "
                    + "Mount or create it, or fix CODEX_HOME, then run this again."
            }
            return "No \(directory) found, so Codex hooks were skipped. Install Codex, then run this again."
        case .noJq:
            return "jq is not installed, so Codex hooks were skipped: their wrapper needs it. Install jq, then run this again."
        }
    }
}

extension AgentHooksFiles.PiResult {
    /// text is the one-line report of this outcome; Pi loads extensions on its next start or `/reload`.
    public var text: String {
        switch self {
        case .installed:
            return "Pi lifecycle extension installed to ~/.pi/agent/extensions/agterm-status.ts. Restart Pi or run /reload."
        case .alreadyConfigured:
            return "Pi lifecycle extension is already current at ~/.pi/agent/extensions/agterm-status.ts."
        case .userOwned:
            return "~/.pi/agent/extensions/agterm-status.ts is user-owned, so agterm left it untouched."
        case .unreadable:
            return "~/.pi/agent/extensions/agterm-status.ts exists but could not be read, so agterm left it untouched."
        case .writeFailed:
            return "Pi's lifecycle extension couldn't be written to ~/.pi/agent/extensions/ (check that directory's permissions), so it was skipped."
        case .noPi:
            return "No ~/.pi/agent found, so Pi's lifecycle extension was skipped. Start Pi once, then run this again."
        }
    }
}

extension AgentHooksFiles.AgyResult {
    /// text is the one-line report of this outcome; agy reads hooks.json when it starts.
    public var text: String {
        switch self {
        case .merged:
            return "agy hooks merged into ~/.gemini/config/hooks.json. Restart agy to load them."
        case .alreadyConfigured:
            return "agy hooks are already present in ~/.gemini/config/hooks.json."
        case .userOwned:
            return "~/.gemini/config/hooks.json has its own \"agterm-status\" hook, so agterm left it untouched."
        case .unparseable:
            return "Your ~/.gemini/config/hooks.json isn't valid JSON, so agterm left it untouched. Fix it and run this again."
        case .unreadable:
            return "Your ~/.gemini/config/hooks.json exists but couldn't be read, so agterm left it untouched."
        case .writeFailed:
            return "agy hooks couldn't be written to ~/.gemini/config/hooks.json (check its permissions, or its link's target), so they were skipped."
        case .noAgy:
            return "No ~/.gemini/config found, so agy hooks were skipped. Start agy once, then run this again."
        }
    }
}

extension AgentHooksFiles.AgyStatusLineResult {
    /// text is the one-line report of this outcome; agy reads settings.json when it starts.
    public var text: String {
        let file = "~/.gemini/antigravity-cli/settings.json"
        switch self {
        case .installed:
            return "agy status line set in \(file), so approval prompts show as blocked. Restart agy to load it."
        case .wrapped:
            return "agy's status line in \(file) now runs your own command through agterm's, so approval prompts show as blocked. Restart agy to load it."
        case .alreadyConfigured:
            return "agy's status line in \(file) already reports approval prompts."
        case .userOwned:
            return "agy's status line in \(file) is disabled, not a command, or an edited agterm one, so agterm left it untouched; approval prompts show as blocked only if it still runs agterm's."
        case .unparseable:
            return "Your \(file) isn't valid JSON, so agterm left it untouched. Fix it and run this again."
        case .unreadable:
            return "Your \(file) exists but couldn't be read, so agterm left it untouched."
        case .writeFailed:
            return "agy's status line couldn't be written to \(file) (check its permissions, or its link's target), so approval prompts show as active."
        case .noSettings:
            return "No ~/.gemini/antigravity-cli found, so agy's status line was skipped. Start agy once, then run this again."
        case .skipped:
            return "agy's status line was left alone, since agterm's agy hooks are not installed."
        }
    }
}

extension AgentHooksFiles.CopilotResult {
    /// text reports this outcome in one line for the selected root, `COPILOT_HOME`'s when the caller resolved one.
    /// Copilot reads its hooks when it starts.
    public func text(copilotHome: String?) -> String {
        let directory = copilotHome ?? "~/.copilot"
        let file = directory + "/hooks/" + AgentHooksInstall.Copilot.fileName
        let cookbook = directory + "/hooks/" + AgentHooksInstall.Copilot.cookbookFileName
        switch self {
        case .installed:
            return "Copilot CLI hooks installed to \(file). Restart Copilot to load them."
        case .alreadyConfigured:
            return "Copilot CLI hooks are already present in \(file)."
        case .replacedCookbook:
            return "Copilot CLI hooks are set up in \(file), and the cookbook recipe's \(cookbook) was moved to .bak. "
                + "Restart Copilot to load them."
        case .cookbookKept:
            return "Copilot CLI hooks are set up in \(file), but \(cookbook) was left in place because it differs from the "
                + "published recipe or could not be read or moved; remove agterm's hooks from it, then restart Copilot."
        case .userOwned:
            return "\(file) holds hooks agterm did not write, so agterm left it untouched."
        case .unparseable:
            return "Your \(file) isn't valid JSON, so agterm left it untouched. Fix or remove it and run this again."
        case .unreadable:
            return "Your \(file) exists but couldn't be read, so agterm left it untouched."
        case .writeFailed:
            return "Copilot CLI hooks couldn't be written to \(directory)/hooks/ (check its permissions, or its link's target), so they were skipped."
        case .noCopilot:
            if copilotHome != nil {
                return "No \(directory) found (your COPILOT_HOME), so Copilot CLI hooks were skipped. "
                    + "Create it or fix COPILOT_HOME, then run this again."
            }
            return "No \(directory) found, so Copilot CLI hooks were skipped. Start Copilot once, then run this again."
        }
    }
}

extension AgentHooksFiles.OpenCodeResult {
    /// text is the one-line report of this outcome; OpenCode loads plugins on its next start.
    public var text: String {
        switch self {
        case .installed(let version, let path):
            return "OpenCode \(version.rawValue) status plugin installed to \(path). Restart OpenCode."
        case .alreadyConfigured(let version, let path):
            return "OpenCode \(version.rawValue) status plugin is already current at \(path)."
        case .userOwned(let version, let path):
            return "\(path) is user-owned, so the OpenCode \(version.rawValue) plugin was left untouched."
        case .unreadable(let version, let path):
            return "\(path) could not be read, so the OpenCode \(version.rawValue) plugin was left untouched."
        case .writeFailed(let version, let path):
            return "OpenCode \(version.rawValue) plugin couldn't be written to \(path) (check permissions), so it was skipped."
        case .noOpenCode(let directory):
            return "No \(directory) found, so the OpenCode plugin was skipped. Start OpenCode once, then run this again. "
                + "Coarse shell detection for opencode is off by default."
        case .skipped:
            return "OpenCode status plugin installation was skipped."
        case .v2ConfigUnavailable:
            return "OpenCode v2 installation was skipped because its configuration directory could not be determined from your login shell. "
                + "Check shell startup and OPENCODE_CONFIG_DIR, then run this again."
        case .v1CleanupUserOwned(let path):
            return "OpenCode v2 status plugin is installed, but \(path) is user-owned and was left untouched."
        case .v1CleanupUnreadable(let path):
            return "OpenCode v2 status plugin is installed, but \(path) could not be read and was left untouched."
        case .v1CleanupFailed(let path):
            return "OpenCode v2 status plugin is installed, but the v1 plugin at \(path) could not be safely removed. "
                + "Check permissions and run this again."
        }
    }
}
