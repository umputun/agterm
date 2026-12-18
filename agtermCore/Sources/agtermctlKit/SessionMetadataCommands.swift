import Foundation
import ArgumentParser
import agtermCore

// the `session` subcommands carrying per-session METADATA rather than driving a surface: the agent status
// glyph, the restore-command pin, flagged membership, the title-bar context and the sidebar info line.
extension Session {
    struct Status: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Set a session's agent status indicator.")
        @Argument(help: "State: idle, active, completed, or blocked.") var state: String
        @Flag(name: .long, help: "Pulse the indicator for attention.") var blink = false
        @Flag(name: .long, help: "Reset the indicator to idle once the session is visited.") var autoReset = false
        @Flag(name: .long, help: "Apply only while the session's status is idle; otherwise leave it unchanged.")
        var ifIdle = false
        @Option(name: .long, help: """
            Play a sound when set: 'default' (or 'beep') for the system alert sound, or a system sound \
            name (Basso, Blow, Bottle, Frog, Funk, Glass, Hero, Morse, Ping, Pop, Purr, Sosumi, \
            Submarine, Tink).
            """)
        var sound: String?
        @Option(name: .long, help: "Override the glyph tint for this call only (#rrggbb); reverts on the next status set without it.")
        var color: String?
        @Option(name: .long, help: """
            Override the glyph silhouette for this call only: \
            \(StatusShape.validNamesPhrase); \
            reverts on the next status set without it.
            """)
        var shape: String?
        @Option(name: .long, help: """
            Which pane set this status: primary/left/top, split/right/bottom, or scratch. Records the blocked \
            pane so navigation reaches it. Defaults to primary.
            """)
        var pane: String?
        @Option(name: .customLong("pane-id"), help: """
            A surface's stable token (the shell's $AGTERM_PANE_ID) — the agent-status hook forwards it so a \
            status set from a promoted-then-re-split pane lands on the pane's current slot. Overrides --pane \
            when it resolves; falls back to --pane otherwise.
            """)
        var paneID: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            if let color, !WatermarkConfig.isValidColorHex(color) {
                throw ValidationError("color must be a #rrggbb hex value")
            }
            if let shape, StatusShape(rawValue: shape) == nil {
                throw ValidationError("shape must be one of: \(StatusShape.validNamesPhrase)")
            }
            try validatePaneArgument(pane)
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionStatus, target: target.target,
                           args: options.withWindow(ControlArgs(pane: pane, paneID: paneID, status: state,
                                                                 blink: blink ? true : nil,
                                                                 autoReset: autoReset ? true : nil,
                                                                 ifIdle: ifIdle ? true : nil, sound: sound,
                                                                 color: color, shape: shape)))
        }
    }

    /// The per-session, per-pane restore-command override. Nested under `Session`, a different verb from the
    /// top-level `restore clear` (app-global and capture-scoped; this one per-session and override-scoped).
    struct Restore: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Pin the command a session's pane re-runs on the next launch.",
            discussion: """
            session restore "claude --resume ID"   pin a shell line for the next launch
            session restore --none                 pin to nothing (the pane restores a plain shell)
            session restore --clear                drop the override, back to auto-capture

            The override is written now and consumed on the NEXT launch — it never touches the running \
            session. It wins over the pane's captured foreground command in rerun mode, and in live mode when \
            the pane's live shell is gone; a shell that survived reconnects without running it. It reads back on \
            `tree` as restoreCommand (main pane) or \
            splitRestoreCommand (split pane). It is STICKY: it stays set until cleared.

            Set and --none still save policy while this launch is in fresh-shell mode; the response \
            names the active mode and says the policy is saved for rerun and live modes. --clear works in every \
            mode. A pin never opts one session out of live mode.

            COMMAND is shell code, stored verbatim in the window's state file and readable via `tree`, so \
            it must not carry secrets.

            Not to be confused with `agtermctl restore clear`, which is app-global and clears every \
            session's CAPTURED foreground command; this one is per-session and clears only the override.
            """)
        @Argument(help: "Shell line to run on the next launch (omit with --none or --clear).") var command: String?
        @Flag(name: .long, help: "Pin the pane to nothing: it restores a plain shell, suppressing the captured command.") var none = false
        @Flag(name: .long, help: "Drop the override so the pane goes back to restoring its captured foreground command.") var clear = false
        @Option(name: .long, help: "Which pane to pin: primary/left/top or split/right/bottom; scratch is rejected. Defaults to primary.") var pane: String?
        @Option(name: .customLong("pane-id"), help: """
            A surface's stable token (the shell's $AGTERM_PANE_ID) — resolves to the pane's CURRENT slot, \
            so a hook in a promoted-then-re-split pane still pins the right one. Unlike `session status`, \
            a token that does not resolve is an error unless --pane is also given as the fallback.
            """)
        var paneID: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        // exactly one of the three forms; reject neither/multiple at parse time so it's a clean usage
        // error, unit-testable without a socket (the dispatcher enforces the same modes server-side).
        func validate() throws {
            guard [command != nil, none, clear].filter({ $0 }).count == 1 else {
                throw ValidationError("provide exactly one of a COMMAND, --none, or --clear")
            }
            try validatePaneArgument(pane)
        }

        func makeRequest() throws -> ControlRequest {
            // validate() guarantees the forms are exclusive, so `command` is nil for none/clear.
            let mode = none ? "none" : clear ? "clear" : "set"
            return ControlRequest(cmd: .sessionRestore, target: target.target,
                                  args: options.withWindow(ControlArgs(mode: mode, command: command,
                                                                        pane: pane, paneID: paneID)))
        }
    }

    // named `FlagCommand` (not `Flag`) so it doesn't shadow ArgumentParser's `@Flag` wrapper within
    // the `Session` namespace; `commandName` keeps the user-facing verb `flag`.
    struct FlagCommand: RequestCommand {
        static let configuration = CommandConfiguration(commandName: "flag", abstract: "Flag a session for the flagged working-set view (on|off|toggle|clear|move).")
        @Argument(help: """
            Mode: on, off, toggle (default), clear (unflag all; ignores --target), or move (reorder the flagged \
            target with --before or --after).
            """) var mode: String = "toggle"
        @Option(name: .long, help: "With move: the flagged session to place the target right before.") var before: String?
        @Option(name: .long, help: "With move: the flagged session to place the target right after.") var after: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions
        @OptionGroup var operation: OperationOptions

        func validate() throws {
            guard ["on", "off", "toggle", "clear", "move"].contains(mode) else {
                throw ValidationError("mode must be on, off, toggle, clear, or move")
            }
            guard mode == "move" else {
                guard before == nil, after == nil else { throw ValidationError("--before and --after apply only to move") }
                return
            }
            guard (before == nil) != (after == nil) else {
                throw ValidationError("move requires exactly one of --before or --after")
            }
        }

        func makeRequest() throws -> ControlRequest {
            var args = ControlArgs(mode: mode)
            args.before = before
            args.after = after
            return operation.stamp(ControlRequest(cmd: .sessionFlag, target: target.target, args: options.withWindow(args)))
        }
    }

    struct Snooze: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Hide a session until a return time, or change how a snoozed session wakes.",
            discussion: """
                A snoozed session leaves the sidebar and holds its notifications until it returns in its place. \
                --for snoozes or replaces the return time; --wake alone changes the mode of a snoozed session. \
                A companion hides with a snoozed parent.
                """)
        @Option(name: .customLong("for"), help: "How long: 1h, 4h, 8h, 1d, 2d or 1w.") var duration: String?
        @Option(name: .long, help: ArgumentHelp(visibility: .hidden)) var until: Double?
        @Option(name: .long, help: """
            What it does when it needs you: never (stays quiet), while-blocked (shows while blocked) or \
            on-blocked (ends the snooze). Without it a new snooze takes the Settings default.
            """) var wake: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions
        @OptionGroup var operation: OperationOptions

        func validate() throws {
            guard duration != nil || until != nil || wake != nil else { throw ValidationError("provide --for or --wake") }
            guard duration == nil || until == nil else { throw ValidationError("use either --for or --until, not both") }
            if let duration, SessionSnooze.preset(duration) == nil { throw ValidationError("--for must be 1h, 4h, 8h, 1d, 2d or 1w") }
            if let wake, SnoozeWakeMode(rawValue: wake) == nil {
                throw ValidationError("--wake must be never, while-blocked or on-blocked")
            }
        }

        func makeRequest() throws -> ControlRequest {
            var args = ControlArgs()
            args.until = until ?? duration.flatMap(SessionSnooze.preset).map { Date().addingTimeInterval($0).timeIntervalSince1970 }
            args.wake = wake
            return operation.stamp(ControlRequest(cmd: .sessionSnooze, target: target.target, args: options.withWindow(args)))
        }
    }

    struct Unsnooze: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Bring a snoozed session back now, with the parent that hides it.")
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions
        @OptionGroup var operation: OperationOptions

        func makeRequest() throws -> ControlRequest {
            operation.stamp(ControlRequest(cmd: .sessionUnsnooze, target: target.target, args: options.withWindow(ControlArgs())))
        }
    }

    struct Context: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "context",
            abstract: "Set or clear what a session is about, shown in the title bar.",
            discussion: """
                The text says what the session is FOR — a PR, an issue, a task. It persists across a \
                relaunch and stays until --clear; nothing expires it.
                """)
        @Argument(help: """
            The context text (omit with --clear). Trimmed; max 256 UTF-8 bytes; no control characters or \
            line breaks.
            """)
        var text: String?
        @Flag(name: .long, help: "Remove the context.") var clear = false
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        // exactly one form; a blank TEXT is rejected server-side rather than treated as a second clear.
        func validate() throws {
            guard [text != nil, clear].filter({ $0 }).count == 1 else {
                throw ValidationError("provide exactly one of a TEXT or --clear")
            }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionContext, target: target.target,
                           args: options.withWindow(ControlArgs(text: text, mode: clear ? "clear" : "set")))
        }
    }

    struct Info: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "info",
            abstract: "Set or clear the info line drawn under a session's sidebar row.",
            discussion: """
                The line shows current activity, such as a status or a count. Each set replaces the whole \
                line: omitting --markdown sends plain text and omitting --hide-after cancels an earlier \
                expiry. It is not kept across a relaunch. Settings > Interface > Session info picks where it \
                shows: Always (default), Flagged (the flagged view only) or Off; that hides it, never clears it.
                Markdown example: '**3** agents ^[running](color: "green") ^[idle](dim: true)'. Colors: \
                \(TintColor.validNamesList); the value must be quoted.
                """)
        @Argument(help: """
            The line (omit with --clear); max \(SessionInfo.maxSourceBytes) UTF-8 bytes, one visible line.
            """)
        var text: String?
        @Flag(name: .long, help: "Remove the line.") var clear = false
        @Flag(name: .long, help: "Read TEXT as inline markdown with ^[text](color: \"NAME\") and ^[text](dim: true).")
        var markdown = false
        @Option(name: .customLong("hide-after"), help: """
            Clear the line by itself after SECONDS, 0...\(Int(HudSpec.maxHideAfter)), 0 for never; each set \
            restarts it. Use a positive value and refresh activity lines so they expire if the caller stops.
            """)
        var hideAfter: Double?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            guard [text != nil, clear].filter({ $0 }).count == 1 else {
                throw ValidationError("provide exactly one of a TEXT or --clear")
            }
            if clear, markdown || hideAfter != nil {
                throw ValidationError("--clear takes no --markdown or --hide-after")
            }
            try Hud.validateHideAfter(hideAfter)
        }

        func makeRequest() throws -> ControlRequest {
            var args = ControlArgs(text: text, mode: clear ? "clear" : "set")
            args.markdown = markdown ? true : nil
            args.hideAfter = hideAfter
            return ControlRequest(cmd: .sessionInfo, target: target.target, args: options.withWindow(args))
        }
    }

    // named `ProgressCommand` (not `Progress`) so it doesn't shadow Foundation's `Progress`
    struct ProgressCommand: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "progress",
            abstract: "Set or clear a terminal's progress bar on its session's sidebar row.",
            discussion: """
                Writes the bar a program would set with OSC 9;4, for a caller without the pane's output: an \
                agent's tool shell, an event hook, a background job. The program's own reports and these share \
                one bar, and the latest of either shows. A bar expires 15 seconds after its last write, so a \
                long job repeats its write. Refused while progress-style = false.
                From inside a pane, address it with --target "$AGTERM_SESSION_ID" --pane-id "$AGTERM_PANE_ID": \
                --target defaults to the selected session, which may change while the job runs.
                """)
        @Argument(help: "set (needs PERCENT), pause, error, indeterminate, or clear.") var state: String
        @Argument(help: "0...100; required by set, optional for pause and error.") var percent: Int?
        @Option(name: .long, help: "The terminal: left, right, scratch, overlay, overlay-left or overlay-right. Defaults to left.")
        var pane: String?
        @Option(name: .customLong("pane-id"), help: """
            A pane's stable token (the shell's $AGTERM_PANE_ID); replaces --pane. A token that does not resolve \
            is an error even with --pane.
            """)
        var paneID: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            var args = ControlArgs(mode: state, pane: pane, paneID: paneID)
            args.percent = percent
            return ControlRequest(cmd: .sessionProgress, target: target.target, args: options.withWindow(args))
        }
    }
}
