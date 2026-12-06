import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

struct AgentQuestionTests {
    final class Host: @unchecked Sendable {
        var requests: [ControlRequest] = []
        var answers: [ControlAskResult]
        var refuseOpenAt: Int?
        var refusal = "not presented"
        var onOpen: () -> Void = {}
        var onPoll: () -> Void = {}
        var pollError = false
        private var opened = 0

        init(_ answers: [ControlAskResult]) { self.answers = answers }

        var opens: [ControlArgs] { requests.filter { $0.cmd == .askAgent }.compactMap(\.args) }
        var cancels: [String] { requests.filter { $0.cmd == .askCancel }.compactMap(\.target) }

        func send(_ request: ControlRequest) throws -> SocketReply {
            requests.append(request)
            switch request.cmd {
            case .askAgent:
                opened += 1
                if refuseOpenAt == opened { return SocketReply(ControlResponse(ok: false, error: refusal)) }
                onOpen()
                var result = ControlResult(id: "ask-\(opened)")
                result.token = "lead"
                return SocketReply(ControlResponse(ok: true, result: result))
            case .askResult:
                onPoll()
                if pollError { throw SocketClientError("no response") }
                let answer = answers.count >= opened ? answers[opened - 1] : ControlAskResult(result: .pending)
                return SocketReply(ControlResponse(ok: true, result: ControlResult(ask: answer)))
            default: return SocketReply(ControlResponse(ok: true))
            }
        }
    }

    final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSince1970: 1_790_000_000)
        var parent: Int32 = 10
    }

    static let twoQuestions = """
    {"session_id":"s","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[\
    {"question":"Where should the build run?","header":"Build host","options":[{"label":"Mac","description":"Run the build on macOS"},\
    {"label":"Linux","description":"Run the build on Linux"}],"multiSelect":false},\
    {"question":"Which docs need updates?","header":"Docs","options":[{"label":"README","description":"The project README"},\
    {"label":"site docs","description":"The documentation site"}],"multiSelect":true}]},"tool_use_id":"t"}
    """

    private static func payload(_ questions: [[String: Any]], tool: String = "AskUserQuestion", event: String = "PreToolUse",
                                agent: String? = nil) throws -> Data {
        var object: [String: Any] = ["hook_event_name": event, "tool_name": tool, "tool_input": ["questions": questions]]
        object["agent_id"] = agent
        return try JSONSerialization.data(withJSONObject: object)
    }

    private static func question(_ text: String = "Where?", options: [[String: Any]] = [["label": "Mac"], ["label": "Linux"]],
                                 multiple: Bool = false, header: String = "Host") -> [String: Any] {
        ["question": text, "header": header, "options": options, "multiSelect": multiple]
    }

    private func runner(_ payload: Data, host: Host, clock: Clock = Clock(), pause: ((TimeInterval) -> Void)? = nil) throws -> AgentQuestionRunner {
        AgentQuestionRunner(call: try #require(AgentQuestionCall(payload: payload)), place: .init(session: "session", paneID: "pane"),
                            environment: .init(send: host.send, now: { clock.now }, parent: { clock.parent }, pause: pause ?? { _ in clock.now += 1 }))
    }

    private func answers(_ output: String?) throws -> [String: String] {
        let text = try #require(output)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let hook = try #require(object["hookSpecificOutput"] as? [String: Any])
        #expect(hook["hookEventName"] as? String == "PreToolUse")
        #expect(hook["permissionDecision"] as? String == "allow")
        let updated = try #require(hook["updatedInput"] as? [String: Any])
        #expect(updated["questions"] is [[String: Any]])
        return try #require(updated["answers"] as? [String: String])
    }

    private static func picked(_ ids: String..., text: String? = nil) -> ControlAskResult {
        ControlAskResult(result: .answered, id: "send", label: "Send", index: 1, text: text, selected: ids)
    }

    @Test func onlyAPhoneEntryInTheKeysFileCountsAsPaired() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("question-keys-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("authorized_keys")
        #expect(!AgentQuestion.phonePaired(keysFile: file))

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMHCtnLre6AZ/zDNVPpJEoGvjh0pksTSeh0RvKT546El agterm-phone:x\n".utf8).write(to: file)
        #expect(!AgentQuestion.phonePaired(keysFile: file))

        let blob = try PhoneKey.parse(PhoneCommandsTests.p256).blob
        try AuthorizedPhones.entryLine(AuthorizedPhone(id: UUID(), paired: "2026-12-06", name: "Pocket"), blob: blob).write(to: file)
        #expect(AgentQuestion.phonePaired(keysFile: file))
    }

    @Test func aSingleQuestionIsOneAskWhoseAnswerReachesClaude() throws {
        let host = Host([Self.picked("1")])
        let options: [[String: Any]] = [["label": "Mac", "description": "here"], ["label": "Linux"]]
        let output = try runner(Self.payload([Self.question(options: options)]), host: host).run()

        #expect(try answers(output) == ["Where?": "Linux"])
        let ask = try #require(host.opens.first)
        #expect(host.opens.count == 1)
        #expect(ask.title == "Where?")
        #expect(ask.message == "Claude Code")
        #expect(ask.buttons?.map(\.label) == ["In Claude", "Send"])
        #expect(ask.cancelButton == ask.buttons?.first?.id)
        #expect(ask.choices == [ControlAskChoice(id: "0", label: "Mac", subtitle: "here"), ControlAskChoice(id: "1", label: "Linux")])
        #expect(ask.other == "Other")
        #expect(ask.multiple == nil)
        #expect(ask.paneID == "pane")
        #expect(ask.token == nil)
        #expect(host.requests.allSatisfy { $0.cmd == .askResult || $0.target == "session" })
        #expect(host.requests.filter { $0.cmd == .sessionStatus }.compactMap(\.args?.status) == ["blocked"])
        #expect(host.cancels.isEmpty)
    }

    @Test func thePayloadNamesTheTranscriptAndEachQuestionCarriesTheExcerpt() throws {
        var object = try #require(try JSONSerialization.jsonObject(with: Data(Self.twoQuestions.utf8)) as? [String: Any])
        #expect(AgentQuestionCall(payload: Data(Self.twoQuestions.utf8))?.transcript == nil)
        object["transcript_path"] = "/t.jsonl"
        object["prompt_id"] = "p"
        var call = try #require(AgentQuestionCall(payload: try JSONSerialization.data(withJSONObject: object)))
        #expect(call.transcript == AgentTranscript.Anchor(path: "/t.jsonl", toolUseID: "t", promptID: "p"))

        call.context = "Two hosts can run it."
        let host = Host([Self.picked("1"), Self.picked("0"), ControlAskResult(result: .answered, id: "send", label: "Send", index: 1)])
        _ = AgentQuestionRunner(call: call, place: .init(session: "session", paneID: "pane"),
                                environment: .init(send: host.send, now: { Date() }, parent: { 10 }, pause: { _ in })).run()

        #expect(host.opens.map(\.context) == Array(repeating: "Two hosts can run it.", count: 3))
    }

    @Test func multiSelectLabelsAndOtherTextJoinInClaudesOwnEncoding() throws {
        let host = Host([Self.picked("0", "1", text: "the cookbook index")])
        let options: [[String: Any]] = [["label": "README"], ["label": "site docs"]]
        let output = try runner(Self.payload([Self.question("Which?", options: options, multiple: true)]), host: host).run()

        #expect(try answers(output) == ["Which?": "README, site docs, the cookbook index"])
        #expect(host.opens.first?.multiple == true)
    }

    @Test func otherTextAloneIsPassedAsTyped() throws {
        let output = try runner(Self.payload([Self.question()]), host: Host([Self.picked(text: " both, Mac first ")])).run()
        #expect(try answers(output) == ["Where?": " both, Mac first "])
    }

    @Test func twoQuestionsAreAskedInTurnAndSentFromTheReview() throws {
        let send = ControlAskResult(result: .answered, id: "send", label: "Send", index: 1)
        let host = Host([Self.picked("1"), Self.picked("0", text: "site\nindex"), send])
        let output = try runner(Data(Self.twoQuestions.utf8), host: host).run()

        #expect(try answers(output) == ["Where should the build run?": "Linux", "Which docs need updates?": "README, site\nindex"])
        #expect(host.opens.map(\.message) == ["Claude Code · 1 of 2", "Claude Code · 2 of 2", "Build host: Linux\nDocs: README, site index"])
        #expect(host.opens.map { $0.buttons?.last?.label } == ["Next", "Next", "Send"])
        #expect(host.opens.map(\.token) == [nil, "lead", "lead"])
        #expect(host.opens.last?.title == "Send both answers?")
        #expect(host.opens.last?.choices == nil)
        #expect(host.opens.last?.other == nil)
        #expect(host.requests.filter { $0.cmd == .sessionStatus }.count == 1)
    }

    @Test func theOriginalInputIsReturnedWithTheAnswers() throws {
        let call = try #require(AgentQuestionCall(payload: Data(Self.twoQuestions.utf8)))
        let output = try JSONSerialization.jsonObject(with: Data(call.decision(answers: ["a", "b"]).utf8)) as? [String: Any]
        let updated = try #require((output?["hookSpecificOutput"] as? [String: Any])?["updatedInput"] as? NSDictionary)
        let original = try JSONSerialization.jsonObject(with: Data(Self.twoQuestions.utf8)) as? [String: Any]
        let input = try #require((original?["tool_input"] as? [String: Any])?["questions"] as? NSArray)
        #expect(updated["questions"] as? NSArray == input)
    }

    @Test func awkwardTextSurvivesTheRoundTrip() throws {
        let text = #"Use "a.b" or C:\x? 🚀"#
        let output = try runner(Self.payload([Self.question(text, options: [["label": #"say "hi" \o/ 🎯"#], ["label": "b"]])]),
                                host: Host([Self.picked("0")])).run()
        #expect(try answers(output) == [text: #"say "hi" \o/ 🎯"#])
    }

    @Test func callsTheAsksCannotCarryAreLeftToClaude() throws {
        let plain = Self.question()
        func parses(_ questions: [[String: Any]], tool: String = "AskUserQuestion", event: String = "PreToolUse", agent: String? = nil) throws -> Bool {
            AgentQuestionCall(payload: try Self.payload(questions, tool: tool, event: event, agent: agent)) != nil
        }
        #expect(try parses([plain]))
        #expect(try parses([Self.question(options: [["label": "a, b"], ["label": "c"]])]))
        #expect(try parses([Self.question(options: [["label": "a", "description": "one\ntwo"], ["label": "c"]])]))
        #expect(try parses([plain], agent: ""))

        #expect(try !parses([plain], tool: "Bash"))
        #expect(try !parses([plain], event: "PermissionRequest"))
        #expect(try !parses([plain], agent: "sub-1"))
        #expect(try !parses([]))
        #expect(try !parses((1...5).map { Self.question("q\($0)") }))
        #expect(try !parses([plain, plain]))
        #expect(try !parses([Self.question(options: [["label": "a, b"], ["label": "c"]], multiple: true)]))
        #expect(try !parses([Self.question(options: [["label": "a", "preview": "code"], ["label": "c"]])]))
        #expect(try !parses([Self.question(options: [["label": ""], ["label": "c"]])]))
        #expect(try !parses([Self.question(options: [["label": "a\tb"], ["label": "c"]])]))
        #expect(try !parses([Self.question(options: [["label": "a", "description": "x\u{1b}[31m"], ["label": "c"]])]))
        #expect(try !parses([Self.question(options: [])]))
        #expect(try !parses([Self.question("line\nbreak")]))
        #expect(try !parses([Self.question("  ")]))
        #expect(try !parses([plain, Self.question("second\u{7}")]))
        #expect(AgentQuestionCall(payload: Data("not json".utf8)) == nil)
    }

    @Test func aLaterQuestionTooLargeToSendOpensNothing() throws {
        let host = Host([Self.picked("0"), Self.picked("0")])
        let huge = String(repeating: "x", count: 2 << 20)
        let output = try runner(Self.payload([Self.question("first"), Self.question("second", options: [["label": huge], ["label": "b"]])]),
                                host: host).run()
        #expect(output == nil)
        #expect(host.requests.isEmpty)
    }

    @Test(arguments: [ControlAskOutcome.escaped, .cancelled])
    func anUnansweredAskLeavesTheWholeCallToClaude(outcome: ControlAskOutcome) throws {
        let host = Host([Self.picked("0"), ControlAskResult(result: outcome)])
        #expect(try runner(Data(Self.twoQuestions.utf8), host: host).run() == nil)
        #expect(host.opens.count == 2)
    }

    @Test(arguments: ["not presented", "ask already pending", "invalid request: cannot initialize Command from ask.agent"])
    func aRefusedFirstAskAbstainsWithNothingOpenAndNoStatus(refusal: String) throws {
        let host = Host([])
        host.refuseOpenAt = 1
        host.refusal = refusal
        #expect(try runner(Self.payload([Self.question()]), host: host).run() == nil)
        #expect(host.requests.map(\.cmd) == [.askAgent])
    }

    @Test(arguments: [2, 3])
    func aRefusedLaterStepThrowsTheAnswersAway(step: Int) throws {
        let host = Host([Self.picked("0"), Self.picked("0")])
        host.refuseOpenAt = step
        #expect(try runner(Data(Self.twoQuestions.utf8), host: host).run() == nil)
        #expect(host.opens.count == step)
    }

    @Test func everyStepGetsWhatIsLeftOfOneDeadline() throws {
        let host = Host([Self.picked("0"), Self.picked("0")])
        let clock = Clock()
        host.onPoll = { clock.now += 50 }
        #expect(try runner(Data(Self.twoQuestions.utf8), host: host, clock: clock, pause: { _ in clock.now += 100 }).run() == nil)

        let full = AgentQuestionRunner.deadlineSeconds
        #expect(host.opens.compactMap(\.timeout) == [full, full - 50, full - 100])
        #expect(host.cancels == ["ask-3"])
    }

    @Test func stoppedWhileTheAskIsOpeningItIsCancelledOnceItsIDIsKnown() throws {
        let host = Host([])
        let subject = try runner(Self.payload([Self.question()]), host: host)
        host.onOpen = { subject.stop() }

        #expect(subject.run() == nil)
        #expect(host.cancels == ["ask-1"])
        #expect(!host.requests.contains { $0.cmd == .askResult })
    }

    @Test func stoppedWhileWaitingTheAskIsCancelled() throws {
        let host = Host([])
        var subject: AgentQuestionRunner?
        subject = try runner(Self.payload([Self.question()]), host: host, pause: { _ in subject?.stop() })

        #expect(subject?.run() == nil)
        #expect(host.cancels == ["ask-1"])
    }

    @Test func stoppedBeforeItStartsItOpensNothing() throws {
        let host = Host([])
        let subject = try runner(Self.payload([Self.question()]), host: host)
        subject.stop()
        #expect(subject.run() == nil)
        #expect(host.requests.isEmpty)
    }

    @Test func aDeadParentEndsTheAsk() throws {
        let host = Host([])
        let clock = Clock()
        let start = clock.now
        let pause: (TimeInterval) -> Void = { _ in
            clock.parent = 1
            clock.now += 1
        }
        #expect(try runner(Self.payload([Self.question()]), host: host, clock: clock, pause: pause).run() == nil)
        #expect(host.cancels == ["ask-1"])
        #expect(clock.now.timeIntervalSince(start) < 5)
    }

    @Test func aStalledPollEndsTheAsk() throws {
        let host = Host([])
        host.pollError = true
        #expect(try runner(Self.payload([Self.question()]), host: host).run() == nil)
        #expect(host.cancels == ["ask-1"])
    }

    @Test func anAnswerTheQuestionDoesNotOfferAbstains() throws {
        for answer in [Self.picked("7"), Self.picked(), Self.picked("0", "1"), Self.picked("0", text: "also")] {
            #expect(try runner(Self.payload([Self.question()]), host: Host([answer])).run() == nil)
        }
    }

    @Test func anEmptyCheckboxAnswerAsksTheSameQuestionAgainWithTheReason() throws {
        let host = Host([Self.picked(), Self.picked(), Self.picked("1")])
        let output = try runner(Self.payload([Self.question("Which?", multiple: true)]), host: host).run()

        #expect(try answers(output) == ["Which?": "Linux"])
        #expect(host.opens.count == 3)
        #expect(host.opens[2].message == host.opens[1].message)
        #expect(host.opens[1].title == host.opens[0].title)
        #expect(host.opens[1].choices == host.opens[0].choices)
        #expect(host.opens[1].token == "lead")
        #expect(host.opens[1].message == "Claude Code\nPick at least one, or choose In Claude.")
        #expect(host.cancels.isEmpty)
    }

    @Test func anEmptyCheckboxAnswerKeepsTheAnswersAlreadyGiven() throws {
        let host = Host([Self.picked("0"), Self.picked(), Self.picked("1"), Self.picked()])
        let output = try runner(Data(Self.twoQuestions.utf8), host: host).run()

        #expect(try answers(output) == ["Where should the build run?": "Mac", "Which docs need updates?": "site docs"])
        #expect(host.opens.count == 4)
        #expect(host.opens[2].message == "Claude Code · 2 of 2\nPick at least one, or choose In Claude.")
    }

    @Test func aLeaseLostBeforeTheRepeatedQuestionLeavesItToClaude() throws {
        let host = Host([Self.picked()])
        host.refuseOpenAt = 2
        #expect(try runner(Self.payload([Self.question(multiple: true)]), host: host).run() == nil)
        #expect(host.opens.count == 2)
    }

    @Test func aPaneIsNeeded() {
        #expect(AgentQuestion.place(environment: ["AGTERM_SESSION_ID": "s", "AGTERM_PANE_ID": "p"])?.paneID == "p")
        #expect(AgentQuestion.place(environment: ["AGTERM_SESSION_ID": "s"]) == nil)
        #expect(AgentQuestion.place(environment: ["AGTERM_SESSION_ID": "", "AGTERM_PANE_ID": "p"]) == nil)
    }
}
