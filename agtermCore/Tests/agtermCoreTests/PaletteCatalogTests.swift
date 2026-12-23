import Testing
@testable import agtermCore

struct PaletteCatalogTests {
    @Test func snoozeMenuFollowsPresetOrder() {
        #expect(Action.allCases.compactMap(\.snoozePreset) == SessionSnooze.presets.map(\.name))
    }

    @Test func dashboardNeedsContentToOpenButAlwaysClosesAnOpenGrid() {
        #expect(!Action.dashboard.isEnabled(in: ActionContext(hasDashboardContent: false)))
        #expect(Action.dashboard.isEnabled(in: ActionContext(hasDashboardContent: true)))
        #expect(Action.dashboard.isEnabled(in: ActionContext(dashboardOpen: true, hasDashboardContent: false)))
    }
}
