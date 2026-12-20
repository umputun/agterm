import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct InsertCommandsTests {
    private func run(_ socket: String) throws {
        try Insert.parse(["--window", "W1", "--page", UUID().uuidString, "hello", "--socket", socket, "--json"]).run()
    }

    private func served(_ line: Data?) throws {
        let server = line.map { StubServer(line: $0) } ?? StubServer()
        try server.start()
        defer { server.stop() }
        try run(server.path)
    }

    @Test func aRefusalExitsOne() throws {
        let refusal = try JSONEncoder().encode(ControlResponse(ok: false, error: "field does not have focus"))
        #expect(throws: ExitCode.failure) { try served(refusal) }
    }

    @Test func anUnconfirmedInsertExitsTwo() throws {
        #expect(throws: ExitCode(2)) { try served(try JSONEncoder().encode(InsertOutcome.unconfirmedResponse)) }
    }

    @Test func aReplyLostAfterTheRequestWasWrittenExitsTwo() throws {
        #expect(throws: ExitCode(2)) { try served(nil) }
    }

    @Test func aSocketNobodyServesExitsOne() throws {
        let missing = NSTemporaryDirectory() + "agterm-none-\(UUID().uuidString.prefix(8)).sock"
        #expect { try run(missing) } throws: { ($0 as? SocketClientError)?.bodyWritten == false }
    }
}
