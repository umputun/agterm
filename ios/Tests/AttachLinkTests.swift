import agtermCore
import Foundation
import NIOCore
import NIOEmbedded
import NIOSSH
import Testing
@testable import agterm

@MainActor
struct AttachLinkTests {
    let keys = FakeKeys()
    let sleep = ManualSleep()

    private final class Recorder {
        var started = 0
        var output = Data()
        var chunks = 0
        var ends: [AttachEnd] = []
    }

    private func connected(_ server: TestSSHServer) async throws -> HostLink {
        let host = Host(name: "test", address: "127.0.0.1", port: server.port, user: "me",
                        hostKey: String(openSSHPublicKey: server.hostKey.publicKey))
        let link = HostLink(host: host, keys: keys, timing: LinkTiming(sleep: sleep.sleep))
        link.start()
        #expect(await eventually { link.state == .connected })
        return link
    }

    private func busy(_ seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {}
    }

    private func argv() throws -> [String] {
        let endpoint = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/tmp/zmx")
        return try RemoteSession.attachCommand(host: "127.0.0.1", endpoint: endpoint, daemon: ZmxSupport.daemonName(for: UUID()),
                                               lead: ZmxLeadAttachment(claim: true))
    }

    private func attach(_ link: HostLink, grid: PtyGrid = PtyGrid(cols: 50, rows: 20), _ recorder: Recorder) throws -> AttachLink {
        link.attach(try argv(), grid: grid, onStart: { recorder.started += 1 },
                           onOutput: { data in
                               recorder.output.append(data)
                               recorder.chunks += 1
                           },
                           onEnd: { recorder.ends.append($0) })
    }

    @Test func thePtyRequestCarriesTheGridAndAResizeGoesOnTheSameChannel() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let recorder = Recorder()
        let attach = try attach(link, recorder)
        #expect(await eventually { recorder.started == 1 })

        attach.resize(PtyGrid(cols: 50, rows: 20))
        attach.resize(PtyGrid(cols: 60, rows: 25))

        #expect(await eventually { server.seen.resizes == ["60x25"] })
        #expect(server.seen.grids == ["50x20"])
        #expect(server.seen.channelOpens == 1)
        #expect(server.seen.commands.first?.contains("ZMX_MANAGED_CLAIM=1") == true)
    }

    @Test func outputArrivesInOrderWithItsBytesIntactAcrossChunks() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let recorder = Recorder()
        _ = try attach(link, recorder)
        #expect(await eventually { server.streamsOpened == 1 })
        let bytes = Data("日本\u{1b}]2;zmx-role;n:leader:1\u{7}\r\n".utf8)

        for index in bytes.indices { server.emit(bytes.subdata(in: index..<index + 1)) }

        #expect(await eventually { recorder.output == bytes })
    }

    @Test func aBurstPastTheBufferWaitsAtTheChannelWindowAndArrivesWhole() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let recorder = Recorder()
        _ = try attach(link, recorder)
        #expect(await eventually { server.streamsOpened == 1 })
        let chunk = Data(repeating: 0x61, count: 64 << 10)

        for _ in 0..<48 { server.emit(chunk) }
        // a busy main actor lets the burst pile up past the mark, so reading stops and must resume with no new input
        busy(1)

        #expect(await eventually(20) { recorder.output.count == 48 * chunk.count })
        #expect(recorder.ends.isEmpty)
    }

    @Test func theLastBytesOfABurstArriveBeforeTheExit() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let recorder = Recorder()
        var outputAtEnd = -1
        _ = link.attach(try argv(), grid: PtyGrid(cols: 50, rows: 20), onStart: {}, onOutput: { recorder.output.append($0) },
                        onEnd: { end in
                            outputAtEnd = recorder.output.count
                            recorder.ends.append(end)
                        })
        #expect(await eventually { server.streamsOpened == 1 })
        let chunk = Data(repeating: 0x62, count: 64 << 10)

        for _ in 0..<40 { server.emit(chunk) }
        server.emit("tail")
        server.exitStreams(status: 0)

        #expect(await eventually(20) { recorder.ends == [.exit(0)] })
        #expect(outputAtEnd == 40 * chunk.count + 4)
    }

    @Test func aRefusedPtyEndsAsRefused() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey], refusesPTY: true) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let recorder = Recorder()

        _ = try attach(link, recorder)

        #expect(await eventually { recorder.ends.count == 1 })
        guard case .refused = recorder.ends.first else {
            Issue.record("expected a refused end, got \(recorder.ends)")
            return
        }
    }

    @Test(arguments: [0, 1, 255])
    func anExitReportsItsStatus(status: Int) async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let recorder = Recorder()
        _ = try attach(link, recorder)
        #expect(await eventually { server.streamsOpened == 1 })

        server.exitStreams(status: status)

        #expect(await eventually { recorder.ends == [.exit(Int32(status))] })
    }

    @Test func aLostConnectionEndsTheAttachWithNoStatus() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let recorder = Recorder()
        _ = try attach(link, recorder)
        #expect(await eventually { server.streamsOpened == 1 })

        server.dropConnections()

        #expect(await eventually { recorder.ends.count == 1 })
        guard case .lost = recorder.ends.first else {
            Issue.record("expected a lost end, got \(recorder.ends)")
            return
        }
    }

    @Test func theAttachSlotIsOneAndAClosedAttachFreesItAndCallsNothingBack() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        let link = try await connected(server)
        let first = Recorder()
        let second = Recorder()
        let attach = try attach(link, first)
        _ = try self.attach(link, second)
        #expect(await eventually { second.ends.count == 1 })
        #expect(await eventually { server.streamsOpened == 1 })

        attach.close()
        server.emit("late")
        let third = Recorder()
        _ = try self.attach(link, third)

        #expect(await eventually { third.started == 1 })
        #expect(first.output.isEmpty)
        #expect(first.ends.isEmpty)
    }

    @Test func aReplyToAQueryInTheFirstOutputWaitsForTheChannelToAttach() async throws {
        var link: AttachLink?
        var started = 0
        link = AttachLink(grid: PtyGrid(cols: 50, rows: 20), onStart: { started += 1 },
                          onOutput: { _ in link?.send(Data("\u{1b}[?62c".utf8)) }, onEnd: { _ in }, release: {})
        let events = try #require(link).events
        events.started()
        _ = events.output(Data("\u{1b}[c".utf8), false)
        for _ in 0..<50 { await Task.yield() }
        #expect(started == 0)

        let channel = EmbeddedChannel()
        link?.attach(channel)

        let reply = try #require(try channel.readOutbound(as: ByteBuffer.self))
        #expect(String(buffer: reply) == "\u{1b}[?62c")
        #expect(started == 1)
    }

    @Test func inputGoesOnlyAfterTheCommandStarted() async throws {
        let server = try TestSSHServer(accept: [keys.publicKey]) { _ in .stream }
        defer { server.stop() }
        server.holdPTY()
        let link = try await connected(server)
        let recorder = Recorder()
        let attach = try attach(link, recorder)
        #expect(await eventually { server.seen.ptyRequests == 1 })

        attach.send(Data("early".utf8))
        server.releasePTY()
        #expect(await eventually { recorder.started == 1 })
        attach.send(Data("x\r".utf8))

        #expect(await eventually { server.seen.stdin == Data("x\r".utf8) })
    }
}
