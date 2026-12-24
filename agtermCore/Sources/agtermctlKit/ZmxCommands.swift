import ArgumentParser
import Foundation
import agtermCore

// MARK: - zmx

struct Zmx: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Inspect and manage the daemons behind live sessions.",
        discussion: """
        Live sessions keep each primary and split pane's process alive in a zmx daemon, so closing agterm \
        ends the attach client while the process keeps running. These commands show which daemons exist, \
        who owns them, and which are left over.

        Every one needs a running agterm: only the app can join its live windows, its pending closes and \
        its persisted snapshots against what zmx reports. With agterm stopped there is nothing to ask.
        """,
        subcommands: [List.self, Screen.self, Prune.self, Kill.self, Reset.self, Tree.self, Attach.self, Present.self]
    )

    struct Present: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Carry a presentation stream for one session between stdin/stdout and this app.",
            discussion: """
            Run by the agterm on another Mac, over ssh, after it attached one of this app's sessions: it \
            is how that Mac shows this session's status, context, notifications and HUD. Stdout carries \
            newline-delimited JSON frames and nothing else, and stdin takes the other side's frames. It \
            is not meant to be run by hand. A refused session exits nonzero with the reason on stderr.
            """)

        @Argument(help: "The session id the other Mac attached.")
        var session: String

        @OptionGroup var options: BasicOptions

        func makeRequest() -> ControlRequest { ControlRequest(cmd: .zmxPresent, target: session) }

        func run() throws {
            let socket = try SocketClient(path: options.socketPath()).connect()
            defer { close(socket) }
            let bridge = StreamBridge(socket: socket, input: STDIN_FILENO, output: STDOUT_FILENO)
            try bridge.open(makeRequest())
            bridge.pump()
        }
    }

    struct Reset: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Reset live sessions that are unsupervised or predate the recorded zmx update, then reopen.",
            discussion: """
            The same operation as Agterm > Reset Live Sessions, without the dialog. A live session created \
            before the session host existed keeps its own macOS permission identity, so every new version \
            of a tool in it asks for the microphone again. The reset ends those sessions' processes at the \
            next launch and recreates them under the host, starting their captured commands again where \
            possible. It also covers every session created before the recorded first launch with this zmx \
            build: live sessions keep the zmx they started with through updates. Other supervised sessions \
            are left alone.

            agterm quits and reopens itself right after answering. Running work in the affected sessions \
            stops, and agent conversations may need to be resumed by hand. Run from inside one of those \
            sessions, this kills the shell this agtermctl runs in.

            It refuses outside Live sessions mode, when a mode change is waiting for a restart, when the \
            pane inventory is incomplete, and when nothing needs resetting. The next launch re-checks every \
            session and only ever resets fewer than confirmed; the tree's `liveReset` reports the result.
            """)
        @Flag(name: .long, help: "Required. Confirms ending the processes in every affected live session.")
        var force = false

        @OptionGroup var options: BasicOptions

        func validate() throws {
            guard force else { throw ValidationError("--force is required to end the processes in the affected live sessions") }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .zmxReset, args: ControlArgs(force: true))
        }
    }

    struct Attach: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Attach to a session on another Mac, as a session here.",
            discussion: """
            Takes a host and the id of one of the sessions `zmx tree` listed, and opens it in the chosen window \
            marked as remote. Defaults to the frontmost window after discovery. A remote session with a split arrives with the same split.

            The remote is resolved again before anything is created, so a session that has gone since the \
            list was taken fails rather than handing back a fresh shell wearing its name.

            Closing it here ends only this side's connection: the far-side processes keep running, and \
            nothing this command does can kill them. An open attached session is saved and attached again at the next launch.
            """)
        @Argument(help: "The host, as ssh would take it.")
        var host: String
        @Argument(help: "The remote session's id, as `zmx tree` prints it.")
        var session: String
        @Option(help: "Local open window id, unique prefix, or active (default: frontmost after discovery).")
        var window: String?
        @Flag(help: "Also attach every companion of the session, under it; the session must not itself be a companion.")
        var companions = false
        @Option(help: "Workspace id, unique prefix, active, or root for the top-level sessions (default: the window's current workspace).")
        var workspace: String?
        @Option(help: "Workspace by name; errors if not found unless --create-workspace. Mutually exclusive with --workspace.")
        var workspaceName: String?
        @Flag(help: "With --workspace-name, create the workspace when it does not exist (reuse it otherwise).")
        var createWorkspace = false
        @OptionGroup var options: BasicOptions

        func validate() throws {
            if workspace != nil, workspaceName != nil {
                throw ValidationError("use either --workspace or --workspace-name, not both")
            }
            if createWorkspace, workspaceName == nil {
                throw ValidationError("--create-workspace requires --workspace-name")
            }
        }

        /// It creates a local session, so it echoes that session's id like every other create command.
        var echoesResultID: Bool { true }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: companions ? .zmxAttachGroup : .zmxAttach, target: session,
                           args: ControlArgs(workspace: workspace, workspaceName: workspaceName,
                                             createWorkspace: createWorkspace ? true : nil, host: host, window: window))
        }

        func run() throws {
            guard companions else { return try defaultRun() }
            let send = companionSend(SocketClient(path: options.socketPath()).send, json: options.json,
                                     tooOld: "the running app is too old for group attach")
            let reply = try send(try makeRequest())
            if options.json {
                print(reply.line)
            } else {
                printGroup(reply.response)
            }
            if !reply.response.ok { throw ExitCode.failure }
        }

        // the note goes out on failure too: a partial attach from an origin that lists no membership can
        // have missed companions it never named
        private func printGroup(_ response: ControlResponse) {
            if response.ok {
                print(SocketClient.formatRemoteGroup(parent: response.result?.id, group: response.result?.remoteGroup))
            } else {
                FileHandle.standardError.write(Data((SocketClient.formatResponse(response) + "\n").utf8))
            }
            if response.result?.remoteGroup?.membershipKnown == false {
                FileHandle.standardError.write(Data((SocketClient.remoteGroupNote(host: host) + "\n").utf8))
            }
        }
    }

    struct Tree: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the sessions that can be attached to, here or on another Mac.",
            discussion: """
            With a HOST, runs over ssh against a machine that is also running agterm and reports what it \
            offers, across every one of its open windows. Feed the result to a picker and hand what the \
            user chooses to `zmx attach`.

            With no HOST, reports this app's own attachable sessions in the same shape — which is exactly \
            the form the remote call runs on the far side, so it is also how to see what another machine \
            would answer without sshing anywhere.

            Only a session whose every pane has a live daemon is listed. One whose daemon has gone is \
            omitted rather than offered, because attaching to a name that no longer exists would create a \
            fresh shell wearing it. An empty list is a successful answer: it does not distinguish a store \
            that is not running in live mode, which `zmx list` reports.

            The connection is non-interactive: ssh runs with BatchMode, so key-based auth must already \
            work for this host and a password or host-key prompt is a failure rather than a question.
            """)
        @Argument(help: "The host, as ssh would take it. Omit for this app's own sessions.")
        var host: String?
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .zmxTree, args: ControlArgs(host: host))
        }
    }

    struct List: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "List every daemon and the pane that claims it.",
            discussion: """
            One row per daemon and per pane expecting one, so a leaked daemon and a pane whose daemon has \
            vanished are both visible. The header reports the restore mode this launch is running.

            State reads: claimed (a pane owns it), orphan (nothing does), pendingClose (its session is \
            inside its undo window), foreign (a zmx session that is not agterm's), unknown (the pane \
            inventory was incomplete, so no row can be called an orphan), conflicted (two panes claim it).

            A closed window's panes are claimed with zero clients. That is the normal resting state after \
            you close a window, not a leak.
            """)
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .zmxList) }
    }

    struct Screen: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Print a daemon's screen as plain text, whether or not a window shows its pane.",
            discussion: """
            NAME is a daemon name as `zmx list` prints it, not a session id. The read attaches nothing, \
            opens no window and changes no pane's size, so it reaches a pane in a closed window.

            The default is the daemon's current screen at the size its last leader gave it, \
            which has no scroll position of its own. --all adds the scrollback the daemon retains; \
            --lines keeps the last N lines of that.
            """)
        @Argument(help: "Daemon name, from `zmx list`.") var name: String
        @Flag(name: .long, help: "Read the screen plus the retained scrollback.") var all = false
        @Option(name: .long, help: "Keep only the last N lines of the full buffer.") var lines: Int?
        @OptionGroup var options: BasicOptions

        func validate() throws {
            if all, lines != nil {
                throw ValidationError("use either --all or --lines, not both")
            }
            if let lines, lines <= 0 {
                throw ValidationError("--lines must be greater than 0")
            }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .zmxScreen, args: ControlArgs(name: name, all: all ? true : nil, lines: lines))
        }
    }

    struct Prune: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Kill the daemons no pane claims and nothing is attached to.",
            discussion: """
            Acts only on rows `zmx list` shows as orphan with no clients, so you can see what is eligible \
            before running it. It refuses outright when the pane inventory is incomplete or two panes \
            claim one daemon, since neither answer can be acted on safely.

            The check is not atomic. zmx has no kill-if-detached, so this re-lists immediately before it \
            kills and drops anything that gained a client in between; a client attaching from outside \
            agterm inside that last gap can still be terminated.

            It reports each daemon separately. A "cleaned up a stale socket" line is not a kill: zmx \
            unlinked a socket it could not reach, and that daemon may still be running.
            """)
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .zmxPrune) }
    }

    struct Kill: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Destroy one pane's daemon and the process running in it.",
            discussion: """
            This kills a backend process, not a model object. It reaches a pane no window is currently \
            showing, and it takes down every client attached to that daemon, so there is no sensible \
            default for who is affected: the target, the pane and --force are all required.

            What happens next depends on the pane. Killing a shown split closes that split; killing a \
            primary promotes its split survivor, or closes the session when there is none. A pane whose \
            window is closed simply comes back as a fresh shell on its next attach. None of these gets \
            the three-second undo, and Reopen Last Closed Item brings the session back with a fresh shell. \
            Either fresh shell runs the pane's "session restore" pin if it has one, not the process that was running.

            Killing the daemon of the pane you are typing in can kill this agtermctl before it reads the \
            reply, the same way "session close" on your own session can.

            It refuses a daemon that is already gone, one zmx could not read (forcing that can unlink a \
            live daemon's socket and leave it running unreachable), and a session inside its undo window.
            """)
        @Option(name: .long, help: "Which pane's daemon: left/primary/top or right/split/bottom.")
        var pane: String

        @Flag(name: .long, help: "Required. Confirms destroying the process running in that pane.")
        var force = false

        @Option(name: .customLong("pane-id"), help: "The pane's stable token ($AGTERM_PANE_ID); refuses, killing nothing, when it is no longer that pane.")
        var paneID: String?

        /// Required and never defaulted, unlike every other command's `--target`: the whole contract here
        /// is that nothing about this destruction falls back to whatever is in front of you.
        @Option(name: .long, help: "Session id or unique prefix. Required; 'active' is not accepted.")
        var target: String

        /// Its own option rather than `ClientOptions`, whose help promises `active` and a frontmost
        /// default. Both are wrong here: omitting it searches EVERY window's claims, including closed and
        /// unindexed ones the frontmost window knows nothing about.
        @Option(name: .long, help: "Window id or unique prefix to disambiguate. Omit to search every window; 'active' is not accepted.")
        var window: String?

        @OptionGroup var options: BasicOptions
        @OptionGroup var operation: OperationOptions

        func validate() throws {
            guard ZmxPaneRole(controlName: pane) != nil else {
                throw ValidationError("--pane must be left/primary/top or right/split/bottom")
            }
            guard force else { throw ValidationError("--force is required to destroy a running process") }
            guard target != "active" else {
                throw ValidationError("--target must name a session; 'active' is not accepted here")
            }
            guard window != "active" else {
                throw ValidationError("--window must name a window; 'active' is not accepted here")
            }
        }

        func makeRequest() throws -> ControlRequest {
            operation.stamp(ControlRequest(cmd: paneID == nil ? .zmxKill : .zmxKillPane, target: target,
                                           args: ControlArgs(force: true, window: window, pane: pane, paneID: paneID)))
        }

        func run() throws {
            guard paneID != nil else { return try defaultRun() }
            let send = companionSend(SocketClient(path: options.socketPath()).send, json: options.json,
                                     tooOld: "the running app is too old for a pinned pane kill")
            let reply = try send(try makeRequest())
            SocketClient.printResponse(reply, json: options.json)
            if !reply.response.ok { throw ExitCode.failure }
        }
    }
}
