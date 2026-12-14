import ArgumentParser
import agtermCore

struct Remote: ParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Hosts listed in remotes.conf.",
        subcommands: [List.self]
    )

    struct List: RequestCommand {
        static let configuration = CommandConfiguration(
            abstract: "List the remotes.conf entries in file order, marking the one that is this Mac.",
            discussion: "An entry is this Mac when its destination, as ssh resolves it, reaches this Mac's own sshd. "
                + "The File-menu host pickers leave that entry out."
        )
        @OptionGroup var options: BasicOptions

        func makeRequest() throws -> ControlRequest { ControlRequest(cmd: .remoteList) }
    }
}
