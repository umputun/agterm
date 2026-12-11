import Testing
@testable import agtermCore

struct AgentStatusTests {
    @Test func indicatorClearsOnlyFromTheOwningPaneUnderTheResetMode() {
        let right = AgentIndicator(status: .completed, statusPane: .right)
        #expect(right.clearedBy(pane: .right, keystroke: .other, reset: .firstKey))
        #expect(!right.clearedBy(pane: .left, keystroke: .other, reset: .firstKey))
        #expect(!right.clearedBy(pane: .right, keystroke: .other, reset: .enter))
        #expect(right.clearedBy(pane: .right, keystroke: .submit, reset: .enter))
        #expect(!right.clearedBy(pane: .right, keystroke: .submit, reset: .never))
        let untagged = AgentIndicator(status: .blocked)
        #expect(untagged.clearedBy(pane: .left, keystroke: .other, reset: .firstKey))
        #expect(!untagged.clearedBy(pane: .right, keystroke: .other, reset: .firstKey))
    }

    @Test func statusShapeOriginalIsTheSixShapesOlderViewersDecode() {
        #expect(StatusShape.original == [.circle, .square, .triangle, .diamond, .capsule, .star])
    }
}
