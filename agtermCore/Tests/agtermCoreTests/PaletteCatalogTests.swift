import Testing
@testable import agtermCore

struct PaletteCatalogTests {
    @Test func anotherWindowWithTheKeyboardTurnsOffWhatWouldWaitForTypingBehindIt() {
        func context(otherWindow: Bool) -> ActionContext {
            ActionContext(hasActiveSession: true, hasSessions: true, hasCurrentWorkspace: true,
                          otherWindowHasKey: otherWindow, hasSnoozed: true)
        }
        let waiting: Set<Action> = [.sessionPalette, .commandPalette, .customCommandPalette, .showAttention, .goToSnoozed,
                                    .selectTheme, .editFlaggedSessions, .editFocusedWorkspaces, .renameSession, .renameWorkspace]
        let turnedOff = Action.allCases.filter { $0.isEnabled(in: context(otherWindow: false)) && !$0.isEnabled(in: context(otherWindow: true)) }
        #expect(Set(turnedOff) == waiting)
    }

    @Test func dashboardNeedsContentToOpenButAlwaysClosesAnOpenGrid() {
        #expect(!Action.dashboard.isEnabled(in: ActionContext(hasDashboardContent: false)))
        #expect(Action.dashboard.isEnabled(in: ActionContext(hasDashboardContent: true)))
        #expect(Action.dashboard.isEnabled(in: ActionContext(dashboardOpen: true, hasDashboardContent: false)))
    }
}
