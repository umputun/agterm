import ArgumentParser
import Foundation
import agtermCore

/// `question` is what the phone runs over ssh for an agent question held for its list.
struct Question: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Answer an agent question held for the phone list, or mark a pane open on a phone.",
        shouldDisplay: false,
        subcommands: [Answer.self, Presence.self]
    )

    struct Answer: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Answer a held question with a presentation answer read as JSON on standard input; refused once it ended.")
        // a 64 KiB answer text can double when JSON escapes it
        static let inputLimit = PresentationCodec.maxFrameBytes
        static let inputSeconds: TimeInterval = 15

        @Option(name: .customLong("pane-id"), help: "The pane the question was held for.")
        var paneID: String

        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest {
            guard isatty(STDIN_FILENO) == 0 else { throw ValidationError("question answer reads its answer on standard input") }
            guard let input = BoundedInput.read(from: STDIN_FILENO, limit: Self.inputLimit,
                                                until: Date().addingTimeInterval(Self.inputSeconds)) else {
                throw ValidationError("the answer did not arrive whole on standard input")
            }
            return try makeRequest(input: input)
        }

        func makeRequest(input: Data) throws -> ControlRequest {
            guard let answer = try? JSONDecoder().decode(PresentationAskAnswer.self, from: input), let button = answer.button else {
                throw ValidationError("the answer must be a JSON presentation answer naming a button")
            }
            var args = ControlArgs()
            args.paneID = paneID
            args.question = answer.id
            args.button = button
            args.selected = answer.selected
            args.text = answer.text
            return ControlRequest(cmd: .questionAnswer, args: args)
        }
    }

    struct Presence: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Mark a pane open on a phone, handing its held question back, or clear the mark with --close.")

        @Option(name: .customLong("pane-id"), help: "The pane the phone shows.")
        var paneID: String

        @Option(name: .long, help: "A token fresh for each time the phone opens the pane.")
        var viewer: String

        @Flag(name: .long, help: "Clear this viewer's mark.")
        var close = false

        @OptionGroup var options: BasicOptions

        func makeRequest() -> ControlRequest {
            var args = ControlArgs()
            args.paneID = paneID
            args.viewer = viewer
            args.close = close ? true : nil
            return ControlRequest(cmd: .questionPresence, args: args)
        }
    }
}
