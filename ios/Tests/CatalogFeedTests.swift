import agtermCore
import Foundation
import NIOSSH
import Testing
@testable import agterm

@MainActor
struct CatalogFeedTests {
    typealias Make = CatalogFixture
    let keys = FakeKeys()
    let sleep = ManualSleep()

    private final class Recorder {
        var closedWindows = 0
        var snapshots = 0
    }

    private func connected(_ server: TestSSHServer) async throws -> HostLink {
        let host = Host(name: "test", address: "127.0.0.1", port: server.port, user: "me",
                        hostKey: String(openSSHPublicKey: server.hostKey.publicKey))
        let link = HostLink(host: host, keys: keys, timing: LinkTiming(sleep: sleep.sleep))
        link.start()
        #expect(await eventually { link.state == .connected })
        return link
    }

    private func feed(_ link: HostLink, window: UUID? = nil, _ recorder: Recorder = Recorder()) -> CatalogFeed {
        CatalogFeed(window: window, host: "127.0.0.1", transport: link.transport(.catalog), sleep: sleep.sleep,
                    events: .init(windowClosed: { recorder.closedWindows += 1 }, snapshot: { _ in recorder.snapshots += 1 }))
    }

    private func stdin(_ server: TestSSHServer) -> String { String(decoding: server.seen.stdin, as: UTF8.self) }

    @Test func aStreamSilentPastTheLimitIsOpenedAgain() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        feed.open()
        #expect(await eventually { server.seen.commands.count == 1 && sleep.pending.contains(CatalogFeed.silenceLimit) })

        sleep.fire(CatalogFeed.silenceLimit)

        #expect(await eventually { server.seen.commands.count == 2 })
        #expect(await eventually { server.seen.channelCloses == 1 })
        #expect(feed.dropped == CatalogFeed.silent)
        link.suspend()
    }

    @Test func anEndedStreamKeepsItsReasonUntilASnapshotArrives() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })

        server.endStreams()

        #expect(await eventually { feed.dropped == "closed" })
        let backoff = RemoteRetryBackoff.delay(afterFailures: 1)
        #expect(await eventually { sleep.pending.contains(backoff) })
        sleep.fire(backoff)
        #expect(await eventually { server.streamsOpened == 2 })
        #expect(feed.dropped == "closed")
        server.emit(Make.text([Make.hello(), .snapshot(Make.snapshot([Make.workspace("w", [Make.session("s")])]))]))
        #expect(await eventually { feed.fresh && feed.dropped == nil })
        link.suspend()
    }
}
