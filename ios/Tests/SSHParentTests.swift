import agtermCore
import Foundation
import NIOSSH
import Testing
@testable import agterm

@MainActor
struct SSHParentTests {
    let keys = FakeKeys()

    private func connect(_ server: TestSSHServer, check: HostCheck, sleep: ManualSleep = ManualSleep()) async throws -> SSHParent {
        try await SSHParent.connect(to: SSHTarget(host: "127.0.0.1", port: server.port, user: "me"), key: NIOSSHPrivateKey(p256Key: keys.key),
                                    check: check, deadline: 10, sleep: sleep.sleep)
    }

    private func command(_ line: String, pty: Bool = false) throws -> RemoteCommand {
        try #require(RemoteCommand(argv: ["ssh", pty ? "-tt" : "-T", "host", line]))
    }

    @Test func aPinnedHostConnectsAndRunsACommand() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .exit(stdout: "hello\n", status: 3) }
        defer { server.stop() }
        let parent = try await connect(server, check: .pinned(server.hostKey.publicKey))
        defer { parent.close() }

        let result = try await parent.run(try command("greet"))

        #expect(result.status == 3)
        #expect(result.stdout == "hello\n")
        #expect(parent.hostKey == server.hostKey.publicKey)
        #expect(server.seen.commands == ["greet"])
    }

    @Test func aChangedHostKeyIsRefusedBeforeThePhoneAuthenticates() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        let presented = HostKeyFingerprint.sha256(server.hostKey.publicKey)

        await #expect(throws: LinkError.hostKeyChanged(presented: presented)) {
            try await connect(server, check: .pinned(NIOSSHPrivateKey(ed25519Key: .init()).publicKey))
        }
        #expect(server.seen.authRequests == 0)
    }

    @Test func aHostBeingPairedMustPresentAKeyItsCodeLists() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        let presented = HostKeyFingerprint.sha256(server.hostKey.publicKey)

        await #expect(throws: LinkError.hostKeyNotInCode(presented: presented)) {
            try await connect(server, check: .fingerprints(["SHA256:mrqxmemH9fagdeT6pVMzakhZcCKSLodUU48BBpgiDFo"]))
        }
        #expect(server.seen.authRequests == 0)

        let parent = try await connect(server, check: .fingerprints(["SHA256:other", presented]))
        parent.close()
    }

    @Test func aRefusedPhoneKeyIsReportedAsRefused() async throws {
        let server = try TestSSHServer(accept: [])
        defer { server.stop() }

        await #expect(throws: LinkError.keyRefused) {
            try await connect(server, check: .pinned(server.hostKey.publicKey))
        }
        #expect(server.seen.authRequests >= 1)
    }

    @Test func theConnectDeadlineEndsAHostThatNeverSpeaks() async throws {
        let silent = try SilentListener()
        defer { silent.stop() }
        let sleep = ManualSleep()
        let dial = Task { [keys] in
            try await SSHParent.connect(to: SSHTarget(host: "127.0.0.1", port: silent.port, user: "me"), key: NIOSSHPrivateKey(p256Key: keys.key),
                                        check: .fingerprints([]), deadline: 10, sleep: sleep.sleep)
        }
        #expect(await eventually { sleep.pending == [10] })

        sleep.fire(10)

        await #expect(throws: LinkError.timedOut("connect")) { try await dial.value }
    }

    // a refused TCP connect left the handshake promise unfulfilled, which traps when its future is released
    @Test func aHostNothingListensOnFailsTheDialWithoutLeakingTheHandshake() async throws {
        let gone = try SilentListener()
        let port = gone.port
        gone.stop()

        for _ in 0..<3 {
            await #expect(throws: (any Error).self) {
                try await SSHParent.connect(to: SSHTarget(host: "127.0.0.1", port: port, user: "me"), key: NIOSSHPrivateKey(p256Key: keys.key),
                                            check: .fingerprints([]), deadline: 10, sleep: ManualSleep().sleep)
            }
        }
        try await Task.sleep(for: .milliseconds(100))
    }

    @Test func aRefusedPtyNeverStartsTheCommand() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], refusesPTY: true)
        defer { server.stop() }
        let parent = try await connect(server, check: .pinned(server.hostKey.publicKey))
        defer { parent.close() }

        await #expect(throws: LinkError.refused("pty")) { try await parent.run(try command("attach", pty: true)) }
        #expect(server.seen.commands.isEmpty)
    }

    @Test func aRefusedExecFailsItsCommand() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .refuseExec }
        defer { server.stop() }
        let parent = try await connect(server, check: .pinned(server.hostKey.publicKey))
        defer { parent.close() }

        await #expect(throws: LinkError.refused("exec")) { try await parent.run(try command("nope")) }
    }

    @Test func aClosedConnectionRefusesAChannelInsteadOfQueueingOnItsStoppedLoop() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        let parent = try await connect(server, check: .pinned(server.hostKey.publicKey))

        parent.close()

        await #expect(throws: LinkError.closed("the connection closed")) { try await parent.run(try command("late")) }
        #expect(server.seen.channelOpens == 0)
    }

    @Test(arguments: [true, false])
    func aRunCancelledBeforeItsCommandIsSentEndsAtOnceAndNeverSendsIt(holdingPTY: Bool) async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        let parent = try await connect(server, check: .pinned(server.hostKey.publicKey))
        defer { parent.close() }
        if holdingPTY { server.holdPTY() } else { server.holdOpens() }

        let run = Task { [command = try command("attach", pty: holdingPTY)] in try await parent.run(command) }
        #expect(await eventually { holdingPTY ? server.seen.ptyRequests == 1 : server.seen.channelOpens == 1 })
        run.cancel()
        _ = await run.result
        if holdingPTY { server.releasePTY() } else { server.releaseOpens() }

        #expect(await eventually { server.seen.channelCloses == 1 })
        #expect(server.seen.commands.isEmpty)
    }
}
