import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerActionsScratchTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private func newSession() async throws -> Session {
        try harness.session(await harness.actions.serve(ControlRequest(cmd: .sessionNew)))
    }

    private func scratch(_ session: Session, _ mode: String, command: String? = nil) -> ControlResponse {
        harness.actions.scratchSession(session.id.uuidString, window: nil, mode: mode, command: command)
    }

    @Test func aStaleExpectedScratchIsRefusedAndLeavesTheReplacementRunning() async throws {
        let session = try await newSession()
        _ = scratch(session, "on")
        let stale = try #require(session.scratchDaemon?.identity)
        _ = scratch(session, "on", command: "htop")
        let current = try #require(session.scratchDaemon?.identity)
        var args = ControlArgs(mode: "on", command: "top")
        args.opID = "replace"
        args.epoch = harness.actions.streams.catalogHub.epoch
        args.scratch = stale.uuidString

        let reply = await harness.actions.serve(ControlRequest(cmd: .sessionScratch, target: session.id.uuidString, args: args))

        #expect(!reply.ok)
        #expect(reply.error == "the session's scratch changed; take the catalog again")
        #expect(session.scratchDaemon?.identity == current)
        #expect(!harness.runner.kills.contains(ZmxSupport.scratchDaemonName(for: current)))
    }

    @Test func closingTheSessionEndsItsScratch() async throws {
        let session = try await newSession()
        _ = scratch(session, "on")
        let identity = try #require(session.scratchDaemon?.identity)

        #expect(harness.actions.closeSession(session.id.uuidString, window: nil).ok)

        #expect(harness.runner.kills.contains(ZmxSupport.scratchDaemonName(for: identity)))
        #expect(harness.runner.kills.contains(ZmxSupport.daemonName(for: session.paneIdentity)))
    }
}
