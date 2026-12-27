import Foundation
import Testing
@testable import agtermCore

/// A realistic `keymap.conf` holding no `|` and no multi-chord `map` — the exact shape the compatibility
/// invariant covers. It carries the paths that could drift: a bare non-arrow map, a modified arrow, keyed and
/// palette-only commands, and three conflicts whose diagnostics quote non-canonical raw spellings.
let pipeFreeKeymapFixture = """
# regression fixture: no `|` anywhere, no multi-chord map
map cmd+shift+e toggle_split
map t toggle_sidebar
map ctrl+cmd+left focus_left_pane
map cmd+w new_session

command "Deploy" cmd+shift+y ./deploy.sh
command "Open Notes" vim {AGT_SESSION_PWD}/notes.md
command "Clash" command+shift+e echo clash
command "First" control+shift+g echo one
command "Second" ctrl+shift+g echo two
"""

struct KeymapTests {
    @Test(arguments: ["ctrl+1", "ctrl+2", "ctrl+1>x", "ctrl+a>ctrl+2", "ctrl+é", "ctrl++", "ctrl++>f5"])
    func paneKeysCanStartOrFinishMapsAndCommands(_ binding: String) throws {
        let keys = try #require(parseKeybind(binding))
        let (map, mapErrors) = parseKeymap("map \(binding) toggle_sidebar")
        #expect(mapErrors.isEmpty)
        var engine = KeybindEngine(keymap: map)
        #expect(engine.hasBinding(startingWith: keys[0]))
        for key in keys.dropLast() { #expect(engine.advance(key) == .armed) }
        #expect(engine.advance(keys[keys.count - 1]) == .firedBuiltin(.toggleSidebar, viaLeader: keys.count > 1))

        let (commands, commandErrors) = parseKeymap("command \"Probe\" \(binding) echo ok")
        #expect(commandErrors.isEmpty)
        #expect(commands.commands.first?.shortcut == binding)
    }

    @Test func listedPaneShortcutOnCzechAndSlovakLayoutsCanBeRebound() throws {
        let plus = Chord(mods: .control, key: "+")
        let listing = ControlKeymap.project(keymap: parseKeymap("").0, diagnostics: [], path: "keymap.conf",
                                            paneFallbacks: [.focusLeftPane: plus])
        let shortcut = try #require(listing.actions.first { $0.action == "focus_left_pane" }?.alternates?.first)
        #expect(shortcut == "ctrl++")
        let (map, errors) = parseKeymap("map \(shortcut) toggle_sidebar")
        #expect(errors.isEmpty)
        #expect(map.equivalent(for: .toggleSidebar) == plus)
        #expect(parseKeybind("cmd++") == [Chord(mods: .command, key: "+")])
    }

    @Test(arguments: ["+", "++", "ctrl+", "ctrl+++", "ctrl++a", "ctrl+a++", "c++"])
    func literalPlusRequiresModifiersAndNoOtherKey(_ token: String) {
        #expect(parseKeybind(token) == nil)
    }

    @Test func conflictingCommandsLeaveThePaneKeyFree() {
        let (map, errors) = parseKeymap("""
        command "First" ctrl+1 echo first
        command "Second" ctrl+1 echo second
        """)
        #expect(!errors.isEmpty)
        var engine = KeybindEngine(keymap: map)
        let key = Chord(mods: .control, key: "1")
        #expect(!engine.hasBinding(startingWith: key))
        #expect(engine.advance(key) == .unmatched)
    }

    // agterm-linux refuses keymap lines by this answer
    @Test func paneKeysStayReservedForLinux() {
        #expect(isReservedMonitorChord(Chord(mods: .control, key: "1")))
        #expect(isReservedMonitorChord(Chord(mods: .control, key: "2")))
    }

    @Test(arguments: ["ctrl+tab", "ctrl+shift+tab", "ctrl+tab>x", "ctrl+a>ctrl+opt+tab"])
    func switcherIsReservedInMapsAndCommands(_ binding: String) {
        let (map, mapErrors) = parseKeymap("map \(binding) toggle_sidebar")
        #expect(mapErrors.first?.message.contains("reserved shortcut") == true)
        #expect(map.equivalent(for: .toggleSidebar) == Action.toggleSidebar.defaultChord)
        #expect(map.sequences(for: .toggleSidebar).isEmpty)

        let (commands, commandErrors) = parseKeymap("command \"Probe\" \(binding) echo ok")
        #expect(commandErrors.first?.message.contains("reserved shortcut") == true)
        #expect(commands.commands.first?.shortcut == "")
    }

    @Test(arguments: ["x", "left", "space"])
    func ordinaryBareFirstChordsStillRejected(_ key: String) {
        let (commands, commandDiagnostics) = parseKeymap("command \"Run\" \(key)>x echo hello")
        #expect(commands.commands.first?.shortcut == "")
        #expect(!commandDiagnostics.isEmpty)
        let (maps, mapDiagnostics) = parseKeymap("map \(key)>x toggle_sidebar")
        #expect(maps.builtinSequences.isEmpty)
        #expect(!mapDiagnostics.isEmpty)
        let (global, globalDiagnostics) = parseKeymap("global-hotkey \(key)")
        #expect(global.globalHotkey == nil)
        #expect(!globalDiagnostics.isEmpty)
    }

    // MARK: glyphHint — the shortcut shown in the palette and toolbar tooltips

    @Test func parseCommandPaletteOnlyShellTokenNotSwallowed() {
        // the trap: a shell line starting with a single-char token (`[`, `:`, a one-letter alias) must
        // not have that token silently bound as a shortcut.
        let (keymap, diagnostics) = parseKeymap("command \"Check\" [ -f /tmp ] && echo ok")
        #expect(keymap.commands.count == 1)
        #expect(keymap.commands[0].shortcut.isEmpty)
        #expect(keymap.commands[0].command == "[ -f /tmp ] && echo ok")
        #expect(diagnostics.count == 1)
    }

    @Test func aFileWithBadLinesKeepsTheGoodOnesAndNamesTheBad() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("keymap-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try """
        global-hotkey ctrl+cmd+space
        map cmd+shift+e|ctrl+x>e toggle_split
        map cmd+k no_such_action
        command "Deploy" cmd+shift+y --error-hud --error-position top-right ./deploy.sh
        open *.log,*.txt less "$AGT_PATH"
        nonsense
        """.write(to: directory.appendingPathComponent("keymap.conf"), atomically: true, encoding: .utf8)

        let (keymap, diagnostics) = KeymapStore(configDirectory: directory).load()
        let listed = ControlKeymap.project(keymap: keymap, diagnostics: diagnostics, path: "keymap.conf")
        let read = try JSONDecoder().decode(ControlKeymap.self, from: JSONEncoder().encode(listed))

        #expect(keymap.globalHotkey != nil)
        let split = try #require(read.actions.first { $0.action == "toggle_split" })
        #expect(split.chord == "cmd+shift+e")
        #expect(split.alternates == ["ctrl+x>e"])
        #expect(read.commands.map(\.name) == ["Deploy"])
        #expect(read.openers?.count == 1)
        #expect(read.diagnostics.map(\.line) == [3, 6])
    }

    @Test func anOpenRuleRefusesASymlinkEndingAtAFileItDoesNotName() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("opener-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = { (name: String) in directory.appendingPathComponent(name).path }
        for name in ["real.xlsx", "run.command"] { try Data("x".utf8).write(to: URL(fileURLWithPath: path(name))) }
        for (link, target) in [("copy.xlsx", "real.xlsx"), ("trap.xlsx", "run.command"), ("chain.xlsx", "trap.xlsx"), ("gone.xlsx", "none.xlsx")] {
            try FileManager.default.createSymbolicLink(atPath: path(link), withDestinationPath: target)
        }
        let rule = try #require(parseKeymap("open *.xlsx view").keymap.opener(forFile: "real.xlsx"))

        #expect(["real.xlsx", "copy.xlsx"].allSatisfy { rule.takesTarget(ofPath: path($0)) })
        #expect(!["trap.xlsx", "chain.xlsx", "gone.xlsx", "missing.xlsx"].contains { rule.takesTarget(ofPath: path($0)) })
        #if os(macOS)
        // only macOS gives a link its own permissions, and one that cannot be read is still followed by open()
        #expect(lchmod(path("trap.xlsx"), 0) == 0)
        #expect(!rule.takesTarget(ofPath: path("trap.xlsx")))
        #endif
    }

    @Test func hashInsideSingleQuotedShellArgIsKept() {
        let (keymap, diagnostics) = parseKeymap("command \"Commit\" cmd+shift+c git commit -m 'fix #42'")
        #expect(diagnostics.isEmpty)
        #expect(keymap.commands.count == 1)
        #expect(keymap.commands[0].command == "git commit -m 'fix #42'")
    }

    // MARK: map alternatives — `|` splits a binding into a menu-bound chord and monitor-bound rest

    @Test func collidingBuiltinLineOrderCannotSilentlyChangeACustomShortcut() {
        let forward = parseKeymap("""
        map cmd+shift+x toggle_split
        map cmd+shift+x new_session
        command "C" cmd+d echo c
        """)
        let reversed = parseKeymap("""
        map cmd+shift+x new_session
        map cmd+shift+x toggle_split
        command "C" cmd+d echo c
        """)

        for result in [forward, reversed] {
            #expect(result.keymap.builtinOverrides.isEmpty)
            #expect(result.keymap.equivalent(for: .toggleSplit) == Action.toggleSplit.defaultChord)
            #expect(result.keymap.equivalent(for: .newSession) == Action.newSession.defaultChord)
            #expect(result.keymap.commands.map(\.shortcut) == [""])
            #expect(result.diagnostics.count == 3)
            #expect(result.diagnostics.last == KeymapDiagnostic(
                line: 0,
                message: "custom command 'C' shortcut 'cmd+d' conflicts with built-in 'toggle_split'; keybind dropped"))
        }
        #expect(bindingSummary(reversed.keymap) == bindingSummary(forward.keymap))
    }

    @Test func mapCascadingCollisionDropsBothRevertsToDefaults() {
        // cascade: toggle_split's cmd+o override loses to open_directory's UNMOVED default, reverts to
        // its own cmd+d default, and that then collides with new_session's accepted cmd+d — so
        // resolution must iterate to a fixpoint and drop BOTH.
        let text = """
        map cmd+o toggle_split
        map cmd+d new_session
        """
        let (keymap, diagnostics) = parseKeymap(text)
        #expect(keymap.builtinOverrides.isEmpty)
        #expect(keymap.equivalent(for: .toggleSplit) == Action.toggleSplit.defaultChord)
        #expect(keymap.equivalent(for: .newSession) == Action.newSession.defaultChord)
        #expect(keymap.equivalent(for: .openDirectory) == Action.openDirectory.defaultChord)
        // the final state is collision-free: no two distinct actions resolve to the same chord.
        let chords = Action.bindable.compactMap { keymap.equivalent(for: $0) }
        #expect(chords.count == Set(chords).count)
        #expect(diagnostics.count == 2)
        #expect(diagnostics[0].line == 1)
        #expect(diagnostics[1].line == 2)
        #expect(diagnostics.allSatisfy { $0.message.contains("conflicts with built-in") })
    }

    // MARK: cross-section validation — per alternative, across both verbs

    // the whole file, not one binding: the same lines in any order must bind the same keys.
    @Test func lineOrderDoesNotDecideWhichBindingsSurvive() {
        let lines = [
            "map cmd+t|ctrl+a>t toggle_split",
            #"command "Boom" ctrl+a>t|ctrl+b>t echo boom"#,
            #"command "Lead" ctrl+c echo lead"#,
            #"command "Seq" ctrl+c>s echo seq"#,
            "map cmd+y|ctrl+d>n new_session",
        ]
        let forward = bindingSummary(parseKeymap(lines.joined(separator: "\n")).keymap)

        #expect(forward.contains("toggle_split=cmd+t"))
        #expect(forward.contains("new_session=cmd+y|ctrl+d>n"))
        #expect(forward.contains("Boom=ctrl+b>t"))
        #expect(forward.contains("Lead="))
        #expect(forward.contains("Seq="))
        #expect(bindingSummary(parseKeymap(lines.reversed().joined(separator: "\n")).keymap) == forward)
        #expect(bindingSummary(parseKeymap(([lines[2], lines[4], lines[0], lines[3], lines[1]])
            .joined(separator: "\n")).keymap) == forward)
    }

    /// Every binding the keymap ended up with, in an order derived from the model rather than from the file, so
    /// two spellings of the same set compare equal.
    private func bindingSummary(_ keymap: Keymap) -> [String] {
        let builtins = Action.bindable.compactMap { action -> String? in
            let binds = (keymap.equivalent(for: action).map { [$0.displayString] } ?? [])
                + keymap.sequences(for: action).map(\.displayString)
            return binds.isEmpty ? nil : "\(action.rawValue)=\(binds.joined(separator: "|"))"
        }
        return builtins + keymap.commands.map { "\($0.name)=\($0.shortcut)" }.sorted()
    }

    // the compatibility invariant: values below are the pre-alternatives parser's output, captured from it.
    @Test func pipeFreeKeymapParsesExactlyAsItDidBeforeAlternatives() {
        let (keymap, diagnostics) = parseKeymap(pipeFreeKeymapFixture)

        #expect(keymap.builtinOverrides == [.toggleSplit: Chord(mods: [.command, .shift], key: "e"),
                                            .toggleSidebar: Chord(mods: [], key: "t"),
                                            .focusLeftPane: Chord(mods: [.control, .command], key: "left")])
        #expect(keymap.builtinSequences.isEmpty)
        #expect(keymap.builtinUnbound.isEmpty)

        #expect(keymap.commands.map(\.name) == ["Deploy", "Open Notes", "Clash", "First", "Second"])
        #expect(keymap.commands.map(\.shortcut) == ["cmd+shift+y", "", "", "", ""])
        #expect(keymap.commands.map(\.command) == ["./deploy.sh", "vim {AGT_SESSION_PWD}/notes.md",
                                                   "echo clash", "echo one", "echo two"])

        #expect(diagnostics == [
            KeymapDiagnostic(line: 5, message: "chord conflicts with built-in 'close_session'; map skipped"),
            KeymapDiagnostic(line: 0,
                             message: "custom command 'Clash' shortcut 'command+shift+e' conflicts with a built-in; keybind dropped"),
            KeymapDiagnostic(line: 0,
                             message: "custom command 'First' shortcut 'control+shift+g' conflicts with custom command 'Second'; keybind dropped"),
            KeymapDiagnostic(line: 0,
                             message: "custom command 'Second' shortcut 'ctrl+shift+g' conflicts with custom command 'First'; keybind dropped"),
        ])
    }

    @Test func existingCustomCommandsAreNotBrokenByLaterDefaults() {
        let (keymap, diagnostics) = parseKeymap("""
            command "Prev" cmd+[ echo prev
            command "Next" cmd+] echo next
            command "Rerun" cmd+r>t make test
            """)
        #expect(diagnostics.isEmpty)
        #expect(keymap.commands.map(\.shortcut) == ["cmd+[", "cmd+]", "cmd+r>t"])
        #expect(keymap.equivalent(for: .sessionBack) == nil)
        #expect(keymap.equivalent(for: .sessionForward) == nil)
        #expect(keymap.equivalent(for: .reloadPage) == nil)
    }
}
