import ArgumentParser
import Testing
import agtermCore
@testable import agtermctlKit

struct SessionMetadataCommandsTests {
    private func request(_ argv: [String]) throws -> ControlRequest {
        let parsed = try Agtermctl.parseAsRoot(argv)
        guard let command = parsed as? any RequestCommand else {
            throw SocketClientError("parsed \(argv) is not a RequestCommand")
        }
        return try command.makeRequest()
    }

    @Test(arguments: [(ControlRestoreOverride.pin("-x --resume"), "set", "-x --resume" as String?), (.pinNone, "none", nil), (.unpin, "clear", nil)])
    func anAttachedRestoreParsesOnItsOrigin(pin: ControlRestoreOverride, mode: String, command: String?) throws {
        let forward = AttachedForward.restore(session: "s1", paneID: "tok", pin: pin)

        let parsed = try request(forward.originArgv)

        #expect(parsed == ControlRequest(cmd: .sessionRestore, target: "s1", args: ControlArgs(mode: mode, command: command, paneID: "tok")))
        #expect(parsed.cmd == forward.command)
    }
}
