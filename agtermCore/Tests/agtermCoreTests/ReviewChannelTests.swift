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
        func closeReview(_ id: UUID, _ exit: ReviewExit) -> ReviewFailure? {
            if exit == .later || exit == .close { return nil }
            return ReviewRegistry.shared.end(id, exit == .submit ? .submitted : .cancelled, by: .user)
        }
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
        let replica = try attach()
        try await replica.load()
        return replica
    }

    private func attach() throws -> ReviewReplica { try attach(review.page).replica }

    private func attach(_ source: HtmlSource) throws -> (replica: ReviewReplica, client: PageServeClient) {
        var ends: [Int32] = [0, 0]
        try #require(socketpair(AF_UNIX, UnixSocket.streamType, 0, &ends) == 0)
        host.pageServeStreams[page] = PageServeStream.adopt(descriptor: ends[0], page: page, source: source, attachment: nil, host: host)
        let client = PageServeClient()
        let replica = ReviewReplica(client)
        client.start(Wire(ends[1]))
        return (replica, client)
    }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<400 where !condition() { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    private var saved: [String] { registry.entry(review.id)?.draft.notes.map(\.text) ?? [] }

    @Test func aReviewHeldHereIsCancelledWithoutItsText() async throws {
        try open()
        let replica = try attach()
        let kept = try #require(await ShownReview.notes(of: review.id, replica: replica))
        #expect(kept.review.id == review.id && replica.source == nil)
        #expect(await replica.exit(.cancel) == nil)
        #expect(registry.entry(review.id) == nil)
    }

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

        // a command replaced the text after the editor had saved it, and Save wrote nothing
        let model = ReviewModel(review, in: LocalReview(review.id))
        #expect(model.open(.note(second)))
        model.typed("typed more")
        #expect(model.store())
        _ = registry.apply(.note(second, "a script's"), to: review.id)
        try await until { model.draft.note(at: second) == "a script's" }
        #expect(model.save())
        #expect(saved == ["from a script", "typed more"])

        // the editor's old text came back over the script's when the review went to another screen
        #expect(model.open(.note(second)))
        model.typed("typed again\n")
        #expect(model.store())
        _ = registry.apply(.note(second, "a script's"), to: review.id)
        try await until { model.draft.note(at: second) == "a script's" }
        #expect(model.handOver() == nil)
        #expect(saved == ["from a script", "a script's"])

        // saving an untouched editor kept a script's unseen text
        #expect(model.open(.note(second)))
        _ = registry.apply(.note(second, "unseen"), to: review.id)
        try await until { model.draft.note(at: second) == "unseen" }
        #expect(model.save())
        #expect(saved == ["from a script", "a script's"])
        registry.discard(review.id)
    }

    // esc on another screen deleted the note a command had written there meanwhile
    @Test func escOnAnotherScreenLeavesACommandsNote() async throws {
        try open()
        defer { registry.discard(review.id) }
        let screen = try await connect(), model = ReviewModel(review, in: screen)
        let first = ReviewAnchor(lines: ReviewLines(1, 1)), note = ReviewModel.Target.note(second)
        func command(_ text: String) { _ = registry.apply(.note(second, text), to: review.id) }
        func type(_ text: String) {
            model.typed(text)
            #expect(model.store())
        }
        func esc(leaves text: String?) async throws {
            model.cancelEditor()
            await screen.settled()
            try await until { screen.current?.draft == registry.entry(review.id)?.draft }
            #expect(registry.entry(review.id)?.draft.note(at: second) == text)
            command("")
            try await until { screen.current?.draft.note(at: second) == nil }
        }

        #expect(model.open(note))
        type("mine ")
        await screen.settled()
        try await esc(leaves: nil)

        #expect(model.open(note))
        type("mine")
        command("before the edit arrived")
        await Task.yield()
        try await esc(leaves: "before the edit arrived")

        for turns in 0..<20 {
            #expect(model.open(note))
            command("read meanwhile")
            for _ in 0..<turns { await Task.yield() }
            type("mine")
            await Task.yield()
            try await esc(leaves: "read meanwhile")
        }

        #expect(model.open(note))
        type("mine")
        await screen.settled()
        command("after the edit arrived")
        try await esc(leaves: "after the edit arrived")

        #expect(model.open(note))
        type("mine")
        await screen.settled()
        #expect(screen.apply(.note(first, "elsewhere")) == nil)
        model.cancelEditor()
        command("while another edit was on its way")
        try await esc(leaves: "while another edit was on its way")

        #expect(model.open(note))
        type("mine")
        command("under the edit")
        await screen.settled()
        #expect(saved.contains("mine"))
        try await esc(leaves: "under the edit")

        #expect(model.open(note))
        type("mine")
        command("under the edit")
        await screen.settled()
        command("a second one")
        try await until { model.draft.note(at: second) == "a second one" }
        type("mine again")
        await screen.settled()
        try await esc(leaves: "a second one")
    }

    // a refusal that arrived after the editor had closed took the text with it
    @Test func aFoldersNoteIsOnTheVersionItWasWrittenOnOrComesBack() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-folder-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        func write(_ name: String, _ text: String) throws { try text.write(to: base.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        try write("a.txt", "one\ntwo\n")
        try write("b.txt", "uno\ndos\n")
        let source = try ReviewSource.read(ReviewOpenRequest(kind: .folder, file: base.path, path: base.path), in: nil), id = source.review.id
        try registry.create(source, place: ReviewPlace(session: UUID(), pane: nil))
        defer { registry.discard(id) }
        let (screen, client) = try attach(source.review.page)
        try await screen.load()
        let model = ReviewModel(source.review, in: screen), files = try #require(source.files)
        func copy(_ path: String, _ reading: ReviewReading) async throws -> Int {
            guard case .copied(let copied) = try await client.folder(.copy(path: path, reading)) else { throw CancellationError() }
            return copied.file.version
        }
        func line(_ path: String, _ line: Int) -> ReviewModel.Target { .note(ReviewAnchor(path: path, lines: ReviewLines(line, line))) }

        let shown = try await copy("a.txt", ReviewReading(number: 1, kept: []))
        screen.file = ReviewShownFile(path: "a.txt", version: shown)
        #expect(model.open(line("a.txt", 2)))
        model.typed("on two")
        try write("a.txt", "changed\n")
        #expect(try await copy("a.txt", ReviewReading(number: 2, kept: [shown], editing: shown)) != shown)
        #expect(model.save())
        let next = try await copy("b.txt", ReviewReading(number: 3, kept: [], pending: screen.versions))
        await screen.settled()
        #expect(files.copy("a.txt").flatMap(files.text) == "one\ntwo\n")

        _ = try await client.folder(.keeps(ReviewReading(number: 4, kept: [])))
        func write(_ number: Int, _ text: String) {
            screen.file = ReviewShownFile(path: "b.txt", version: next)
            #expect(model.open(line("b.txt", number)))
            model.typed(text)
            #expect(model.save())
        }
        func comesBack(_ number: Int, _ text: String) async throws {
            await screen.settled()
            try await until { model.editor?.text == text }
            #expect(model.editor?.target == line("b.txt", number))
            #expect(!model.save())
            model.cancelEditor()
        }
        write(1, "lost")
        await Task.yield()
        write(1, "lost and typed on")
        try await comesBack(1, "lost and typed on")

        let other = try await copy("b.txt", ReviewReading(number: 5, kept: [])), first = ReviewAnchor(path: "b.txt", lines: ReviewLines(1, 1))
        screen.file = ReviewShownFile(path: "b.txt", version: next)
        #expect(model.open(line("b.txt", 1)))
        model.typed("given up")
        #expect(model.store())
        await Task.yield()
        _ = try registry.apply(.note(first, "a command's"), to: id, version: other).get()
        model.cancelEditor()
        await screen.settled()
        #expect(screen.problem == nil && screen.returned.isEmpty)
        #expect(registry.entry(id)?.draft.note(at: first) == "a command's")
        _ = try registry.apply(.note(first, ""), to: id).get()

        write(1, "lost 1")
        write(2, "lost 2")
        #expect(model.open(.note(ReviewAnchor(path: "b.txt"))))
        await screen.settled()
        model.cancelEditor()
        for number in [1, 2] { try await comesBack(number, "lost \(number)") }
        #expect(registry.entry(id)?.draft.notes.map(\.text) == ["on two"])
        #expect(await screen.answer(within: .seconds(3)) == .saved)
    }

    // the first answer in a review hid every card of the file on screen
    @Test func onlyAFileFirstNotedWhileItShowsWaitsForItsText() {
        let card = ReviewCard(id: "A1", kind: .question, text: "Which?", anchor: ReviewAnchor(path: "a.txt"), options: [.init(label: "a")])
        let review = Review(title: "t", path: "/tmp/t", kind: .folder, cards: [card]), holder = LocalReview(review.id)
        let versions = ReviewVersions(ReviewModel(review, in: holder), in: holder) { _ in .failed("") }
        holder.file = ReviewShownFile(path: "a.txt", version: 1)
        _ = versions.follow(["a.txt"])
        #expect(!versions.hides("a.txt"))
        holder.file = ReviewShownFile(path: "b.txt", version: 1)
        _ = versions.follow(["a.txt", "b.txt"])
        #expect(versions.hides("b.txt") && !versions.hides("a.txt"))
    }

    // autosave stripped the seeded flag before the editor was cancelled
    @Test func escLeavesAPrecheckedAnswerAsItCame() async throws {
        let card = ReviewCard(id: "A1", kind: .question, text: "Which?", options: [.init(label: "a", checked: true), .init(label: "b")], multi: true)
        let other = ReviewCard(id: "A2", kind: .question, text: "Why?")
        let review = Review(title: "plan", path: "/tmp/plan.txt", kind: .document, cards: [card, other])
        try registry.create(ReviewSource(review: review, text: "one\n", content: .document("one\n", blocks: false)),
                            place: ReviewPlace(session: UUID(), pane: nil))
        defer { registry.discard(review.id) }
        let model = ReviewModel(review, in: LocalReview(review.id))
        #expect(model.open(.card("A1")))
        model.typed("no")
        #expect(model.store())
        model.cancelEditor()
        #expect(!model.draft.holdsInput)
        #expect(model.choose(1, of: card) && model.choose(1, of: card))
        #expect(model.draft.holdsInput)

        // a choice in the open editor made Esc put its old text back over a script's, and so did opening another card
        for (script, leave) in [("one", { _ = model.handOver() }), ("two", { model.cancelEditor() }), ("three", { _ = model.open(.card("A2")) })] {
            #expect(model.open(.card("A1")))
            model.typed("mine")
            #expect(model.store())
            _ = registry.apply(.reply(card: "A1", ReviewReply(text: script)), to: review.id)
            try await until { model.saved(.card("A1")).text == script }
            #expect(model.choose(0, of: card))
            leave()
            #expect(registry.entry(review.id)?.draft.replies["A1"]?.text == script)
        }

        // another autosave made Esc discard a script's text too
        #expect(model.open(.card("A1")))
        model.typed("mine")
        #expect(model.store())
        _ = registry.apply(.reply(card: "A1", ReviewReply(text: "four")), to: review.id)
        try await until { model.saved(.card("A1")).text == "four" }
        model.typed("mine again")
        #expect(model.store())
        model.cancelEditor()
        #expect(registry.entry(review.id)?.draft.replies["A1"]?.text == "four")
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

    @Test func aRefusedTextGivenUpNoLongerStopsAMove() async throws {
        try open()
        let screen = try await connect(), stream = try #require(host.pageServeStreams[page])
        let model = ReviewModel(review, in: screen)
        screen.saveScreen = { model.handOver() }
        #expect(model.open(.note(second)))
        model.typed(String(repeating: "x", count: 70_000))
        #expect(!registry.readyToMove(review.id))
        try await until { registry.screens.refused.contains(review.id) && screen.pause == nil }
        model.cancelEditor()
        try await until { !registry.screens.refused.contains(review.id) }
        #expect(await screen.answer(within: .seconds(3)) == .saved)
        screen.resume()
        #expect(await stream.answer(within: .seconds(3)) == .saved)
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
        await screen.finish()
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

        // the next screen on this device said nothing about it when the host's own word on it was already used up
        _ = registry.takeLoss(review.id)
        let next = try await connect()
        #expect(next.problem == ReviewFlush.lossNotice)
        #expect(next.apply(.note(second, "typed again")) == nil)
        #expect(next.problem == nil)
        #expect(screen.apply(.note(second, "one more key")) != nil)
        await screen.finish()
        #expect(next.problem == ReviewFlush.lossNotice)
        registry.discard(review.id)
    }

    // every link lost by a sleeping Mac was called lost text
    @Test func aLostConnectionWarnsOnlyOfTextThatWasNotSent() async throws {
        try open()
        _ = try await connect()
        try #require(host.pageServeStreams[page]).shutdown()
        #expect(!registry.takeLoss(review.id))

        let screen = try await connect(), stream = try #require(host.pageServeStreams[page])
        let model = ReviewModel(review, in: screen)
        #expect(model.open(.note(second)))
        model.typed("typed")
        try await until { stream.review.unsent }
        #expect(model.store())
        try await until { !stream.review.unsent }
        #expect(saved == ["typed"])
        model.typed(String(repeating: "x", count: 70_000))
        #expect(!model.store())
        try await until { stream.review.unsent }
        model.cancelEditor()
        try await until { !stream.review.unsent }
        stream.shutdown()
        #expect(!registry.takeLoss(review.id))

        let last = try await connect(), next = try #require(host.pageServeStreams[page])
        let other = ReviewModel(review, in: last)
        #expect(other.open(.note(second)))
        other.typed("typed more")
        try await until { next.review.unsent }
        next.shutdown()
        #expect(registry.takeLoss(review.id))
        registry.discard(review.id)
    }

    @Test func anotherHostsReviewIsCancelledByItsIDAlone() {
        #expect(ControlRequest(cmd: .reviewCancel).remoteReview(review.id)?.operands == [review.id.uuidString])
    }

    @Test func aReviewSentHomeByItsViewerTakesWhatWasTypedAlong() async throws {
        try open()
        let screen = try await connect()
        var asked = false
        screen.saveScreen = { [weak screen, second] in
            asked = true
            return screen?.apply(.note(second, "just typed"))?.message
        }
        let stream = try #require(host.pageServeStreams[page])
        // the origin's word to take the page down overtook its answer, which then read as a lost connection
        let exit = Task { await screen.exit(.later) }
        try await until { asked }
        await screen.finish()
        #expect(await exit.value == nil)
        #expect(saved == ["just typed"])
        #expect(registry.screen(of: review.id) == nil)
        try await until { stream.review.ended }
        #expect(!registry.takeLoss(review.id))
        registry.discard(review.id)
    }

    @Test func aCommandsSubmitTakesWhatIsBeingTyped() async throws {
        try open()
        let screen = try await connect()
        screen.saveScreen = { [weak screen, second] in screen?.apply(.note(second, "just typed"))?.message }

        // a submit that was sure to be refused closed the editor on the viewing Mac
        let stale = (registry.version(review.id)?.revision ?? 0) + 1
        #expect(await registry.submit(review.id, revision: stale) { registry.end(review.id, .submitted, by: .control) } != nil)
        #expect(saved.isEmpty)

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

        // the move a screen called off was not tried again once its text could be saved
        var ready = 0
        registry.onReady = { _ in ready += 1 }
        _ = registry.apply(.note(ReviewAnchor(), "now it can"), to: review.id)
        _ = registry.apply(.note(ReviewAnchor(), "more"), to: review.id)
        #expect(ready == 1)

        // nor when the text it refused was given up, which changes nothing in the draft
        let model = ReviewModel(review, in: LocalReview(review.id))
        #expect(model.open(.note(second)))
        model.typed(String(repeating: "x", count: 70_000))
        #expect(!model.store())
        #expect(!registry.readyToMove(review.id))
        model.cancelEditor()
        #expect(ready == 2)
        registry.discard(review.id)
    }

    @Test func theNextScreenWaitsForTheLastTextOfTheOneBefore() async throws {
        final class Screen: ReviewScreen {
            let name = "test"
            var last: () -> Void = {}
            var overtaken = { false }
            func flush(_ done: @escaping @MainActor (ReviewFlush) -> Void) { done(.saved) }
            func resume() {}
            func part() async {
                for _ in 0..<20 where !overtaken() { try? await Task.sleep(for: .milliseconds(5)) }
                last()
            }
        }
        try open()
        let before = Screen()
        before.last = { [registry, review, second] in _ = registry.apply(.note(second, "last words"), to: review.id) }
        registry.setScreen(before, of: review.id)
        let next = try attach()
        before.overtaken = { next.current != nil }
        var read: [String?] = []
        let reads = (0..<2).map { _ in
            Task { try await next.load(); read.append(next.current?.draft.note(at: second)) }
        }
        for load in reads { try await load.value }
        #expect(read == ["last words", "last words"])
        #expect(await next.submit() == nil)
        #expect(registry.answer(review.id)?.notes.map(\.text) == ["last words"])
    }
}
