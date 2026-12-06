import Foundation
import Testing
@testable import agtermCore

@MainActor
struct HeldQuestionsTests {
    final class Clock {
        var now = Date(timeIntervalSince1970: 1_000_000)
        func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
    }

    let clock = Clock()
    let session = UUID()
    let pane = UUID()
    let window: WindowInfo.ID = UUID()

    private func book() -> HeldQuestions {
        HeldQuestions { [clock] in clock.now }
    }

    private func question(_ id: String = UUID().uuidString, deadline: TimeInterval? = 3500) -> PendingAsk {
        let form = AskChoiceForm(choices: [ControlAskChoice(id: "0", label: "Small"), ControlAskChoice(id: "1", label: "Large")],
                                 other: "Other")
        var ask = PendingAsk(id: id, title: "Pick a size", message: "Claude Code",
                             buttons: [ControlAskButton(id: "decline", label: "In Claude"), ControlAskButton(id: "send", label: "Send")],
                             defaultID: "send", form: .choices(form), cancelID: "decline")
        ask.deadline = deadline.map { clock.now.addingTimeInterval($0) }
        return ask
    }

    @Test func admitsOnlyAnUnviewedPaneWithNoHoldOrOpenLease() {
        let held = book()
        #expect(held.admits(pane: pane, viewed: false))
        #expect(!held.admits(pane: pane, viewed: true))

        held.hold(question(), session: session, pane: pane, window: window)
        #expect(!held.admits(pane: pane, viewed: false))
        #expect(held.admits(pane: UUID(), viewed: false))

        let other = UUID()
        held.open(viewer: "v1", pane: other)
        #expect(!held.admits(pane: other, viewed: false))
        clock.advance(HeldQuestions.leaseSeconds + 1)
        #expect(held.admits(pane: other, viewed: false))
    }

    @Test func aPollKeepsTheHoldPendingAndAnAnswerResolvesIt() throws {
        let held = book()
        let ask = question("q1")
        held.hold(ask, session: session, pane: pane, window: window)
        #expect(held.result("q1")?.result.result == .pending)

        #expect(held.answer("q1", button: "send", text: nil, selected: ["1"]) == .accepted)
        let result = try #require(held.result("q1"))
        #expect(result.result.result == .answered)
        #expect(result.result.selected == ["1"])
        #expect(result.window == window)
        #expect(held.question("q1") == nil)
        #expect(held.answer("q1", button: "send", text: nil, selected: ["0"]) == .ended)
    }

    @Test func anAnswerThatDoesNotFitIsRefusedAndTheHoldStays() {
        let held = book()
        held.hold(question("q1"), session: session, pane: pane, window: window)
        #expect(held.answer("q1", button: "send", text: nil, selected: ["0", "1"]) == .invalid)
        #expect(held.answer("q1", button: "nope", text: nil, selected: ["0"]) == .invalid)
        #expect(held.question("q1") != nil)
    }

    @Test func anExpiredHoldRefusesItsAnswer() {
        let held = book()
        held.hold(question("q1", deadline: 60), session: session, pane: pane, window: window)
        clock.advance(61)
        #expect(held.answer("q1", button: "send", text: nil, selected: ["0"]) == .ended)
    }

    @Test func openingThePaneHandsItsHoldBack() {
        let held = book()
        held.hold(question("q1"), session: session, pane: pane, window: window)
        held.hold(question("q2"), session: session, pane: UUID(), window: window)
        held.open(viewer: "v1", pane: pane)
        #expect(held.result("q1")?.result.result == .cancelled)
        #expect(held.question("q2") != nil)
    }

    @Test func aClearedViewerCannotBeRenewedUntilItsTombstoneLapses() {
        let held = book()
        #expect(held.open(viewer: "v1", pane: pane))
        held.close(viewer: "v1")
        #expect(held.admits(pane: pane, viewed: false))
        #expect(!held.open(viewer: "v1", pane: pane))
        #expect(held.admits(pane: pane, viewed: false))
        clock.advance(HeldQuestions.leaseSeconds + 1)
        held.sweep()
        #expect(held.open(viewer: "v1", pane: pane))
    }

    @Test func leasesAndTombstonesLapseWithNoSweep() {
        let held = book()
        held.open(viewer: "v1", pane: pane)
        held.close(viewer: "v1")
        held.open(viewer: "v2", pane: pane)
        clock.advance(HeldQuestions.leaseSeconds + 1)

        #expect(held.admits(pane: pane, viewed: false))
        #expect(held.open(viewer: "v1", pane: pane))
    }

    @Test func closingOneViewerLeavesAnotherViewersLease() {
        let held = book()
        held.open(viewer: "old", pane: pane)
        held.open(viewer: "new", pane: pane)
        held.close(viewer: "old")
        #expect(!held.admits(pane: pane, viewed: false))
    }

    @Test func sweepEndsAHoldWhoseHookStoppedPolling() {
        let held = book()
        held.hold(question("q1"), session: session, pane: pane, window: window)
        clock.advance(HeldQuestions.pollGrace - 1)
        _ = held.result("q1")
        clock.advance(HeldQuestions.pollGrace - 1)
        held.sweep()
        #expect(held.question("q1") != nil)
        clock.advance(2)
        held.sweep()
        #expect(held.result("q1")?.result.result == .cancelled)
    }

    @Test func sweepEndsAHoldPastItsDeadline() {
        let held = book()
        held.hold(question("q1", deadline: 5), session: session, pane: pane, window: window)
        clock.advance(6)
        held.sweep()
        #expect(held.result("q1")?.result.result == .cancelled)
    }

    @Test func handBackAllEndsEveryHold() {
        let held = book()
        held.hold(question("q1"), session: session, pane: pane, window: window)
        held.hold(question("q2"), session: session, pane: UUID(), window: window)
        held.handBackAll()
        #expect(held.held.isEmpty)
        #expect(held.result("q2")?.result.result == .cancelled)
    }

    @Test func aHoldTokenIsRecognisedAfterItsHoldFinished() {
        let held = book()
        let token = held.hold(question("q1"), session: session, pane: pane, window: window)
        #expect(held.issued(token))
        held.cancel("q1")
        #expect(held.issued(token))
        #expect(!held.issued("lease-token"))
    }

    @Test func everyChangeToTheHeldSetIsReported() {
        let held = book()
        var changes = 0
        held.onChange = { changes += 1 }
        held.hold(question("q1"), session: session, pane: pane, window: window)
        _ = held.result("q1")
        held.cancel("q1")
        held.cancel("q1")
        #expect(changes == 2)
    }

    @Test func aSessionsHeldQuestionReachesTheListWithItsPaneAndEnd() throws {
        let held = book()
        #expect(held.catalogQuestion(forSession: session) == nil)
        held.hold(question("q1"), session: session, pane: pane, window: window)

        let listed = try #require(held.catalogQuestion(forSession: session))
        #expect(listed.ask.id == "q1")
        #expect(listed.ask.cancelID == "decline")
        #expect(listed.ask.choices?.other == "Other")
        #expect(listed.ask.pane == .identity(pane))
        #expect(listed.ask.remaining == nil)
        #expect(listed.pane == pane)
        #expect(listed.expires == clock.now.addingTimeInterval(3500).timeIntervalSince1970)
        #expect(held.catalogQuestion(forSession: UUID()) == nil)

        held.cancel("q1")
        #expect(held.catalogQuestion(forSession: session) == nil)
    }

    @Test func aListedQuestionRoundTripsThroughTheCatalogCodec() throws {
        let held = book()
        held.hold(question("q1"), session: session, pane: pane, window: window)
        let fields = CatalogSessionFields(id: session, name: "s", parent: nil, cwd: "/", primary: pane, axis: nil, shown: true,
                                          lifecycle: .live, question: held.catalogQuestion(forSession: session))
        let decoded = try JSONDecoder().decode(CatalogSessionFields.self, from: JSONEncoder().encode(fields))
        #expect(decoded.question == fields.question)
    }

    @Test func anAnswerAfterTheHookStoppedPollingFindsTheQuestionEnded() {
        let held = book()
        held.hold(question("q1"), session: session, pane: pane, window: window)
        clock.advance(HeldQuestions.pollGrace + 1)

        #expect(held.answer("q1", button: "send", text: nil, selected: ["1"]) == .ended)
    }

    @Test func theOwningWindowIsReadWithoutCountingAsAPoll() {
        let held = book()
        held.hold(question("q1"), session: session, pane: pane, window: window)
        clock.advance(HeldQuestions.pollGrace - 1)
        #expect(held.window(of: "q1") == window)
        clock.advance(2)

        #expect(held.answer("q1", button: "send", text: nil, selected: ["1"]) == .ended)
        #expect(held.window(of: "q1") == window)
        #expect(held.window(of: "other") == nil)
    }
}
