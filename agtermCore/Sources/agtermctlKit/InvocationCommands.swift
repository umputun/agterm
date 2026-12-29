import ArgumentParser
import Foundation
import agtermCore

struct Act: RequestCommand {
    static let configuration = CommandConfiguration(abstract: "Queue a built-in action in the current Mac UI. Returns on acceptance.")
    @OptionGroup var options: BasicOptions
    @Argument(help: "Action name, e.g. toggle_split.") var name: String?
    @Flag(help: "List built-in action names.") var list = false

    func run() throws {
        if list {
            guard name == nil else { throw ValidationError("--list takes no action name") }
            for action in Action.allCases { print(action.rawValue) }
            return
        }
        try defaultRun()
    }

    func makeRequest() throws -> ControlRequest {
        guard let name, Action(rawValue: name) != nil else {
            throw ValidationError("Expected a built-in action name. See agtermctl act --list.")
        }
        return ControlRequest(cmd: .actionRun, args: ControlArgs(name: name))
    }
}

struct Call: RequestCommand {
    private static let commands = Command.allCases.filter { $0 != .debugAppearance }
    static let configuration = CommandConfiguration(abstract: "Send a control command and print its JSON reply. Streaming commands then relay frames over stdin and stdout.")
    @OptionGroup var options: BasicOptions
    @Argument(help: "Wire command, e.g. session.split.") var command: String?
    @Option(help: "Wire target, omitted by default.") var target: String?
    @Option(help: "Control arguments as a JSON object.") var args: String?
    @Flag(help: "List control command names.") var list = false

    func run() throws {
        if list {
            guard command == nil, target == nil, args == nil else { throw ValidationError("--list takes no command or arguments") }
            for cmd in Self.commands { print(cmd.rawValue) }
            return
        }
        let request = try makeRequest()
        let client = SocketClient(path: options.socketPath())
        switch request.cmd {
        case .catalogSubscribe, .zmxPresent, .sessionOverlayJobRun, .sessionOverlayPageServe:
            let socket = try client.connect()
            defer { close(socket) }
            let bridge = StreamBridge(socket: socket, input: STDIN_FILENO, output: STDOUT_FILENO)
            let reply = try bridge.handshake(request)
            // Use the same unbuffered descriptor as the pump so frames cannot overtake the reply.
            guard StreamBridge.writeAll(STDOUT_FILENO, reply.raw + Data([10])), reply.response.ok else { throw ExitCode.failure }
            bridge.pump()
        default:
            let reply = try client.send(request)
            SocketClient.printResponse(reply, json: true)
            if !reply.response.ok { throw ExitCode.failure }
        }
    }

    func makeRequest() throws -> ControlRequest {
        guard let command, let cmd = Self.commands.first(where: { $0.rawValue == command }) else {
            throw ValidationError("Expected a control command name. See agtermctl call --list.")
        }
        let decoded = try args.map { try Self.decodeArgs($0, for: cmd) }
        if cmd.takesWindowTarget, decoded?.window != nil || decoded?.targets != nil {
            throw ValidationError("\(command) takes its window via --target. Remove window and targets from --args.")
        }
        if cmd == .sessionClose || cmd == .sessionTerminate, target != nil, decoded?.targets != nil {
            throw ValidationError("\(command) takes either --target or targets in --args, not both.")
        }
        return ControlRequest(cmd: cmd, target: target, args: decoded)
    }

    private static func decodeArgs(_ json: String, for cmd: Command) throws -> ControlArgs {
        let data = Data(json.utf8)
        let args: ControlArgs
        do {
            args = try JSONDecoder().decode(ControlArgs.self, from: data)
        } catch {
            throw ValidationError(ControlWire.invalidRequestMessage(error))
        }
        // Codable ignores unknown keys. A misspelled field could turn an explicit operation into a toggle.
        let supplied = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        if let allowed = allowedArgs(for: cmd, args: args) {
            if let key = supplied.keys.filter({ !allowed.contains($0) }).min() {
                throw ValidationError(unusedArgument(key, for: cmd))
            }
            return args
        }
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(args)) as? [String: Any]
        for (key, value) in supplied where encoded?[key] == nil && !(value is NSNull) {
            throw ValidationError("Unknown control argument: \(key)")
        }
        return args
    }

    // Ignoring a field can close the wrong object or paste the clipboard instead of the supplied text.
    private static func allowedArgs(for cmd: Command, args: ControlArgs) -> Set<String>? {
        var keys: Set<String>
        switch cmd {
        case .windowDelete, .windowClose: return []
        case .workspaceDelete, .sessionSplitClose: keys = ["window"]
        case .sessionClose, .sessionTerminate: keys = ["window", "targets", "undoable"]
        case .sessionRestart: keys = ["window", "pane", "paneID", "command", "attachPending"]
        case .zmxKill: keys = ["window", "pane", "force"]
        case .sessionOverlayClose, .sessionPaste: return ["window", "pane"]
        case .sessionOverlaySubmit: return ["window", "pane", "value"]
        case .sessionOverlayReload: return ["window", "pane", "current"]
        default: return nil
        }
        // The catalog checks these before dispatching an operation with a receipt.
        if args.opID != nil {
            keys.formUnion(["opID", "epoch"])
            if cmd != .workspaceDelete, args.targets == nil { keys.formUnion(["panes", "scratch"]) }
        }
        return keys
    }

    private static func unusedArgument(_ key: String, for cmd: Command) -> String {
        let message = "\(cmd.rawValue) does not accept \(key)."
        switch (cmd, key) {
        case (.windowDelete, _), (.windowClose, _), (.workspaceDelete, "workspace"), (.workspaceDelete, "workspaceName"):
            return message + " Use --target."
        case (.sessionSplitClose, "paneID"): return message + " Use session.split.close.pane."
        case (.sessionClose, "expectCompanions"): return message + " Use session.close.checked."
        case (.zmxKill, "paneID"): return message + " Use zmx.kill.pane."
        case (.sessionPaste, "text"): return message + " Use session.paste.text."
        case (.sessionPaste, "paneID"): return message + " Use pane for a clipboard paste."
        case (.sessionOverlaySubmit, "page"), (.sessionOverlayReload, "page"): return message + " Use --target SESSION, and pane in --args only for a pane overlay."
        default: return message
        }
    }
}
