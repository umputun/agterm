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
        let decoded = try args.map(Self.decodeArgs)
        if cmd.takesWindowTarget, decoded?.window != nil || decoded?.targets != nil {
            throw ValidationError("\(command) takes its window via --target. Remove window and targets from --args.")
        }
        return ControlRequest(cmd: cmd, target: target, args: decoded)
    }

    private static func decodeArgs(_ json: String) throws -> ControlArgs {
        let data = Data(json.utf8)
        let args: ControlArgs
        do {
            args = try JSONDecoder().decode(ControlArgs.self, from: data)
        } catch {
            throw ValidationError(ControlWire.invalidRequestMessage(error))
        }
        // Codable ignores unknown keys. A misspelled field could turn an explicit operation into a toggle.
        let supplied = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(args)) as? [String: Any]
        for (key, value) in supplied ?? [:] where encoded?[key] == nil && !(value is NSNull) {
            throw ValidationError("Unknown control argument: \(key)")
        }
        return args
    }
}
