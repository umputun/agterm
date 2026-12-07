import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherQuestionTests {
    let pane = UUID()

    private func held(_ id: String = "q1") -> HeldQuestions {
        let book = HeldQuestions()
        let list = AskChoiceForm(choices: [ControlAskChoice(id: "0", label: "Small"), ControlAskChoice(id: "1", label: "Large")])
        var ask = PendingAsk(id: id, title: "Pick a size", buttons: [ControlAskButton(id: "send", label: "Send")],
                             defaultID: "send", form: .choices(list))
        ask.deadline = Date().addingTimeInterval(600)
        book.hold(ask, session: UUID(), pane: pane, window: UUID())
        return book
    }

    private func dispatch(_ cmd: Command, _ args: ControlArgs, book: HeldQuestions?) async -> ControlResponse {
        let actions = MockControlActions()
        actions.heldQuestions = book
        return await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: cmd, args: args)) ?? ControlResponse(ok: false, error: "fell through")
    }

    private func answer(pane: UUID? = nil, question: String? = "q1", button: String? = "send",
                        selected: [String]? = ["1"]) -> ControlArgs {
        var args = ControlArgs()
        args.paneID = (pane ?? self.pane).uuidString
        args.question = question
        args.button = button
        args.selected = selected
        return args
    }

    @Test func anAnswerForTheHeldPaneIsTaken() async throws {
        let book = held()
        let response = await dispatch(.questionAnswer, answer(), book: book)
        #expect(response == ControlResponse(ok: true))
        let result = try #require(book.result("q1"))
        #expect(result.result.selected == ["1"])
    }

    @Test func aSecondAnswerFindsTheQuestionEnded() async {
        let book = held()
        _ = await dispatch(.questionAnswer, answer(), book: book)
        #expect(await dispatch(.questionAnswer, answer(selected: ["0"]), book: book)
            == ControlResponse(ok: false, error: "question ended"))
    }

    @Test func anAnswerNamingAnotherPaneIsRefusedAndTheHoldStays() async {
        let book = held()
        #expect(await dispatch(.questionAnswer, answer(pane: UUID()), book: book)
            == ControlResponse(ok: false, error: "question ended"))
        #expect(book.question("q1") != nil)
    }

    @Test func anAnswerThatDoesNotFitIsRefused() async {
        #expect(await dispatch(.questionAnswer, answer(selected: ["0", "1"]), book: held())
            == ControlResponse(ok: false, error: "answer does not fit the question"))
    }

    @Test(arguments: [(Optional<String>.none, Optional("send")), (Optional("q1"), Optional<String>.none)])
    func anAnswerNeedsAQuestionAndAButton(question: String?, button: String?) async {
        #expect(await dispatch(.questionAnswer, answer(question: question, button: button), book: held())
            == ControlResponse(ok: false, error: "question.answer requires a question and a button"))
    }

    @Test(arguments: [Command.questionAnswer, .questionPresence])
    func everyQuestionCommandNeedsAPaneID(cmd: Command) async {
        var args = answer()
        args.paneID = "not-a-uuid"
        #expect(await dispatch(cmd, args, book: held())
            == ControlResponse(ok: false, error: "\(cmd.rawValue) requires a pane id"))
    }

    @Test(arguments: [Command.questionAnswer, .questionPresence])
    func aHostWithoutABookRefuses(cmd: Command) async {
        #expect(await dispatch(cmd, answer(), book: nil)
            == ControlResponse(ok: false, error: "\(cmd.rawValue) is not served by this agterm"))
    }

    @Test func openingThePaneHandsTheQuestionBackAndClosingClearsTheMark() async {
        let book = held()
        var open = ControlArgs()
        open.paneID = pane.uuidString
        open.viewer = "v1"
        #expect(await dispatch(.questionPresence, open, book: book) == ControlResponse(ok: true))
        #expect(book.result("q1")?.result.result == .cancelled)
        #expect(!book.admits(pane: pane, viewed: false))

        var close = open
        close.close = true
        #expect(await dispatch(.questionPresence, close, book: book) == ControlResponse(ok: true))
        #expect(book.admits(pane: pane, viewed: false))
        #expect(await dispatch(.questionPresence, open, book: book) == ControlResponse(ok: false, error: "viewer closed"))
    }

    @Test func presenceNeedsAViewer() async {
        var args = ControlArgs()
        args.paneID = pane.uuidString
        #expect(await dispatch(.questionPresence, args, book: held())
            == ControlResponse(ok: false, error: "question.presence requires a viewer"))
    }
}
