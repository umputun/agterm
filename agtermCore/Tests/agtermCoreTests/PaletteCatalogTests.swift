import Testing
@testable import agtermCore

struct PaletteCatalogTests {
    @Test func dashboardNeedsContentToOpenButAlwaysClosesAnOpenGrid() {
        #expect(!Action.dashboard.isEnabled(in: ActionContext(hasDashboardContent: false)))
        #expect(Action.dashboard.isEnabled(in: ActionContext(hasDashboardContent: true)))
        #expect(Action.dashboard.isEnabled(in: ActionContext(dashboardOpen: true, hasDashboardContent: false)))
    }
}
