import agtermCore
import Foundation
import NIOSSH
import Testing
@testable import agterm

@MainActor
struct StreamLinkTests {
    let keys = FakeKeys()

    private final class Recorder {
        var lines: [String] = []
        var closes: [String] = []
        var released = 0
    }

    private func parent(_ server: TestSSHServer) async throws -> SSHParent {
        try await SSHParent.connect(to: SSHTarget(host: "127.0.0.1", port: server.port, user: "me"), key: NIOSSHPrivateKey(p256Key: keys.key),
                                    check: .pinned(server.hostKey.publicKey), deadline: 10, sleep: ManualSleep().sleep)
    }

    private func link(_ recorder: Recorder) -> StreamLink {
        StreamLink(onLine: { recorder.lines.append(String(decoding: $0, as: UTF8.self)) },
                   onClose: { recorder.closes.append($0) }, release: { recorder.released += 1 })
    }

    @Test func linesSentBeforeTheCommandStartsGoOutInOrderAndALastLineWithoutNewlineArrivesBeforeTheClose() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let parent = try await parent(server)
        defer { parent.close() }
        let recorder = Recorder()
        let link = link(recorder)

        link.send(Data("hello\n".utf8))
        link.send(Data("again\n".utf8))
        link.attach(try await parent.openChild(command: "subscribe", pty: false, events: link.events, gate: link.gate))
        #expect(await eventually { server.seen.stdin == Data("hello\nagain\n".utf8) })

        server.emit("one\ntwo\nlast")
        #expect(await eventually { recorder.lines == ["one", "two"] })
        server.endStreams()

        #expect(await eventually { recorder.closes == ["closed"] })
        #expect(recorder.lines == ["one", "two", "last"])
        #expect(recorder.released == 1)
    }
}
