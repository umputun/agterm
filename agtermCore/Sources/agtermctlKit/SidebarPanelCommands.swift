import ArgumentParser
import Foundation
import agtermCore

extension Sidebar {
    struct Panel: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "An HTML page docked at the bottom of a window's sidebar.",
            subcommands: [Open.self, Close.self, Reload.self, Collapse.self, Expand.self, Height.self, Attach.self]
        )

        struct Open: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Show an HTML file at the bottom of the sidebar, replacing the window's panel. It takes clicks, never the keyboard.")
            @Option(name: .long, help: "The HTML file to show.") var html: String
            @Option(name: .long, help: "A folder containing the file that the page may read from; without it the page reads no files.")
            var cwd: String?
            @Flag(name: .customLong("js"), help: "Let the page run its own scripts.") var javascript = false
            @Option(name: .long, help: "The panel height in points (default 180), cut where the session list would get under 160.") var height: Int?
            @Flag(name: .long, help: "Open the page in every window open now, each with its own copy.") var allWindows = false
            @OptionGroup var options: ClientOptions

            func validate() throws {
                if let height, height <= 0 { throw ValidationError("height must be a positive number of points") }
                if allWindows, options.window != nil { throw ValidationError("--all-windows and --window are exclusive") }
            }

            func makeRequest() throws -> ControlRequest {
                let args = ControlArgs(cwd: cwd.map(Session.Overlay.absolutePath), height: height,
                                       html: Session.Overlay.absolutePath(html), javascript: javascript ? true : nil,
                                       allWindows: allWindows ? true : nil)
                return ControlRequest(cmd: .sidebarPanelOpen, args: options.withWindow(args))
            }
        }

        struct Close: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Remove the window's sidebar panel.")
            @Option(name: .long, help: .hidden) var page: String?
            @OptionGroup var options: ClientOptions

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sidebarPanelClose, args: options.withWindow(page.map { ControlArgs(page: $0) }))
            }
        }

        struct Reload: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Load the window's sidebar panel file again.")
            @Option(name: .long, help: .hidden) var page: String?
            @OptionGroup var options: ClientOptions

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sidebarPanelReload, args: options.withWindow(page.map { ControlArgs(page: $0) }))
            }
        }

        struct Collapse: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Fold the window's sidebar panel to its header; the page keeps running.")
            @OptionGroup var options: ClientOptions

            func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .sidebarPanelCollapse, args: options.withWindow()) }
        }

        struct Expand: RequestCommand {
            static let configuration = CommandConfiguration(abstract: "Show a folded sidebar panel again without reloading it.")
            @OptionGroup var options: ClientOptions

            func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .sidebarPanelExpand, args: options.withWindow()) }
        }

        struct Height: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Set the height of the window's sidebar panel without reloading it; a folded panel stays folded.")
            @Argument(help: "The panel height in points, cut where the session list would get under 160.") var points: Int
            @OptionGroup var options: ClientOptions

            func validate() throws {
                if points <= 0 { throw ValidationError("height must be a positive number of points") }
            }

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sidebarPanelHeight, args: options.withWindow(ControlArgs(height: points)))
            }
        }

        struct Attach: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Hand out one view of the window's sidebar panel to a paired iPhone.",
                discussion: "Run by the iPhone app over ssh; the reply carries the page and a single-use token its `page-serve` claims.",
                shouldDisplay: false)
            @OptionGroup var options: ClientOptions

            func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .sidebarPanelAttach, args: options.withWindow()) }
        }
    }
}
