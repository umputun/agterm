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
}
