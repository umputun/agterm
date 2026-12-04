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
        static let configuration = CommandConfiguration(abstract: "Answer a held question; refused once it ended.")

        @Option(name: .customLong("pane-id"), help: "The pane the question was held for.")
        var paneID: String

        @Option(name: .long, help: "The held question's id.")
        var question: String

        @Option(name: .long, help: "The button the answer goes out with.")
        var button: String

        @Option(name: .long, help: "Comma-separated choice ids, in the question's order; empty picks none.")
        var selected: String?

        @Option(name: .long, help: "The free-form answer.")
        var text: String?

        @OptionGroup var options: BasicOptions

        func makeRequest() -> ControlRequest {
            var args = ControlArgs()
            args.paneID = paneID
            args.question = question
            args.button = button
            args.selected = selected.map { $0.split(separator: ",").map(String.init) }
            args.text = text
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
