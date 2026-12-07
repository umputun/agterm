import Foundation
import NIOConcurrencyHelpers
import Testing
@testable import agterm

struct OneShotOutputTests {
    @Test func eachCompleteLineReachesTheCallbackOnceAndTheResultKeepsAllOutput() async throws {
        let lines = NIOLockedValueBox<[String]>([])
        let output = OneShotOutput { line in lines.withLockedValue { $0.append(line) } }
        let events = output.events

        #expect(events.output(Data(#"{"confirm":"48"#.utf8), false))
        #expect(lines.withLockedValue { $0 }.isEmpty)
        #expect(events.output(Data("2913\"}\n{\"added\"".utf8), false))
        #expect(events.output(Data("noise\n".utf8), true))
        #expect(events.output(Data(":true}\n\nlast".utf8), false))
        events.closed(0)

        #expect(lines.withLockedValue { $0 } == [#"{"confirm":"482913"}"#, #"{"added":true}"#, ""])
        let result = try await output.result()
        #expect(result.status == 0)
        #expect(result.stdout == "{\"confirm\":\"482913\"}\n{\"added\":true}\n\nlast")
    }

    @Test func outputPastTheLimitFails() async {
        let output = OneShotOutput()
        #expect(!output.events.output(Data(count: OneShotOutput.maxBytes + 1), false))
        await #expect(throws: LinkError.self) { try await output.result() }
    }
}
