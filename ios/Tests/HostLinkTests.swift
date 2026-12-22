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

    @Test func aFailedDialKeepsItsReasonOnlyUntilTheLinkConnects() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .exit(stdout: "", status: 0) }
        defer { server.stop() }
        let link = link(server)
        keys.refusal = LinkError.timedOut("connect")
        link.start()
        #expect(link.dialing)
        #expect(await eventually { link.state == .unreachable && link.failure != nil })
        #expect(!link.dialing)

        keys.refusal = nil
        link.retry()
        #expect(link.dialing && link.failure != nil)
        #expect(await eventually { link.state == .connected })
        #expect(link.failure == nil && !link.dialing)
        link.suspend()
    }

    @Test func anAttemptTheBackoffStartsShowsAsDialingAndASuspendedOneDoesNot() async throws {
        let silent = try SilentListener()
        defer { silent.stop() }
        let link = link(port: silent.port, hostKey: NIOSSHPrivateKey(ed25519Key: .init()).publicKey)
        keys.refusal = LinkError.timedOut("connect")
        link.start()
        #expect(await eventually { !link.dialing && sleep.pending.contains(1) })

        keys.refusal = nil
        sleep.fire(1)
        #expect(await eventually { link.dialing })
        link.suspend()
        #expect(!link.dialing)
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

        #expect(await eventually { closes == [LinkFailure.words(LinkError.timedOut("open"))] })
        #expect(await eventually { link.state == .reconnecting && sleep.pending.contains(1) })
        sleep.fire(1)
        #expect(await eventually { link.state == .connected && server.seen.connections == 2 })
        link.suspend()
    }

    @Test(arguments: [("changed", HostLink.KeyUpgrade.changed, 2), ("current", .current, 1)])
    func aKeyUpgradeRedialsOnlyWhenTheHostChangedTheLine(answer: String, upgrade: HostLink.KeyUpgrade, connections: Int) async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { $0.contains("upgrade") ? .exit(stdout: answer + "\n", status: 0) : .silent }
        defer { server.stop() }
        let link = link(server)
        link.start()
        #expect(await eventually { link.state == .connected })

        #expect(await link.upgradeKey() == upgrade)
        #expect(link.state == (upgrade == .changed ? .reconnecting : .connected))

        #expect(await eventually { link.state == .connected && server.seen.connections == connections })
        await settle()
        #expect(server.seen.connections == connections)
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
