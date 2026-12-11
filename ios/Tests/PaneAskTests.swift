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

    @Test func anAskAnswersOnceAndNeverAfterItsDeadline() {
        let late = card(remaining: 30)
        let timely = card(remaining: 30)

        #expect(late.answer(buttonAt: 1, now: Self.start.addingTimeInterval(30)) == nil)
        #expect(!late.sent)
        #expect(timely.answer(buttonAt: 1, now: Self.start.addingTimeInterval(10)) != nil)
        #expect(timely.answer(buttonAt: 0, now: Self.start.addingTimeInterval(11)) == nil)
    }
}
