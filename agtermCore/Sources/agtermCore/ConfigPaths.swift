import Foundation

/// Pure resolvers for the user-editable config directory and the keymap file path, mirroring
/// `ControlResolve`'s shape (an enum of static resolvers) so the app and any host-free caller agree
/// on where the keymap lives.
public enum ConfigPaths {
    /// configDirectory resolves the directory holding `keymap.conf`. Precedence:
    /// - explicit `setting` (the `AppSettings.configDirectory` value, when non-nil/non-empty) wins.
    /// - else `<stateDir>/config` when `stateDir` is set — test isolation. Callers pass
    ///   `DebugStateDirectory.configStateDirectory`, which is nil for the `agterm-debug` sibling.
    /// - else `<home>/.config/agterm`.
    public static func configDirectory(setting: String?, stateDir: String?, home: URL) -> URL {
        if let setting, !setting.isEmpty { return URL(fileURLWithPath: setting) }
        if let stateDir, !stateDir.isEmpty {
            return URL(fileURLWithPath: stateDir).appendingPathComponent("config")
        }
        return home.appendingPathComponent(".config").appendingPathComponent("agterm")
    }

    /// The keymap file path within a resolved config directory: `<dir>/keymap.conf`.
    public static func keymapPath(configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent("keymap.conf")
    }

    /// The hooks file path within a resolved config directory: `<dir>/hooks.conf`.
    public static func hooksPath(configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent("hooks.conf")
    }

    /// remotesPath is `<dir>/remotes.conf` within a resolved config directory.
    public static func remotesPath(configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent("remotes.conf")
    }

    /// starterRemotesConf is the commented `remotes.conf` Edit Remotes writes when the file is missing.
    /// Every line is a comment, so the remote menu items stay disabled until a host is added.
    public static func starterRemotesConf() -> String {
        """
        # agterm remotes — the hosts File ▸ Attach Remote…, Attach Remote Attention…, New Remote Session…
        # and Open Remote Window… offer. Those items stay disabled until this file lists one. A host is
        # another Mac running agterm, or a Linux host with agterm-server (`agtermctl server install HOST`).
        #
        #   destination [label]
        #
        # The destination is what ssh takes: a host, user@host, or a Host alias from ~/.ssh/config. agterm
        # connects without a terminal, so `ssh -o BatchMode=yes <destination> true` must succeed with no
        # prompt. The rest of the line is the label the picker shows, the destination when omitted.
        # Blank lines and lines starting with `#` are ignored. Saving the file updates the menu; there is
        # nothing to reload.
        #
        # Examples:
        #
        #   studio.local          Studio
        #   me@mini.lan           Mac mini
        #   dev.example.com       Dev server

        """
    }

    /// The commented starter `hooks.conf`: the one-verb syntax, every event kind, the delivery contract and
    /// example lines. Every line is a comment so a fresh file runs nothing.
    public static func starterHooksConf() -> String {
        let kinds = ControlEventKind.allCases.map(\.rawValue).joined(separator: ", ")
        return """
        # agterm hooks — run a shell line when a control event fires. Edit this file and run
        # File ▸ Reload Hooks (or `agtermctl hooks reload`) to apply. Blank lines and lines starting
        # with `#` are ignored.
        #
        #   on <kind> <shell...>
        #
        # Kinds: \(kinds).
        # Several lines per kind are allowed and run independently; an identical kind+command line is
        # skipped with a diagnostic. Everything after the kind is the shell line, passed to `/bin/sh -c`
        # untouched, detached with no terminal, in the app's working directory, one process per line at
        # a time. Further events for a busy line queue in order (256 pending, oldest dropped).
        #
        # The script gets the event as one JSON object on stdin, the shape `agtermctl events --json` prints,
        # and these variables: AGT_EVENT_KIND, AGT_EVENT_STATUS, AGT_EVENT_HOST, AGT_SESSION_ID,
        # AGT_WORKSPACE_ID, AGT_WINDOW_ID, AGT_SOCKET. Pass `--socket "$AGT_SOCKET"` to any agtermctl
        # call. A hook whose command emits another event of its own kind triggers itself again; the
        # queue bounds concurrency, it does not detect loops.
        #
        # Examples:
        #
        #   on status           ~/.config/agterm/hooks/status.sh
        #   on session.closed   echo "$(date +%T) closed $AGT_SESSION_ID" >> ~/.local/state/agterm/sessions.log
        #   (a redirection does not create its directory: mkdir -p ~/.local/state/agterm first)
        #   on pane.scratch     ~/.config/agterm/hooks/scratch-layout.sh
        #   on tree.changed     ~/.config/agterm/hooks/sync-outline.sh
        #
        # Uncomment and edit a line below to start.
        # on status [ "$AGT_EVENT_STATUS" = blocked ] || exit 0; afplay /System/Library/Sounds/Glass.aiff

        """
    }

    /// The commented starter `keymap.conf`: the two-verb syntax, every bindable action name with
    /// its shipped default chord (or "no default"), and the `{AGT_X}` token list. Every line is a
    /// comment so a fresh file rebinds nothing.
    public static func starterKeymapConf() -> String {
        // pad the action name column to the longest raw name (+ a 2-space gutter) so a future action
        // longer than any current one can never silently truncate.
        let nameColumnWidth = (Action.bindable.map { $0.rawValue.count }.max() ?? 0) + 2
        let actionLines = Action.bindable.map { action -> String in
            // a default whose key can't round-trip through the keymap grammar (increase_font_size's `+`
            // clashes with the `+` separator) documents as not-expressible, not an unparseable `cmd++`.
            let defaults = [action.defaultChord, Action.defaultAlternatives[action]].compactMap { $0 }
            let chord = defaults.isEmpty ? "(no default)" : defaults.map(starterChordSyntax).joined(separator: "|")
            return "#   \(action.rawValue.padding(toLength: nameColumnWidth, withPad: " ", startingAt: 0))\(chord)"
        }.joined(separator: "\n")
        let tokenLines = CommandContext.tokenNames.map { "#   {\($0)}" }.joined(separator: "\n")

        return """
        # agterm keymap — a kitty-flavored config for rebinding built-in shortcuts and defining
        # custom shell commands. Edit this file and run File ▸ Reload Keymap (or `agtermctl keymap
        # reload`) to apply. Blank lines and lines starting with `#` are ignored. A line that is
        # rejected or skipped is reported in Settings ▸ Key Mapping and by `agtermctl keymap list`.
        #
        # Four verbs:
        #
        #   map <chord> [--repeat] <action>
        #       Rebind a built-in action. Chords use kitty syntax: mods joined by `+`, e.g.
        #       `cmd+shift+l`, `ctrl+\\``. Mods: ctrl, cmd, opt, shift. A Shift-typed symbol is
        #       shift+<base key> (shift+/ for ?, shift+= for +, shift+5 for %). Several
        #       alternatives may be joined by `|` with no spaces around it; the first single-chord
        #       alternative becomes the menu shortcut and the rest fire through a key monitor, so
        #       their first chord needs a modifier or a function key (f1 through f20). A line offering
        #       no single chord leaves the action with no menu shortcut at all. `--repeat` keeps a
        #       leader's prefix live until half a second after its key is released, so its last key
        #       repeats on its own (tmux `bind -r`): `ctrl+a>ctrl+l` then `ctrl+l` fires twice. Examples:
        #
        #           map cmd+shift+l     toggle_split
        #           map cmd+t|ctrl+a>t  toggle_scratch
        #
        #   command "<name>" [chord] [--repeat] <shell...>
        #       Define a custom command, shown in the action palette marked `custom`. The quoted
        #       name may contain spaces. An optional chord (single chord OR a leader like `ctrl+a>g`,
        #       or several of either joined by `|`) binds it to a key; every alternative must start with
        #       a modifier or a function key (f1 through f20). Others are dropped, and a line left with
        #       none becomes palette-only. Omit the chord for a palette-only command. The rest of the
        #       line is run via `/bin/sh -c`, detached with no terminal — so it suits fire-and-forget
        #       launches (GUI apps, scripts), NOT a bare interactive or full-screen TUI program, which
        #       has no TTY and exits at once. Launch a TUI over a session through an overlay terminal,
        #       as the Lazygit example does. The line resolves binaries against the app's GUI `PATH`:
        #       the launchd default plus the bundled agtermctl, /usr/local/bin and /opt/homebrew/bin.
        #       A bare agtermctl or Homebrew binary works; anything else your shell profile adds does
        #       not, so give it an absolute path or wrap the line in `zsh -lc '...'` — `zsh -ilc '...'`
        #       when that PATH comes from ~/.zshrc, which -lc does not read. The program an overlay or
        #       scratch terminal runs gets the app's own unwidened PATH and always needs one of those.
        #       Examples:
        #
        #           command "Open in Zed"  cmd+shift+e  open -a Zed "$AGT_SESSION_PWD"
        #           command "Lazygit"      ctrl+a>g     agtermctl session overlay open 'zsh -lc lazygit' --target "$AGT_SESSION_ID" --socket "$AGT_SOCKET"
        #           command "Deploy"                    ./deploy.sh
        #
        #   global-hotkey <chord>
        #       Bind ONE system-wide chord that summons the quick terminal while any application is
        #       frontmost — the only binding here that fires when agterm does not have the keyboard.
        #       Exactly one chord: no `|` alternatives, no leader sequence. A modifier is required
        #       except for function keys (f1 through f20). A second global-hotkey line replaces the
        #       first. macOS registers it by physical key position, so it works on a non-Latin layout.
        #       The system owns it, so it takes no part in the collision rules above. Note the
        #       precedence: the system hotkey WINS, agterm frontmost included, so a chord shared with a
        #       menu action fires this and the menu binding never sees it. There is no default because
        #       registering a chord takes it from every other application on your Mac, which is not a
        #       cost to impose on someone who never summons the panel from outside agterm. Spending it
        #       on the chord the in-app binding already uses is allowed, and is how to get ONE shortcut
        #       that works everywhere — at the price of that chord no longer reaching anything else.
        #       Examples:
        #
        #           global-hotkey ctrl+opt+space
        #           global-hotkey f5  # takes F5 machine-wide, including from local map/command bindings
        #           global-hotkey ctrl+`            # same chord as the in-app quick_terminal binding
        #
        #   open <selectors> [--error-hud ...] <shell...>
        #       Run your own command when you ⌘-click a file agterm would show in its own viewer (an
        #       image, markdown, HTML or text file), in place of that viewer. Selectors are a
        #       comma-separated list of `*.ext` (any case) and exact file names (`Makefile`); a file
        #       name beats an extension, and a selector repeated on a later line moves to that line.
        #       The command gets the file as "$AGT_PATH", the line a clicked `path:line` names as
        #       "$AGT_LINE" (empty when it names none) and the clicked pane's $AGT_* variables, and
        #       runs from your home folder; in a session attached from another Mac it gets a private
        #       copy of the file. Its text runs exactly as written, with no {AGT_X} expansion, so quote
        #       "$AGT_PATH". Only a path or file:// link the terminal detected runs it: a hyperlink a
        #       program printed (OSC 8), ⌘⇧ and ⌘⌥ keep their usual behavior. The failure options are
        #       the command line's. Examples:
        #
        #           open *.md,*.markdown  /usr/local/bin/mdview "$AGT_PATH"
        #           open *.png,*.jpg  --error-hud  qlmanage -p "$AGT_PATH"
        #           open *.go,*.tex  code -g "$AGT_PATH:${AGT_LINE:-1}"
        #
        # Built-in actions (raw name → shipped default chord):
        #
        \(actionLines)
        #
        # Custom-command tokens (expanded in the shell line and exported as $AGT_X env vars):
        #
        \(tokenLines)
        #
        # NOTE: a {AGT_X} token is substituted RAW into the /bin/sh line — convenient, but unsafe for
        # content you don't control. {AGT_SELECTION} is the obvious case, but a remote host can also set
        # the session title (OSC) and the working directory (OSC 7), so {AGT_SESSION_NAME} and
        # {AGT_SESSION_PWD} are equally unsafe raw. For any such content prefer the matching $AGT_X
        # environment variable, QUOTED, e.g. "$AGT_SELECTION".
        #
        # Uncomment and edit a line below to start.
        # map cmd+shift+l toggle_split
        # global-hotkey ctrl+opt+space

        """
    }

    private static func starterChordSyntax(_ chord: Chord) -> String {
        let rendered = chord.displayString
        guard parseKeybind(rendered) == [chord] else { return "(not expressible)" }
        return rendered
    }

    /// The agterm-scoped ghostty config file path within a resolved config directory: `<dir>/ghostty.conf`.
    /// Co-located with `keymap.conf` so a user-set custom config dir holds both.
    public static func ghosttyConfigPath(configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent("ghostty.conf")
    }

    /// The restore-running-command denylist file within a resolved config directory:
    /// `<dir>/restore-denylist.conf`. Co-located with `keymap.conf`/`ghostty.conf`.
    public static func restoreDenylistPath(configDirectory: URL) -> URL {
        configDirectory.appendingPathComponent("restore-denylist.conf")
    }

    /// The shell command that opens `path` in the user's editor (`$VISUAL` else `$EDITOR` else `vi`), under
    /// POSIX login shells (zsh/bash/dash) AND fish. Shared by the config-file editor overlays.
    ///
    /// The user's INTERACTIVE login shell (`$SHELL -ilc`) runs first so it sources its rc and EXPORTS
    /// `$EDITOR`/`$VISUAL`: the overlay's own process is a bare non-interactive `/bin/sh` sourcing none of
    /// the user's shell config, and a GUI-launched app inherits no shell env, so without this the editor
    /// resolution always fell back to `vi`. It then `exec`s a POSIX `/bin/sh` doing the actual
    /// `${VISUAL:-${EDITOR:-vi}} "$1"` resolution + launch — resolving there rather than in `$SHELL` is what
    /// makes fish work, since fish cannot parse POSIX `${VAR:-default}` and the previous
    /// `$SHELL -ilc '${VISUAL:-${EDITOR:-vi}} …'` died with `${ is not a valid variable` (exit 127), leaving
    /// the overlay to flash. That POSIX text rides in single quotes fish and POSIX shells pass through
    /// verbatim, and the path is embedded single-quoted as the inner shell's positional `$1` (NOT passed
    /// positionally to `$SHELL`, since fish has no `$1`), so spaces and embedded quotes survive.
    ///
    /// Two known limits: `$SHELL` must accept `-ilc` and pass single-quoted text verbatim — true for
    /// sh/bash/zsh/fish, NOT csh/tcsh, which reject `-ilc`; and `$EDITOR`/`$VISUAL` resolve only when
    /// EXPORTED (their universal convention — `export EDITOR=…` / fish `set -gx EDITOR …`), since a
    /// non-exported, shell-local value does not survive the `exec`.
    public static func editorCommand(forPath path: String) -> String {
        // POSIX single-quote: wrap in '…' and escape any embedded ' as '\'' (works in fish + POSIX shells).
        func singleQuoted(_ s: String) -> String { "'\(s.replacingOccurrences(of: "'", with: "'\\''"))'" }
        let inner = "${VISUAL:-${EDITOR:-vi}} \"$1\""
        let viaPosix = "exec /bin/sh -c \(singleQuoted(inner)) agterm-config-edit \(singleQuoted(path))"
        return "${SHELL:-/bin/zsh} -ilc \(singleQuoted(viaPosix))"
    }
}
