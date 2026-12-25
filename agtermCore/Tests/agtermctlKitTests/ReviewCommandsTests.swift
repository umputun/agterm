import Foundation
import Testing
@testable import agtermctlKit
import agtermCore

struct ReviewCommandsTests {
    @Test func aRevisionThatIsAnOptionNeverReachesGit() {
        #expect(throws: (any Error).self) {
            _ = try GitDiff(revisions: ["HEAD", "--output=/tmp/x"], paths: [], staged: false).write()
        }
        #expect(throws: Never.self) { _ = try GitDiff(revisions: ["HEAD~1"], paths: ["-odd"], staged: true).arguments() }
    }

    @Test func aWaitOutlastsARestartAndNeverOpensAgain() throws {
        var sent: [Command] = []
        var printed: [String] = []
        let answer = """
            {"ok":true,"result":{"review":{"state":"submitted","id":"R","title":"t","path":"/p","revision":1,"answer":\
            {"id":"\(UUID().uuidString)","title":"t","path":"/p","outcome":"submitted","by":"user","notes":[],"replies":[],\
            "records":"## /p:1 ( )\\nfix\\n","hasCards":false,"revision":1,"endedAt":0}}}}
            """
        var replies: [Result<String, SocketClientError>] = [
            .success(#"{"ok":true,"result":{"review":{"state":"open","id":"R","title":"t","path":"/p","revision":0}}}"#),
            .failure(SocketClientError("refused")), .failure(SocketClientError("refused")), .success(answer),
        ]
        let runner = ReviewResultRunner(json: false, send: { request in
            sent.append(request.cmd)
            let line = Data(try replies.removeFirst().get().utf8)
            return SocketReply(response: try JSONDecoder().decode(ControlResponse.self, from: line), raw: line)
        }, sleep: { _ in }, output: { printed.append($0) }, errorOutput: { _ in })
        try runner.wait("R")
        #expect(printed == ["## /p:1 ( )\nfix\n"])
        #expect(Set(sent) == [.reviewResult])
    }
}
