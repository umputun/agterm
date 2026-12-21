import ArgumentParser
import Foundation
import agtermCore

extension Sidebar {
    struct Projection: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Named session sets a window's sidebar can show in place of the workspace tree.",
            subcommands: [Set.self, Show.self, Delete.self]
        )

        struct Set: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Store sessions as a named projection, replacing its sessions; a shown one updates in place.")
            @Argument(help: "The projection name.") var name: String
            @Argument(help: "Session ids, unique prefixes or 'active'; none stores an empty projection.") var sessions: [String] = []
            @OptionGroup var options: ClientOptions

            func makeRequest() throws -> ControlRequest {
                var args = ControlArgs(name: name)
                args.sessions = sessions
                return ControlRequest(cmd: .sidebarProjectionSet, args: options.withWindow(args))
            }
        }

        struct Show: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Show a projection in the sidebar; `sidebar mode` returns to the workspace tree.")
            @Argument(help: "The projection name.") var name: String
            @OptionGroup var options: ClientOptions

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sidebarProjectionShow, args: options.withWindow(ControlArgs(name: name)))
            }
        }

        struct Delete: RequestCommand {
            static let configuration = CommandConfiguration(
                abstract: "Forget a projection; deleting the shown one returns the sidebar to the workspace tree.")
            @Argument(help: "The projection name.") var name: String
            @OptionGroup var options: ClientOptions

            func makeRequest() throws -> ControlRequest {
                ControlRequest(cmd: .sidebarProjectionDelete, args: options.withWindow(ControlArgs(name: name)))
            }
        }
    }
}
