import ArgumentParser
import Foundation
import agtermCore

struct Insert: RequestCommand {
    static let configuration = CommandConfiguration(
        abstract: "Type text into the focused field of a page or ask the user is looking at.",
        discussion: "Exits 0 when the field holds the text, 1 when refused with nothing inserted, and 2 when "
            + "delivery is unconfirmed and the field may have changed, so do not retry or fall back to the terminal. "
            + "With --submit, 0 also means Return was pressed, and 3 that the field holds the text but Return was not pressed."
    )
    @Argument(help: "Text to insert (omit with --stdin).") var text: String?
    @Flag(name: .long, help: "Read the text from stdin instead of an argument.") var stdin = false
    @Option(name: .long, help: "Window id or unique prefix from window list; 'active' is refused.") var window: String
    @Option(name: .long, help: "Page id from tree's htmlOverlays[].id.") var page: String?
    @Option(name: .long, help: "Ask id from tree's session ask.id or the window's askPending.") var ask: String?
    @Flag(name: .long, help: "Press Return in the page's field once it holds the text, Command-Return in a review's note or answer; not with --ask.") var submit = false
    @OptionGroup var options: BasicOptions

    func validate() throws {
        guard (page == nil) != (ask == nil) else { throw ValidationError("give exactly one of --page and --ask") }
        guard !submit || ask == nil else { throw ValidationError("--submit takes a page, not an ask") }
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
        return ControlRequest(cmd: submit ? .insertSubmit : .insert, args: args)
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
        if submit, !options.json, reply.response.refusesUnknown(request.cmd) {
            FileHandle.standardError.write(Data("error: the running app is too old for --submit\n".utf8))
            throw ExitCode.failure
        }
        SocketClient.printResponse(reply, json: options.json)
        guard !reply.response.ok else { return }
        switch reply.response.result?.insert {
        case InsertOutcome.unconfirmed: throw ExitCode(2)
        case InsertOutcome.unsubmitted: throw ExitCode(3)
        default: throw ExitCode.failure
        }
    }
}
