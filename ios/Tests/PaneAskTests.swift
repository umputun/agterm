import agtermCore
import Foundation
import Testing
@testable import agterm

@MainActor
struct PaneAskTests {
    static let start = Date(timeIntervalSince1970: 1000)

    private func card(_ form: AskForm? = nil, remaining: Double? = nil, offer: Int? = 3) -> PaneAsk {
        PaneAsk(AskFixture.request(form, remaining: remaining, offer: offer), now: Self.start)
    }

    @Test func aButtonAskAnswersWithTheButtonAloneAndEchoesTheOffer() {
        let card = card()

        #expect(card.answer(buttonAt: 1, now: Self.start) == PresentationAskAnswer(id: "a1", owner: 2, button: "send", offer: 3))
        #expect(card.sent)
    }

    @Test func aRadioListAnswersItsPickOrTheOtherTextInItsPlace() {
        let picked = card(AskFixture.radio)
        picked.draft.toggle(at: 1)
        let typed = card(AskFixture.radio)
        typed.draft.text = "maybe"

        let pick = picked.answer(buttonAt: 1, now: Self.start)
        let other = typed.answer(buttonAt: 1, now: Self.start)

        #expect(pick?.selected == ["1"])
        #expect(pick?.text == nil)
        #expect(other?.selected == [])
        #expect(other?.text == "maybe")
    }

    @Test func aCheckboxListAnswersItsPicksInCallerOrderWithTheOtherText() {
        let card = card(AskFixture.checkbox)
        card.draft.toggle(at: 1)
        card.draft.toggle(at: 0)
        card.draft.text = "also"

        let answer = card.answer(buttonAt: 1, now: Self.start)

        #expect(answer?.selected == ["0", "1"])
        #expect(answer?.text == "also")
    }

    @Test(arguments: [(AskFixture.line, "hello"), (AskFixture.multiline, "two\nlines")])
    func anInputFormAnswersItsText(form: AskForm, text: String) {
        let card = card(form)
        card.draft.text = text

        #expect(card.answer(buttonAt: 1, now: Self.start)?.text == text)
    }

    @Test(arguments: [nil, AskFixture.line, AskFixture.multiline, AskFixture.radio, AskFixture.checkbox])
    func theCancelButtonCarriesNoPayloadOnAnyForm(form: AskForm?) {
        let card = card(form)
        card.draft.text = "typed"

        #expect(card.answer(buttonAt: 0, now: Self.start) == PresentationAskAnswer(id: "a1", owner: 2, button: nil, offer: 3))
    }

    @Test(arguments: [(AskFixture.line, "a\u{1b}b"), (AskFixture.multiline, "a\u{7}"), (AskFixture.radio, "x\u{1b}"),
                      (AskFixture.checkbox, "x\u{7f}")])
    func aForbiddenControlCharacterLeavesOnlyTheCancelButton(form: AskForm, text: String) {
        let card = card(form)
        card.draft.text = text

        #expect(!card.valid(buttonAt: 1))
        #expect(card.answer(buttonAt: 1, now: Self.start) == nil)
        #expect(!card.sent)
        #expect(card.valid(buttonAt: 0))
    }

    @Test func anAskAnswersOnceAndNeverAfterItsDeadline() {
        let late = card(remaining: 30)
        let timely = card(remaining: 30)

        #expect(late.answer(buttonAt: 1, now: Self.start.addingTimeInterval(30)) == nil)
        #expect(!late.sent)
        #expect(timely.answer(buttonAt: 1, now: Self.start.addingTimeInterval(10)) != nil)
        #expect(timely.answer(buttonAt: 0, now: Self.start.addingTimeInterval(11)) == nil)
    }

    @Test func aDismissalMatchesByIdAndOwnerAndByOfferOnlyWhenItCarriesOne() {
        let card = card()

        #expect(card.matches(PresentationAskRef(id: "a1", owner: 2)))
        #expect(card.matches(PresentationAskRef(id: "a1", owner: 2, offer: 3)))
        #expect(!card.matches(PresentationAskRef(id: "a1", owner: 2, offer: 4)))
        #expect(!card.matches(PresentationAskRef(id: "a1", owner: 5)))
        #expect(!card.matches(PresentationAskRef(id: "a2", owner: 2)))
    }
}
