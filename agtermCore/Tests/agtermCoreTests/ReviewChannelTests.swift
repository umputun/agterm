import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ReviewChannelTests {
    private final class Host: PageServeHost {
        var pageServeStreams: [UUID: PageServeStream] = [:]
        var pendingPageClaims: [String: PendingPageClaim] = [:]

        func claimRemotePage(token: String) -> (page: UUID, served: PageServeClaim)? { nil }
        func remotePagePlace(_ page: UUID) -> (session: UUID, pane: OverlayPane?, window: UUID?)? { nil }
        func endRemotePage(_ page: UUID) {}
        func dispatchPageBridge(_ request: ControlRequest) async -> ControlResponse? { nil }
        nonisolated static func pageMimeType(_ path: String) -> String { "" }
        func endReview(_ id: UUID, _ outcome: ReviewOutcome) -> ReviewFailure? { ReviewRegistry.shared.end(id, outcome, by: .user) }
    }

    private final class Wire: PageServeTransport {
        private let owner: ControlStreamOwner

        init(_ descriptor: Int32) { owner = ControlStreamOwner(descriptor: descriptor, limits: PageServeStream.limits) }

        func start(onLine: @escaping @MainActor (Data) -> Void, onClose: @escaping @MainActor () -> Void) {
            owner.start(onLine: { line in
                let line = Data(line)
                DispatchQueue.main.async { MainActor.assumeIsolated { onLine(line) } }
            }, onClose: { DispatchQueue.main.async { MainActor.assumeIsolated { onClose() } } })
        }

        func send(_ line: Data) -> Bool { owner.send(line) }
        func lineHandled() {}
        func close() { owner.shutdown() }
    }

    private let host = Host()
    private let registry = ReviewRegistry.shared
    private let review = Review(title: "plan", path: "/tmp/plan.txt", kind: .document)
    private let second = ReviewAnchor(lines: ReviewLines(2, 2))
    private let page = UUID()

    private func open() throws {
        let text = "one\ntwo\nthree\n"
        try registry.create(ReviewSource(review: review, text: text, content: .document(text, blocks: false)),
                            place: ReviewPlace(session: UUID(), pane: nil))
    }

    private func connect() async throws -> ReviewReplica {
        var ends: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, UnixSocket.streamType, 0, &ends) == 0)
        host.pageServeStreams[page] = PageServeStream.adopt(descriptor: ends[0], page: page, source: review.page, attachment: nil, host: host)
        let client = PageServeClient()
        let replica = ReviewReplica(client)
        client.start(Wire(ends[1]))
        try await replica.load()
        return replica
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    private var saved: [String] { registry.entry(review.id)?.draft.notes.map(\.text) ?? [] }

    @Test func aCommandsEditNeverDropsWhatIsBeingTyped() async throws {
        try open()
        let screen = try await connect()
        #expect(screen.source?.text == "one\ntwo\nthree\n")
        _ = registry.apply(.note(ReviewAnchor(), "from a script"), to: review.id)
        #expect(screen.apply(.note(second, "ty")) == nil)
        #expect(screen.apply(.note(second, "typed")) == nil)
        #expect(screen.current?.draft.note(at: second) == "typed")
        try await until { saved == ["from a script", "typed"] }
        try await until { screen.current?.draft == registry.entry(review.id)?.draft }
        registry.discard(review.id)
    }

    @Test func aScreenThatLostThePageWritesNothing() async throws {
        try open()
        let old = try await connect()
        let retired = try #require(host.pageServeStreams[page])
        let new = try await connect()
        #expect(old.apply(.note(second, "late")) == nil)
        try await until { old.problem != nil }
        #expect(saved.isEmpty)
        #expect(new.apply(.note(second, "current")) == nil)
        try await until { saved == ["current"] }
        retired.shutdown()
        registry.discard(review.id)
    }

    @Test func aFlushTakesTheOpenEditorAndHoldsInputUntilItsOwnResume() async throws {
        try open()
        let screen = try await connect(), stream = try #require(host.pageServeStreams[page])
        screen.saveScreen = { [weak screen, second] in screen?.apply(.note(second, "half a sent"))?.message }
        #expect(await stream.answer(within: .seconds(3)) == .saved)
        #expect(saved == ["half a sent"])
        #expect(screen.apply(.note(second, "more")) != nil)
        _ = registry.apply(.note(ReviewAnchor(), "from a script"), to: review.id)
        try await until { screen.current?.draft.notes.count == 2 }
        stream.send(.resume(UUID()))
        stream.send(.refresh)
        #expect(screen.pause != nil)
        stream.resume()
        try await until { screen.pause == nil }
        #expect(await screen.answer(within: .seconds(3)) == .saved)
        #expect(screen.apply(.note(second, "typed as the window closes")) != nil)
        screen.resume()
        #expect(screen.apply(.note(second, "kept open")) == nil)
        registry.discard(review.id)
    }

    @Test func textTypedAsThePageGoesStillArrives() async throws {
        try open()
        let screen = try await connect()
        screen.saveScreen = { [weak screen, second] in screen?.apply(.note(second, "last words"))?.message }
        let stream = try #require(host.pageServeStreams[page])
        host.pageServeStreams[page] = nil
        stream.drain()
        #expect(!registry.readyToMove(review.id))
        screen.finish()
        try await until { !registry.isDraining(review.id) }
        stream.takeReview(id: 99, data: try JSONEncoder().encode(ReviewRequest.edit(.note(second, "after the end"), revision: registry.version(review.id)?.revision ?? 0)))
        #expect(saved == ["last words"])
        #expect(!registry.takeLoss(review.id))
        registry.discard(review.id)
    }

    @Test func aSubmitIsConfirmedBeforeItsChannelCloses() async throws {
        try open()
        let screen = try await connect()
        #expect(screen.apply(.note(second, "typed")) == nil)
        #expect(await screen.submit() == nil)
        #expect(registry.answer(review.id)?.notes.map(\.text) == ["typed"])
    }

    @Test func aSubmitNeverSendsAnAnswerTheUserHasNotSeen() async throws {
        try open()
        let screen = try await connect()
        #expect(screen.apply(.note(second, "typed")) == nil)
        _ = registry.apply(.note(ReviewAnchor(), "from a script"), to: review.id)
        let first = Task { await screen.submit() }
        for _ in 0..<1000 where screen.pause == nil { await Task.yield() }
        #expect(screen.apply(.note(second, "typed after Submit")) != nil)
        #expect(await first.value != nil)
        #expect(saved.sorted() == ["from a script", "typed"])
        #expect(await screen.submit() == nil)
    }

    @Test func anEditCutOffByALostConnectionIsNeverCalledSaved() async throws {
        try open()
        let screen = try await connect(), stream = try #require(host.pageServeStreams[page])
        #expect(screen.apply(.note(second, "cut off")) == nil)
        stream.shutdown()
        #expect(await screen.answer(within: .seconds(3)) == .lost)
        #expect(saved.isEmpty)
        #expect(await screen.submit() != nil)
        registry.discard(review.id)
    }

    @Test func anotherHostsReviewIsCancelledByItsIDAlone() {
        #expect(ControlRequest(cmd: .reviewCancel).remoteReview(review.id)?.operands == [review.id.uuidString])
    }

    @Test func aCommandsSubmitTakesWhatIsBeingTyped() async throws {
        try open()
        let screen = try await connect()
        screen.saveScreen = { [weak screen, second] in screen?.apply(.note(second, "just typed"))?.message }
        #expect(await registry.submit(review.id) { registry.end(review.id, .submitted, by: .control) } == nil)
        #expect(registry.answer(review.id)?.notes.map(\.text) == ["just typed"])
    }

    @Test func aSubmitWhoseScreenIsLostLeavesTheReviewOpen() async throws {
        try open()
        _ = try await connect()
        let stream = try #require(host.pageServeStreams[page])
        Task { stream.shutdown() }
        #expect(await registry.submit(review.id) { registry.end(review.id, .submitted, by: .control) } != nil)
        #expect(registry.entry(review.id) != nil)
        #expect(registry.takeLoss(review.id))
        registry.discard(review.id)
    }

    @Test func aScreenWhoseTextIsNotOnTheDiskKeepsItsReview() async throws {
        final class Screen: ReviewScreen {
            var name = "test"
            var resumed = 0
            func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) { done(.unsaved) }
            func resume() { resumed += 1 }
        }
        try open()
        let screen = Screen()
        registry.setScreen(screen, of: review.id)
        #expect(await registry.submit(review.id) { registry.end(review.id, .submitted, by: .control) } != nil)
        #expect(!registry.readyToMove(review.id))
        #expect(screen.resumed == 2)
        #expect(registry.entry(review.id) != nil)
        registry.discard(review.id)
    }
}
