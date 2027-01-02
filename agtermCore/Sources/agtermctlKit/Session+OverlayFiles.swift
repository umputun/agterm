import ArgumentParser
import agtermCore

extension Session.Overlay {
    struct Files: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Jump a diff page to one of its files, or a markdown page to one of its headings.",
            discussion: "A file or heading is named by its number from 1 or by its text as the page's list shows it; "
                + "a number wins, and of equal names the first. The jump prints what it reached as N of M: name; tree "
                + "reads it as htmlOverlays[].text.files, or htmlOverlays[].markdownView.files on a markdown page.")
        @Option(name: .long, help: "The file or heading to show: its number from 1, or its text as the page lists it.")
        var go: String
        @Option(name: .long, help: "The pane overlay holding the page (primary/left/top, split/right/bottom or scratch).")
        var pane: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            if go.isEmpty { throw ValidationError("--go needs a file number or path") }
            try Session.Overlay.validatePane(pane)
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionOverlayFiles, target: target.target,
                           args: options.withWindow(ControlArgs(pane: pane, to: go)))
        }
    }
}
