import Testing
@testable import agtermCore

struct UpdateFlowTests {
    @Test func hiddenTitleBarLeavesAScheduledFindToSparkle() {
        let iconShown = UpdateFlow.iconCanShow(elementShown: true, toolbarMode: .hidden)
        #expect(UpdateFlow.sparkleShowsScheduledUpdate(iconShown: iconShown, immediateFocus: false))
    }
}
