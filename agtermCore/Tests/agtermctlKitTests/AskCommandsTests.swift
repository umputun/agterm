import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct AskCommandsTests {
    @Test func anAppWithoutAgentQuestionsReadsAsTooOld() throws {
        let command = try open(["Where?", "--button", "a=A", "--agent-question", "--pane-id", "p"])
        var sent: [Command] = []
        var errors: [String] = []
        #expect(throws: ExitCode.failure) {
            try command.execute(send: {
                sent.append($0.cmd)
                return SocketReply(ControlResponse(ok: false, error: "invalid request: cannot initialize Command from ask.agent"))
            }, sleep: { _ in }, output: { _ in }, errorOutput: { errors.append($0) })
        }
        #expect(sent == [.askAgent])
        #expect(errors == ["error: the running app is too old for agent questions"])
    }

    @Test func blockingPollUsesGlobalIDBackoffAndPrintsOneAnswer() throws {
        let command = try open(["Continue?", "--button", "yes=Yes", "--window", "w"])
        var requests: [ControlRequest] = []
        var delays: [TimeInterval] = []
        var lines: [String] = []
        var polls = 0
        let answer = ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0)
        try command.execute(send: { request in
            requests.append(request)
            if request.cmd == .askOpen { return SocketReply(ControlResponse(ok: true, result: ControlResult(id: "ask-id"))) }
            polls += 1
            return SocketReply(ControlResponse(ok: true, result: ControlResult(
                ask: polls <= 11 ? ControlAskResult(result: .pending) : answer
            )))
        }, sleep: { delays.append($0) }, output: { lines.append($0) })

        #expect(requests.first?.args?.window == "w")
        #expect(requests.dropFirst().allSatisfy { $0 == ControlRequest(cmd: .askResult, target: "ask-id") })
        #expect(delays == Array(repeating: 0.1, count: 10) + [0.5])
        #expect(lines.count == 1)
        #expect(try JSONDecoder().decode(ControlAskResult.self, from: Data(#require(lines.first).utf8)) == answer)
    }

    @Test func malformedPollCancelsTheExactAsk() throws {
        let command = try open(["Continue?", "--button", "yes=Yes", "--window", "w"])
        var requests: [ControlRequest] = []
        var errors: [String] = []
        #expect(throws: ExitCode.failure) {
            try command.execute(send: {
                requests.append($0)
                return $0.cmd == .askOpen ? SocketReply(ControlResponse(ok: true, result: ControlResult(id: "ask-id"))) : SocketReply(ControlResponse(ok: true))
            }, sleep: { _ in }, output: { _ in Issue.record("malformed poll must not print an answer") },
            errorOutput: { errors.append($0) })
        }
        #expect(requests.map(\.cmd) == [.askOpen, .askResult, .askCancel])
        #expect(requests.last == ControlRequest(cmd: .askCancel, target: "ask-id"))
        #expect(errors == ["error: ask.result missing result"])
    }

    @Test(arguments: [
        (ControlAskResult(result: .pending), Int32(1)),
        (ControlAskResult(result: .answered, id: "yes", label: "Yes", index: 0), Int32(0)),
        (ControlAskResult(result: .cancelled), Int32(2)),
        (ControlAskResult(result: .cancelled, reason: ControlAskResult.presentationLost), Int32(2)),
        (ControlAskResult(result: .escaped), Int32(3)),
        (ControlAskResult(result: .answered, id: "ok", label: "OK", index: 0, text: "two\nlines"), Int32(0)),
        (ControlAskResult(result: .answered, id: "ok", label: "OK", index: 0, selected: ["395", "398"]), Int32(0)),
    ])
    func oneShotResultPrintsEveryOutcomeAndMapsExit(result: ControlAskResult, expectedExit: Int32) throws {
        let command = try #require(try Agtermctl.parseAsRoot(["ask", "result", "ask-id", "--window", "w"]) as? Ask.Result)
        var requests: [ControlRequest] = []
        var lines: [String] = []
        var exit: Int32 = 0
        do {
            try command.execute(send: {
                requests.append($0)
                return SocketReply(ControlResponse(ok: true, result: ControlResult(ask: result)))
            }, output: { lines.append($0) })
        } catch let code as ExitCode {
            exit = code.rawValue
        }
        #expect(exit == expectedExit)
        #expect(requests == [ControlRequest(cmd: .askResult, target: "ask-id", args: ControlArgs(window: "w"))])
        #expect(lines.count == 1)
        #expect(try JSONDecoder().decode(ControlAskResult.self, from: Data(#require(lines.first).utf8)) == result)
    }

    @Test func oneShotMalformedResultDoesNotCancelSomeoneElsesDialog() throws {
        let command = try #require(try Agtermctl.parseAsRoot(["ask", "result", "ask-id"]) as? Ask.Result)
        var requests: [ControlRequest] = []
        var errors: [String] = []
        #expect(throws: ExitCode.failure) {
            try command.execute(send: {
                requests.append($0)
                return SocketReply(ControlResponse(ok: true))
            }, output: { _ in }, errorOutput: { errors.append($0) })
        }
        #expect(requests.map(\.cmd) == [.askResult])
        #expect(errors == ["error: ask.result missing result"])
    }

    private func open(_ argv: [String]) throws -> Ask.Open {
        try #require(try Agtermctl.parseAsRoot(["ask"] + argv) as? Ask.Open)
    }
}
