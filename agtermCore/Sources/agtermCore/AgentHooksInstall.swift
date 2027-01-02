import Foundation
import TOMLDecoder

/// Host-free helpers for installing the agent-status hooks package: idempotent string/JSON/TOML transforms
/// returning the new contents plus a `changed` flag. Plus a mode-preserving write (`writeFile`/`posixMode`) so
/// rewriting a restrictive-mode file (e.g. a chmod-600 `settings.json`) keeps its permissions instead of an
/// atomic rename widening it to 0644. The app side owns copying the bundled scripts and resolving symlinks.
public enum AgentHooksInstall {
    /// The wrapper script the hooks invoke, installed into the script directory.
    public static let wrapperName = "agterm-agent-status.sh"

    /// Codex-specific lifecycle adapter installed beside the generic status wrapper; agent-specific event and
    /// terminal-output knowledge stays in this hook resource, outside agterm's runtime.
    public static let codexWrapperName = "agterm-codex-status.sh"

    /// Claude-specific adapter the Claude hooks invoke instead of the generic wrapper: a worker agent
    /// spawned from inside a session inherits the spawner's `AGTERM_*` environment, so its hooks would repaint
    /// the SPAWNER's row. The adapter answers that ownership question from process topology and delegates,
    /// keeping the Claude-specific knowledge in the hook resource the way the Codex adapter does.
    static let claudeWrapperName = "agterm-claude-status.sh"

    /// claudeQuestionName is the adapter behind Claude's AskUserQuestion hook.
    static let claudeQuestionName = "agterm-claude-question.sh"

    /// The bundled Pi extension's path relative to the agent-status package, and its destination filename.
    public static let piExtensionRelativePath = "pi/agterm-status.ts"
    static let piExtensionName = "agterm-status.ts"

    /// Ownership sentinel in the bundled Pi extension: a reinstall refuses to overwrite an unmarked same-named
    /// extension, preserving a user-authored integration.
    public static let piExtensionMarker = "// agterm-pi-status-extension"

    /// Ownership sentinel identifying an agterm-managed OpenCode v1 plugin.
    public static let opencodePluginMarker = OpenCode.marker(version: .v1)

    /// Versioned paths and ownership policy for OpenCode's auto-discovered status plugins.
    public enum OpenCode {
        /// Supported OpenCode major versions, each with its own plugin entrypoint.
        public enum Version: String, CaseIterable, Sendable {
            case v1, v2

            /// Parses a supported semantic version, optionally prefixed with `opencode ` or `v`.
            public init?(versionOutput: String) {
                var output = versionOutput.trimmingCharacters(in: .whitespacesAndNewlines)
                let prefix = "opencode "
                if output.hasPrefix(prefix) { output.removeFirst(prefix.count) }
                let pattern = #"^v?[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$"#
                guard output.range(of: pattern, options: .regularExpression) != nil else { return nil }
                let version = output.hasPrefix("v") ? String(output.dropFirst()) : output
                switch version.split(separator: ".").first {
                case "1": self = .v1
                case "2": self = .v2
                default: return nil
                }
            }
        }

        /// Plugin path relative to the bundled agent-status package for the selected version.
        public static func relativePath(version: Version) -> String {
            "opencode/" + pluginName(for: version)
        }

        /// Ownership sentinel for the selected plugin version.
        public static func marker(version: Version) -> String {
            version == .v1 ? "// agterm-opencode-status-plugin" : "// agterm-opencode-v2-status-plugin"
        }

        /// Plugin destination in an explicitly resolved configuration directory.
        public static func pluginPath(configurationDirectory: String, version: Version) -> String {
            configurationDirectory + "/plugins/" + pluginName(for: version)
        }

        /// Uses override/XDG precedence; normalizes against `workingDirectory` only when supplied.
        public static func configurationDirectory(home: String, opencodeConfigDirectory: String? = nil,
                                                  xdgConfigHome: String? = nil, workingDirectory: String? = nil) -> String? {
            let path: String
            if let opencodeConfigDirectory {
                guard !opencodeConfigDirectory.isEmpty else { return nil }
                path = opencodeConfigDirectory
            } else {
                let base = xdgConfigHome.flatMap { $0.isEmpty ? nil : $0 } ?? home + "/.config"
                path = base + "/opencode"
            }
            guard let workingDirectory else { return path }
            let absolute = path.hasPrefix("/") ? path : workingDirectory + "/" + path
            return URL(fileURLWithPath: absolute).standardizedFileURL.path
        }

        /// Allows absent destinations or those marked for the selected version, protecting unreadable files.
        public static func mayOverwrite(fileExists: Bool, existingContents: String?, version: Version) -> Bool {
            guard fileExists else { return true }
            return existingContents?.contains(marker(version: version)) == true
        }

        private static func pluginName(for version: Version) -> String {
            version == .v1 ? "agterm-status.js" : "agterm-v2/tui.js"
        }
    }

    /// Agy installs the Antigravity CLI (`agy`) integration: one named hook in `~/.gemini/config/hooks.json`, whose
    /// events the adapter maps, and the `statusLine` command in `~/.gemini/antigravity-cli/settings.json`, which
    /// reports approval prompts.
    enum Agy {
        /// The adapter every generated command invokes.
        static let wrapperName = "agterm-agy-status.sh"
        /// The named hook this installer owns in `hooks.json`.
        static let hookName = "agterm-status"
        /// The cookbook recipe's adapter, whose block under the same name an install replaces in place.
        static let cookbookAdapterName = "agy-status-hook.sh"
        /// actions are the hook actions the adapter, or the cookbook's, takes as its one argument; `statusline` is separate.
        static let actions: Set<String> = ["invocation", "ask", "tool-done", "stop"]

        /// The outcome of merging the named hook into an existing `hooks.json`.
        enum MergeOutcome: Equatable {
            case merged(contents: String)
            case unchanged
            /// The named hook carries a handler that is neither ours nor the cookbook's.
            case userOwned
            case unparseable
        }

        /// The config directory agy reads, fixed beneath the home.
        static func configDirectory(home: String) -> String {
            home + "/.gemini/config"
        }

        /// The named hook's value: PreInvocation is the turn's work (and the answer after a question), PreToolUse on
        /// a prompt tool its prompt, Stop its end.
        static func hookBlock(scriptDir: String) -> [String: Any] {
            let wrapper = shellQuote(scriptDir + "/" + wrapperName)
            func handler(_ action: String) -> [String: Any] {
                ["type": "command", "command": wrapper + " " + action, "timeout": AgentHooksInstall.statusHookTimeout]
            }
            return [
                "PreInvocation": [handler("invocation")],
                "PreToolUse": [["matcher": "ask_question|ask_permission", "hooks": [handler("ask")]]],
                "Stop": [handler("stop")],
            ]
        }

        /// merge the named hook into `existing` (nil or blank = no file yet), preserving every other named hook.
        /// An existing block is replaced only when every command it holds is our adapter's or the cookbook's.
        static func mergeHooks(existing: String?, scriptDir: String) -> MergeOutcome {
            guard var root = try? parsedObject(existing) else { return .unparseable }
            let block = hookBlock(scriptDir: scriptDir)
            if let current = root[hookName] {
                if serialize([hookName: current]) == serialize([hookName: block]) { return .unchanged }
                let commands = (current as? [String: Any]).flatMap(handlerCommands) ?? []
                guard !commands.isEmpty, commands.allSatisfy(isAdapterCommand) else { return .userOwned }
            }
            root[hookName] = block
            return .merged(contents: serialize(root, escapingSlashes: false))
        }

        static func isAdapterCommand(_ command: String) -> Bool {
            AgentHooksInstall.isAdapterCommand(command, names: [wrapperName, cookbookAdapterName], actions: actions)
        }

        static let statusLineAction = "statusline"

        static func settingsPath(home: String) -> String {
            home + "/.gemini/antigravity-cli/settings.json"
        }

        enum StatusLineOutcome: Equatable {
            case merged(contents: String)
            case wrapped(contents: String)
            case unchanged
            // a disabled or non-command status line, or any command naming the adapter in a form the installer never writes
            case userOwned
            case unparseable
        }

        /// merge the adapter into `existing`'s `statusLine` (nil or blank = no file yet), keeping every other setting.
        /// agy runs one status line command, so a user's own goes on as one quoted argument the adapter runs.
        static func mergeStatusLine(existing: String?, scriptDir: String) -> StatusLineOutcome {
            guard var root = try? parsedObject(existing) else { return .unparseable }
            let adapter = shellQuote(scriptDir + "/" + wrapperName) + " " + statusLineAction
            guard let current = root["statusLine"] else {
                root["statusLine"] = ["type": "command", "command": adapter, "stack_with_default": true] as [String: Any]
                return .merged(contents: serialize(root, escapingSlashes: false))
            }
            guard var line = current as? [String: Any], (line["type"] as? String ?? "command") == "command",
                  line["enabled"] as? Bool ?? true, let command = line["command"] as? String,
                  !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return .userOwned }
            let original = wrappedOriginal(command)
            // an edited wrapper is left alone, never wrapped a second time
            if original == nil, command.contains(wrapperName) { return .userOwned }
            let regenerated = switch original {
            case nil: adapter + " " + shellQuote(command)
            case "": adapter
            case let original?: adapter + " " + shellQuote(original)
            }
            guard regenerated != command else { return .unchanged }
            line["command"] = regenerated
            root["statusLine"] = line
            let contents = serialize(root, escapingSlashes: false)
            return original == nil ? .wrapped(contents: contents) : .merged(contents: contents)
        }

        // the user's command inside our generated status line command, "" for the adapter alone, nil for any other
        // command; only the exact form re-quoting reproduces counts
        static func wrappedOriginal(_ command: String) -> String? {
            var rest = Substring(command)
            guard let path = unquotedWord(&rest), path.split(separator: "/").last.map(String.init) == wrapperName,
                  rest.hasPrefix(" " + statusLineAction) else { return nil }
            rest = rest.dropFirst(statusLineAction.count + 1)
            var original = ""
            if !rest.isEmpty {
                guard rest.first == " " else { return nil }
                rest = rest.dropFirst()
                guard let word = unquotedWord(&rest), rest.isEmpty, !word.isEmpty else { return nil }
                original = word
            }
            let quoted = shellQuote(path) + " " + statusLineAction + (original.isEmpty ? "" : " " + shellQuote(original))
            return quoted == command ? original : nil
        }

        // one word as shellQuote writes it, a quote inside spelled '\'', consumed from the front of `text`
        private static func unquotedWord(_ text: inout Substring) -> String? {
            guard text.first == "'" else { return nil }
            var value = ""
            while text.first == "'" {
                text = text.dropFirst()
                guard let close = text.firstIndex(of: "'") else { return nil }
                value += text[..<close]
                text = text[text.index(after: close)...]
                guard text.hasPrefix("\\''") else { break }
                value += "'"
                text = text.dropFirst(2)
            }
            return value
        }

        // every handler's command in a named hook, flat events and matcher groups alike; nil for any other key or a
        // handler without a command, such as `"enabled": false`, so a block we did not generate reads as foreign
        private static func handlerCommands(_ block: [String: Any]) -> [String]? {
            var commands: [String] = []
            for value in block.values {
                guard let entries = value as? [[String: Any]] else { return nil }
                for entry in entries {
                    let handlers = entry["hooks"].map { $0 as? [[String: Any]] } ?? [entry]
                    guard let handlers else { return nil }
                    for handler in handlers {
                        guard let command = handler["command"] as? String else { return nil }
                        commands.append(command)
                    }
                }
            }
            return commands
        }
    }

    /// isAdapterCommand accepts only a path named in `names`, bare or wrapped in one pair of quotes, followed by one of
    /// `actions`, so a command with anything chained onto it is the user's.
    static func isAdapterCommand(_ command: String, names: Set<String>, actions: Set<String>) -> Bool {
        guard let space = command.lastIndex(of: " "), actions.contains(String(command[command.index(after: space)...])) else {
            return false
        }
        var path = Substring(command[..<space])
        var rejected = "'\";|&`<>()\n \t"
        if let quote = path.first, quote == "'" || quote == "\"", path.count > 1, path.last == quote {
            path = path.dropFirst().dropLast()
            rejected.removeLast(2)
        }
        guard !path.contains(where: { rejected.contains($0) }) else { return false }
        return path.split(separator: "/").last.map { names.contains(String($0)) } ?? false
    }

    /// GitHub Copilot CLI hooks: one agterm-owned file among the `*.json` files Copilot loads from its `hooks`
    /// directory, whose events the adapter maps.
    public enum Copilot {
        /// The adapter every generated command invokes.
        static let wrapperName = "agterm-copilot-status.sh"
        /// The hooks file this installer owns.
        static let fileName = "agterm-status.json"
        /// The cookbook recipe's hooks file, removed by an install while it is the recipe exactly as published.
        static let cookbookFileName = "copilot-status-hooks.json"
        /// The actions the adapter takes as its one argument.
        static let actions: Set<String> = ["work", "ask", "stop", "end"]

        private static let handlerKeys: Set<String> = ["type", "bash", "command", "timeoutSec", "matcher"]

        /// The outcome of writing the hooks file over an existing one.
        enum MergeOutcome: Equatable {
            case merged(contents: String)
            case unchanged
            /// The file holds a hook that is not our adapter's.
            case userOwned
            case unparseable
        }

        /// The config directory Copilot reads when `COPILOT_HOME` names none.
        static func configDirectory(home: String) -> String {
            home + "/.copilot"
        }

        /// home resolves a `COPILOT_HOME` value as `Codex.home` resolves `CODEX_HOME`, nil for the default `~/.copilot`.
        public static func home(copilotHome: String?, workingDirectory: String) -> String? {
            Codex.home(codexHome: copilotHome, workingDirectory: workingDirectory)
        }

        /// The hooks file: a prompt and every finished tool are work, a permission prompt blocked, the main
        /// agent's stop completed, and the session's end idle unless a `-p` run completed.
        static func hooksFile(scriptDir: String) -> [String: Any] {
            let wrapper = shellQuote(scriptDir + "/" + wrapperName)
            func handler(_ action: String, matcher: String? = nil) -> [[String: Any]] {
                var entry: [String: Any] = ["type": "command", "bash": wrapper + " " + action, "timeoutSec": AgentHooksInstall.statusHookTimeout]
                entry["matcher"] = matcher
                return [entry]
            }
            return ["version": 1, "hooks": [
                "userPromptSubmitted": handler("work"),
                "postToolUse": handler("work"),
                "postToolUseFailure": handler("work"),
                "notification": handler("ask", matcher: "permission_prompt"),
                "agentStop": handler("stop"),
                "sessionEnd": handler("end"),
            ]]
        }

        /// mergeHooks returns the hooks file to write over `existing` (nil or blank = no file yet), rewriting a file only
        /// while every hook in it runs our adapter with one action.
        static func mergeHooks(existing: String?, scriptDir: String) -> MergeOutcome {
            let contents = serialize(hooksFile(scriptDir: scriptDir), escapingSlashes: false)
            guard let existing, !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .merged(contents: contents)
            }
            guard let root = try? parsedObject(existing) else { return .unparseable }
            if serialize(root, escapingSlashes: false) == contents { return .unchanged }
            let isOurs: (String) -> Bool = { isAdapterCommand($0, names: [wrapperName], actions: actions) }
            guard let commands = commands(in: root), !commands.isEmpty, commands.allSatisfy(isOurs) else { return .userOwned }
            return .merged(contents: contents)
        }

        /// isCookbookFile is true when `text` is the cookbook recipe's hooks file as published, events, matcher and timeouts
        /// included, so a recipe the user adjusted is never moved aside.
        static func isCookbookFile(_ text: String) -> Bool {
            guard let root = try? parsedObject(text) else { return false }
            return serialize(root) == serialize(cookbookRecipe)
        }

        /// callsAgtermWrapper is true when `text` runs agterm's generic status wrapper or this adapter anywhere, so a file
        /// holding it would post statuses beside the installed hooks.
        static func callsAgtermWrapper(_ text: String) -> Bool {
            text.contains(AgentHooksInstall.wrapperName) || text.contains(wrapperName)
        }

        private static var cookbookRecipe: [String: Any] {
            func handler(_ arguments: String, matcher: String? = nil) -> [[String: Any]] {
                var entry: [String: Any] = ["type": "command", "timeoutSec": 5,
                                            "bash": "$HOME/.config/agterm/agent-status/" + AgentHooksInstall.wrapperName + " " + arguments]
                entry["matcher"] = matcher
                return [entry]
            }
            return ["version": 1, "hooks": [
                "userPromptSubmitted": handler("active --blink"),
                "postToolUse": handler("active --blink"),
                "agentStop": handler("completed --auto-reset"),
                "notification": handler("blocked", matcher: "permission_prompt"),
            ]]
        }

        // every handler's command; nil for any shape we would not write, such as a top-level `disableAllHooks`, an `env`
        // or `cwd` on a handler, a handler with no command, or an event the user emptied to switch it off
        private static func commands(in root: [String: Any]) -> [String]? {
            guard Set(root.keys).isSubset(of: ["version", "hooks"]), let hooks = root["hooks"] as? [String: Any] else { return nil }
            var commands: [String] = []
            for value in hooks.values {
                guard let handlers = value as? [[String: Any]], !handlers.isEmpty else { return nil }
                for handler in handlers {
                    let lines = ["bash", "command"].compactMap { handler[$0] }
                    guard Set(handler.keys).isSubset(of: handlerKeys), !lines.isEmpty, let lines = lines as? [String] else { return nil }
                    commands += lines
                }
            }
            return commands
        }
    }

    public enum Codex {
        /// home resolves a `CODEX_HOME` value to Codex's root, nil for the default `~/.codex`: unset, empty, or no
        /// absolute `workingDirectory`. A relative value joins `workingDirectory`, never expanded.
        public static func home(codexHome: String?, workingDirectory: String) -> String? {
            guard let codexHome, !codexHome.isEmpty, workingDirectory.hasPrefix("/") else { return nil }
            let absolute = codexHome.hasPrefix("/") ? codexHome : workingDirectory + "/" + codexHome
            return URL(fileURLWithPath: absolute).standardizedFileURL.path
        }
    }

    /// The shell integration scripts sourced from the user's rc files / config.fish, relative to the script
    /// directory.
    public static let integrationRelativePath = "shell/integration.sh"
    public static let fishIntegrationRelativePath = "shell/integration.fish"

    /// Sentinel opening the installer-baked AGTERMCTL block; a re-bake replaces it instead of duplicating it.
    static let agtermctlMarker = "# >>> agterm agtermctl path (installer-baked) >>>"

    /// Marker lines bracketing the agterm-managed block in a shell rc file; the opening marker is also the
    /// idempotency probe (present → already installed).
    static let rcMarkerBegin = "# >>> agterm agent-status >>>"
    static let rcMarkerEnd = "# <<< agterm agent-status <<<"

    /// The Claude Code hook events the merge installs, paired with the state (plus flags) each maps to.
    /// `UserPromptSubmit` and `PostToolUse` both set `active` — the latter after every tool run, so the status
    /// returns to `active` when work RESUMES after a `blocked` permission prompt: Claude Code has no
    /// "permission answered" event, and the gated tool's `PreToolUse` fired BEFORE `blocked` was set, so its
    /// `PostToolUse` is the first hook afterwards. `PermissionRequest` sets `blocked` as the prompt opens.
    /// `Notification[permission_prompt]` fires only once the prompt has waited about six seconds with no
    /// keystroke, and stays for the sandboxed network prompt, which `PermissionRequest` does not cover.
    /// `Interrupt` sets `idle` because a cancel can arrive without a key in the pane; `claudeHooks(writesInterrupt:)`
    /// drops it for a Claude Code that would reject the whole file over it.
    /// `Notification` alone carries a matcher, and only `Stop`→`completed` passes `--auto-reset` (it clears
    /// on visit); the rest stay keep-state.
    static let claudeHooks: [ClaudeHook] = [
        ("UserPromptSubmit", nil, "active --blink"),
        ("PostToolUse", nil, "active --blink"),
        ("Stop", nil, "completed --auto-reset"),
        ("Interrupt", nil, "idle"),
        ("PermissionRequest", nil, "blocked"),
        ("Notification", "permission_prompt", "blocked"),
    ]

    typealias ClaudeHook = (event: String, matcher: String?, state: String)

    static func claudeHooks(writesInterrupt: Bool) -> [ClaudeHook] {
        writesInterrupt ? claudeHooks : claudeHooks.filter { $0.event != "Interrupt" }
    }

    /// claudeReadsUnknownHookEvents reports whether `claude --version` output names 2.1.101 or later. Before it an
    /// event name Claude Code does not know made it ignore the whole `settings.json`; nil or unparseable is false.
    public static func claudeReadsUnknownHookEvents(versionOutput: String?) -> Bool {
        guard let word = versionOutput?.split(whereSeparator: \.isWhitespace).first else { return false }
        let parts = word.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count == 3, let major = parts[0], let minor = parts[1], let patch = parts[2] else { return false }
        return (major, minor, patch) >= (2, 1, 101)
    }

    /// Codex lifecycle events paired with actions the installed Codex hook understands; the adapter, not
    /// agterm's runtime, owns the event-to-status behavior and the Auto Review workaround.
    static let codexHooks: [(event: String, action: String)] = [
        ("SessionStart", "session-start"),
        ("UserPromptSubmit", "user-prompt-submit"),
        ("PreToolUse", "pre-tool-use"),
        ("PostToolUse", "post-tool-use"),
        ("PermissionRequest", "permission-request"),
        ("Stop", "stop"),
    ]

    /// statusHookTimeout is the seconds an agent gives one generated status hook before cancelling it; the
    /// agent's action goes ahead either way. Claude Code and Codex otherwise wait 600 s.
    static let statusHookTimeout = 5

    /// questionHookTimeout is the seconds Claude gives the question hook, past the hook's own deadline.
    static let questionHookTimeout = 3600

    /// The destination directory for Pi's auto-discovered global extensions.
    static func piExtensionDirectory(home: String) -> String {
        home + "/.pi/agent/extensions"
    }

    public static func piExtensionPath(home: String) -> String {
        piExtensionDirectory(home: home) + "/" + piExtensionName
    }

    /// Whether the Pi extension destination is safe to replace: absent is safe, an existing file must carry the
    /// agterm ownership marker, and an unreadable one counts as user-owned.
    public static func mayOverwritePiExtension(fileExists: Bool, existingContents: String?) -> Bool {
        guard fileExists else { return true }
        guard let existingContents else { return false }
        return existingContents.contains(piExtensionMarker)
    }

    /// Installed OpenCode plugin path beneath the supplied home; `version` defaults to `.v1`.
    public static func opencodePluginPath(home: String, version: OpenCode.Version = .v1) -> String {
        OpenCode.pluginPath(configurationDirectory: home + "/.config/opencode", version: version)
    }

    /// Allows absent or marked plugins, protecting unreadable files; `version` defaults to `.v1`.
    public static func mayOverwriteOpenCodePlugin(fileExists: Bool, existingContents: String?, version: OpenCode.Version = .v1) -> Bool {
        OpenCode.mayOverwrite(fileExists: fileExists, existingContents: existingContents, version: version)
    }

    /// Thrown by `mergeClaudeSettings` when the existing `settings.json` is non-empty but not a valid JSON
    /// object: the installer refuses to overwrite a hand-maintained file it cannot safely parse.
    public enum MergeError: Error { case malformedExistingSettings }

    /// merge the agent-status hooks into an existing Claude Code `settings.json`.
    ///
    /// `existing` is the current contents (nil/empty = start from a fresh object). Returns the new JSON and
    /// whether it differs; idempotent — hooks already present (detected by the adapter command) return the
    /// input with `changed == false` unless one matching the generated command exactly lacks a `timeout`,
    /// which then gets one in place. Unrelated hooks and keys are preserved; invalid JSON, and a `hooks` or
    /// written-event value of the wrong shape, throw rather than overwrite what could not be read. Entries a
    /// PRIOR install pointed straight at the generic wrapper are migrated onto the Claude adapter first, so
    /// the ownership guard reaches an existing install rather than only a fresh one. `writesInterrupt` false neither
    /// adds nor manages `Interrupt`, leaving any entry already there as it is.
    public static func mergeClaudeSettings(existing: String?, scriptDir: String,
                                           writesInterrupt: Bool = false) throws -> (json: String, changed: Bool) {
        let command = wrapperCommand(scriptDir: scriptDir)
        let selected = claudeHooks(writesInterrupt: writesInterrupt)
        var root = try parsedObject(existing)

        var hooks = try claudeHooksObject(root, selected: selected)
        var didChange = migrateClaudeEntriesToAdapter(&hooks, scriptDir: scriptDir, selected: selected)
        if addClaudeHookTimeouts(&hooks, scriptDir: scriptDir, selected: selected) { didChange = true }
        for hook in selected {
            var entries = hooks[hook.event] as? [[String: Any]] ?? [] // shape already checked above
            if entries.contains(where: { entryUsesWrapper($0, scriptDir: scriptDir) }) {
                continue
            }
            entries.append(hookEntry(command: command, state: hook.state, matcher: hook.matcher))
            hooks[hook.event] = entries
            didChange = true
        }
        if addClaudeQuestionHook(&hooks, scriptDir: scriptDir) { didChange = true }
        if !didChange {
            return (existing ?? "", false)
        }
        root["hooks"] = hooks
        return (serialize(root), true)
    }

    /// claudeSettingsHoldInterrupt is whether `json` has an `Interrupt` entry running our hooks.
    static func claudeSettingsHoldInterrupt(_ json: String, scriptDir: String) -> Bool {
        guard let root = try? parsedObject(json),
              let entries = (root["hooks"] as? [String: Any])?["Interrupt"] as? [[String: Any]] else { return false }
        return entries.contains { entryUsesWrapper($0, scriptDir: scriptDir) }
    }

    /// append the marker-guarded `source` line for the shell integration to a shell rc file.
    ///
    /// Returns the new contents and whether anything was appended; idempotent — a begin marker already present
    /// returns `existing` with `changed == false`.
    public static func appendShellRC(existing: String, scriptDir: String, scriptName: String = integrationRelativePath) -> (contents: String, changed: Bool) {
        if existing.contains(rcMarkerBegin) {
            return (existing, false)
        }
        let source = "source \(shellQuote(scriptDir + "/" + scriptName))"
        var block = rcMarkerBegin + "\n" + source + "\n" + rcMarkerEnd + "\n"
        if existing.isEmpty {
            return (block, true)
        }
        // ensure exactly one blank line between prior content and the block
        var prefix = existing
        if !prefix.hasSuffix("\n") {
            prefix += "\n"
        }
        block = "\n" + block
        return (prefix + block, true)
    }

    /// The result of merging the Codex hooks into `~/.codex/config.toml`, decided by parsing the file with
    /// `TOMLDecoder` before touching it.
    public enum CodexMergeOutcome: Equatable {
        /// The hooks block was added (and any stale `codex-notify.sh` notify line removed) — write `contents`.
        case merged(contents: String)
        /// The file already carries the current agterm hooks block — nothing to do.
        case unchanged
        /// The file already defines its OWN `hooks` — appending ours would duplicate (array-of-tables form) or
        /// break (compact form) them, so the merge is skipped; point the user at the docs for a manual merge.
        case hooksExist
        /// The existing file is not valid TOML — leave it untouched and point at the docs for a manual add.
        case unparseable
    }

    /// merge the Codex lifecycle-status hooks into an existing `~/.codex/config.toml` (`existing` empty = no
    /// file yet). Marker present → upgrade an older managed block to the currently installed Codex adapter,
    /// keeping the tables Codex wrote after it, else `.unchanged`. Without the marker the decision is made by
    /// PARSING with `TOMLDecoder` rather than string-matching, which is what keeps the merge safe: not valid TOML →
    /// `.unparseable`; already defines `hooks` → `.hooksExist`; otherwise `.merged`, appending the
    /// marker-guarded `[[hooks.*]]` array-of-tables at end-of-file (valid because no existing `hooks` was
    /// found) and removing a stale top-level `notify` ONLY when its PARSED value points at the retired
    /// `codex-notify.sh`, so a comment merely naming the file, or the user's own notifier, is never touched.
    /// The surgical append/removal preserves the user's comments and layout.
    public static func mergeCodexConfig(existing: String, scriptDir: String) -> CodexMergeOutcome {
        if existing.contains(rcMarkerBegin) {
            let refreshed = refreshManagedCodexBlock(in: existing, scriptDir: scriptDir)
            return refreshed == existing ? .unchanged : .merged(contents: refreshed)
        }

        // a genuinely empty/whitespace file has no TOML to parse — start fresh.
        if existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .merged(contents: appendCodexBlock(to: existing, scriptDir: scriptDir))
        }

        // parse to make the merge decisions structurally; a parse failure means don't rewrite it.
        guard let probe = try? TOMLDecoder().decode(CodexConfigProbe.self, from: existing) else {
            return .unparseable
        }
        if probe.hooksPresent {
            return .hooksExist
        }

        var text = existing
        if probe.notify.contains(where: { $0.contains("codex-notify.sh") }) {
            text = removeLegacyCodexNotify(from: text)
        }
        return .merged(contents: appendCodexBlock(to: text, scriptDir: scriptDir))
    }

    // the two top-level keys the merge cares about (Codable ignores every other). `hooksPresent` is a presence
    // check across any hooks shape; `notify` is the top-level notify program (array-of-argv or a bare string),
    // so the retired codex-notify.sh is recognized by its PARSED value, not a fragile line match.
    private struct CodexConfigProbe: Decodable {
        let hooksPresent: Bool
        let notify: [String]

        private enum CodingKeys: String, CodingKey { case hooks, notify }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            hooksPresent = container.contains(.hooks)
            if let array = try? container.decodeIfPresent([String].self, forKey: .notify) {
                notify = array
            } else if let single = try? container.decodeIfPresent(String.self, forKey: .notify) {
                notify = [single]
            } else {
                notify = []
            }
        }
    }

    // append the marker-guarded Codex hooks block, one blank line after any prior content.
    private static func appendCodexBlock(to text: String, scriptDir: String) -> String {
        let block = rcMarkerBegin + "\n" + codexHooksBlock(scriptDir: scriptDir) + "\n" + rcMarkerEnd + "\n"
        if text.isEmpty { return block }
        var prefix = text
        if !prefix.hasSuffix("\n") { prefix += "\n" }
        return prefix + "\n" + block
    }

    // replace only the generated definitions inside an existing managed block. Codex appends its tables (MCP
    // servers, features, hook trust records) before the file's trailing comment, which is our end marker, so
    // keep everything from the first table after our last hook. A marker block with none of our hooks is foreign.
    private static func refreshManagedCodexBlock(in text: String, scriptDir: String) -> String {
        var lines = text.components(separatedBy: "\n")
        guard let begin = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == rcMarkerBegin }),
              let end = lines.indices.dropFirst(begin + 1).first(where: {
                  lines[$0].trimmingCharacters(in: .whitespaces) == rcMarkerEnd
              }) else { return text }
        let body = lines[(begin + 1)..<end]
        guard let lastHook = body.lastIndex(where: isCodexHookCommand) else { return text }

        var suffix: [String] = []
        if var suffixStart = body[lastHook...].firstIndex(where: {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("[")
        }) {
            if lines[suffixStart - 1].trimmingCharacters(in: .whitespaces).isEmpty {
                suffixStart -= 1
            }
            suffix = Array(lines[suffixStart..<end])
        }

        var replacement = codexHooksBlock(scriptDir: scriptDir).components(separatedBy: "\n")
        if !suffix.isEmpty {
            if suffix.first?.trimmingCharacters(in: .whitespaces).isEmpty == false { replacement.append("") }
            replacement.append(contentsOf: suffix)
        }
        lines.replaceSubrange((begin + 1)..<end, with: replacement)
        return lines.joined(separator: "\n")
    }

    // whether a config line is the `command` of a hook we generated: the quoted path of either wrapper, then its
    // action.
    private static func isCodexHookCommand(_ line: String) -> Bool {
        guard let eq = line.firstIndex(of: "="),
              line[..<eq].trimmingCharacters(in: .whitespaces) == "command" else { return false }
        return [wrapperName, codexWrapperName].contains { line[eq...].contains("/\($0)' ") }
    }

    // remove the retired single-line `notify = [...codex-notify.sh...]` — only the old installer wrote that
    // form, and the caller already confirmed the parsed value. Restricted to the TOP-LEVEL region (above the
    // first table header), so a table-scoped notify is untouched, and to codex-notify.sh in the VALUE, so a
    // hand-authored multi-line array isn't half-removed.
    private static func removeLegacyCodexNotify(from text: String) -> String {
        var lines = text.components(separatedBy: "\n")
        let limit = lines.firstIndex { $0.trimmingCharacters(in: .whitespaces).hasPrefix("[") } ?? lines.count
        guard let idx = lines[..<limit].firstIndex(where: { line in
            guard line.contains("codex-notify.sh"), let eq = line.firstIndex(of: "=") else { return false }
            return line[..<eq].trimmingCharacters(in: .whitespaces) == "notify"
        }) else { return text }
        lines.remove(at: idx)
        return lines.joined(separator: "\n")
    }

    /// bake `toolPath` — the bundled `agtermctl` — into an installed wrapper, replacing the block a previous
    /// install left behind. The `-x` test sits INSIDE the unset branch so an explicit override is never
    /// second-guessed; the wrapper's own header owns why the PATH rung has to stay reachable.
    public static func bakeAgtermctlPath(into text: String, toolPath: String) -> String {
        let block = agtermctlBlockLines(toolPath: toolPath)
        return insertAfterShebang(stripBakedBlock(from: text, bodyLines: block.count - 1), lines: block)
    }

    // the baked block, marker line first.
    private static func agtermctlBlockLines(toolPath: String) -> [String] {
        [
            agtermctlMarker,
            "if [ -z \"${AGTERMCTL:-}\" ]; then",
            "  AGTERMCTL=\(shellQuote(toolPath))",
            "  [ -x \"$AGTERMCTL\" ] || AGTERMCTL=\"$(command -v agtermctl || true)\"",
            "fi",
        ]
    }

    // drop a previously baked block: the marker plus `bodyLines` lines below it. `bodyLines` measures the block
    // being WRITTEN, so an older build's block of another length mis-strips; safe only because
    // `copyBundledFolder` re-copies the pristine wrapper first, leaving no marker to match.
    private static func stripBakedBlock(from text: String, bodyLines: Int) -> String {
        var result: [String] = []
        var skip = 0
        for line in text.components(separatedBy: "\n") {
            if skip > 0 { skip -= 1; continue }
            if line == agtermctlMarker { skip = bodyLines; continue }
            result.append(line)
        }
        return result.joined(separator: "\n")
    }

    private static func insertAfterShebang(_ text: String, lines block: [String]) -> String {
        var lines = text.components(separatedBy: "\n")
        let insertAt = lines.first?.hasPrefix("#!") == true ? 1 : 0
        lines.insert(contentsOf: block, at: insertAt)
        return lines.joined(separator: "\n")
    }

    /// derive a backup path by appending `.bak` to the full path, extension intact (`settings.json.bak`).
    public static func backupPath(for path: String) -> String {
        path + ".bak"
    }

    /// the absolute wrapper-script path the installed hooks invoke (`<scriptDir>/agterm-agent-status.sh`); the
    /// caller's hook entry appends the state.
    static func wrapperPath(scriptDir: String) -> String {
        scriptDir + "/" + wrapperName
    }

    static func codexWrapperPath(scriptDir: String) -> String {
        scriptDir + "/" + codexWrapperName
    }

    static func claudeWrapperPath(scriptDir: String) -> String {
        scriptDir + "/" + claudeWrapperName
    }

    /// render the `~/.codex/config.toml` `[[hooks.*]]` block the installer merges in, wiring Codex's lifecycle
    /// events to the indicator. `site/docs.html#codex-hooks-manual` reproduces this block for the cases the
    /// merge declines, and nothing checks the two against each other.
    /// The wrapper's absolute path is baked into each command — shell-quoted (so a path with spaces stays one
    /// token) inside a TOML basic string — so the hook fires without the CLI on PATH.
    static func codexHooksBlock(scriptDir: String) -> String {
        let wrapper = shellQuote(codexWrapperPath(scriptDir: scriptDir))
        return codexHooks.map { hook in
            """
            [[hooks.\(hook.event)]]
            [[hooks.\(hook.event).hooks]]
            type = "command"
            command = \(tomlBasicString(wrapper + " " + hook.action))
            timeout = \(statusHookTimeout)
            """
        }.joined(separator: "\n\n")
    }

    /// the POSIX permission bits of the file at `path`, or nil when it is absent or unreadable — captured
    /// before a mode-preserving rewrite.
    public static func posixMode(ofFile path: String) -> NSNumber? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path) else { return nil }
        return attrs[.posixPermissions] as? NSNumber
    }

    /// write `text` to `path` atomically, then re-apply `posixMode` when non-nil: the atomic write renames a
    /// fresh 0644 temp over the target, which would otherwise widen a restrictive mode (e.g. a chmod-600
    /// secret). A nil `posixMode` leaves the new file's default permissions.
    public static func writeFile(_ text: String, toPath path: String, posixMode: NSNumber?) throws {
        try text.write(toFile: path, atomically: true, encoding: .utf8)
        if let posixMode {
            try FileManager.default.setAttributes([.posixPermissions: posixMode], ofItemAtPath: path)
        }
    }

    private static func wrapperCommand(scriptDir: String) -> String {
        shellQuote(claudeWrapperPath(scriptDir: scriptDir)) + " "
    }

    // repoint an EARLIER install's four entries from the generic wrapper at the Claude adapter, returning
    // whether anything moved. Without it the guard would reach fresh installs only: the merge below skips an
    // event whose entries already invoke us, and the Claude side has no refresh path (`refreshManagedCodexBlock`
    // is Codex-only), so an existing settings.json would keep its unguarded entries forever.
    //
    // The match is BYTE-EXACT against the command this installer generates for that same event — the quoted
    // wrapper path plus the state — which is what makes the rewrite safe: an entry carrying extra flags and a
    // user's own hook that merely mentions the wrapper both fail the comparison and are left alone, and only
    // the command string is replaced, so a matcher and any sibling keys survive. One hand edit is NOT left
    // alone: deleting `--blink` from UserPromptSubmit reproduces the pre-`a9e678d9` form byte for byte, so it
    // migrates and the flag returns; the installer's `.bak` is the recovery.
    // Idempotent, because a migrated entry names the adapter and no longer matches.
    private static func migrateClaudeEntriesToAdapter(_ hooks: inout [String: Any], scriptDir: String, selected: [ClaudeHook]) -> Bool {
        let generated = shellQuote(wrapperPath(scriptDir: scriptDir)) + " "
        let replacement = wrapperCommand(scriptDir: scriptDir)
        var didChange = false
        for hook in selected {
            guard var entries = hooks[hook.event] as? [[String: Any]] else { continue }
            // the states this installer EVER generated for the event, current form first. UserPromptSubmit
            // predates the --blink promotion (a9e678d9) and an install from that window — source builds only,
            // no tag carries the bare form — still holds `active`; every other event has a single historical
            // form. A stale state migrates onto the adapter AND the current state in one rewrite.
            let generatedStates = hook.event == "UserPromptSubmit" ? [hook.state, "active"] : [hook.state]
            var eventChanged = false
            for index in entries.indices {
                guard var commands = entries[index]["hooks"] as? [[String: Any]] else { continue }
                var entryChanged = false
                for slot in commands.indices where generatedStates.contains(where: { commands[slot]["command"] as? String == generated + $0 }) {
                    commands[slot]["command"] = replacement + hook.state
                    entryChanged = true
                }
                if entryChanged {
                    entries[index]["hooks"] = commands
                    eventChanged = true
                }
            }
            if eventChanged {
                hooks[hook.event] = entries
                didChange = true
            }
        }
        return didChange
    }

    // add `timeout` to every entry this installer generated without one, returning whether anything changed.
    // claude code otherwise waits up to 600 s on a status write the agent's turn does not need. a command is
    // ours only when it matches the generated one byte for byte, and a timeout the user set is kept.
    private static func addClaudeHookTimeouts(_ hooks: inout [String: Any], scriptDir: String, selected: [ClaudeHook]) -> Bool {
        let command = wrapperCommand(scriptDir: scriptDir)
        var didChange = false
        for hook in selected {
            guard var entries = hooks[hook.event] as? [[String: Any]] else { continue }
            var eventChanged = false
            for index in entries.indices {
                guard var commands = entries[index]["hooks"] as? [[String: Any]] else { continue }
                var entryChanged = false
                for slot in commands.indices
                where commands[slot]["command"] as? String == command + hook.state && commands[slot]["timeout"] == nil {
                    commands[slot]["timeout"] = statusHookTimeout
                    entryChanged = true
                }
                if entryChanged {
                    entries[index]["hooks"] = commands
                    eventChanged = true
                }
            }
            if eventChanged {
                hooks[hook.event] = entries
                didChange = true
            }
        }
        return didChange
    }

    // a single Claude hook entry: { (matcher?), hooks: [{ type: command, command, timeout }] }.
    private static func hookEntry(command: String, state: String, matcher: String?) -> [String: Any] {
        var entry: [String: Any] = [
            "hooks": [["type": "command", "command": command + state, "timeout": statusHookTimeout]],
        ]
        if let matcher {
            entry["matcher"] = matcher
        }
        return entry
    }

    // found by its own script's path, so it is neither read as a status entry nor added beside a user's edited copy
    private static func addClaudeQuestionHook(_ hooks: inout [String: Any], scriptDir: String) -> Bool {
        let script = scriptDir + "/" + claudeQuestionName
        var entries = hooks[claudeQuestionEvent] as? [[String: Any]] ?? [] // shape already checked above
        let present = entries.contains { entry in
            (entry["hooks"] as? [[String: Any]] ?? []).contains { ($0["command"] as? String)?.contains(script) == true }
        }
        guard !present else { return false }
        entries.append(["matcher": "AskUserQuestion",
                        "hooks": [["type": "command", "command": shellQuote(script), "timeout": questionHookTimeout]]])
        hooks[claudeQuestionEvent] = entries
        return true
    }

    private static let claudeQuestionEvent = "PreToolUse"

    // does a hook entry already invoke us (idempotency probe)? EITHER path counts: the adapter, which is what
    // a current install writes and what the migration leaves behind, and the generic wrapper, which is what an
    // entry the migration declined to rewrite still names. Accepting only the adapter would answer "not
    // installed" for a customized wrapper entry and add a stock one beside it, so both would fire and the row
    // would be posted twice. Its owner keeps the setup they edited, unguarded by their own choice — the same
    // answer this probe has always given.
    private static func entryUsesWrapper(_ entry: [String: Any], scriptDir: String) -> Bool {
        let probes = [claudeWrapperPath(scriptDir: scriptDir), wrapperPath(scriptDir: scriptDir)]
        guard let commands = entry["hooks"] as? [[String: Any]] else { return false }
        return commands.contains { command in
            guard let command = command["command"] as? String else { return false }
            return probes.contains { command.contains($0) }
        }
    }

    // absent/empty/whitespace-only → fresh empty object; a non-empty file that is not a valid JSON object →
    // throw rather than silently discard the user's file.
    // a wrong-TYPED value is not an absent one: `as?` plus an empty default would read it as missing and then
    // write over it, deleting the key the merge could not understand. Only the events this merge writes
    // are checked; an unrelated event of any shape is never read and round-trips.
    private static func claudeHooksObject(_ root: [String: Any], selected: [ClaudeHook]) throws -> [String: Any] {
        guard let value = root["hooks"] else { return [:] }
        guard let hooks = value as? [String: Any] else { throw MergeError.malformedExistingSettings }
        for event in selected.map(\.event) + [claudeQuestionEvent] where hooks[event] != nil {
            guard hooks[event] is [[String: Any]] else { throw MergeError.malformedExistingSettings }
        }
        return hooks
    }

    private static func parsedObject(_ text: String?) throws -> [String: Any] {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [:] }
        guard let data = text.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let object = parsed as? [String: Any] else {
            throw MergeError.malformedExistingSettings
        }
        return object
    }

    // serialize a dictionary to pretty-printed, sorted JSON text (deterministic for tests + diffs).
    private static func serialize(_ object: [String: Any], escapingSlashes: Bool = true) -> String {
        var options: JSONSerialization.WritingOptions = [.prettyPrinted, .sortedKeys]
        if !escapingSlashes { options.insert(.withoutEscapingSlashes) }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: options),
              let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text + "\n"
    }

    // single-quote a string for safe embedding in a /bin/sh command (mirrors CLIInstall.shellQuote).
    public static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // quote a string as a TOML basic (double-quoted) string: escape backslash then double-quote so an
    // arbitrary shell command embeds safely as a config.toml value (the Codex hook `command` field).
    private static func tomlBasicString(_ value: String) -> String {
        "\"" + value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
