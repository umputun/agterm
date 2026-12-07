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

    @Test func theHelloAsksForActivityOnTheWindowAndASnapshotMakesTheFeedFresh() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let window = UUID()
        let recorder = Recorder()
        let feed = feed(link, window: window, recorder)
        let snapshot = Make.snapshot([Make.workspace("w", [Make.session("one", status: .blocked)])])

        feed.open()
        #expect(await eventually { stdin(server).contains(#""activity":true"#) && stdin(server).contains(window.uuidString) })
        server.emit(Make.text([Make.hello(), .snapshot(snapshot)]))

        #expect(await eventually { feed.fresh })
        #expect(feed.snapshot == snapshot)
        #expect(recorder.snapshots == 1)
        link.suspend()
    }

    @Test func anEndedStreamKeepsItsSnapshotStaleAndOpensAgainAfterTheBackoff() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let snapshot = Make.snapshot([Make.workspace("w", [Make.session("one")])])
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })
        server.emit(Make.text([Make.hello(), .snapshot(snapshot)]))
        #expect(await eventually { feed.fresh })

        server.endStreams()
        #expect(await eventually { !feed.fresh && sleep.pending.contains(RemoteRetryBackoff.delay(afterFailures: 1)) })
        #expect(feed.snapshot == snapshot)
        sleep.fire(RemoteRetryBackoff.delay(afterFailures: 1))

        #expect(await eventually { server.seen.commands.count == 2 })
        link.suspend()
    }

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
        link.suspend()
    }

    @Test func anUnreadableLineSubscribesAgainOnlyAfterTheBackoffAndKeepsTheSnapshot() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let snapshot = Make.snapshot([Make.workspace("w", [Make.session("one")])])
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })
        server.emit(Make.text([Make.hello(), .snapshot(snapshot)]))
        #expect(await eventually { feed.fresh })

        server.emit("not json\n")

        #expect(await eventually { !feed.fresh && sleep.pending.contains(RemoteRetryBackoff.delay(afterFailures: 1)) })
        #expect(server.seen.commands.count == 1)
        #expect(feed.snapshot == snapshot)
        sleep.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        #expect(await eventually { server.seen.commands.count == 2 })
        link.suspend()
    }

    @Test func aPingIsAnswered() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })

        server.emit(Make.text([.ping]))

        #expect(await eventually { stdin(server).contains(String(decoding: Make.line(.ack), as: UTF8.self)) })
        feed.close()
        link.suspend()
    }

    @Test func aWindowRefusedAsClosedIsReportedAndNotOpenedAgain() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let recorder = Recorder()
        let feed = feed(link, window: UUID(), recorder)
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })

        server.emit(Make.text([.refused(reason: "the window closed", final: false)]))

        #expect(await eventually { recorder.closedWindows == 1 })
        #expect(feed.refusal == nil)
        #expect(!sleep.pending.contains(RemoteRetryBackoff.delay(afterFailures: 1)))
        link.suspend()
    }

    @Test func aFinalRefusalStopsRetryingUntilTheFeedIsConnectedAgain() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })

        server.emit(Make.text([.refused(reason: "not served", final: true)]))
        #expect(await eventually { feed.refusal == "not served" })
        feed.open()
        #expect(server.seen.commands.count == 1)
        #expect(!sleep.pending.contains(RemoteRetryBackoff.delay(afterFailures: 1)))

        feed.connected()

        #expect(feed.refusal == nil)
        #expect(await eventually { server.streamsOpened == 2 })
        link.suspend()
    }
}
