import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ReviewRegistryTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-reviews-\(UUID().uuidString)")

    private func source(_ text: String = "one\ntwo\n", cards: [ReviewCard] = []) -> ReviewSource {
        let review = Review(title: "plan", path: "/tmp/plan.txt", kind: .document, cards: cards)
        return ReviewSource(review: review, text: text, content: .document(text, blocks: false))
    }

    @Test func whatTheUserWroteSurvivesARestart() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let card = ReviewCard(id: "A1", kind: .question, text: "which?", options: [.init(label: "x"), .init(label: "y")])
        let source = source(cards: [card])
        let id = source.review.id
        let first = ReviewRegistry(directory: directory)
        try first.create(source, place: ReviewPlace(session: UUID(), pane: nil))
        #expect(try first.apply(.note(ReviewAnchor(lines: ReviewLines(2, 2)), "why two"), to: id).get() == 1)
        #expect(try first.apply(.reply(card: "A1", ReviewReply(picks: ["y"])), to: id).get() == 2)
        #expect(first.setLater(of: id, Date(timeIntervalSince1970: 1000)) == nil)

        let second = ReviewRegistry()
        second.load(from: directory)
        #expect(second.entry(id)?.draft == first.entry(id)?.draft)
        #expect(second.source(id)?.text == "one\ntwo\n")
        #expect(second.entry(id)?.later == Date(timeIntervalSince1970: 1000))

        #expect(second.end(id, .submitted, by: .user) == nil)
        let third = ReviewRegistry()
        third.load(from: directory)
        #expect(third.entry(id) == nil)
        #expect(third.answer(id)?.replies.first?.picks == ["y"])
        #expect(third.answer(id)?.notes.first?.text == "why two")
    }

    @Test func aCancelledReviewKeepsNothingTheUserWrote() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = source(cards: [ReviewCard(id: "A1", kind: .remark, text: "note this")])
        let id = source.review.id
        let first = ReviewRegistry(directory: directory)
        try first.create(source, place: ReviewPlace(session: UUID(), pane: nil))
        _ = try first.apply(.note(ReviewAnchor(), "private"), to: id).get()
        _ = try first.apply(.reply(card: "A1", ReviewReply(text: "private")), to: id).get()
        #expect(first.end(id, .cancelled, by: .user) == nil)
        let second = ReviewRegistry()
        second.load(from: directory)
        for answer in [first.answer(id), second.answer(id)] {
            #expect(answer?.outcome == .cancelled)
            #expect(answer.map { $0.json.contains("private") || $0.records.contains("private") } == false)
        }
    }

    @Test func anEditOfAnOlderDraftChangesNothing() throws {
        let source = source()
        let id = source.review.id
        let registry = ReviewRegistry()
        try registry.create(source, place: ReviewPlace(session: UUID(), pane: nil))
        let anchor = ReviewAnchor(lines: ReviewLines(1, 1))
        _ = try registry.apply(.note(anchor, "from the Mac"), to: id, revision: 0).get()
        #expect(registry.apply(.note(anchor, "from the phone"), to: id, revision: 0) == .failure(.stale(1)))
        #expect(registry.entry(id)?.draft.note(at: anchor) == "from the Mac")
    }

    @Test func aRefusedSubmitTakesNoneOfItsAnswers() throws {
        let cards = ["A1", "A2"].map { ReviewCard(id: $0, kind: .question, text: "which?", options: [.init(label: "x"), .init(label: "y")]) }
        let source = source(cards: cards)
        let id = source.review.id
        let registry = ReviewRegistry()
        try registry.create(source, place: ReviewPlace(session: UUID(), pane: nil))
        _ = try registry.apply(.reply(card: "A1", ReviewReply(picks: ["x"])), to: id).get()
        let draft = registry.entry(id)?.draft
        let one = ReviewAnswers.Answer(picks: ["y"]), both = ["A1": one, "A2": one]
        for answers in [ReviewAnswers(cards: ["A1": one]), ReviewAnswers(revision: 0, cards: both),
                        ReviewAnswers(cards: ["A1": one, "A2": .init(picks: ["z"])])] {
            #expect(registry.end(id, .submitted, by: .control, with: answers) != nil)
            #expect(registry.entry(id)?.draft == draft)
        }
        #expect(registry.end(id, .submitted, by: .control, with: ReviewAnswers(revision: 1, cards: both)) == nil)
        #expect(registry.answer(id)?.replies.map(\.picks) == [["y"], ["y"]])
    }

    @Test func aNoteTheDiskRefusesStaysAndHoldsBackASubmit() throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = source()
        let id = source.review.id
        let registry = ReviewRegistry(directory: directory)
        try registry.create(source, place: ReviewPlace(session: UUID(), pane: nil))
        let entry = directory.appendingPathComponent(id.uuidString).appendingPathComponent("review.json")
        let answer = directory.appendingPathComponent(id.uuidString).appendingPathComponent("answer.json")
        try FileManager.default.removeItem(at: entry)
        for file in [entry, answer] {
            try FileManager.default.createDirectory(at: file.appendingPathComponent("taken"), withIntermediateDirectories: true)
        }
        let edit = ReviewEdit.note(ReviewAnchor(), "keep me")
        #expect(throws: ReviewFailure.self) { try registry.apply(edit, to: id).get() }
        #expect(registry.entry(id)?.draft.note(at: ReviewAnchor()) == "keep me")
        #expect(registry.end(id, .submitted, by: .user) != nil)
        #expect(registry.setLater(of: id, Date()) != nil && registry.entry(id)?.later == nil)

        for file in [entry, answer] { try FileManager.default.removeItem(at: file) }
        #expect(try registry.apply(edit, to: id).get() == 1)
        let reloaded = ReviewRegistry()
        reloaded.load(from: directory)
        #expect(reloaded.entry(id)?.draft.note(at: ReviewAnchor()) == "keep me")
    }
}
