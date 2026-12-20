import ArgumentParser
import Foundation
import agtermCore

struct Insert: RequestCommand {
    static let configuration = CommandConfiguration(
        abstract: "Type text into the focused field of a page or ask the user is looking at.",
        discussion: "Exits 0 when the field holds the text, 1 when refused with nothing inserted, and 2 when "
            + "delivery is unconfirmed and the field may have changed, so do not retry or fall back to the terminal."
    )
    @Argument(help: "Text to insert (omit with --stdin).") var text: String?
    @Flag(name: .long, help: "Read the text from stdin instead of an argument.") var stdin = false
    @Option(name: .long, help: "Window id or unique prefix from window list; 'active' is refused.") var window: String
    @Option(name: .long, help: "Page id from tree's htmlOverlays[].id.") var page: String?
    @Option(name: .long, help: "Ask id from tree's session ask.id or the window's askPending.") var ask: String?
    @OptionGroup var options: BasicOptions

    func validate() throws {
        guard (page == nil) != (ask == nil) else { throw ValidationError("give exactly one of --page and --ask") }
        guard (text == nil) != !stdin else { throw ValidationError("give exactly one of TEXT and --stdin") }
        guard window.lowercased() != "active" else { throw ValidationError("--window takes a window id, not active") }
    }

    func makeRequest() throws -> ControlRequest {
        if stdin { return makeRequest(payload: try decodeTypedStdin(FileHandle.standardInput.readDataToEndOfFile())) }
        guard let text else { throw ValidationError("give exactly one of TEXT and --stdin") }
        return makeRequest(payload: text)
    }

    private func makeRequest(payload: String) -> ControlRequest {
        var args = ControlArgs(text: payload, window: window, page: page)
        args.ask = ask
        return ControlRequest(cmd: .insert, args: args)
    }

    func run() throws {
        let request = try makeRequest()
        let reply: SocketReply
        do {
            reply = try SocketClient(path: options.socketPath()).send(request)
        } catch let error as SocketClientError where error.bodyWritten {
            FileHandle.standardError.write(Data("Error: \(error.description)\n".utf8))
            throw ExitCode(2)
        }
        SocketClient.printResponse(reply, json: options.json)
        guard !reply.response.ok else { return }
        throw reply.response.result?.insert == InsertOutcome.unconfirmed ? ExitCode(2) : ExitCode.failure
    }
}
