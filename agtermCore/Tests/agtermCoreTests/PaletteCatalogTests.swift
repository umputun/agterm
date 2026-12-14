import Testing
@testable import agtermCore

struct PaletteCatalogTests {
    @Test func dashboardNeedsContentToOpenButAlwaysClosesAnOpenGrid() {
        #expect(!PaletteCommand.dashboard.isEnabled(in: PaletteContext(hasDashboardContent: false)))
        #expect(PaletteCommand.dashboard.isEnabled(in: PaletteContext(hasDashboardContent: true)))
        #expect(PaletteCommand.dashboard.isEnabled(in: PaletteContext(dashboardOpen: true, hasDashboardContent: false)))
    }
}
