import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ReplicaPageTests {
    @Test func everyTextActionIsAnsweredInOrderAndOneForAReplacedPageIsRefused() async throws {
        var page = ReplicaPage(session: UUID(), origin: UUID(), offer: 7)
        let origin = page.origin.uuidString
        var answers: [PresentationPageResult] = []
        var shown = true
        let (gate, open) = AsyncStream<Void>.makeStream()

        page.queueText(TextPageAction.wrap(.on).command(page: origin, seq: 1), perform: { _ in
            for await _ in gate { break }
            shown = false
            return (ControlResponse(ok: true, result: ControlResult(id: "s", text: "wrapped")),
                    PresentationPageState(page: origin, title: nil, address: nil, load: .loaded, error: nil, canGoBack: false, canGoForward: false,
                                          hidden: false, appliedSeq: 0, text: PresentationTextState(wrap: true)))
        }, answer: { answers.append($0) })
        page.queueText(TextPageAction.search(.next).command(page: origin, seq: 2), perform: { _ in shown ? (ControlResponse(ok: true), nil) : nil },
                       answer: { answers.append($0) })
        page.queueText(PresentationPageCommand(page: origin, seq: 3, action: .follow), perform: { _ in nil }, answer: { answers.append($0) })
        for _ in 0..<50 { await Task.yield() }

        #expect(answers.map(\.seq) == [3])
        open.yield()
        for _ in 0..<1000 where answers.count < 3 { await Task.yield() }

        try #require(answers.count == 3)
        #expect(answers.map(\.seq) == [3, 1, 2])
        #expect(answers.map(\.ok) == [false, true, false])
        #expect(answers[1].text == "wrapped" && answers[1].offer == 7 && answers[1].state?.wrap == true)
        #expect(answers[2].error == "page not shown")
    }
}
