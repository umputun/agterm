import XCTest
@testable import agterm
import agtermCore

@MainActor
final class RemotePageChannelTests: XCTestCase {
    private var launcher: FakePageLauncher!
    private var channels: [RemotePageChannel] = []

    override func setUp() async throws {
        try await super.setUp()
        launcher = FakePageLauncher(files: [
            "/docs/index.html": ("text/html", Data("<p>index</p>".utf8)),
            "/docs/big.bin": ("application/octet-stream", Data((0..<300 * 1024).map { UInt8($0 % 251) })),
        ])
    }

    override func tearDown() async throws {
        for channel in channels { channel.close("test over") }
        channels.removeAll()
        launcher.closeAll()
        try await super.tearDown()
    }

    private func channel() -> RemotePageChannel {
        let channel = RemotePageChannel()
        channels.append(channel)
        channel.start(["ssh", "-T", "origin", "page-serve", "tok"], launcher: launcher)
        return channel
    }

    private var origin: FakePageOrigin { launcher.origins[0] }

    private func read(_ resource: HtmlPageResource) async throws -> Data {
        var data = Data()
        for try await chunk in resource.chunks { data.append(chunk) }
        return data
    }

    private func untilOrigin(_ condition: ([PageServeFrame]) -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !condition(origin.received) {
            guard Date() < deadline else { return XCTFail("the origin never received the expected frames: \(origin.received)") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func resources(_ frames: [PageServeFrame]) -> [Int] {
        frames.compactMap { if case .resource(let id, _) = $0 { id } else { nil } }
    }

    private final class Outcome {
        var entered = false
        var done = false
        var error: Error?
    }

    private func untilEntered(_ outcomes: Outcome...) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !outcomes.allSatisfy(\.entered) {
            guard Date() < deadline else { return XCTFail("a call never reached the channel") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    // regression: a catalog row's channel starts once its pooled master is up, and the page's first load came earlier
    func testRequestsMadeBeforeStartWaitForIt() async throws {
        let channel = RemotePageChannel()
        channels.append(channel)
        let fetched = Outcome()
        let fetch = Task { () -> Data in
            defer { fetched.done = true }
            fetched.entered = true
            return try await read(channel.fetch("/docs/index.html", current: { true }))
        }
        let bridged = Outcome()
        let bridge = Task { () -> String in
            defer { bridged.done = true }
            bridged.entered = true
            return try await channel.bridge(Data(#"{"cmd":"tree"}"#.utf8))
        }
        try await untilEntered(fetched, bridged)
        XCTAssertFalse(fetched.done)
        XCTAssertFalse(bridged.done)

        channel.start(["ssh", "-T", "origin", "page-serve", "tok"], launcher: launcher)

        let data = try await fetch.value
        XCTAssertEqual(data, Data("<p>index</p>".utf8))
        let reply = try await bridge.value
        XCTAssertEqual(reply, #"{"ok":true,"result":{}}"#)
        XCTAssertEqual(resources(origin.received).count, 1)
    }

    func testClosingFailsPendingHeadAndBridgeCalls() async throws {
        launcher.held = ["/docs/held.bin"]
        launcher.reply = nil
        let channel = channel()
        let fetch = Task { _ = try await channel.fetch("/docs/held.bin", current: { true }) }
        let bridge = Task { _ = try await channel.bridge(Data(#"{"cmd":"tree"}"#.utf8)) }
        try await untilOrigin { frames in frames.count == 2 }

        channel.close("test")

        for task in [fetch, bridge] {
            do {
                try await task.value
                XCTFail("a pending call must fail when the channel closes")
            } catch {
                XCTAssertEqual(error as? RemotePageChannel.Failure, .closed)
            }
        }
    }
}

extension RemotePageChannel.Failure: Equatable {
    public static func == (lhs: Self, rhs: Self) -> Bool {
        switch (lhs, rhs) {
        case (.closed, .closed): return true
        case (.tooLarge, .tooLarge): return true
        case (.refused(let left), .refused(let right)): return left == right
        default: return false
        }
    }
}
