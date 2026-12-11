import Foundation
import Testing
@testable import agtermCore

struct CommandErrorOptionsTests {
    @Test func preservesShellQuotingAndWhitespaceAfterThePrefix() throws {
        let body = #"env  FLAG='two  spaces' ./script --error-pane right; printf '%s' "a  b""#
        let parsed = parseKeymap("command \"probe\" --error-hud \(body)")
        #expect(parsed.diagnostics.isEmpty)
        #expect(try #require(parsed.keymap.commands.first).command == body)
    }
}
