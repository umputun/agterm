import Foundation
import Testing
@testable import agtermCore

@MainActor
struct AskTests {
    @Test func anAnswerPastTheDeadlineResolvesCancelledBeforeAnyExpiryRuns() {
        let session = Session(initialCwd: "/tmp")
        var ask = PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: buttons(count: 1))
        ask.deadline = Date().addingTimeInterval(-1)
        #expect(session.openAsk(ask))
        AskRegistry.shared.register(id: ask.id, owner: .session(session.id, window: UUID()))

        #expect(session.resolveAsk(id: ask.id, ControlAskResult(result: .answered, id: "button-0", label: "Button 0", index: 0)))

        #expect(AskRegistry.shared.result(for: ask.id)?.result == ControlAskResult(result: .cancelled))
    }

    @Test func registryDoesNotMistakeTheOwnersNextAskForTheRegisteredID() {
        let controller = PickController()
        let registry = AskRegistry { _ in controller.pendingAsk }
        #expect(registry.register(id: "first", owner: .window(UUID())))
        #expect(registry.result(for: "first") == nil)
        #expect(controller.openAsk(makeAsk(id: "first")))
        #expect(registry.result(for: "first")?.result.result == .pending)
        controller.cancelAsk()
        #expect(controller.openAsk(makeAsk(id: "next")))
        #expect(registry.result(for: "first") == nil)
        #expect(registry.result(for: "next") == nil)
    }

    @Test func registryEvictsByResolutionOrderAndNeverEvictsPendingAsks() {
        let windowIDs = (0..<(AskRegistry.retainedResultLimit + 3)).map { _ in UUID() }
        var controllers: [UUID: PickController] = [:]
        let registry = AskRegistry { controllers[$0.windowID]?.pendingAsk }
        for (index, windowID) in windowIDs.enumerated() {
            let controller = PickController()
            controllers[windowID] = controller
            #expect(controller.openAsk(makeAsk(id: "ask-\(index)")))
            #expect(registry.register(id: "ask-\(index)", owner: .window(windowID)))
        }
        for index in windowIDs.indices {
            #expect(registry.result(for: "ask-\(index)")?.result.result == .pending)
        }
        for index in windowIDs.indices.dropFirst().reversed() {
            #expect(registry.retain(id: "ask-\(index)", result: ControlAskResult(result: .cancelled), window: windowIDs[index]))
            controllers[windowIDs[index]]?.cancelAsk()
            controllers[windowIDs[index]] = nil
        }

        #expect(registry.result(for: "ask-0")?.result.result == .pending)
        #expect(registry.owner(for: "ask-0") == .window(windowIDs[0]))
        for index in 1...AskRegistry.retainedResultLimit {
            #expect(registry.result(for: "ask-\(index)")?.result.result == .cancelled)
            #expect(registry.result(for: "ask-\(index)")?.windowID == windowIDs[index])
        }
        #expect(registry.result(for: "ask-\(AskRegistry.retainedResultLimit + 1)") == nil)
        #expect(registry.result(for: "ask-\(AskRegistry.retainedResultLimit + 2)") == nil)
    }

    @Test(arguments: [1, 6])
    func navigationWithoutDefaultAnswersFirstNonDestructiveButton(count: Int) {
        let navigation = AskNavigation(buttons: buttons(count: count), destructiveID: "button-0")
        #expect(navigation.highlighted == (count == 1 ? 0 : 1))
        #expect(navigation.activate() == (count == 1 ? 0 : 1))
    }

    @Test(arguments: [
        (UInt16(31), "щ", "o"), (31, "Щ", "o"), (12, ";", "q"), (12, "/", "q"), (18, "&", nil), (10, "\\", nil),
    ] as [(UInt16, String?, String?)])
    func hotkeyOnANonLatinLayoutResolvesByUSPosition(keyCode: UInt16, produced: String?, expected: String?) {
        #expect(AskNavigation.resolvedHotkey(forKeyCode: keyCode, produced: produced, layoutIsASCIICapable: false) == expected)
    }

    private func makeAsk(id: String) -> PendingAsk {
        PendingAsk(id: id, title: "Choose", buttons: buttons(count: 1))
    }

    @Test func aResultFromAServerWithoutTheReasonDecodes() throws {
        let result = try JSONDecoder().decode(ControlAskResult.self, from: Data(#"{"result":"cancelled"}"#.utf8))

        #expect(result == ControlAskResult(result: .cancelled))
    }

    @Test(arguments: [
        OtherAnswer(false, [], " mine ", true), OtherAnswer(false, ["a"], nil, true), OtherAnswer(true, ["a", "c"], " mine ", true),
        OtherAnswer(true, [], nil, true), OtherAnswer(false, ["a"], "mine", false), OtherAnswer(false, [], nil, false),
        OtherAnswer(true, ["a"], "  ", false), OtherAnswer(true, [], "a\u{1}b", false), OtherAnswer(true, [], "a\tb", false),
        OtherAnswer(true, [], String(repeating: "x", count: AskInputForm.maxTextBytes + 1), false),
    ])
    func validatedOtherAnswerFollowsTheFormsShape(answer: OtherAnswer) {
        let ask = PendingAsk(id: "a", title: "Pick", buttons: formButtons, form: otherForm(multiple: answer.multiple), cancelID: "cancel")
        let result = ask.validatedAnswer(buttonID: "ok", text: answer.text, selected: answer.selected)
        #expect((result != nil) == answer.accepted)
        if answer.accepted {
            #expect(result == ControlAskResult(result: .answered, id: "ok", label: "OK", index: 0, text: answer.text, selected: answer.selected))
        }
    }

    @Test(arguments: [
        ("plain é \"q\"", ControlAskInputMode.line, false), ("a\nb\tc", .multiline, false),
        ("a\nb", .line, true), ("a\tb", .line, true), ("a\u{1}b", .multiline, true),
        ("a\rb", .multiline, true), ("a\u{7f}", .multiline, true), ("a\u{1b}[31m", .line, true),
    ])
    func controlCharactersAreForbiddenExceptNewlineAndTabInMultiline(text: String, mode: ControlAskInputMode, forbidden: Bool) {
        #expect(AskInputForm.hasForbiddenControls(text, mode: mode) == forbidden)
    }

    @Test(arguments: ControlAskStyle.allCases)
    func slotOwnersKeepTheDraftUntilResolutionAndIgnoreStaleIDs(style: ControlAskStyle) {
        let session = Session(initialCwd: "/tmp")
        let controller = PickController()
        let ask = PendingAsk(id: "a", title: "Name", buttons: formButtons, style: style,
                             form: .input(AskInputForm(mode: .line, value: "x")), cancelID: "cancel")
        let draft: () -> AskDraft? = { style == .terminal ? session.askDraft : controller.askDraft }
        let update: (String, String) -> Void = { id, text in
            if style == .terminal { session.updateAskDraft(id: id) { $0.text = text } } else {
                controller.updateAskDraft(id: id) { $0.text = text }
            }
        }
        #expect(style == .terminal ? session.openAsk(ask) : controller.openAsk(ask))
        update("a", "typed")
        update("stale", "lost")
        #expect(draft()?.text == "typed")
        if style == .terminal { session.answerAsk(id: "a", buttonAt: 0) } else { controller.answerAsk(id: "a", buttonAt: 0) }
        #expect(draft() == nil)
        #expect(style == .terminal ? session.askPending == nil : controller.pendingAsk == nil)
    }

    @Test func aPlainResultEncodesWithoutFormFields() throws {
        let data = try JSONEncoder().encode(ControlAskResult(result: .answered, id: "ok", label: "OK", index: 0))
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == ["result", "id", "label", "index"])
    }

    private var formButtons: [ControlAskButton] {
        [ControlAskButton(id: "ok", label: "OK"), ControlAskButton(id: "cancel", label: "Cancel")]
    }

    private func choices(_ ids: String...) -> [ControlAskChoice] {
        ids.map { ControlAskChoice(id: $0, label: $0.uppercased()) }
    }

    private func otherForm(multiple: Bool, checked: [String] = []) -> AskForm {
        .choices(AskChoiceForm(choices: choices("a", "b", "c"), multiple: multiple, checked: checked, other: "Something else"))
    }

    private func buttons(count: Int) -> [ControlAskButton] {
        (0..<count).map { ControlAskButton(id: "button-\($0)", label: "Button \($0)") }
    }
}

// a 65 KB argument line made CI's log drop every later line of the run, failures included
struct OtherAnswer: Sendable, CustomTestStringConvertible {
    let multiple: Bool
    let selected: [String]
    let text: String?
    let accepted: Bool

    init(_ multiple: Bool, _ selected: [String], _ text: String?, _ accepted: Bool) {
        self.multiple = multiple
        self.selected = selected
        self.text = text
        self.accepted = accepted
    }

    var testDescription: String {
        let shown = text.map { $0.count > 80 ? "\($0.count) characters" : $0.debugDescription } ?? "nil"
        return "multiple: \(multiple), selected: \(selected), text: \(shown), accepted: \(accepted)"
    }
}
