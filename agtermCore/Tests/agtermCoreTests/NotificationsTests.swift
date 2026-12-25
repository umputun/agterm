import Foundation
import Testing
@testable import agtermCore

struct NotificationsTests {
    @Test func identityRoundTripsForEveryPane() {
        let windowID = UUID()
        let sessionID = UUID()
        for pane in PaneRole.allCases {
            let identity = TerminalNotification.identity(windowID: windowID, sessionID: sessionID, pane: pane)
            let parsed = TerminalNotification.parseIdentity(identity)
            #expect(parsed?.windowID == windowID)
            #expect(parsed?.sessionID == sessionID)
            #expect(parsed?.pane == pane)
            #expect(!TerminalNotification.isControl(identity))
        }
        #expect(TerminalNotification.isControl(TerminalNotification.controlIdentity(windowID: windowID, sessionID: sessionID)))
    }
}
