import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct SessionCompanionsCommandsTests {
    private func request(_ argv: [String]) throws -> ControlRequest {
        let parsed = try Agtermctl.parseAsRoot(argv)
        guard let command = parsed as? any RequestCommand else {
            throw SocketClientError("parsed \(argv) is not a RequestCommand")
        }
        return try command.makeRequest()
    }

    @Test func theOriginArgvParsesAsAPlainSessionNewOnTheOrigin() throws {
        let create = RemoteSessionCreate(host: "mac", cwd: "-srv", command: "-x make run")

        let mac = try request(create.arguments(origin: .mac(window: "6f1c"), workspaceName: "-ops"))
        let server = try request(create.arguments(origin: .server, workspaceName: "dev"))

        #expect(mac == ControlRequest(cmd: .sessionNew, args: ControlArgs(
            cwd: "-srv", workspaceName: "-ops", createWorkspace: true, noSelect: true, command: "-x make run", window: "6f1c")))
        #expect(server.cmd == .sessionNew)
        #expect(server.args?.window == nil)
    }
}
