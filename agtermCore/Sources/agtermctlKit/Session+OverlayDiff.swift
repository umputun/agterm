import ArgumentParser
import agtermCore

extension Session.Overlay {
    struct Diff: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "Show what changed in the folder page's file, show the file again, or toggle between the two.",
            discussion: "Acts on a page opened with overlay open --folder or the Files action, in a git repository. Changes are "
                + "counted from where the branch left the main one, uncommitted work included. Prints the state left behind, on or "
                + "off; tree reads it as htmlOverlays[].fileTree.diff, with what it compares with in base.")
        @Argument(help: "on, off or toggle.") var mode: String
        @Option(name: .long, help: "The pane overlay holding the page (primary/left/top, split/right/bottom or scratch).")
        var pane: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            guard ControlToggleMode.parse(mode) != nil else { throw ValidationError("mode must be on, off or toggle") }
            try Session.Overlay.validatePane(pane)
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionOverlayDiff, target: target.target, args: options.withWindow(ControlArgs(mode: mode, pane: pane)))
        }
    }
}
