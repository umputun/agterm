import Testing
@testable import agtermCore

struct PaletteCatalogTests {
    @Test func quickTerminalTurnsOffWhatWouldWaitForTypingBehindIt() {
        func context(quick: Bool) -> ActionContext {
            ActionContext(hasActiveSession: true, hasSessions: true, hasCurrentWorkspace: true,
                          quickTerminalHoldsKey: quick, hasSnoozed: true)
        }
        let waiting: Set<Action> = [.sessionPalette, .commandPalette, .customCommandPalette, .showAttention, .goToSnoozed,
                                    .selectTheme, .editFlaggedSessions, .editFocusedWorkspaces, .renameSession, .renameWorkspace]
        let turnedOff = Action.allCases.filter { $0.isEnabled(in: context(quick: false)) && !$0.isEnabled(in: context(quick: true)) }
        #expect(Set(turnedOff) == waiting)
    }

    @Test func dashboardNeedsContentToOpenButAlwaysClosesAnOpenGrid() {
        #expect(!Action.dashboard.isEnabled(in: ActionContext(hasDashboardContent: false)))
        #expect(Action.dashboard.isEnabled(in: ActionContext(hasDashboardContent: true)))
        #expect(Action.dashboard.isEnabled(in: ActionContext(dashboardOpen: true, hasDashboardContent: false)))
    }
}
