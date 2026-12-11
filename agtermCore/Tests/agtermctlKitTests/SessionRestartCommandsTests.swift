import ArgumentParser
import Testing
import agtermCore
@testable import agtermctlKit

struct SessionRestartCommandsTests {
    private func request(_ argv: [String]) throws -> ControlRequest {
        let parsed = try Agtermctl.parseAsRoot(argv)
        guard let command = parsed as? any RequestCommand else {
            throw SocketClientError("parsed \(argv) is not a RequestCommand")
        }
        return try command.makeRequest()
    }

    @Test(arguments: ["-x" as String?, nil])
    func anAttachedRestartParsesOnItsOrigin(command: String?) throws {
        let forward = AttachedForward.restart(session: "s1", paneID: "tok", command: command)

        let parsed = try request(forward.originArgv)

        #expect(parsed == ControlRequest(cmd: .sessionRestart, target: "s1", args: ControlArgs(command: command, paneID: "tok")))
        #expect(parsed.cmd == forward.command)
    }
}
