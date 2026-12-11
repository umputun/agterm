import Foundation
import Testing
@testable import AgtermServerKit
import agtermCore

@MainActor
struct ServerCatalogTests {
    private let harness: ServerHarness

    init() throws { harness = try ServerHarness() }

    private var hub: CatalogHub { harness.actions.streams.catalogHub }

    private final class Sink: CatalogSink {
        var frames: [CatalogFrame] = []

        func offer(_ frame: CatalogFrame) -> Bool {
            frames.append(frame)
            return true
        }

        func close(_: CatalogHub.CloseReason) {}

        var changes: [CatalogChange] {
            frames.compactMap { frame in
                guard case .delta(_, _, let change) = frame else { return nil }
                return change
            }
        }
    }

    private func subscribe() throws -> Sink {
        let sink = Sink()
        try hub.subscribe(hello: CatalogHello(version: 1), sink: sink, versions: harness.actions.catalogVersions)
        return sink
    }

    private func serve(_ cmd: Command, target: String? = nil, args: ControlArgs? = nil) async -> ControlResponse {
        await harness.actions.serve(ControlRequest(cmd: cmd, target: target, args: args))
    }

    private func newSession() async throws -> Session {
        try harness.session(await serve(.sessionNew))
    }

    @Test func aLostDaemonPublishesTheSessionEndedWithItsPaneGone() async throws {
        let session = try await newSession()
        let observer = PaneObserver(store: harness.store, panes: harness.panes, cwd: { _ in nil })
        observer.onApplied = { [hub] in hub.refresh() }
        let sink = try subscribe()

        observer.apply([], listedAt: Date().addingTimeInterval(1))

        #expect(session.ended)
        #expect(sink.changes.map(\.kind) == ["pane.removed", "session.changed"])
        guard case .sessionChanged(let fields)? = sink.changes.last else { Issue.record("no session change"); return }
        #expect(fields.lifecycle == .ended)
    }

    @Test func aStreamOverTheSocketGetsTheSnapshotThenADelta() async throws {
        var fds: [Int32] = [-1, -1]
        #expect(socketpair(AF_UNIX, UnixSocket.streamType, 0, &fds) == 0)
        defer { close(fds[1]) }
        harness.actions.streams.adoptCatalogStream(descriptor: fds[0])
        let viewer = fds[1]
        var timeout = timeval(tv_sec: 60, tv_usec: 0)
        setsockopt(viewer, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        try sendNoSignal(viewer, try CatalogCodec.encode(.hello(CatalogHello(version: 1))))

        let opening = await offPool { [Self.readFrame(viewer), Self.readFrame(viewer)] }
        _ = try await newSession()
        let delta = await offPool { Self.readFrame(viewer) }

        guard case .hello(let hello)? = opening[0], case .snapshot(let snapshot)? = opening[1] else {
            Issue.record("unexpected opening \(opening)")
            return
        }
        #expect(hello.epoch == hub.epoch)
        #expect(hello.versions == harness.actions.catalogVersions)
        #expect(snapshot.epoch == hub.epoch)
        guard case .delta(let epoch, let rev, .sessionAdded)? = delta else {
            Issue.record("unexpected delta \(String(describing: delta))")
            return
        }
        #expect(epoch == hub.epoch)
        #expect(rev == snapshot.rev + 1)
    }

    private nonisolated static func readFrame(_ fd: Int32) -> CatalogFrame? {
        var bytes: [UInt8] = []
        var byte: UInt8 = 0
        while read(fd, &byte, 1) == 1 {
            guard byte == UInt8(ascii: "\n") else {
                bytes.append(byte)
                continue
            }
            return try? CatalogCodec.decode(Data(bytes))
        }
        return nil
    }
}
