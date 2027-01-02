import ArgumentParser
import agtermCore

extension Session.Overlay {
    struct OpenFile: RequestCommand {
        static let configuration = CommandConfiguration(
            commandName: "open-file",
            abstract: "Show a file of the folder page, or select a folder in it.",
            discussion: "Acts on a page opened with overlay open --folder or the Files action. The folders above the path are "
                + "opened, and ignored files are shown when the path is one. tree reads the selection as htmlOverlays[].fileTree "
                + "and the file shown as htmlOverlays[].page.")
        @Argument(help: "The path, relative to the folder the page shows.") var path: String
        @Option(name: .long, help: "The pane overlay holding the page (primary/left/top, split/right/bottom or scratch).")
        var pane: String?
        @OptionGroup var target: TargetOptions
        @OptionGroup var options: ClientOptions

        func validate() throws {
            if path.isEmpty || path.hasPrefix("/") { throw ValidationError("the path is relative to the folder the page shows") }
            try Session.Overlay.validatePane(pane)
        }

        func makeRequest() throws -> ControlRequest {
            ControlRequest(cmd: .sessionOverlayOpenFile, target: target.target, args: options.withWindow(ControlArgs(pane: pane, path: path)))
        }
    }
}
