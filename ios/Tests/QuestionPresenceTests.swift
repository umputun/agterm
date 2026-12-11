import agtermCore
import Foundation
import Testing
@testable import agterm

@MainActor
struct QuestionPresenceTests {
    final class Runs {
        var commands: [[String]] = []
    }

    private func presence(_ runs: Runs, stdout: String = "") -> QuestionPresence {
        var tokens = ["v1", "v2", "v3"].makeIterator()
        return QuestionPresence(host: "mac", run: { argv, _ in
            runs.commands.append(argv)
            return (0, stdout)
        }, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) }, token: { tokens.next() ?? "v?" })
    }

    @Test(arguments: [
        (Int32(0), #"{"ok":true}"#, true),
        (Int32(1), #"{"ok":false,"error":"question.presence is not served by this agterm"}"#, true),
        (Int32(1), #"{"ok":false,"error":"invalid request: Cannot initialize Command from invalid String value question.presence"}"#, true),
        (Int32(1), #"{"ok":false,"error":"viewer closed"}"#, false),
        (Int32(64), "Error: Unexpected argument 'presence'", false),
        (Int32(1), "", false),
        (Int32(-1), "", false),
    ])
    func aReplyKeepsThePaneOnlyWhenTheHostSaysSo(status: Int32, stdout: String, kept: Bool) {
        #expect(QuestionPresence.kept(status: status, stdout: stdout) == kept)
    }
}
