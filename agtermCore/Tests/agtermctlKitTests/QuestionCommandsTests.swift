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

    @Test func answerCarriesTheQuestionButtonAndPicks() throws {
        let request = try request(["question", "answer", "--pane-id", "p1", "--question", "q1", "--button", "send",
                                   "--selected", "0,2", "--text", "mine"])
        #expect(request.cmd == .questionAnswer)
        #expect(request.target == nil)
        #expect(request.args?.paneID == "p1")
        #expect(request.args?.question == "q1")
        #expect(request.args?.button == "send")
        #expect(request.args?.selected == ["0", "2"])
        #expect(request.args?.text == "mine")
    }

    @Test(arguments: [(Optional<String>.none, Optional<[String]>.none), (Optional(""), Optional([String]()))])
    func anAbsentSelectionStaysAbsentAndAnEmptyOnePicksNone(flag: String?, selected: [String]?) throws {
        let argv = ["question", "answer", "--pane-id", "p1", "--question", "q1", "--button", "send"]
            + (flag.map { ["--selected", $0] } ?? [])
        #expect(try request(argv).args?.selected == selected)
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
