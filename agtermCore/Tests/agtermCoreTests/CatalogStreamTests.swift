import Foundation
import Testing
@testable import agtermCore

@MainActor
@Suite(.serialized)
final class CatalogStreamTests {
    private final class Host: CatalogStreamHost {
        var catalogStreams: [CatalogStream] = []
        var catalogHeartbeat: Task<Void, Never>?
        var catalogHelloDeadline: TimeInterval = 60
        var clock = Date(timeIntervalSince1970: 1000)
        var answer: CatalogSubscription?
        var hellos: [CatalogHello] = []
        var entries: [CatalogWindowEntry] = []
        var windowHubs: [UUID: CatalogHub] = [:]
        lazy var hub = CatalogHub(epoch: "e1", staleTimeout: 30, now: { [unowned self] in clock },
                                  source: { CatalogFixture.snapshot([]) })

        var catalogHubs: [CatalogHub] { [hub] + windowHubs.values }

        func catalogSubscription(for hello: CatalogHello) -> CatalogSubscription {
            hellos.append(hello)
            let window = hello.window.flatMap(UUID.init(uuidString:)).flatMap { windowHubs[$0] }
            return answer ?? .serve(window ?? hub, CatalogFixture.versions)
        }

        func catalogWindows(for hello: CatalogHello) -> CatalogWindowsSubscription {
            .serve(CatalogFixture.versions, entries)
        }

        func catalogNow() -> Date { clock }

        func window(_ name: String, snapshot: CatalogSnapshot? = nil) -> CatalogWindowEntry {
            let entry = CatalogWindowEntry(id: UUID(), name: name)
            let served = snapshot ?? CatalogFixture.snapshot([CatalogWorkspace(id: UUID(), name: name, sessions: [])])
            windowHubs[entry.id] = CatalogHub(epoch: name, staleTimeout: 30, now: { [unowned self] in clock }, source: { served })
            entries.append(entry)
            return entry
        }
    }

    private let host = Host()
    private var viewer: Int32 = -1

    deinit {
        if viewer >= 0 { close(viewer) }
    }

    private func adopt() throws {
        var fds: [Int32] = [-1, -1]
        try #require(socketpair(AF_UNIX, UnixSocket.streamType, 0, &fds) == 0)
        viewer = fds[1]
        var timeout = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(viewer, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(viewer, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
        host.adoptCatalogStream(descriptor: fds[0])
    }

    private func send(_ frame: CatalogFrame) throws {
        let line = try CatalogCodec.encode(frame)
        let sent = line.withUnsafeBytes { UnixSocket.write(viewer, $0.baseAddress!, line.count) }
        #expect(sent == line.count)
    }

    private func readFrame() async -> CatalogFrame? {
        let fd = viewer
        return await withCheckedContinuation { continuation in
            Thread {
                var bytes: [UInt8] = []
                var byte: UInt8 = 0
                while read(fd, &byte, 1) == 1 {
                    guard byte == UInt8(ascii: "\n") else {
                        bytes.append(byte)
                        continue
                    }
                    continuation.resume(returning: try? CatalogCodec.decode(Data(bytes)))
                    return
                }
                continuation.resume(returning: nil)
            }.start()
        }
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<3000 where !condition() { try? await Task.sleep(nanoseconds: 10_000_000) }
        return condition()
    }

    @Test func aHelloSubscribesTheViewerToTheHubItNames() async throws {
        try adopt()
        try send(.hello(CatalogHello(version: 1, window: "W1")))

        guard case .hello(let hello)? = await readFrame(), case .snapshot? = await readFrame() else {
            Issue.record("no opening")
            return
        }
        #expect(hello.epoch == "e1")
        #expect(hello.versions == CatalogFixture.versions)
        #expect(host.hellos.map(\.window) == ["W1"])
    }

    @Test func aRefusedHelloGetsTheReasonAndTheStreamCloses() async throws {
        host.answer = .refuse(reason: "window W1 is closed on box", final: false)
        try adopt()
        try send(.hello(CatalogHello(version: 1, window: "W1")))

        #expect(await readFrame() == .refused(reason: "window W1 is closed on box", final: false))
        #expect(await readFrame() == nil)
        #expect(await eventually { host.catalogStreams.isEmpty })
    }

    @Test func aStreamThatOpensWithoutHelloIsClosed() async throws {
        try adopt()
        try send(.ping)

        #expect(await readFrame() == nil)
        #expect(await eventually { host.catalogStreams.isEmpty })
    }

    @Test func aStreamThatSendsNoHelloIsClosedAtTheDeadline() async throws {
        host.catalogHelloDeadline = 0.2
        try adopt()

        #expect(await readFrame() == nil)
        #expect(host.hellos.isEmpty)
    }

    @Test func aViewerLeavingAPingUnansweredIsDroppedOnceItGoesStale() async throws {
        try adopt()
        try send(.hello(CatalogHello(version: 1)))
        _ = await readFrame()
        _ = await readFrame()

        host.beatCatalogStreams()
        #expect(await readFrame() == .ping)
        host.clock += 31
        host.beatCatalogStreams()

        #expect(await readFrame() == nil)
        #expect(await eventually { host.catalogStreams.isEmpty })
    }

    private func openWindows() async throws {
        try adopt()
        try send(.hello(CatalogHello(version: 1, activity: true, windows: true)))
        #expect(await readFrame() == .hello(CatalogHello(version: 1, versions: CatalogFixture.versions)))
        #expect(await readFrame() == .windows(host.entries))
    }

    private func ask(_ window: CatalogWindowEntry) async throws -> CatalogSnapshot? {
        try send(.window(window.id, .hello(CatalogHello(version: 1, activity: true))))
        guard case .window(window.id, .hello(let hello))? = await readFrame(), hello.epoch == window.name,
              case .window(window.id, .snapshot(let snapshot))? = await readFrame() else { return nil }
        return snapshot
    }

    @Test func anAllWindowsHelloGetsTheWindowListAndEachAskedWindowItsWrappedCatalog() async throws {
        let one = host.window("one"), two = host.window("two")
        try await openWindows()

        #expect(try await ask(two)?.workspaces.map(\.name) == ["two"])
        #expect(try await ask(one)?.workspaces.map(\.name) == ["one"])
        #expect(host.hellos.map(\.window) == [two.id.uuidString, one.id.uuidString])
        #expect(host.hellos.allSatisfy { $0.activity == true && $0.windows == nil })
    }

    @Test func askingForAWindowAgainServesItAfreshOnTheSameStream() async throws {
        let one = host.window("one")
        try await openWindows()
        _ = try await ask(one)

        #expect(try await ask(one) != nil)
        #expect(host.windowHubs[one.id]?.subscriberCount == 1)
        #expect(host.catalogStreams.count == 1)
    }

    @Test func aRefusedWindowIsRefusedInsideItsWrapperAndTheStreamStays() async throws {
        let one = host.window("one")
        host.answer = .refuse(reason: "window one is closed on box", final: false)
        try await openWindows()

        try send(.window(one.id, .hello(CatalogHello(version: 1))))
        #expect(await readFrame() == .window(one.id, .refused(reason: "window one is closed on box", final: false)))
        try send(.ping)
        #expect(await readFrame() == .ack)
    }

    @Test func aWindowLeavingTheListIsDroppedAndTheOthersStay() async throws {
        let one = host.window("one"), two = host.window("two")
        try await openWindows()
        _ = try await ask(one)
        _ = try await ask(two)

        host.catalogStreams.first?.windowsChanged([two])

        #expect(await readFrame() == .windows([two]))
        #expect(host.windowHubs[one.id]?.subscriberCount == 0)
        #expect(host.windowHubs[two.id]?.subscriberCount == 1)
    }

    @Test func anAllWindowsViewerLeavingItsPingUnansweredIsClosedWithNoWindowAsked() async throws {
        try await openWindows()

        host.beatCatalogStreams()
        #expect(await readFrame() == .ping)
        host.clock += 31
        host.beatCatalogStreams()

        #expect(await readFrame() == nil)
        #expect(await eventually { host.catalogStreams.isEmpty })
    }

    @Test func anAnsweredPingKeepsAnAllWindowsViewerWithNoWindowAsked() async throws {
        try await openWindows()

        host.beatCatalogStreams()
        #expect(await readFrame() == .ping)
        try send(.ack)
        try send(.ping)
        #expect(await readFrame() == .ack)
        host.clock += 31
        host.beatCatalogStreams()

        #expect(await readFrame() == .ping)
    }

    @Test func aWindowsPingIsAnsweredInsideItsWrapperAndKeepsItServed() async throws {
        let one = host.window("one")
        try await openWindows()
        _ = try await ask(one)

        host.beatCatalogStreams()
        #expect(await readFrame() == .window(one.id, .ping))
        #expect(await readFrame() == .ping)
        try send(.window(one.id, .ack))
        try send(.ack)
        try send(.ping)
        #expect(await readFrame() == .ack)
        host.clock += 31
        host.beatCatalogStreams()

        #expect(await readFrame() == .window(one.id, .ping))
    }

    @Test func aWindowLeftUnansweredPastTheStaleTimeoutClosesTheWholeStream() async throws {
        let one = host.window("one")
        try await openWindows()
        _ = try await ask(one)

        host.beatCatalogStreams()
        _ = await readFrame()
        _ = await readFrame()
        host.clock += 31
        host.beatCatalogStreams()

        #expect(await readFrame() == nil)
        #expect(await eventually { host.catalogStreams.isEmpty })
    }

    @Test func closingTheStreamReleasesEveryWindow() async throws {
        let one = host.window("one"), two = host.window("two")
        try await openWindows()
        _ = try await ask(one)
        _ = try await ask(two)

        close(viewer)
        viewer = -1

        #expect(await eventually { host.catalogStreams.isEmpty })
        #expect(host.windowHubs.values.allSatisfy { $0.subscriberCount == 0 })
    }

    @Test func aWindowSnapshotTheWrapperPushesPastTheCapGoesAsChunks() async throws {
        let full = try CatalogFixture.fullFrame()
        let one = host.window("e1", snapshot: full)
        try await openWindows()

        try send(.window(one.id, .hello(CatalogHello(version: 1))))
        _ = await readFrame()
        var chunks = CatalogChunks()
        var assembled: CatalogSnapshot?
        while assembled == nil, let frame = await readFrame() {
            switch frame {
            case .window(one.id, .chunk(let index, let data)): try chunks.add(index: index, data: data)
            case .window(one.id, .commit(let epoch, let rev, let count)): assembled = try chunks.commit(epoch: epoch, rev: rev, chunks: count)
            default: Issue.record("unexpected \(frame)")
            }
        }

        #expect(assembled?.workspaces == full.workspaces)
    }

    @Test func anAnsweredPingKeepsTheViewer() async throws {
        try adopt()
        try send(.hello(CatalogHello(version: 1)))
        _ = await readFrame()
        _ = await readFrame()

        host.beatCatalogStreams()
        #expect(await readFrame() == .ping)
        try send(.ack)
        try send(.ping)
        #expect(await readFrame() == .ack)
        host.clock += 31
        host.beatCatalogStreams()

        #expect(await readFrame() == .ping)
    }
}
