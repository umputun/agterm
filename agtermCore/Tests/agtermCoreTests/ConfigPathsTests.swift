import Foundation
import Testing
@testable import agtermCore

struct ConfigPathsTests {
    private let home = URL(fileURLWithPath: "/Users/test")

    @Test func explicitSettingWins() {
        let dir = ConfigPaths.configDirectory(setting: "/custom/dir", stateDir: "/state", home: home)
        #expect(dir.path == "/custom/dir")
    }

    @Test func stateDirUsedWhenSetAndNoSetting() {
        let dir = ConfigPaths.configDirectory(setting: nil, stateDir: "/state", home: home)
        #expect(dir.path == "/state/config")
    }

    @Test func defaultWhenNeitherSettingNorStateDir() {
        let dir = ConfigPaths.configDirectory(setting: nil, stateDir: nil, home: home)
        #expect(dir.path == "/Users/test/.config/agterm")
    }

    @Test func emptyStringsFallThrough() {
        #expect(ConfigPaths.configDirectory(setting: "", stateDir: "/state", home: home).path == "/state/config")
        #expect(ConfigPaths.configDirectory(setting: "", stateDir: "", home: home).path == "/Users/test/.config/agterm")
    }

    @Test func keymapPathIsKeymapConfInDir() {
        let dir = URL(fileURLWithPath: "/Users/test/.config/agterm")
        #expect(ConfigPaths.keymapPath(configDirectory: dir).path == "/Users/test/.config/agterm/keymap.conf")
    }

    @Test func hooksPathIsHooksConfInDir() {
        let dir = URL(fileURLWithPath: "/Users/test/.config/agterm")
        #expect(ConfigPaths.hooksPath(configDirectory: dir).path == "/Users/test/.config/agterm/hooks.conf")
    }

    @Test(arguments: [
        ("/custom/dir", nil, "/custom/dir/remotes.conf"),
        (nil, "/tmp/agt-state", "/tmp/agt-state/config/remotes.conf"),
        (nil, nil, "/Users/test/.config/agterm/remotes.conf"),
    ] as [(String?, String?, String)])
    func remotesPathFollowsTheResolvedConfigDirectory(setting: String?, stateDir: String?, expected: String) {
        let dir = ConfigPaths.configDirectory(setting: setting, stateDir: stateDir, home: URL(fileURLWithPath: "/Users/test"))
        #expect(ConfigPaths.remotesPath(configDirectory: dir).path == expected)
    }

    @Test func starterRemotesConfIsCommentedAndParsesToNothing() {
        let starter = ConfigPaths.starterRemotesConf()
        #expect(starter.contains("destination [label]"))
        #expect(starter.contains("ssh -o BatchMode=yes"))
        for line in starter.split(separator: "\n") {
            #expect(line.trimmingCharacters(in: .whitespaces).hasPrefix("#") || line.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        let (remotes, diagnostics) = parseRemotesConf(starter)
        #expect(remotes.entries.isEmpty)
        #expect(diagnostics.isEmpty)
    }

    @Test func starterRemotesExamplesParseWhenUncommented() {
        let examples = ConfigPaths.starterRemotesConf().split(separator: "\n")
            .drop { !$0.hasPrefix("# Examples:") }.dropFirst()
            .map { $0.dropFirst().trimmingCharacters(in: .whitespaces) }
            .joined(separator: "\n")
        let (remotes, diagnostics) = parseRemotesConf(examples)
        #expect(diagnostics.isEmpty)
        #expect(remotes.entries.map(\.destination) == ["studio.local", "me@mini.lan", "dev.example.com"])
        #expect(remotes.entries.map(\.label) == ["Studio", "Mac mini", "Dev server"])
    }

    @Test func starterHooksConfIsCommentedListsKindsAndParsesToNothing() {
        let starter = ConfigPaths.starterHooksConf()
        #expect(starter.contains("on <kind> <shell...>"))
        #expect(starter.contains("AGT_EVENT_KIND"))
        #expect(starter.contains("AGT_SOCKET"))
        #expect(starter.contains("agtermctl events --json"))
        #expect(starter.contains("mkdir -p ~/.local/state/agterm"))
        // a status filter must exit 0 for the statuses it ignores, or every idle event banners a failure
        #expect(starter.contains(#"[ "$AGT_EVENT_STATUS" = blocked ] || exit 0; afplay"#))
        for kind in ControlEventKind.allCases {
            #expect(starter.contains(kind.rawValue))
        }
        for line in starter.split(separator: "\n") {
            #expect(line.trimmingCharacters(in: .whitespaces).hasPrefix("#") || line.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        let (hooks, diagnostics) = parseHooksConf(starter)
        #expect(hooks.entries.isEmpty)
        #expect(diagnostics.isEmpty)
    }

    @Test func starterKeymapConfIsCommentedAndListsActions() {
        let starter = ConfigPaths.starterKeymapConf()
        #expect(starter.contains("agterm keymap — a kitty-flavored config"))
        #expect(starter.contains("map <chord> [--repeat] <action>"))
        #expect(starter.contains("command \"<name>\" [chord] [--repeat] <shell...>"))
        #expect(starter.contains("single chord OR a leader like `ctrl+a>g`"))
        #expect(starter.contains("command \"Open in Zed\"  cmd+shift+e  open -a Zed \"$AGT_SESSION_PWD\""))
        #expect(starter.contains("command \"Lazygit\"      ctrl+a>g     agtermctl session overlay open 'zsh -lc lazygit' --target \"$AGT_SESSION_ID\" --socket \"$AGT_SOCKET\""))
        #expect(starter.contains("command \"Deploy\"                    ./deploy.sh"))
        #expect(starter.contains("ctrl+shift+p"))
        #expect(!starter.contains("super"))
        for action in BuiltinAction.allCases {
            #expect(starter.contains("#   \(action.rawValue)"))
        }
        #expect(starter.contains("#   new_session"))
        #expect(starter.contains("cmd+n"))
        #expect(starter.contains("#   increase_font_size"))
        #expect(starter.contains("(not expressible)"))
        #expect(starter.contains("#   rename_session"))
        #expect(starter.contains("(no default)"))
        // the six arrow-bound actions must print their real chords, not "(no default)".
        #expect(starter.contains("cmd+opt+left"))
        #expect(starter.contains("cmd+opt+right"))
        #expect(starter.contains("cmd+opt+up"))
        #expect(starter.contains("cmd+opt+down"))
        #expect(starter.contains("ctrl+opt+up"))
        #expect(starter.contains("ctrl+opt+down"))
        for action in [BuiltinAction.focusLeftPane, .focusRightPane, .previousSession, .nextSession,
                       .previousAttentionSession, .nextAttentionSession] {
            let line = starter.split(separator: "\n").first { $0.contains("#   \(action.rawValue) ") }
            #expect(line?.contains("(no default)") == false, "\(action.rawValue) should print a real chord")
        }
        for token in CommandContext.tokenNames {
            #expect(starter.contains("#   {\(token)}"))
        }
        #expect(!starter.contains("{AGT_SESSION}"))
        #expect(!starter.contains("{AGT_WINDOW}"))
        #expect(!starter.contains("{AGT_CWD}"))
        #expect(starter.contains("a {AGT_X} token is substituted RAW into the /bin/sh line"))
        #expect(starter.contains("a remote host can also set"))
        #expect(starter.contains("the session title (OSC) and the working directory (OSC 7)"))
        #expect(starter.contains("{AGT_SESSION_NAME} and"))
        #expect(starter.contains("{AGT_SESSION_PWD} are equally unsafe raw"))
        #expect(starter.contains("environment variable, QUOTED, e.g. \"$AGT_SELECTION\""))
        let parsed = parseKeymap(starter)
        #expect(parsed.keymap.builtinOverrides.isEmpty)
        #expect(parsed.keymap.commands.isEmpty)
        #expect(parsed.diagnostics.isEmpty)
    }

    // issue #405: a shipped map example once used a chord a later built-in default took,
    // so uncommenting the starter's own suggestion silently bound nothing. A `command` example rots the
    // same way, `validateCommands` dropping a custom shortcut a built-in has since claimed, and a
    // `global-hotkey` example is rejected outright when its base key is not one `parseChord` spells.
    @Test func starterKeymapExamplesApplyWhenUncommented() {
        let examples = ConfigPaths.starterKeymapConf().split(separator: "\n").compactMap { line -> String? in
            let text = line.drop { $0 == "#" || $0.isWhitespace }
            let verb = text.prefix { !$0.isWhitespace }
            guard verb == "map" || verb == "command" || verb == "global-hotkey" || verb == "open",
                  !text.contains("<") else { return nil }
            return String(text)
        }
        #expect(examples.count == 12)
        var bound = 0
        for example in examples {
            let (keymap, diagnostics) = parseKeymap(example)
            #expect(diagnostics.isEmpty, "starter example '\(example)' is skipped: \(diagnostics.map(\.message))")
            // an unparseable command chord is absorbed as shell text without a diagnostic.
            bound += keymap.builtinOverrides.count + keymap.commands.filter { !$0.shortcut.isEmpty }.count
                + keymap.builtinSequences.values.reduce(0) { $0 + $1.count }
                + (keymap.globalHotkey == nil ? 0 : 1) + keymap.openers.count
        }
        #expect(bound == 12)
    }

    @Test func ghosttyConfigPathIsGhosttyConfInDir() {
        let dir = URL(fileURLWithPath: "/Users/test/.config/agterm")
        #expect(ConfigPaths.ghosttyConfigPath(configDirectory: dir).path == "/Users/test/.config/agterm/ghostty.conf")
    }

    @Test func restoreDenylistPathIsRestoreDenylistConfInDir() {
        let dir = URL(fileURLWithPath: "/Users/test/.config/agterm")
        #expect(ConfigPaths.restoreDenylistPath(configDirectory: dir).path == "/Users/test/.config/agterm/restore-denylist.conf")
    }

    @Test func editorCommandRunsThroughInteractiveLoginShellThenPosixSh() {
        // the POSIX ${VISUAL:-${EDITOR:-vi}} text rides inside single quotes so a non-POSIX login shell
        // (fish) passes it verbatim to the exec'd /bin/sh instead of choking on `${`.
        #expect(ConfigPaths.editorCommand(forPath: "/Users/test/.config/agterm/keymap.conf")
                == "${SHELL:-/bin/zsh} -ilc 'exec /bin/sh -c '\\''${VISUAL:-${EDITOR:-vi}} \"$1\"'\\'' agterm-config-edit '\\''/Users/test/.config/agterm/keymap.conf'\\'''")
    }

    @Test func editorCommandEmbedsAnyPathForBothEditorOverlays() {
        // arbitrary-path integrity is proven behaviorally below, so this only checks the call site rather
        // than repeating the full golden string.
        let dir = URL(fileURLWithPath: "/Users/test/.config/agterm")
        let cmd = ConfigPaths.editorCommand(forPath: ConfigPaths.ghosttyConfigPath(configDirectory: dir).path)
        #expect(cmd.hasPrefix("${SHELL:-/bin/zsh} -ilc 'exec /bin/sh -c "))
        #expect(cmd.contains("agterm-config-edit '\\''/Users/test/.config/agterm/ghostty.conf'\\'''"))
    }

    // MARK: - Cross-shell behavioral tests
    //
    // These run the command exactly as libghostty does (`/bin/sh -c "<cmd>"`). The `vi` fallback is
    // deliberately not exercised behaviorally: a login shell's path_helper reorders PATH so the real,
    // tty-blocking `/usr/bin/vi` would win over a fake one. The golden test above pins it literally instead.

    /// Writes an executable recorder at `<dir>/<name>` that records its first argument to `<dir>/<name>.got`,
    /// returning the script path and the marker URL.
    private func makeRecorder(in dir: URL, named name: String) throws -> (script: String, got: URL) {
        let got = dir.appendingPathComponent("\(name).got")
        let script = dir.appendingPathComponent(name)
        try "#!/bin/sh\nprintf '%s' \"$1\" > \"\(got.path)\"\n".writeExecutable(to: script)
        return (script.path, got)
    }

    private func makeTmp() throws -> URL {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-editorcmd-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return tmp
    }

    /// Runs `editorCommand(forPath:)` under `/bin/sh -c` with `overrides` merged onto the process env;
    /// EDITOR/VISUAL are cleared first (so only `overrides` set them) and the login-shell rc is isolated to
    /// `tmp` via HOME/ZDOTDIR/XDG_CONFIG_HOME. Returns the exit status; a nil value in `overrides` removes a key.
    @discardableResult
    private func runEditorCommand(forPath path: String, tmp: URL, env overrides: [String: String?]) throws -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", ConfigPaths.editorCommand(forPath: path)]
        var env = ProcessInfo.processInfo.environment
        env["HOME"] = tmp.path
        env["ZDOTDIR"] = tmp.path
        env["XDG_CONFIG_HOME"] = tmp.path
        env.removeValue(forKey: "EDITOR")
        env.removeValue(forKey: "VISUAL")
        for (key, value) in overrides {
            if let value { env[key] = value } else { env.removeValue(forKey: key) }
        }
        proc.environment = env
        try proc.run()
        proc.waitUntilExit()
        return proc.terminationStatus
    }

    @Test func editorCommandResolvesExportedEditorAndPreservesPath() throws {
        // the fixture path carries a space AND a single quote, the characters the nested quoting can break.
        let tmp = try makeTmp(); defer { try? FileManager.default.removeItem(at: tmp) }
        let (editor, got) = try makeRecorder(in: tmp, named: "editor")
        let path = tmp.appendingPathComponent("a b/o'd.conf").path
        let status = try runEditorCommand(forPath: path, tmp: tmp, env: ["SHELL": "/bin/zsh", "EDITOR": editor])
        #expect(status == 0)
        #expect((try? String(contentsOf: got, encoding: .utf8)) == path)
    }

    @Test func editorCommandPrefersVisualOverEditor() throws {
        let tmp = try makeTmp(); defer { try? FileManager.default.removeItem(at: tmp) }
        let (visual, visualGot) = try makeRecorder(in: tmp, named: "visual")
        let (editor, editorGot) = try makeRecorder(in: tmp, named: "editor")
        let path = tmp.appendingPathComponent("k.conf").path
        let status = try runEditorCommand(forPath: path, tmp: tmp,
                                          env: ["SHELL": "/bin/zsh", "VISUAL": visual, "EDITOR": editor])
        #expect(status == 0)
        #expect((try? String(contentsOf: visualGot, encoding: .utf8)) == path)
        #expect(!FileManager.default.fileExists(atPath: editorGot.path), "EDITOR must not run when VISUAL is set")
    }

    @Test func editorCommandSourcesLoginShellRcForExportedEditor() throws {
        // the `-ilc` hop is load-bearing: $EDITOR is exported only in the rc, never in the process env, so
        // without it the rc is not sourced and this falls back to vi.
        let tmp = try makeTmp(); defer { try? FileManager.default.removeItem(at: tmp) }
        let (editor, got) = try makeRecorder(in: tmp, named: "rc-editor")
        // zsh -i sources $ZDOTDIR/.zshrc
        try "export EDITOR='\(editor)'\n".write(to: tmp.appendingPathComponent(".zshrc"), atomically: true, encoding: .utf8)
        let path = tmp.appendingPathComponent("k.conf").path
        let status = try runEditorCommand(forPath: path, tmp: tmp, env: ["SHELL": "/bin/zsh"])
        #expect(status == 0)
        #expect((try? String(contentsOf: got, encoding: .utf8)) == path)
    }

    @Test(.enabled(if: ConfigPathsTests.fishPath() != nil,
                   "no non-POSIX login shell (fish) installed — the cross-shell parse assertion is skipped here"))
    func editorCommandWorksUnderNonPosixLoginShell() throws {
        // a non-POSIX login shell (fish) must run the command without choking on `${`.
        let fish = try #require(ConfigPathsTests.fishPath())
        let tmp = try makeTmp(); defer { try? FileManager.default.removeItem(at: tmp) }
        let (editor, got) = try makeRecorder(in: tmp, named: "editor")
        let path = tmp.appendingPathComponent("a b/o'd.conf").path
        let status = try runEditorCommand(forPath: path, tmp: tmp, env: ["SHELL": fish, "EDITOR": editor])
        #expect(status == 0)
        #expect((try? String(contentsOf: got, encoding: .utf8)) == path)
    }

    /// The first installed `fish` binary, or nil — gates the non-POSIX behavioral test above.
    private static func fishPath() -> String? {
        ["/opt/homebrew/bin/fish", "/usr/local/bin/fish", "/usr/bin/fish"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
