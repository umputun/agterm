import ArgumentParser
import Foundation
import Testing
@testable import agtermCore
@testable import agtermctlKit

struct QuestionCommandsTests {
    private func request(_ argv: [String]) throws -> ControlRequest {
        guard let command = try Agtermctl.parseAsRoot(argv) as? any RequestCommand else {
            throw SocketClientError("parsed \(argv) is not a RequestCommand")
        }
        return try command.makeRequest()
    }

    private func answer(_ json: String) throws -> ControlRequest {
        let command = try #require(try Agtermctl.parseAsRoot(["question", "answer", "--pane-id", "p1"]) as? Question.Answer)
        return try command.makeRequest(input: Data(json.utf8))
    }

    @Test func answerReadsTheQuestionButtonAndPicksFromItsInput() throws {
        let request = try answer(#"{"id":"q1","owner":0,"button":"send","selected":["0","2"],"text":"it's \"mine\""}"#)
        #expect(request.cmd == .questionAnswer)
        #expect(request.target == nil)
        #expect(request.args?.paneID == "p1")
        #expect(request.args?.question == "q1")
        #expect(request.args?.button == "send")
        #expect(request.args?.selected == ["0", "2"])
        #expect(request.args?.text == "it's \"mine\"")
    }

    // regression: an "Other"-only answer was an empty --selected, which the parser refused as a missing value
    @Test(arguments: [
        (#"{"id":"q1","owner":0,"button":"send"}"#, Optional<[String]>.none, Optional<String>.none),
        (#"{"id":"q1","owner":0,"button":"send","selected":[],"text":"other"}"#, Optional([String]()), Optional("other")),
    ])
    func anAbsentSelectionStaysAbsentAndAnEmptyOnePicksNone(json: String, selected: [String]?, text: String?) throws {
        let args = try answer(json).args
        #expect(args?.selected == selected)
        #expect(args?.text == text)
    }

    @Test(arguments: [#"{"id":"q1","owner":0}"#, "not json", ""])
    func anAnswerWithNoButtonOrNoJSONIsRefused(json: String) {
        #expect(throws: (any Error).self) { try answer(json) }
    }

    @Test func theAnswerNeverRidesTheCommandLine() {
        #expect(throws: (any Error).self) {
            try Agtermctl.parseAsRoot(["question", "answer", "--pane-id", "p1", "--question", "q1", "--button", "send"])
        }
    }

    @Test(arguments: [false, true])
    func presenceOpensOrClosesAViewer(close: Bool) throws {
        let request = try request(["question", "presence", "--pane-id", "p1", "--viewer", "v1"] + (close ? ["--close"] : []))
        #expect(request.cmd == .questionPresence)
        #expect(request.args?.paneID == "p1")
        #expect(request.args?.viewer == "v1")
        #expect(request.args?.close == (close ? true : nil))
    }
}
