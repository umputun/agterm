import agtermCore
import Foundation
import os

private let logger = Logger(subsystem: "com.umputun.agterm", category: "SettingsModel")

// the commented starter files seeded into the config directory when absent
extension SettingsModel {
    /// Write a commented starter `restore-denylist.conf` (and its directory) when none exists, listing the
    /// terminal multiplexers — the one class of program that just starts a fresh empty session on re-run.
    func ensureStarterRestoreDenylist() {
        let url = restoreDenylistURL()
        if FileManager.default.fileExists(atPath: url.path) { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try starterRestoreDenylistText().write(to: url, atomically: true, encoding: .utf8)
        } catch {
            logger.notice("could not write starter restore-denylist at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The commented starter `restore-denylist.conf` text.
    func starterRestoreDenylistText() -> String {
        """
        # restore-denylist.conf: programs NOT to re-run in rerun restore mode. One command name per line,
        # matched on the command's basename. Blank lines and lines
        # starting with # are ignored. Read at launch; edits take effect on the next launch.
        #
        # Terminal multiplexers just start a fresh, empty session when re-run (your old session is gone),
        # so they are listed by default — delete a line to let it restore:
        tmux
        screen
        zellij
        #
        # Add anything else you would rather start fresh, e.g. an editor or pager:
        # vim
        # less

        """
    }

    /// Write a commented starter `keymap.conf` (and its directory) when none exists, documenting every
    /// built-in action name + default, the `map`/`command` syntax, and the `{AGT_X}` tokens.
    func ensureStarterKeymap() {
        let url = keymapURL()
        if FileManager.default.fileExists(atPath: url.path) { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try ConfigPaths.starterKeymapConf().write(to: url, atomically: true, encoding: .utf8)
        } catch {
            logger.notice("could not write starter keymap at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Write a commented starter `ghostty.conf` (and its directory) when none exists. Seeded AFTER
    /// GhosttyApp's first `loadConfig`, but harmless: the starter is all comments, a no-op.
    func ensureStarterGhosttyConfig() {
        let url = ghosttyConfigURL()
        if FileManager.default.fileExists(atPath: url.path) { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try starterGhosttyConfigText().write(to: url, atomically: true, encoding: .utf8)
        } catch {
            logger.notice("could not write starter ghostty.conf at \(url.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    /// The commented starter `ghostty.conf` text; every line is a comment, so a fresh file is a no-op.
    func starterGhosttyConfigText() -> String {
        """
        # agterm-scoped ghostty config — applies ONLY to agterm, not the standalone Ghostty.app.
        # Put any ghostty terminal config key here to override agterm's bundled defaults and your global
        # ~/.config/ghostty/config. Full key reference: https://ghostty.org/docs/config
        # Keys for Ghostty.app's own window and split chrome are mostly not read; split-divider-color is.
        #
        # Edit this file and run File ▸ Reload Config (or relaunch) to apply. Blank lines and lines
        # starting with `#` are ignored. Most keys apply to open terminals on reload, but layout keys
        # (window-padding-*) and shell-spawn keys (term, shell-integration-features) only take effect in
        # a new session/window or after a relaunch.
        #
        # Example — make the macOS Option key send Alt (uncomment to enable):
        # macos-option-as-alt = true
        #
        # NOTE: Values agterm emits from Settings load after this file and win. See the current list at
        # https://agterm.com/docs#ghostty; put other keys here.
        #
        # NOT SUPPORTED: the `ssh-env` and `ssh-terminfo` shell-integration features. They work by
        # wrapping `ssh` as a call to the `ghostty` CLI absent from agterm's bundle,
        # so agterm forces them back off. Your other shell-integration-features flags are kept.
        # To install the terminfo entry on a remote host once: agtermctl terminfo install <host>
        #
        # NO EFFECT: an `env` line naming a variable agterm injects into the shell (`TERM_PROGRAM`,
        # `TERM_PROGRAM_VERSION`, `AGTERM_*`). agterm applies those after this file. Other `env` keys
        # reach every new shell.

        """
    }
}
