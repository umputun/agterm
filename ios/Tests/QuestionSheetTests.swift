import agtermCore
import Foundation
import Testing
@testable import agterm

@MainActor
struct QuestionSheetTests {
    static let now = Date(timeIntervalSince1970: 10_000)

    private func question(expires: Double?) -> CatalogQuestion {
        var ask = PendingAsk(id: "q1", title: "Pick a size", message: "Claude Code",
                             buttons: [ControlAskButton(id: "decline", label: "In Claude"), ControlAskButton(id: "send", label: "Send")],
                             defaultID: "send", form: AskFixture.radio, cancelID: "decline")
        ask.deadline = expires.map { Date(timeIntervalSince1970: $0) }
        let book = HeldQuestions { Self.now }
        let session = UUID()
        book.hold(ask, session: session, pane: UUID(), window: UUID())
        return book.catalogQuestion(forSession: session)!
    }

    @Test func theCardCountsDownToTheHostsDeadline() {
        let card = QuestionSheet.card(question(expires: Self.now.timeIntervalSince1970 + 600), now: Self.now)
        #expect(card.deadline == Self.now.addingTimeInterval(600))
        #expect(!card.expired(at: Self.now))
    }

    @Test func aDeadlineAlreadyPastClosesTheCard() {
        let card = QuestionSheet.card(question(expires: Self.now.timeIntervalSince1970 - 5), now: Self.now)
        #expect(card.expired(at: Self.now))
        #expect(card.answer(buttonAt: 1, now: Self.now) == nil)
    }

    @Test func theInClaudeButtonAnswersWithNoButtonForTheSheetToNameTheCancel() {
        let card = QuestionSheet.card(question(expires: nil), now: Self.now)
        #expect(card.deadline == nil)
        let answer = card.answer(buttonAt: 0, now: Self.now)
        #expect(answer?.id == "q1")
        #expect(answer?.button == nil)
    }
}
