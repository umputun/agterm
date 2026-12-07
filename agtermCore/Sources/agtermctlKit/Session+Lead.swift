import ArgumentParser
import agtermCore
import Foundation

extension Session {
    struct Lead: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Take the lead of a pane's terminal for this Mac.",
            discussion: """
                A session attached from another Mac has one leading client per pane, whose window size the \
                program sees. A pane that does not lead is covered; this uncovers it, as a key press or \
                click on the cover does, and covers it on the other Mac. Read each pane's `lead` from `tree`.
                """)
        @Option(name: .long, help: "Which pane: primary/left/top, split/right/bottom, or a Live scratch. Defaults to primary.") var pane: String?
        @Option(name: .customLong("pane-id"),
                help: "The pane's stable identity ($AGTERM_PANE_ID), found wherever it sits; an older host refuses it.")
        var paneID: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            try validatePaneArgument(pane)
            guard let paneID else { return }
            guard pane == nil else { throw ValidationError("--pane and --pane-id cannot be combined") }
            guard UUID(uuidString: paneID) != nil else { throw ValidationError("--pane-id must be a pane identity") }
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionLead, target: target.target, args: options.withWindow(ControlArgs(pane: paneID ?? pane)))
        }
    }
}
