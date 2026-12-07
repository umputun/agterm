import agtermCore
import Foundation
import NIOSSH
import Testing
@testable import agterm

@MainActor
struct HostLinkTests {
    let keys = FakeKeys()
    let sleep = ManualSleep()

    private func link(port: Int, hostKey: NIOSSHPublicKey) -> HostLink {
        let host = Host(name: "test", address: "127.0.0.1", port: port, user: "me", hostKey: String(openSSHPublicKey: hostKey))
        return HostLink(host: host, keys: keys, timing: LinkTiming(connect: 10, open: 10, run: 15, sleep: sleep.sleep))
    }

    private func link(_ server: TestSSHServer) -> HostLink {
        link(port: server.port, hostKey: server.hostKey.publicKey)
    }

    private static func argv(_ command: String) -> [String] { ["ssh", "-T", "host", command] }

    @Test func aLostConnectionIsDialedAgainAfterTheBackoff() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        let link = link(server)

        link.start()
        #expect(await eventually { link.state == .connected })
        server.dropConnections()
        #expect(await eventually { link.state == .reconnecting && sleep.pending.contains(1) })
        sleep.fire(1)

        #expect(await eventually { link.state == .connected })
        #expect(server.seen.connections == 2)
        link.suspend()
    }

    @Test func aChangedHostKeyStopsWithoutDialingAgain() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        let other = NIOSSHPrivateKey(ed25519Key: .init()).publicKey
        let link = link(port: server.port, hostKey: other)

        link.start()

        let presented = HostKeyFingerprint.sha256(server.hostKey.publicKey)
        #expect(await eventually { link.state == .stopped(.hostKeyChanged(presented: presented)) })
        #expect(await eventually { sleep.pending.isEmpty })
        link.retry()
        #expect(link.state == .stopped(.hostKeyChanged(presented: presented)))
        #expect(server.seen.connections == 1)
    }

    @Test func aRefusedKeyStopsUntilRetry() async throws {
        let server = try TestSSHServer(accept: [])
        defer { server.stop() }
        let link = link(server)

        link.start()
        #expect(await eventually { link.state == .stopped(.keyRefused) })
        #expect(await eventually { sleep.pending.isEmpty })
        server.accept([keys.publicKey])
        link.retry()

        #expect(await eventually { link.state == .connected })
        link.suspend()
    }

    @Test func aDeclinedFaceIDStopsUntilTheAppComesBack() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        let link = link(server)
        keys.declines = true

        link.start()
        #expect(await eventually { link.state == .stopped(.presenceNeeded) })
        #expect(server.seen.connections == 0)
        keys.declines = false
        link.start()

        #expect(await eventually { link.state == .connected })
        #expect(keys.asked == 2)
        link.suspend()
    }

    @Test func backgroundingEndsAnAttemptInFlightAndSchedulesNothing() async throws {
        let silent = try SilentListener()
        defer { silent.stop() }
        let link = link(port: silent.port, hostKey: NIOSSHPrivateKey(ed25519Key: .init()).publicKey)

        link.start()
        #expect(await eventually { sleep.pending == [10] })
        link.suspend()

        #expect(link.state == .idle)
        #expect(await eventually { sleep.pending.isEmpty })
    }

    @Test func theCloseOfAReplacedConnectionLeavesTheNewOneInUse() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .exit(stdout: "ok", status: 0) }
        defer { server.stop() }
        let link = link(server)
        link.start()
        #expect(await eventually { link.state == .connected })

        link.suspend()
        link.start()
        #expect(await eventually { link.state == .connected && server.seen.connections == 2 })

        let result = await link.run(Self.argv("check"))
        #expect(result.status == 0)
        #expect(result.stdout == "ok")
        #expect(link.state == .connected)
        link.suspend()
    }

    @Test func anOpenThatNeverAnswersDropsTheConnectionAndDialsAgain() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .silent }
        defer { server.stop() }
        let link = link(server)
        link.start()
        #expect(await eventually { link.state == .connected })
        var closes: [String] = []

        _ = link.transport(.catalog).open(Self.argv("subscribe"), onLine: { _ in }, onClose: { closes.append($0) })
        #expect(await eventually { sleep.pending.contains(10) })
        sleep.fire(10)

        #expect(await eventually { closes == [String(describing: LinkError.timedOut("open"))] })
        #expect(await eventually { link.state == .reconnecting && sleep.pending.contains(1) })
        sleep.fire(1)
        #expect(await eventually { link.state == .connected && server.seen.connections == 2 })
        link.suspend()
    }

    @Test func aStreamPastItsShareIsRefusedAndTheConnectionStays() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = link(server)
        link.start()
        #expect(await eventually { link.state == .connected })
        var closes: [String] = []

        let first = link.transport(.presentation).open(Self.argv("present"), onLine: { _ in }, onClose: { closes.append($0) })
        _ = link.transport(.presentation).open(Self.argv("present"), onLine: { _ in }, onClose: { closes.append($0) })

        #expect(await eventually { closes == [String(describing: LinkError.channelLimit(.presentation))] })
        #expect(link.state == .connected)
        first.stop()
        link.suspend()
    }

    @Test func aRunHandsItsInputToTheCommand() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .exit(stdout: #"{"push":true}"#, status: 0) }
        defer { server.stop() }
        let link = link(server)
        link.start()
        #expect(await eventually { link.state == .connected })

        let result = await link.run(Self.argv("file"), deadline: 15, stdin: Data("registration".utf8))

        #expect(result.status == 0 && result.stdout == #"{"push":true}"#)
        #expect(await eventually { String(decoding: server.seen.stdin, as: UTF8.self) == "registration" })
        link.suspend()
    }

    @Test func aRunPastItsDeadlineReturnsNoOutput() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .silent }
        defer { server.stop() }
        let link = link(server)
        link.start()
        #expect(await eventually { link.state == .connected })

        let run = Task { await link.run(Self.argv("hang")) }
        #expect(await eventually { sleep.pending.contains(15) })
        sleep.fire(15)

        let result = await run.value
        #expect(result.status == -1)
        #expect(result.stdout.isEmpty)
        link.suspend()
    }

    @Test func aRunWhoseChannelNeverOpensEndsAtItsDeadlineAndALateOpenSendsNothing() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey])
        defer { server.stop() }
        let link = link(server)
        link.start()
        #expect(await eventually { link.state == .connected })
        server.holdOpens()

        let run = Task { await link.run(Self.argv("late")) }
        #expect(await eventually { server.seen.channelOpens == 1 && sleep.pending.contains(15) })
        sleep.fire(15)
        #expect(await run.value.status == -1)
        server.releaseOpens()

        #expect(await eventually { server.seen.channelCloses == 1 })
        #expect(server.seen.commands.isEmpty)
        link.suspend()
    }

    @Test func aRunCancelledWhileQueuedIsNeverSent() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { $0 == "hold" ? .silent : .exit(stdout: "", status: 0) }
        defer { server.stop() }
        let link = link(server)
        link.start()
        #expect(await eventually { link.state == .connected })
        let holds = [Task { await link.run(Self.argv("hold")) }, Task { await link.run(Self.argv("hold")) }]
        #expect(await eventually { server.seen.commands == ["hold", "hold"] })

        let queued = Task { await link.run(Self.argv("stale")) }
        await Task.yield()
        queued.cancel()
        #expect(await queued.value.status == -1)
        sleep.fire(15)
        for hold in holds { _ = await hold.value }

        #expect(await link.run(Self.argv("after")).status == 0)
        #expect(server.seen.commands == ["hold", "hold", "after"])
        link.suspend()
    }
}
