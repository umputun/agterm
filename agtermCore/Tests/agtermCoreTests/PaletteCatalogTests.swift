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

    @Test func theQuickTerminalWithTheKeysTurnsOffPaneFocusBehindIt() {
        func enabled(quickTerminal: Bool) -> Set<Action> {
            let context = ActionContext(activeSessionHasSplit: true, hasActiveSession: true, quickTerminalHasKey: quickTerminal)
            return Set(Action.allCases.filter { $0.isEnabled(in: context) })
        }
        #expect(enabled(quickTerminal: false).subtracting(enabled(quickTerminal: true)) == [.focusLeftPane, .focusRightPane])
    }

    @Test func fullScreenRemainsAvailableUnderEachCover() {
        for context in [ActionContext(terminalZoomActive: true), ActionContext(dashboardOpen: true),
                        ActionContext(pickerActive: true)] {
            #expect(Action.toggleFullscreen.isEnabled(in: context))
            #expect(!Action.newSession.isEnabled(in: context))
        }
    }

    @Test func dashboardNeedsContentToOpenButAlwaysClosesAnOpenGrid() {
        #expect(!Action.dashboard.isEnabled(in: ActionContext(hasDashboardContent: false)))
        #expect(Action.dashboard.isEnabled(in: ActionContext(hasDashboardContent: true)))
        #expect(Action.dashboard.isEnabled(in: ActionContext(dashboardOpen: true, hasDashboardContent: false)))
    }
}
