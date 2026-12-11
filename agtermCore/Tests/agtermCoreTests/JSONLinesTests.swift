import Testing
@testable import agtermCore

struct JSONLinesTests {
    @Test func noOutputPassesTheBudget() {
        let deep = String(repeating: "[", count: 200) + String(repeating: "]", count: 200)
        let text = Array(repeating: deep, count: 20).joined(separator: "\n")
        let laid = JSONLines.format(deep, budget: .max)
        let budget = text.utf8.count + 2 * (laid.text.utf8.count - deep.utf8.count) + 10

        let formatted = JSONLines.format(text, budget: budget)

        #expect(formatted.text.utf8.count <= budget)
        #expect(laid.starts == [0, 399])
        #expect(Array(formatted.starts.prefix(4)) == [0, 399, 798, 799])
        #expect(formatted.starts.last == 816)
    }
}
