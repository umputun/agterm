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

    @Test(arguments: ["not presented", "ask already pending", "invalid request: cannot initialize Command from ask.agent"])
    func aRefusedFirstAskAbstainsWithNothingOpenAndNoStatus(refusal: String) throws {
        let host = Host([])
        host.refuseOpenAt = 1
        host.refusal = refusal
        #expect(try runner(Self.payload([Self.question()]), host: host).run() == nil)
        #expect(host.requests.map(\.cmd) == [.askAgent])
    }

    @Test func stoppedWhileTheAskIsOpeningItIsCancelledOnceItsIDIsKnown() throws {
        let host = Host([])
        let subject = try runner(Self.payload([Self.question()]), host: host)
        host.onOpen = { subject.stop() }

        #expect(subject.run() == nil)
        #expect(host.cancels == ["ask-1"])
        #expect(!host.requests.contains { $0.cmd == .askResult })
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

    @Test func anAnswerTheQuestionDoesNotOfferAbstains() throws {
        for answer in [Self.picked("7"), Self.picked(), Self.picked("0", "1"), Self.picked("0", text: "also")] {
            #expect(try runner(Self.payload([Self.question()]), host: Host([answer])).run() == nil)
        }
    }
}
