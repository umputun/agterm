import ArgumentParser
import Foundation
import agtermCore

extension Sidebar {
    struct Panel: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "An HTML page docked at the bottom of a window's sidebar.",
            subcommands: [Open.self, Close.self]
        )

        struct Open: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Show an HTML file at the bottom of the sidebar, replacing the window's panel. It takes clicks, never the keyboard.")
            @Option(name: .long, help: "The HTML file to show.") var html: String
            @Option(name: .long, help: "A folder containing the file that the page may read from; without it the page reads no files.")
            var cwd: String?
            @Flag(name: .customLong("js"), help: "Let the page run its own scripts.") var javascript = false
            @Option(name: .long, help: "The panel height in points (default 180), shown at most 40% of the sidebar.") var height: Int?
            @OptionGroup var options: ClientOptions

            func validate() throws {
                if let height, height <= 0 { throw ValidationError("height must be a positive number of points") }
            }

            func makeRequest() throws -> ControlRequest {
                let args = ControlArgs(cwd: cwd.map(Session.Overlay.absolutePath), height: height,
                                       html: Session.Overlay.absolutePath(html), javascript: javascript ? true : nil)
                return ControlRequest(cmd: .sidebarPanelOpen, args: options.withWindow(args))
            }
        }

        struct Close: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Remove the window's sidebar panel.")
            @OptionGroup var options: ClientOptions

            func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .sidebarPanelClose, args: options.withWindow()) }
        }
    }
}
