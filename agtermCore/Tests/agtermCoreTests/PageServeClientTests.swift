import Foundation
import Testing
@testable import agtermCore

@MainActor
struct PageServeClientTests {
    final class Transport: PageServeTransport {
        var sent: [PageServeFrame] = []
        var handled = 0
        var closed = false
        private var onLine: (@MainActor (Data) -> Void)?

        func start(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor () -> Void) { self.onLine = onLine }

        func send(_ line: Data) -> Bool {
            sent.append(try! PageServeCodec.decode(line.dropLast()))
            return true
        }

        func lineHandled() { handled += 1 }

        func close() { closed = true }

        func deliver(_ frame: PageServeFrame) { onLine?(try! PageServeCodec.encode(frame).dropLast()) }

        var resourceIDs: [Int] { sent.compactMap { if case .resource(let id, _) = $0 { id } else { nil } } }
        var bridgeIDs: [Int] { sent.compactMap { if case .bridge(let id, _) = $0 { id } else { nil } } }
    }

    final class Flag {
        var value = true
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<1000 where !condition() { await Task.yield() }
        try #require(condition())
    }

    private func read(_ resource: HtmlPageResource) async throws -> Data {
        var data = Data()
        for try await chunk in resource.chunks { data.append(chunk) }
        return data
    }

    @Test func requestsMadeBeforeStartWaitForIt() async throws {
        let client = PageServeClient(), transport = Transport()
        let fetch = Task { try await read(client.fetch("/docs/index.html", current: { true })) }
        let bridge = Task { try await client.bridge(Data(#"{"cmd":"tree"}"#.utf8)) }
        for _ in 0..<20 { await Task.yield() }
        #expect(transport.sent.isEmpty)

        client.start(transport)
        try await until { transport.resourceIDs.count == 1 && transport.bridgeIDs.count == 1 }
        let id = transport.resourceIDs[0]
        transport.deliver(.head(id: id, mimeType: "text/html"))
        transport.deliver(.chunk(id: id, data: Data("<p>index</p>".utf8)))
        transport.deliver(.end(id: id))
        transport.deliver(.reply(id: transport.bridgeIDs[0], response: #"{"ok":true}"#))

        #expect(try await fetch.value == Data("<p>index</p>".utf8))
        #expect(try await bridge.value == #"{"ok":true}"#)
    }

    @Test func aChunkHoldsItsLineUntilThePagePullsIt() async throws {
        let client = PageServeClient(), transport = Transport()
        client.start(transport)
        let fetch = Task { try await client.fetch("/big.bin", current: { true }) }
        try await until { transport.resourceIDs.count == 1 }
        let id = transport.resourceIDs[0]
        transport.deliver(.head(id: id, mimeType: "application/octet-stream"))
        var chunks = try await fetch.value.chunks.makeAsyncIterator()

        transport.deliver(.chunk(id: id, data: Data([1])))
        transport.deliver(.chunk(id: id, data: Data([2])))
        transport.deliver(.end(id: id))
        #expect(transport.handled == 2)

        #expect(try await chunks.next() == Data([1]))
        #expect(transport.handled == 3)
        #expect(try await chunks.next() == Data([2]))
        #expect(try await chunks.next() == nil)
        #expect(transport.handled == 4)
    }

    @Test func aChunkForALoadThePageLeftIsDroppedAndCancelled() async throws {
        let client = PageServeClient(), transport = Transport(), current = Flag()
        client.start(transport)
        let fetch = Task { try await client.fetch("/big.bin", current: { current.value }) }
        try await until { transport.resourceIDs.count == 1 }
        let id = transport.resourceIDs[0]
        transport.deliver(.head(id: id, mimeType: "application/octet-stream"))
        let resource = try await fetch.value

        current.value = false
        transport.deliver(.chunk(id: id, data: Data([1])))

        #expect(transport.handled == 2)
        #expect(transport.sent.contains(.cancel(id: id)))
        await #expect(throws: CancellationError.self) { _ = try await read(resource) }
    }

    @Test func aBridgeRequestTakesOneAnswer() async throws {
        let client = PageServeClient(), transport = Transport()
        client.start(transport)
        let bridge = Task { try await client.bridge(Data(#"{"cmd":"tree"}"#.utf8)) }
        try await until { transport.bridgeIDs.count == 1 }
        let id = transport.bridgeIDs[0]

        transport.deliver(.reply(id: id, response: "first"))
        transport.deliver(.reply(id: id, response: "second"))
        transport.deliver(.failure(id: id, error: "late"))

        #expect(try await bridge.value == "first")
        #expect(transport.handled == 3)
        #expect(!client.closed)
    }

    @Test func closingFailsEveryWaiter() async throws {
        let client = PageServeClient(), transport = Transport()
        let early = Task { _ = try await client.bridge(Data("{}".utf8)) }
        for _ in 0..<20 { await Task.yield() }
        client.start(transport)
        let fetch = Task { _ = try await client.fetch("/held.bin", current: { true }) }
        let queued = (0..<PageServeStream.bridgeLimit).map { _ in Task { _ = try await client.bridge(Data("{}".utf8)) } }
        try await until { transport.resourceIDs.count == 1 && transport.bridgeIDs.count == PageServeStream.bridgeLimit }

        client.close("test")

        for task in [early, fetch] + queued {
            await #expect(throws: PageServeClient.Failure.closed) { try await task.value }
        }
        #expect(transport.closed)
    }
}
