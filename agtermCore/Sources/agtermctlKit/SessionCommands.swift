import ArgumentParser
import Foundation
import agtermCore

/// Shared `--pane` validation for session type, text, status, restore, and font. Accepts role and position
/// aliases through `StatusPane`; the stable rejection names the canonical read-back values.
func validatePaneArgument(_ pane: String?) throws {
    if let pane, StatusPane(controlName: pane) == nil {
        throw ValidationError("--pane must be left, right, or scratch")
    }
}

// MARK: - session

struct Session: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Session commands.",
        subcommands: [New.self, Duplicate.self, Close.self, Undo.self, Detach.self, Reattach.self, Select.self, Go.self, Rename.self, Reveal.self, Move.self, TypeText.self,
                      Split.self, Swap.self, Lead.self, Reconnect.self, Scratch.self, Focus.self, Resize.self, Copy.self, Paste.self,
                      SelectAll.self,
                      Text.self, Status.self, Restore.self, Restart.self, FlagCommand.self, Snooze.self, Unsnooze.self, Context.self, Info.self, ProgressCommand.self, Tint.self,
                      Seen.self, Search.self, Background.self, Overlay.self, Hud.self, Wait.self,
                      Collapse.self, Expand.self, Convert.self]
    )

    /// The target session names the destination workspace and the cwd, so a plain duplicate is fully described by
    /// `--target` (the GUI half is the sidebar row's "Duplicate"); `--companion` is "Duplicate as Companion".
    struct Duplicate: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Duplicate a session: a fresh shell in its directory, placed right after it.")
        @Flag(name: .long, help: "Create a companion copying the session's split layout and starting another copy of each pane's program.")
        var companion = false
        @Flag(name: .long, help: "With --companion: create it without selecting or focusing it.")
        var noSelect = false
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions
        @OptionGroup var operation: OperationOptions
        @OptionGroup var attach: AttachOptions
        var echoesResultID: Bool { true }

        func validate() throws {
            if noSelect, !companion { throw ValidationError("--no-select needs --companion") }
            if operation.opID != nil, !companion { throw ValidationError("--op-id needs --companion") }
        }

        func run() throws {
            guard companion else { return try defaultRun() }
            try runCompanionRequest(makeRequest(), options: options, echoID: true)
        }

        func makeRequest() throws -> ControlRequest {
            attach.stamp(operation.stamp(ControlRequest(cmd: companion ? .sessionCompanionDuplicate : .sessionDuplicate,
                                                        target: target.target,
                                                        args: options.withWindow(noSelect ? ControlArgs(noSelect: true) : nil))))
        }
    }

    struct Select: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Select a session.")
        @Flag(name: .long, help: "Leave the folded workspace and parent holding it folded and the sidebar unscrolled.")
        var noReveal = false
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionSelect, target: target.target,
                           args: options.withWindow(noReveal ? ControlArgs(noReveal: true) : nil))
        }
    }

    struct Go: RequestCommand {
        static let configuration = CommandConfiguration(commandName: "go",
            abstract: "Navigate sessions: next|prev|next-visible|prev-visible|first|last|next-attention|prev-attention|back|forward|N.")
        @Option(name: .long, help: """
            Direction: next, prev, next-visible, prev-visible (skip sessions in collapsed workspaces and companions under folded parents), first, last, \
            next-attention, prev-attention (attention = blocked/completed, \
            plus active when enabled in Settings), back, forward (the window's visit history), or a 1-based \
            position N in the sidebar order.
            """) var to: String
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionGo, args: options.withWindow(ControlArgs(to: to)))
        }
    }

    struct Rename: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Rename a session.")
        @Argument(help: "New session name.") var name: String
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions
        @OptionGroup var operation: OperationOptions

        func makeRequest() throws -> ControlRequest {
            operation.stamp(ControlRequest(cmd: .sessionRename, target: target.target,
                                           args: options.withWindow(ControlArgs(name: name))))
        }
    }

    struct Reveal: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Reveal a session's focused working directory in Finder.")
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionReveal, target: target.target, args: options.withWindow())
        }
    }

    struct Move: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Move a session: to another workspace, reorder with --to, place relative to an anchor with --after/--before, "
                + "put a companion under another session with --parent, or make one a top-level session with --top-level.")
        @Argument(help: "Destination workspace id/prefix, or root for the top-level sessions (relocate). Omit with --to or --after/--before.") var workspace: String?
        @Option(name: .long, help: "Reorder within the workspace: up, down, top, or bottom.") var to: String?
        @Option(name: .long, help: "Place right AFTER this anchor session (id/prefix/active); the anchor carries its own workspace (relocates + positions in one shot).") var after: String?
        @Option(name: .long, help: "Place right BEFORE this anchor session (id/prefix/active); mirror of --after.") var before: String?
        @Option(name: .long, help: "Move the target under this top-level session (id/prefix) instead; a top-level target brings its companions.") var parent: String?
        @Option(name: .long, help: "With --parent: the slot among the new parent's companions, 0 first; omitted appends.")
        var index: Int?
        @Flag(name: .customLong("top-level"), help: "Make the target companion a top-level session: after its group, or in the workspace or beside the --after/--before anchor given.")
        var topLevel = false
        @OptionGroup var target: BatchTargetOptions
        @OptionGroup var options: ClientOptions
        @OptionGroup var operation: OperationOptions

        // exactly one placement intent among {workspace positional (relocate), --to (reorder), --after/--before
        // (anchor-relative)}; reject empty/conflicting cases at parse time as a clean usage error, unit-testable
        // without a socket. the anchor carries its own workspace, so placement excludes --to and a workspace.
        func validate() throws {
            if topLevel { return try validateCompanionPromotion() }
            if parent != nil || index != nil { return try validateCompanionMove() }
            if after != nil, before != nil {
                throw ValidationError("use either --after or --before, not both")
            }
            if after != nil || before != nil {
                if to != nil {
                    throw ValidationError("session.move takes --after/--before or --to, not both")
                }
                if workspace != nil {
                    throw ValidationError("session.move takes --after/--before or a workspace, not both")
                }
                return
            }
            if target.targets.count > 1, to != nil {
                throw ValidationError("session.move --target can be repeated only with a workspace or --after/--before")
            }
            switch (workspace, to) {
            case (nil, nil): throw ValidationError("provide a destination workspace, --to, --after/--before, or --parent")
            case (.some, .some): throw ValidationError("provide a destination workspace or --to, not both")
            default: break
            }
        }

        func makeRequest() throws -> ControlRequest {
            if topLevel { return companionPromotionRequest() }
            if parent != nil { return companionMoveRequest() }
            let args: ControlArgs
            if let after {
                args = ControlArgs(after: after)
            } else if let before {
                args = ControlArgs(before: before)
            } else if let workspace {
                args = ControlArgs(workspace: workspace)
            } else {
                args = ControlArgs(to: to)
            }
            var withTargets = args
            withTargets.targets = target.batchTargets
            return operation.stamp(ControlRequest(cmd: .sessionMove, target: target.targets.first ?? "active",
                                                  args: options.withWindow(withTargets)))
        }
    }

    struct TypeText: RequestCommand {
        static let configuration = CommandConfiguration(commandName: "type", abstract: "Inject text into a session.")
        @Argument(help: "Text to inject (omit with --stdin).") var text: String?
        @Flag(name: .long, help: "Read the text from stdin instead of an argument.") var stdin = false
        @Flag(name: .long, help: "Select the session first if its surface is not ready (main pane only; a split pane must already exist).") var select = false
        @Option(name: .long, help: "Which pane to type into: primary/left/top, split/right/bottom, or scratch (even when hidden). Defaults to primary.") var pane: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        @Option(name: .customLong("pane-id"), help: "Stable pane token ($AGTERM_PANE_ID); overrides --pane, and unknown without --pane is an error.") var paneID: String?

        func validate() throws { try validatePaneArgument(pane) }

        func makeRequest() throws -> ControlRequest {
            if stdin {
                return try makeRequest(input: FileHandle.standardInput.readDataToEndOfFile())
            }
            guard let text else { throw ValidationError("provide TEXT or --stdin") }
            return makeRequest(payload: text)
        }

        func makeRequest(input: Data) throws -> ControlRequest { makeRequest(payload: try decodeTypedStdin(input)) }

        private func makeRequest(payload: String) -> ControlRequest {
            return ControlRequest(cmd: .sessionType, target: target.target,
                                  args: options.withWindow(ControlArgs(text: payload, select: select, pane: pane, paneID: paneID)))
        }
    }

    struct Split: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show, hide, or close a session split.",
            subcommands: [Visibility.self, Close.self],
            defaultSubcommand: Visibility.self
        )

        /// `agtermctl session split [on|off|toggle]` — the default subcommand, so the bare verb keeps working
        /// (the `sidebar` group's shape).
        struct Visibility: RequestCommand {
            static let configuration = CommandConfiguration(commandName: "visibility",
                                                           abstract: "Show or hide a session split (on|off|toggle).")
            @Argument(help: "Mode: on (show), off (hide), or toggle (default). Hidden panes stay alive.") var mode: String = "toggle"
            @Option(name: .long, help: "Divider direction: vertical (left/right) or horizontal (top/bottom).") var axis: String?
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions
            @OptionGroup var operation: OperationOptions
            @OptionGroup var attach: AttachOptions

            func validate() throws {
                if let axis, SplitAxis(rawValue: axis) == nil {
                    throw ValidationError("--axis must be vertical or horizontal")
                }
            }

            func makeRequest() throws -> ControlRequest {
                attach.stamp(operation.stamp(ControlRequest(cmd: .sessionSplit, target: target.target,
                                                            args: options.withWindow(ControlArgs(mode: mode, axis: axis)))))
            }
        }

        struct Close: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Close the split pane (destroys it, killing whatever it runs); ok when there is none.")
            @OptionGroup var target: TargetOptions
            @Option(name: .customLong("pane-id"), help: """
                Close the pane with this id (its AGTERM_PANE_ID) instead, left or right; the other pane stays. Refused unless it is one of two.
                """) var paneID: String?
            @OptionGroup var options: ClientOptions
            @OptionGroup var operation: OperationOptions

            func makeRequest() throws -> ControlRequest {
                guard let paneID else {
                    return operation.stamp(ControlRequest(cmd: .sessionSplitClose, target: target.target, args: options.withWindow()))
                }
                return operation.stamp(ControlRequest(cmd: .sessionSplitClosePane, target: target.target,
                                                      args: options.withWindow(ControlArgs(paneID: paneID))))
            }

            func run() throws {
                guard paneID != nil else { return try defaultRun() }
                try runCompanionRequest(try makeRequest(), options: options, echoID: false,
                                        tooOld: "the running app is too old for closing a pane by its id")
            }
        }
    }

    struct Scratch: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Show or hide a session scratch terminal (on|off|toggle).")
        @Argument(help: "Mode: on (show), off (hide), or toggle (default). The hidden scratch shell stays alive.") var mode: String = "toggle"
        @Option(name: .long, help: "When showing, run this command as the scratch's process instead of a login shell (run-once; respawns the scratch if one is already open).") var command: String?
        @Flag(name: .long, help: "Select (switch to) the target session when showing its scratch (default: show without switching).") var follow = false
        @Option(name: .customLong("expect-scratch"), help: "The scratch identity, or none, the target session must still have; needs --op-id.") var expectScratch: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions
        @OptionGroup var operation: OperationOptions
        @OptionGroup var attach: AttachOptions

        func validate() throws {
            guard let expectScratch else { return }
            guard operation.opID != nil else { throw ValidationError("--expect-scratch needs --op-id") }
            guard expectScratch.lowercased() == "none" || UUID(uuidString: expectScratch) != nil else {
                throw ValidationError("--expect-scratch takes a scratch identity or none")
            }
        }

        func makeRequest() throws -> ControlRequest {
            var args = ControlArgs(mode: mode, command: command, follow: follow ? true : nil)
            args.scratch = expectScratch
            return attach.stamp(operation.stamp(ControlRequest(cmd: .sessionScratch, target: target.target,
                                                               args: options.withWindow(args))))
        }
    }

    struct Focus: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Focus a split session's pane by position or role.")
        @Argument(help: "Pane: primary/left/top, split/right/bottom, or other (toggle, default).") var pane: String = "other"
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionFocus, target: target.target, args: options.withWindow(ControlArgs(pane: pane)))
        }
    }

    struct Resize: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Resize a split session's divider (set or nudge the primary-pane fraction).")
        @Option(name: .customLong("split-ratio"), help: "Absolute primary-pane fraction 0..1 of the area below the titlebar (left or top; e.g. 0.7). Clamped to 0.05..0.95.") var splitRatio: Double?
        @Option(name: .customLong("grow-left"), help: "Grow the left pane by this fraction (e.g. 0.05); shrinks the right.") var growLeft: Double?
        @Option(name: .customLong("grow-right"), help: "Grow the right pane by this fraction (e.g. 0.05); shrinks the left.") var growRight: Double?
        @Option(name: .customLong("grow-primary"), help: "Grow the primary pane by this fraction.") var growPrimary: Double?
        @Option(name: .customLong("grow-split"), help: "Grow the split pane by this fraction.") var growSplit: Double?
        @Option(name: .customLong("grow-top"), help: "Alias for --grow-primary in a horizontal split.") var growTop: Double?
        @Option(name: .customLong("grow-bottom"), help: "Alias for --grow-split in a horizontal split.") var growBottom: Double?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        // exactly one of the three forms must be set; reject neither/multiple at parse time so it's a clean
        // usage error, unit-testable without a socket. Prints the applied (clamped) fraction.
        func validate() throws {
            let values = [splitRatio, growLeft, growRight, growPrimary, growSplit, growTop, growBottom].compactMap { $0 }
            guard values.count == 1 else {
                throw ValidationError("provide exactly one split ratio or grow option")
            }
            // nan/inf parse as Double but fail to JSON-encode (a generic error after the socket opens), so
            // reject non-finite input here with a clean usage error.
            guard values[0].isFinite else {
                throw ValidationError("the resize value must be a finite number")
            }
        }

        func makeRequest() throws -> ControlRequest {
            // legacy left/right and role/axis aliases map to the same signed primary-pane delta.
            let args: ControlArgs
            if let splitRatio {
                args = ControlArgs(ratio: splitRatio)
            } else if let grow = growLeft ?? growPrimary ?? growTop {
                args = ControlArgs(ratioDelta: grow)
            } else {
                args = ControlArgs(ratioDelta: -(growRight ?? growSplit ?? growBottom ?? 0))
            }
            return ControlRequest(cmd: .sessionResize, target: target.target, args: options.withWindow(args))
        }
    }

    struct Copy: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Print a session's selected text (does not touch the system clipboard).")
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionCopy, target: target.target, args: options.withWindow())
        }
    }

    struct Paste: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Paste the system clipboard into a session (like ⌘V), or with --stdin paste text read from stdin.")
        @Option(name: .long, help: "Which pane to paste into: primary/left/top, split/right/bottom, or scratch (even when hidden). Defaults to primary.") var pane: String?
        @Flag(name: .long, help: "Paste the text read from stdin instead of the clipboard; the clipboard is left alone.") var stdin = false
        @Option(name: .customLong("pane-id"), help: "Stable pane token ($AGTERM_PANE_ID), with --stdin only; overrides --pane, and unknown without --pane is an error.") var paneID: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            try validatePaneArgument(pane)
            if paneID != nil, !stdin { throw ValidationError("--pane-id requires --stdin") }
        }

        func makeRequest() throws -> ControlRequest {
            if stdin { return try makeRequest(input: FileHandle.standardInput.readDataToEndOfFile()) }
            return ControlRequest(cmd: .sessionPaste, target: target.target,
                                  args: options.withWindow(pane.map { ControlArgs(pane: $0) }))
        }

        func makeRequest(input: Data) throws -> ControlRequest {
            let text = try decodeTypedStdin(input)
            guard !text.isEmpty else { throw ValidationError("stdin is empty: nothing to paste") }
            return ControlRequest(cmd: .sessionPasteText, target: target.target,
                                  args: options.withWindow(ControlArgs(text: text, pane: pane, paneID: paneID)))
        }

        // the text form is its own wire command, so an app predating it refuses it instead of pasting the clipboard
        func run() throws {
            guard stdin else { return try defaultRun() }
            try runCompanionRequest(try makeRequest(), options: options, echoID: false,
                                    tooOld: "the running app is too old for text paste")
        }
    }

    struct SelectAll: RequestCommand {
        static let configuration = CommandConfiguration(commandName: "select-all",
                                                        abstract: "Select a session's entire terminal buffer (like ⌘A).")
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionSelectAll, target: target.target, args: options.withWindow())
        }
    }

    struct Text: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Print a session's terminal buffer as plain text (does not touch the system clipboard).")
        @Flag(name: .long, help: "Read the full screen + scrollback instead of just the visible screen.") var all = false
        @Option(name: .long, help: "Keep only the last N lines of the full buffer.") var lines: Int?
        @Option(name: .long, help: "Which pane to read: primary/left/top, split/right/bottom, or scratch (even when hidden). Defaults to the on-screen pane.") var pane: String?
        @Option(name: .customLong("pane-id"), help: "Stable pane token ($AGTERM_PANE_ID); overrides --pane when it resolves, and an unknown token without --pane is an error.")
        var paneID: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            if all, lines != nil {
                throw ValidationError("use either --all or --lines, not both")
            }
            if let lines, lines <= 0 {
                throw ValidationError("--lines must be greater than 0")
            }
            try validatePaneArgument(pane)
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionText, target: target.target,
                           args: options.withWindow(ControlArgs(pane: pane, paneID: paneID,
                                                               all: all ? true : nil, lines: lines)))
        }
    }

    struct Search: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Search a session's terminal output (open the bar, set a needle, or step matches).")
        @Argument(help: "Needle to search for (omit to just open the bar).") var needle: String?
        @Flag(name: .long, help: "Step to the next match.") var next = false
        @Flag(name: .long, help: "Step to the previous match.") var prev = false
        @Flag(name: .long, help: "Close the search bar.") var close = false
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        // the three navigation flags are mutually exclusive; reject 2+ at parse time so it's a clean
        // usage error, unit-testable without a socket. a needle alongside --close is also rejected: close
        // ignores the needle, so the combo is a usage error rather than a silent no-op.
        func validate() throws {
            if [next, prev, close].filter({ $0 }).count > 1 {
                throw ValidationError("--next, --prev, and --close are mutually exclusive")
            }
            if close, needle != nil {
                throw ValidationError("--close cannot be combined with a needle")
            }
        }

        func makeRequest() throws -> ControlRequest {
            let to = next ? "next" : prev ? "prev" : close ? "close" : nil
            return ControlRequest(cmd: .sessionSearch, target: target.target,
                                  args: options.withWindow(ControlArgs(text: needle, to: to)))
        }
    }

    struct Background: ParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "background",
            abstract: "Set or clear a session's background (image, rasterized text, or solid color).",
            subcommands: [Image.self, Text.self, Color.self, Clear.self]
        )

        static let paneHelp = "Set only this pane's override: left, right, or scratch (primary/top and split/bottom "
            + "are aliases). Omitted sets the session default, which every pane without an override inherits; "
            + "`clear --pane` returns that pane to the default."

        /// Shared input validation against the host-free `WatermarkConfig`, so a bad value is a clean parse
        /// error before any socket round-trip, matching the server's rejection exactly. The enum checks
        /// reject `""` too, so no separate empty-string case is needed.
        static func validate(fit: String? = nil, position: String? = nil, opacity: Double? = nil,
                             color: String? = nil, text: String? = nil, path: String? = nil) throws {
            if let fit, !WatermarkConfig.isValidFit(fit) {
                throw ValidationError("fit must be one of: \(WatermarkConfig.validFits.joined(separator: ", "))")
            }
            if let position, !WatermarkConfig.isValidPosition(position) {
                throw ValidationError("position must be one of: \(WatermarkConfig.validPositions.joined(separator: ", "))")
            }
            if let opacity, !WatermarkConfig.isValidOpacity(opacity) {
                throw ValidationError("opacity must be between 0.0 and 1.0")
            }
            if let color, !WatermarkConfig.isValidColorHex(color) {
                throw ValidationError("color must be a #rrggbb hex value")
            }
            if let text, !WatermarkConfig.isValidText(text) {
                throw ValidationError("text must be 1–\(WatermarkConfig.maxTextLength) characters")
            }
            if let path, !WatermarkConfig.isValidImagePath(path) {
                throw ValidationError("image path must not contain control characters")
            }
        }

        struct Image: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Show a PNG or JPEG image behind the terminal (auto-fits the window).")
            @Argument(help: "Path to a PNG or JPEG image file.") var path: String
            @Option(name: .long, help: "Image opacity 0.0-1.0 (default 1.0).") var opacity: Double?
            @Option(name: .long, help: "Fit: contain (default), cover, stretch, or none.") var fit: String?
            @Option(name: .long, help: "Position: center (default) or an edge/corner anchor (top-left, bottom-right, …).") var position: String?
            @Flag(name: .customLong("repeat"), help: "Tile the image to fill blank space.") var repeatImage = false
            @Option(name: .long, help: ArgumentHelp(Background.paneHelp)) var pane: String?
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions

            func validate() throws {
                try Background.validate(fit: fit, position: position, opacity: opacity, path: path)
                try validatePaneArgument(pane)
            }

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sessionBackground, target: target.target,
                               args: options.withWindow(ControlArgs(mode: "image", pane: pane, path: path, opacity: opacity,
                                                                    fit: fit, position: position,
                                                                    repeats: repeatImage ? true : nil)))
            }
        }

        struct Text: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Render TEXT as a watermark behind the terminal (auto-fits the window).")
            @Argument(help: "Watermark text.") var text: String
            @Option(name: .long, help: "Text color as #rrggbb (default: the terminal foreground color).") var color: String?
            @Option(name: .long, help: "Opacity 0.0-1.0 (default 1.0).") var opacity: Double?
            @Option(name: .long, help: "Fit: contain (default), cover, stretch, or none.") var fit: String?
            @Option(name: .long, help: "Position: center (default) or an edge/corner anchor (top-left, bottom-right, …).") var position: String?
            @Option(name: .long, help: ArgumentHelp(Background.paneHelp)) var pane: String?
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions

            func validate() throws {
                try Background.validate(fit: fit, position: position, opacity: opacity, color: color, text: text)
                try validatePaneArgument(pane)
            }

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sessionBackground, target: target.target,
                               args: options.withWindow(ControlArgs(text: text, mode: "text", pane: pane, color: color,
                                                                    opacity: opacity, fit: fit, position: position)))
            }
        }

        struct Color: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Set a solid background color for the terminal (honors the Settings window translucency).")
            @Argument(help: "Background color as #rrggbb.") var color: String
            @Option(name: .long, help: ArgumentHelp(Background.paneHelp)) var pane: String?
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions

            func validate() throws {
                try Background.validate(color: color)
                try validatePaneArgument(pane)
            }

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sessionBackground, target: target.target,
                               args: options.withWindow(ControlArgs(mode: "color", pane: pane, color: color)))
            }
        }

        struct Clear: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Remove the session's background (watermark or solid color).")
            @Option(name: .long, help: ArgumentHelp(Background.paneHelp)) var pane: String?
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions

            func validate() throws { try validatePaneArgument(pane) }

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sessionBackground, target: target.target,
                               args: options.withWindow(ControlArgs(mode: "clear", pane: pane)))
            }
        }
    }

    struct Overlay: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Open, read, resize, or close an ephemeral overlay terminal on a session.",
            subcommands: [Open.self, Close.self, Hide.self, Show.self, Toggle.self, Follow.self, Search.self, Changes.self, Files.self, OpenFile.self, Diff.self, Wrap.self, Expand.self,
                          Resize.self,
                          Reload.self, Navigate.self,
                          Result.self, Submit.self, Copy.self, Text.self, Page.self, RunJob.self, PageServe.self, PageAttach.self]
        )

        static let widthHelp: ArgumentHelp = "Panel content width in points, in place of --size-percent's width (at most 80% of the session)."
        static let heightHelp: ArgumentHelp = """
            Panel content height in points, in place of --size-percent's height (at most 80% of the session); \
            a page's title strip is added on top.
            """

        static func validatePoints(width: Int?, height: Int?) throws {
            if [width, height].contains(where: { ($0 ?? 1) <= 0 }) {
                throw ValidationError("--width/--height must be positive")
            }
        }

        /// `--pane` validation for the overlay commands: the two pane roles only, deliberately NOT the shared
        /// `validatePaneArgument`, which also accepts `scratch` — there is no scratch pane to cover, and
        /// reusing it would send `scratch` to the socket instead of failing as a usage error.
        static func validatePane(_ pane: String?) throws {
            if let pane, OverlayPane(controlName: pane) == nil {
                throw ValidationError("--pane must be left or right")
            }
        }

        struct Open: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: """
                    Open an overlay running COMMAND (it closes when COMMAND exits), showing a page with --html, --url, --image, \
                    --markdown, --text, --pdf or --folder, or showing another session with --session.
                    """)
            @Argument(help: "Program to run in the overlay (e.g. revdiff); omit with --html, --url, --image, --markdown, --text, --pdf, --folder or --session.") var command: String?
            @Option(name: .long, help: "Show this local HTML file instead of running COMMAND.") var html: String?
            @Option(name: .long, help: """
                Show this http or https URL instead of running COMMAND; links to its own origin load in place. \
                localhost means the Mac running agterm.
                """)
            var url: String?
            @Option(name: .long, help: """
                Show this png, jpg, gif or webp picture instead of running COMMAND. Without --size-percent the panel \
                fits the picture, up to 80% of the session; a larger picture is scaled down.
                """)
            var image: String?
            @Option(name: .long, help: """
                Show this .md or .markdown file rendered with the terminal theme instead of running COMMAND; pictures \
                in its own folder are shown, and a web link opens in the browser after a confirmation.
                """)
            var markdown: String?
            @Option(name: .long, help: """
                Show this source, config, text or log file read-only with the terminal theme instead of running COMMAND, \
                highlighted when its language is known; FILE is taken literally, never as path:line.
                """)
            var text: String?
            @Option(name: .long, help: """
                Show this .pdf file in a PDF viewer instead of running COMMAND; the document runs no script and opens \
                no link without a confirmation.
                """)
            var pdf: String?
            @Option(name: .long, help: "Show this folder as a file tree with the picked file beside it, instead of running COMMAND: exactly DIR, a worktree included.") var folder: String?
            @Option(name: .long, help: Open.sessionHelp) var session: String?
            @Flag(name: .long, help: Open.titleBarHelp) var titleBar = false
            @Option(name: .long, help: "With --text, open scrolled to line N (from 1) and mark it.") var line: Int?
            @Option(name: .long, help: """
                With --text, show only the file's last N lines (1...\(TextPage.maxTail)), read from its end so a log of any \
                size opens.
                """)
            var tail: Int?
            @Flag(name: .customLong("follow-file"), help: """
                With --text, follow the file's end as it grows, with the last \(TextPage.defaultTail) lines unless --tail \
                says otherwise. Not --follow, which selects the session.
                """)
            var followFile = false
            @Flag(name: .long, help: """
                With --html or --url, add back, forward, reload, open in browser, and Show in Finder or Copy Link buttons. \
                With --markdown, follow links to markdown files in its folder, with back and forward.
                """)
            var navigation = false
            @Flag(name: .customLong("js"), help: "With --html or --url, let the page run its own JavaScript (off by default).") var javascript = false
            @Flag(name: .customLong("accept-files"), help: """
                With --html and --js, give the page the paths of files, or an image offered alone, dropped or pasted on it \
                (an `agterm:files` event), never their contents.
                """)
            var acceptFiles = false
            @Flag(name: .customLong("file-drops"), help: """
                With --url, --js and --chromeless, let files dropped on the page reach it as in a browser: the page, and the \
                server it came from, can read the contents of every file and folder dropped. Pasted files stay refused.
                """)
            var fileDrops = false
            @Flag(name: .long, help: """
                With --html, or --url on 127.0.0.1, ::1 or localhost, show the page without agterm's strip naming it; \
                ⌘W or session overlay close closes it.
                """)
            var chromeless = false
            @Flag(name: .long, help: Open.persistentHelp) var persistent = false
            @Flag(name: .long, help: Open.browseHelp) var browse = false
            @Option(name: .long, help: Open.escHelp) var esc: String?
            @Flag(name: .customLong("ctrl-tab"), help: Open.ctrlTabHelp) var ctrlTab = false
            @Flag(name: .customLong("page-keys-first"), help: Open.pageKeysFirstHelp) var pageKeysFirst = false
            @Option(name: .long, help: """
                Working directory (default: the session's current directory). With --html, grants read access \
                inside this directory; relative links resolve beside FILE. Without --cwd, the page has no file access.
                """)
            var cwd: String?
            @Flag(name: .long, help: "Keep the overlay open after COMMAND exits (press any key to close).") var wait = false
            @Flag(name: .long, help: Open.blockHelp) var block = false
            @Flag(name: .long, help: """
                Open the --html/--url/--markdown page as a page companion under the target session, \
                full size, that closes with its page. Refuses --pane, --size-percent, --width and --height.
                """)
            var companion = false
            @Flag(name: .long, help: """
                Open the --html/--url/--markdown page as a top-level page session placed after the target session's group, which can \
                hold companions. Refuses --pane, --size-percent, --width and --height.
                """)
            var page = false
            @Flag(name: .long, help: """
                Select (switch to) the target session after opening the overlay; with --companion or --page, the new row \
                (default: open without switching).
                """)
            var follow = false
            @Option(name: .long, help: "Render a floating, framed panel at PERCENT (1-100) of the pane instead of full-size.") var sizePercent: Int?
            @Option(name: .long, help: Overlay.widthHelp) var width: Int?
            @Option(name: .long, help: Overlay.heightHelp) var height: Int?
            @Option(name: .long, help: "Solid background color (#rrggbb) for the overlay pane, independent of the session's own.") var backgroundColor: String?
            @Option(name: .long, help: """
                Scope the overlay to ONE split pane (primary/left/top or split/right/bottom), leaving the sibling pane live and \
                visible; omit for the session-wide overlay. A pane overlay is always full-pane, so this \
                cannot be combined with --size-percent.
                """)
            var pane: String?
            @OptionGroup var operation: OperationOptions
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions

            private func validateAcceptFiles() throws {
                guard acceptFiles else { return }
                if html == nil { throw ValidationError("--accept-files requires --html") }
                if !javascript { throw ValidationError("--accept-files requires --js") }
            }

            private func validateFileDrops() throws {
                guard fileDrops else { return }
                if url == nil || !javascript || !chromeless { throw ValidationError("--file-drops requires --url, --js and --chromeless") }
                if let rowFlag { throw ValidationError("--file-drops cannot be combined with \(rowFlag)") }
            }

            private var rowFlag: String? { companion ? "--companion" : page ? "--page" : nil }

            // reject the mutually-exclusive combos + a malformed color at parse time (before any connection),
            // so it's a clean usage error and is unit-testable without a socket.
            func validate() throws {
                if session != nil || titleBar { return try validateSession() }
                if companion, page { throw ValidationError("--page cannot be combined with --companion") }
                if operation.opID != nil, rowFlag == nil { throw ValidationError("--op-id requires --companion or --page") }
                if let rowFlag, html == nil && url == nil && markdown == nil { throw ValidationError("\(rowFlag) requires --html, --url or --markdown") }
                if let rowFlag, pane != nil || sizePercent != nil || width != nil || height != nil {
                    throw ValidationError("\(rowFlag) is full size: it takes no --pane, --size-percent, --width or --height")
                }
                if block && wait { throw ValidationError("--block cannot be combined with --wait") }
                if [command, html, url, image, markdown, text, pdf, folder].compactMap({ $0 }).count != 1 {
                    throw ValidationError("provide exactly one of COMMAND, --html, --url, --image, --markdown, --text, --pdf, --folder or --session")
                }
                try validateNoDescriptorPath()
                if line != nil, text == nil { throw ValidationError("--line requires --text") }
                if let line, line < 1 { throw ValidationError("--line must be 1 or more") }
                try validateLog()
                try validateFilePage()
                if command == nil, wait || (url != nil && block) { throw ValidationError("a page takes no --wait, and a --url page no --block") }
                if navigation, command != nil { throw ValidationError("--navigation requires --html, --url or --markdown") }
                if javascript, command != nil { throw ValidationError("--js requires --html or --url") }
                try validateAcceptFiles()
                try validateFileDrops()
                if chromeless, command != nil { throw ValidationError("--chromeless requires --html or a loopback --url") }
                if chromeless, navigation { throw ValidationError("--chromeless cannot be combined with --navigation") }
                if chromeless, browse { throw ValidationError("--chromeless cannot be combined with --browse") }
                if chromeless, let url, HtmlSource.webURL(url) != nil, !HtmlSource.isLoopback(url) {
                    throw ValidationError("--chromeless with --url requires a loopback host: 127.0.0.1, ::1 or localhost")
                }
                if persistent, url == nil { throw ValidationError("--persistent requires --url") }
                if browse, url == nil { throw ValidationError("--browse requires --url") }
                try validateEsc()
                if ctrlTab, !javascript { throw ValidationError("--ctrl-tab requires --js") }
                if pageKeysFirst, !javascript { throw ValidationError("--page-keys-first requires --js") }
                if url != nil, cwd != nil { throw ValidationError("--cwd cannot be combined with --url") }
                if let backgroundColor, !WatermarkConfig.isValidColorHex(backgroundColor) {
                    throw ValidationError("background-color must be a #rrggbb hex value")
                }
                try Overlay.validatePane(pane)
                if pane != nil, sizePercent != nil {
                    throw ValidationError("--pane cannot be combined with --size-percent (pane overlays are always full)")
                }
                if pane != nil, width != nil || height != nil {
                    throw ValidationError("--pane cannot be combined with --width/--height (pane overlays are always full)")
                }
                try Session.validateSizePercent(sizePercent)
                try Overlay.validatePoints(width: width, height: height)
                if width != nil || height != nil, sizePercent == nil {
                    throw ValidationError("--width/--height need --size-percent")
                }
            }

            func makeRequest() throws -> ControlRequest {
                operation.stamp(ControlRequest(cmd: companion ? .sessionCompanionPage : page ? .sessionPage : .sessionOverlayOpen, target: target.target,
                               args: options.withWindow(ControlArgs(cwd: html == nil ? cwd : cwd.map(Overlay.absolutePath),
                                                                     command: command, wait: wait ? true : nil,
                                                                     sizePercent: sizePercent, follow: follow ? true : nil,
                                                                     pane: pane, width: width, height: height,
                                                                     color: backgroundColor,
                                                                     html: html.map(Overlay.absolutePath),
                                                                     navigation: navigation ? true : nil, url: url,
                                                                     javascript: javascript ? true : nil, acceptFiles: acceptFiles ? true : nil,
                                                                     fileDrops: fileDrops ? true : nil,
                                                                     chromeless: chromeless ? true : nil, persistent: persistent ? true : nil,
                                                                     browse: browse ? true : nil, esc: esc, ctrlTab: ctrlTab ? true : nil, pageKeysFirst: pageKeysFirst ? true : nil,
                                                                     image: image.map(Overlay.absolutePath),
                                                                     markdownFile: markdown.map(Overlay.absolutePath),
                                                                     textFile: text.map(Overlay.absolutePath),
                                                                     pdf: pdf.map(Overlay.absolutePath), folder: folder.map(Overlay.absolutePath), line: line,
                                                                     tail: tail, followFile: followFile ? true : nil, session: session,
                                                                     titleBar: titleBar ? true : nil))))
            }

            func run() throws {
                let tooOld = page ? "the running app is too old for page sessions" : "the running app is too old for companions"
                if rowFlag != nil, !block { return try runCompanionRequest(makeRequest(), options: options, echoID: true, tooOld: tooOld) }
                guard block else { try defaultRun(); return }
                if html != nil {
                    let send = SocketClient(path: options.socketPath()).send
                    return try HtmlPageRunner(json: options.json, send: rowFlag != nil ? companionSend(send, json: options.json, tooOld: tooOld) : send)
                        .block(makeRequest())
                }
                let client = SocketClient(path: options.socketPath())
                // open via the same `makeRequest()` as the non-block path: in block mode `validate()` guarantees
                // `!wait`, so its `wait` is nil, and the floating `--size-percent` rides that single source
                // instead of a duplicated ControlArgs.
                let opened = try client.send(makeRequest())
                guard opened.response.ok, let id = opened.response.result?.id else {
                    SocketClient.printResponse(opened, json: options.json)
                    throw ExitCode.failure
                }
                while true {
                    let res = try client.send(resultRequest(id: id))
                    if res.response.ok {
                        if options.json { SocketClient.printResponse(res, json: true) }
                        // a successful result must carry the status; its absence is a protocol violation, not success.
                        guard let code = res.response.result?.exitCode else {
                            FileHandle.standardError.write(Data("error: result missing exit code\n".utf8))
                            throw ExitCode.failure
                        }
                        throw ExitCode(rawValue: Int32(code))
                    }
                    if res.response.error == OverlayResultError.stillRunning {
                        Thread.sleep(forTimeInterval: 0.1)
                        continue
                    }
                    SocketClient.printResponse(res, json: options.json)
                    throw ExitCode.failure
                }
            }
        }

        struct Close: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Close the overlay terminal (destroys it; for one shown on another Mac, requests its cancel).")
            @Option(name: .long, help: "Close that split pane's overlay (primary/left/top or split/right/bottom); omit for the session-wide overlay.")
            var pane: String?
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions

            func validate() throws { try Overlay.validatePane(pane) }

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sessionOverlayClose, target: target.target,
                               args: options.withWindow(pane.map { ControlArgs(pane: $0) }))
            }
        }

        struct Resize: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Resize an open overlay: floating at a percent or in points, or back to full-pane.",
                discussion: """
                    --size-percent re-sizes from that percent, keeping only the --width/--height given with it. \
                    --width/--height alone change those axes of an overlay that is already floating.
                    """)
            @Option(name: .long, help: "Resize to a floating, framed panel at PERCENT (1-100) of the pane.") var sizePercent: Int?
            @Option(name: .long, help: Overlay.widthHelp) var width: Int?
            @Option(name: .long, help: Overlay.heightHelp) var height: Int?
            @Flag(name: .long, help: "Resize to full-pane (translucent, hides the session).") var full = false
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions

            // the dispatcher re-checks the same rules; here they are a clean usage error before any connection
            func validate() throws {
                let points = width != nil || height != nil
                if full && sizePercent != nil { throw ValidationError("--full cannot be combined with --size-percent") }
                if full && points { throw ValidationError("--full cannot be combined with --width/--height") }
                if !full && sizePercent == nil && !points {
                    throw ValidationError("provide --size-percent PERCENT, --width/--height POINTS or --full")
                }
                try Session.validateSizePercent(sizePercent)
                try Overlay.validatePoints(width: width, height: height)
            }

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sessionOverlayResize, target: target.target,
                               args: options.withWindow(ControlArgs(sizePercent: sizePercent, full: full ? true : nil,
                                                                    width: width, height: height)))
            }
        }

        struct Result: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Print the overlay program's exit status, or with --page an HTML page's outcome.")
            @Option(name: .long, help: "Read that split pane's overlay status (primary/left/top or split/right/bottom); omit for the session-wide overlay.")
            var pane: String?
            @Option(name: .long, help: "Read the outcome of the HTML page with this id, as a --block open prints it.") var page: String?
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions
        }

        struct Copy: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Print the selection made INSIDE the overlay (session copy reads the pane underneath).")
            @Option(name: .long, help: "Read that split pane's overlay (primary/left/top or split/right/bottom); omit for the session-wide overlay.")
            var pane: String?
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions

            func validate() throws { try Overlay.validatePane(pane) }

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sessionOverlayCopy, target: target.target,
                               args: options.withWindow(pane.map { ControlArgs(pane: $0) }))
            }
        }

        struct Text: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Print the overlay's terminal buffer as plain text (a TUI's drawn screen, wrapped as rendered).")
            @Flag(name: .long, help: "Read the full screen + scrollback instead of just the visible screen.") var all = false
            @Option(name: .long, help: "Keep only the last N lines of the full buffer.") var lines: Int?
            @Option(name: .long, help: "Read that split pane's overlay (primary/left/top or split/right/bottom); omit for the session-wide overlay.")
            var pane: String?
            @OptionGroup var target: TargetOptions
            @OptionGroup var options: ClientOptions

            // same order as the dispatcher, so the CLI and the socket reject the same call the same way.
            func validate() throws {
                if all, lines != nil {
                    throw ValidationError("use either --all or --lines, not both")
                }
                if let lines, lines <= 0 {
                    throw ValidationError("--lines must be greater than 0")
                }
                try Overlay.validatePane(pane)
            }

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sessionOverlayText, target: target.target,
                               args: options.withWindow(ControlArgs(pane: pane, all: all ? true : nil, lines: lines)))
            }
        }
    }
}

extension Session {
    struct Seen: RequestCommand {
        static let configuration = CommandConfiguration(abstract: "Clear a session's unseen-notification badge without changing the selection or focus (idempotent).")
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionSeen, target: target.target, args: options.withWindow())
        }
    }

    /// The overlay and HUD arms share one accepted range for `--size-percent`, so the gate belongs to
    /// neither. `1...100` is the input domain both document; the narrower bound for rendering a HUD is a
    /// presentation limit applied app-side, not a rejection.
    static func validateSizePercent(_ sizePercent: Int?) throws {
        if let sizePercent, !(1...100).contains(sizePercent) {
            throw ValidationError("--size-percent must be between 1 and 100")
        }
    }
}

extension Session.Overlay.Open {
    // a page read from one local file takes none of the flags that shape an html or url page or a program
    fileprivate func validateFilePage() throws {
        let pageOnly = [rowFlag != nil, block, wait, navigation, javascript, acceptFiles, chromeless, persistent, browse, cwd != nil].contains(true)
        let pageOnlyFlags = "--companion, --page, --block, --wait, --navigation, --js, --accept-files, --chromeless, --persistent, "
            + "--browse or --cwd"
        if image != nil, pageOnly { throw ValidationError("--image takes no \(pageOnlyFlags)") }
        if markdown != nil, [block, wait, javascript, acceptFiles, chromeless, persistent, browse, cwd != nil].contains(true) {
            throw ValidationError("--markdown takes no --block, --wait, --js, --accept-files, --chromeless, --persistent, --browse or --cwd")
        }
        if text != nil, pageOnly { throw ValidationError("--text takes no \(pageOnlyFlags)") }
        if pdf != nil, pageOnly { throw ValidationError("--pdf takes no \(pageOnlyFlags)") }
        if folder != nil, pageOnly { throw ValidationError("--folder takes no \(pageOnlyFlags)") }
    }

    // the app opens a page path in its own process, where a `<(...)` path names its own descriptor;
    // matched as typed, so parsing never touches the caller's filesystem
    fileprivate func validateNoDescriptorPath() throws {
        let pages = [("--html", html), ("--image", image), ("--markdown", markdown), ("--text", text), ("--pdf", pdf), ("--folder", folder)]
        for (flag, path) in pages {
            guard let path, path.wholeMatch(of: /\/dev\/fd\/[0-9]+/) != nil else { continue }
            let hint = flag == "--html" ? ", or use zsh =(...) with --block for self-contained HTML" : ""
            throw ValidationError("\(flag) \(path) names a process-local file descriptor. Pass a named file\(hint).")
        }
    }

    fileprivate func validateLog() throws {
        guard tail != nil || followFile else { return }
        if text == nil { throw ValidationError("--tail and --follow-file require --text") }
        if line != nil { throw ValidationError("--tail and --follow-file cannot be combined with --line") }
        if let tail, !(1...TextPage.maxTail).contains(tail) {
            throw ValidationError("--tail must be 1...\(TextPage.maxTail)")
        }
    }

    fileprivate func validateEsc() throws {
        guard let esc else { return }
        if url == nil { throw ValidationError("--esc requires --url") }
        if let rowFlag { throw ValidationError("\(rowFlag) takes no --esc: its page is the session") }
        if PageEscape(rawValue: esc) == nil { throw ValidationError("--esc must be close or hide") }
    }
}
