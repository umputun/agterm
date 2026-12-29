import Foundation
import Testing
import WebKit
@testable import agterm
@testable import agtermCore

/// ReviewOrigin keeps one review in this process and serves it over a socket pair as a host does over ssh.
@MainActor
final class ReviewOrigin: PageServeHost {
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

    var pageServeStreams: [UUID: PageServeStream] = [:]
    var pendingPageClaims: [String: PendingPageClaim] = [:]
    let source: ReviewSource
    private let page = UUID()

    init(_ request: ReviewOpenRequest) throws {
        source = try ReviewSource.read(request)
        try ReviewRegistry.shared.create(source, place: ReviewPlace(session: UUID(), pane: nil))
    }

    var pageHost: PageHost {
        PageHost(channel: { [self] _ in
            var ends: [Int32] = [0, 0]
            precondition(socketpair(AF_UNIX, UnixSocket.streamType, 0, &ends) == 0)
            pageServeStreams[page] = PageServeStream.adopt(descriptor: ends[0], page: page, source: source.review.page, attachment: nil, host: self)
            return Wire(ends[1])
        }, forward: { _, _ in nil }, upgradeKey: { .current })
    }

    var draft: ReviewDraft? { ReviewRegistry.shared.entry(source.review.id)?.draft }

    func claimRemotePage(token _: String) -> (page: UUID, served: PageServeClaim)? { nil }
    func remotePagePlace(_: UUID) -> (session: UUID, pane: OverlayPane?, window: UUID?)? { nil }
    func endRemotePage(_: UUID) {}
    func dispatchPageBridge(_: ControlRequest) async -> ControlResponse? { nil }
    nonisolated static func pageMimeType(_: String) -> String { "" }
}

@MainActor
struct ReviewPageBridgeTests {
    private func open(_ text: String, cards: String) async throws -> (ReviewOrigin, PaneSessionTests.Harness, WKWebView) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("plan.txt"), notes = folder.appendingPathComponent("cards.json")
        try text.write(to: file, atomically: true, encoding: .utf8)
        try cards.write(to: notes, atomically: true, encoding: .utf8)
        let origin = try ReviewOrigin(ReviewOpenRequest(kind: .document, file: file.path, path: file.path, cards: notes.path))
        let harness = PaneSessionTests.Harness(pageHost: origin.pageHost)
        await harness.typing()
        harness.page(try #require(AppStore.presentationSource(origin.source.review.page)))
        let page = try #require(harness.pane.pages.pages.first)
        #expect(await eventually { page.overlay.loadState == .loaded })
        return (origin, harness, try #require(page.view?.webView))
    }

    private func run(_ script: String, in web: WKWebView) async throws -> Any? {
        try await web.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: ReviewPageBridge.world)
    }

    private func appears(_ selector: String, in web: WKWebView) async throws {
        for _ in 0..<200 {
            if try await run("return !!document.querySelector('\(selector)')", in: web) as? Bool == true { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("no \(selector)")
    }

    @Test func whatTheAppHasNotHeardYetStillReachesTheHostAfterALeave() async throws {
        let (origin, harness, web) = try await open("one\ntwo\n", cards: #"""
            [{"kind": "question", "lines": "1", "text": "which?", "multi": true, "options": [{"label": "a"}, {"label": "b"}]}]
            """#)
        defer { ReviewRegistry.shared.discard(origin.source.review.id) }
        try await appears(".choice", in: web)
        _ = try await run("document.querySelectorAll('.row')[1].click()", in: web)
        try await appears(".editor textarea", in: web)

        _ = try await run("document.querySelector('.editor textarea').value = 'typed last'", in: web)
        await harness.pane.close()
        await harness.pane.left()

        #expect(harness.pane.pages.pages.isEmpty)
        #expect(origin.draft?.notes.map(\.text) == ["typed last"])
    }

    @Test func goingBackToTheFilesTakesTheLastTextOrStays() async throws {
        let (origin, harness, web) = try await open("one\ntwo\n", cards: #"[{"kind": "remark", "lines": "1", "text": "hm"}]"#)
        defer { ReviewRegistry.shared.discard(origin.source.review.id) }
        let bridge = try #require(harness.pane.pages.pages.first?.view?.reviewPage)
        try await appears(".row", in: web)
        _ = try await run("document.querySelectorAll('.row')[1].click()", in: web)
        try await appears(".editor textarea", in: web)
        _ = try await run("document.querySelector('.editor textarea').value = 'typed last'", in: web)
        _ = try await run("window.kept = agtermReview.last; agtermReview.last = () => { throw new Error('busy') }", in: web)
        #expect(await !bridge.leaveFile())
        try await appears(".editor textarea", in: web)

        _ = try await run("agtermReview.last = window.kept", in: web)
        #expect(await bridge.leaveFile())
        #expect(await eventually { origin.draft?.notes.map(\.text) == ["typed last"] })
    }

    // a slow file left behind took the page from the one opened after it, whose notes then went on the wrong text
    @Test func theLastFileAskedForIsTheOneOnThePage() async throws {
        let (origin, harness, web) = try await open("one\n", cards: #"[{"kind": "remark", "lines": "1", "text": "hm"}]"#)
        defer { ReviewRegistry.shared.discard(origin.source.review.id) }
        let bridge = try #require(harness.pane.pages.pages.first?.view?.reviewPage)
        try await appears(".row", in: web)
        var marked: [String] = []
        @MainActor func show(_ name: String, _ text: String) async -> Bool {
            let source = ReviewSource(review: origin.source.review, text: text, content: .document(text, blocks: false))
            return await bridge.show(source, ReviewPageFile(path: name, hasText: true), shown: { marked.append(name) })
        }
        _ = try await run("window.load = agtermReview.load; agtermReview.load = async it => { await new Promise(done => setTimeout(done, 50)); return window.load(it) }", in: web)
        let slow = Task { await show("slow.txt", String(repeating: "slow\n", count: 20000)) }
        await Task.yield()
        #expect(await show("quick.txt", "quick\n"))
        _ = await slow.value
        #expect(marked.last == "quick.txt")
        #expect(try await run("return document.querySelectorAll('.row').length", in: web) as? Int == 1)
    }

    @Test func aPageThatNeverGaveItsLastTextIsNotCalledSaved() async throws {
        let (origin, harness, web) = try await open("one\ntwo\n", cards: #"[{"kind": "remark", "lines": "1", "text": "hm"}]"#)
        let id = origin.source.review.id
        defer { ReviewRegistry.shared.discard(id) }
        try await appears(".row", in: web)
        _ = try await run("agtermReview.last = () => { throw new Error('busy') }", in: web)
        await harness.pane.close()
        await harness.pane.left()
        #expect(await eventually { ReviewRegistry.shared.takeLoss(id) })
    }

    @Test func picksMadeWhileOneIsBeingSavedAllArrive() async throws {
        let (origin, harness, web) = try await open("one\ntwo\n", cards: #"""
            [{"kind": "question", "lines": "1", "text": "which?", "multi": true,
              "options": [{"label": "a"}, {"label": "b"}, {"label": "c"}]}]
            """#)
        defer { ReviewRegistry.shared.discard(origin.source.review.id) }
        try await appears(".choice", in: web)
        _ = try await run("document.querySelectorAll('.choice').forEach((el, i) => { if (i < 3) el.click() })", in: web)
        await harness.pane.close()
        await harness.pane.left()
        #expect(origin.draft?.replies["A1"]?.picks.sorted() == ["a", "b", "c"])
    }
}
