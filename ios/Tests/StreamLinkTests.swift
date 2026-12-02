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

    @Test func aStoppedLinkCallsNothingBackAndOpensNoChannel() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let parent = try await parent(server)
        defer { parent.close() }
        let recorder = Recorder()
        let link = link(recorder)

        link.stop()
        await #expect(throws: CancellationError.self) {
            try await parent.openChild(command: "subscribe", pty: false, events: link.events, gate: link.gate)
        }

        link.stop()
        #expect(server.seen.channelOpens == 0)
        #expect(recorder.lines.isEmpty)
        #expect(recorder.closes.isEmpty)
        #expect(recorder.released == 1)
    }

    @Test(arguments: [true, false])
    func aLinkStoppedBeforeItsCommandIsSentNeverSendsIt(holdingPTY: Bool) async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let parent = try await parent(server)
        defer { parent.close() }
        let link = link(Recorder())
        if holdingPTY { server.holdPTY() } else { server.holdOpens() }

        let opening = Task { try await parent.openChild(command: "attach", pty: holdingPTY, events: link.events, gate: link.gate) }
        #expect(await eventually { holdingPTY ? server.seen.ptyRequests == 1 : server.seen.channelOpens == 1 })
        link.stop()
        if !holdingPTY {
            await #expect(throws: CancellationError.self) { try await opening.value }
        }
        if holdingPTY { server.releasePTY() } else { server.releaseOpens() }

        _ = await opening.result
        #expect(await eventually { server.seen.channelCloses == 1 })
        #expect(server.seen.commands.isEmpty)
    }

    @Test func aRefusedPtyClosesTheLinkWithTheReason() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], refusesPTY: true) { _ in .stream }
        defer { server.stop() }
        let parent = try await parent(server)
        defer { parent.close() }
        let recorder = Recorder()
        let link = link(recorder)

        link.attach(try await parent.openChild(command: "attach", pty: true, events: link.events, gate: link.gate))

        #expect(await eventually { recorder.closes == ["the host refused the pty request"] })
        #expect(server.seen.commands.isEmpty)
        #expect(recorder.released == 1)
    }

    @Test func stderrNeverReachesTheLineStream() async {
        let recorder = Recorder()
        let link = link(recorder)

        #expect(link.events.output(Data("noise\n".utf8), true))

        link.events.closed(0)
        #expect(await eventually { recorder.closes == ["exit 0"] })
        #expect(recorder.lines.isEmpty)
    }

    @Test func aLineLongerThanAFrameClosesTheStreamWithoutDeliveringIt() async {
        let (stream, continuation) = AsyncStream<ChildEvent>.makeStream()
        let framer = LineFramer(maxLine: 8, continuation: continuation)

        #expect(framer.feed(Data("short\n".utf8)))
        #expect(!framer.feed(Data("much too long".utf8)))
        #expect(!framer.feed(Data("more\n".utf8)))

        #expect(await Self.collect(stream) == ["line short", "closed the host sent more than the phone could take"])
    }

    @Test func moreLinesWaitingThanTheMainActorTookCloseTheStream() async {
        let (stream, continuation) = AsyncStream<ChildEvent>.makeStream()
        let framer = LineFramer(continuation: continuation)
        let burst = Data(String(repeating: "x\n", count: LineFramer.maxPending).utf8)

        #expect(framer.feed(burst))
        #expect(!framer.feed(Data("x\n".utf8)))

        let events = await Self.collect(stream)
        #expect(events.count == LineFramer.maxPending + 1)
        #expect(events.last == "closed the host sent more than the phone could take")
    }

    private static func collect(_ stream: AsyncStream<ChildEvent>) async -> [String] {
        var events: [String] = []
        for await event in stream {
            switch event {
            case .started: events.append("started")
            case .line(let line): events.append("line " + String(decoding: line, as: UTF8.self))
            case .closed(let reason): events.append("closed " + reason)
            }
        }
        return events
    }
}
