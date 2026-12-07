import agtermCore
import Foundation
import NIOSSH
import Testing
@testable import agterm

@MainActor
struct MacFeedTests {
    typealias Make = CatalogFixture
    let keys = FakeKeys()
    let sleep = ManualSleep()

    private final class Recorder {
        var whole: [(UUID, CatalogSnapshot)] = []
        var changed = 0
    }

    private func connected(_ server: TestSSHServer) async throws -> HostLink {
        let host = Host(name: "test", address: "127.0.0.1", port: server.port, user: "me",
                        hostKey: String(openSSHPublicKey: server.hostKey.publicKey))
        let link = HostLink(host: host, keys: keys, timing: LinkTiming(sleep: sleep.sleep))
        link.start()
        #expect(await eventually { link.state == .connected })
        return link
    }

    private func feed(_ link: HostLink, _ recorder: Recorder = Recorder()) -> MacFeed {
        MacFeed(host: "127.0.0.1", transport: link.transport(.catalog), sleep: sleep.sleep,
                events: .init(catalog: { window, snapshot, whole in
                    if whole { recorder.whole.append((window, snapshot)) } else { recorder.changed += 1 }
                }))
    }

    private func sent(_ server: TestSSHServer) -> [CatalogFrame] {
        String(decoding: server.seen.stdin, as: UTF8.self).split(separator: "\n").compactMap { try? CatalogCodec.decode(Data($0.utf8)) }
    }

    private func asks(_ server: TestSSHServer, _ window: CatalogWindowEntry) -> Int {
        sent(server).filter { frame in
            guard case .window(let id, .hello) = frame else { return false }
            return id == window.id
        }.count
    }

    private func list(_ server: TestSSHServer, _ windows: [CatalogWindowEntry]) {
        server.emit(Make.text([.hello(CatalogHello(version: CatalogCodec.version, versions: Make.versions)), .windows(windows)]))
    }

    private func answer(_ server: TestSSHServer, _ window: CatalogWindowEntry, _ snapshot: CatalogSnapshot) {
        server.emit(Make.text([.window(window.id, Make.hello()), .window(window.id, .snapshot(snapshot))]))
    }

    private func entry(_ name: String) -> CatalogWindowEntry { CatalogWindowEntry(id: UUID(), name: name) }

    private func snapshot(_ name: String) -> CatalogSnapshot { Make.snapshot([Make.workspace(name, [Make.session(name)])]) }

    @Test func theHelloAsksForEveryWindowAndTheListedWindowsAreAskedOneAtATime() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let one = entry("one"), two = entry("two")
        let first = snapshot("one")

        feed.open()
        #expect(await eventually { sent(server).first.map { if case .hello(let hello) = $0 { hello.windows == true } else { false } } == true })
        list(server, [one, two])
        #expect(await eventually { asks(server, one) == 1 })
        #expect(asks(server, two) == 0)
        answer(server, one, first)

        #expect(await eventually { feed.catalogs[one.id]?.fresh == true && asks(server, two) == 1 })
        #expect(feed.windows == [one, two])
        #expect(feed.catalogs[one.id]?.snapshot == first)
        link.suspend()
    }

    @Test func aManyWindowBootstrapAsksEachInTurnUntilEveryCatalogIsFresh() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let windows = (0..<12).map { entry("w\($0)") }
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })

        list(server, windows)
        for (index, window) in windows.enumerated() {
            #expect(await eventually { asks(server, window) == 1 })
            #expect(windows[(index + 1)...].allSatisfy { asks(server, $0) == 0 })
            answer(server, window, snapshot(window.name))
        }

        #expect(await eventually { windows.allSatisfy { feed.catalogs[$0.id]?.fresh == true } })
        link.suspend()
    }

    @Test func aRefreshTakesOnlyTheNewestAsksAnswer() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let recorder = Recorder()
        let feed = feed(link, recorder)
        let one = entry("one")
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })
        list(server, [one])
        #expect(await eventually { asks(server, one) == 1 })

        feed.refresh(one.id)
        #expect(await eventually { asks(server, one) == 2 })
        answer(server, one, snapshot("older"))
        server.emit(Make.text([.ping]))
        #expect(await eventually { sent(server).contains(.ack) })
        #expect(feed.catalogs[one.id]?.fresh == false)
        #expect(recorder.whole.isEmpty)
        answer(server, one, snapshot("newest"))

        #expect(await eventually { feed.catalogs[one.id]?.fresh == true })
        #expect(recorder.whole.map { $0.1.workspaces.map(\.name) } == [["newest"]])
        link.suspend()
    }

    @Test func aRefusedWindowIsMarkedAndTheNextWindowIsAsked() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let one = entry("one"), two = entry("two")
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })
        list(server, [one, two])
        #expect(await eventually { asks(server, one) == 1 })

        server.emit(Make.text([.window(one.id, .refused(reason: "window one is closed on box", final: false))]))

        #expect(await eventually { feed.catalogs[one.id]?.refusal == "window one is closed on box" && asks(server, two) == 1 })
        #expect(feed.catalogs[one.id]?.fresh == false)
        link.suspend()
    }

    @Test func aWindowWhoseCatalogCannotBeFollowedIsGivenUpAndTheOthersStillLoad() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let one = entry("one"), two = entry("two"), three = entry("three")
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })
        list(server, [one, two, three])
        #expect(await eventually { asks(server, one) == 1 })
        answer(server, one, snapshot("one"))

        for attempt in 1...(MacFeed.rereads + 1) {
            #expect(await eventually { asks(server, two) == attempt })
            #expect(asks(server, three) == 0)
            server.emit(Make.text([.window(two.id, Make.hello()), .window(two.id, .commit(epoch: "e1", rev: 1, chunks: 1))]))
        }

        #expect(await eventually { asks(server, three) == 1 })
        #expect(feed.catalogs[two.id]?.refusal == "127.0.0.1 sent two's sessions in a form this iPhone cannot read")
        #expect(feed.catalogs[one.id]?.fresh == true)
        #expect(server.streamsOpened == 1)
        server.emit(Make.text([.window(two.id, .ping)]))
        #expect(await eventually { sent(server).contains(.window(two.id, .ack)) })
        link.suspend()
    }

    @Test func aWindowRefusedAsClosedWhileStillListedIsAskedAgainAfterTheBackoff() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let one = entry("one")
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })
        list(server, [one])
        #expect(await eventually { asks(server, one) == 1 })

        server.emit(Make.text([.window(one.id, .refused(reason: "window one is closed on box", final: false))]))
        #expect(await eventually { sleep.pending.contains(RemoteRetryBackoff.delay(afterFailures: 1)) })
        sleep.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        #expect(await eventually { asks(server, one) == 2 })
        answer(server, one, snapshot("one"))

        #expect(await eventually { feed.catalogs[one.id]?.fresh == true })
        #expect(feed.catalogs[one.id]?.refusal == nil)
        link.suspend()
    }

    @Test func aClosedWindowsRetryDoesNothingOnceARefreshBroughtItBack() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let one = entry("one")
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })
        list(server, [one])
        #expect(await eventually { asks(server, one) == 1 })
        server.emit(Make.text([.window(one.id, .refused(reason: "window one is closed on box", final: false))]))
        #expect(await eventually { sleep.pending.contains(RemoteRetryBackoff.delay(afterFailures: 1)) })

        feed.refresh(one.id)
        #expect(await eventually { asks(server, one) == 2 })
        answer(server, one, snapshot("one"))
        #expect(await eventually { feed.catalogs[one.id]?.fresh == true })
        sleep.fire(RemoteRetryBackoff.delay(afterFailures: 1))
        server.emit(Make.text([.ping]))

        #expect(await eventually { sent(server).contains(.ack) })
        #expect(asks(server, one) == 2)
        #expect(feed.catalogs[one.id]?.fresh == true)
        link.suspend()
    }

    @Test func aWindowLeavingTheListDropsItsCatalogAndANewOneIsAsked() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let one = entry("one"), three = entry("three")
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })
        list(server, [one])
        #expect(await eventually { asks(server, one) == 1 })
        answer(server, one, snapshot("one"))
        #expect(await eventually { feed.catalogs[one.id]?.fresh == true })

        server.emit(Make.text([.windows([three])]))

        #expect(await eventually { feed.catalogs[one.id] == nil && asks(server, three) == 1 })
        #expect(feed.windows == [three])
        link.suspend()
    }

    @Test func pingsAreAnsweredOnTheStreamAndInsideTheirWindow() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let one = entry("one")
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })
        list(server, [one])
        #expect(await eventually { asks(server, one) == 1 })
        answer(server, one, snapshot("one"))
        #expect(await eventually { feed.catalogs[one.id]?.fresh == true })

        server.emit(Make.text([.ping, .window(one.id, .ping)]))

        #expect(await eventually { sent(server).contains(.ack) && sent(server).contains(.window(one.id, .ack)) })
        link.suspend()
    }

    @Test func aFinalRefusalStopsTheFeedUntilConnectedAgain() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })

        server.emit(Make.text([.refused(reason: "box does not run Live sessions", final: true)]))
        #expect(await eventually { feed.refusal == "box does not run Live sessions" })
        #expect(!sleep.pending.contains(RemoteRetryBackoff.delay(afterFailures: 1)))
        feed.connected()

        #expect(feed.refusal == nil)
        #expect(await eventually { server.streamsOpened == 2 })
        link.suspend()
    }

    @Test func anEndedStreamKeepsItsCatalogsStaleAndAsksAgainAfterTheBackoff() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let feed = feed(link)
        let one = entry("one")
        feed.open()
        #expect(await eventually { server.streamsOpened == 1 })
        list(server, [one])
        #expect(await eventually { asks(server, one) == 1 })
        answer(server, one, snapshot("one"))
        #expect(await eventually { feed.catalogs[one.id]?.fresh == true })

        server.endStreams()
        #expect(await eventually { feed.catalogs[one.id]?.fresh == false && sleep.pending.contains(RemoteRetryBackoff.delay(afterFailures: 1)) })
        #expect(feed.catalogs[one.id]?.snapshot != nil)
        #expect(feed.windows == [one])
        sleep.fire(RemoteRetryBackoff.delay(afterFailures: 1))

        #expect(await eventually { server.streamsOpened == 2 })
        list(server, [one])
        #expect(await eventually { asks(server, one) == 2 })
        link.suspend()
    }
}
