import Foundation
import Testing
@testable import agtermCore

struct SurfaceEnvironmentTests {
    @Test func sessionEnvironmentCarriesAllKnownIdentifiers() {
        let sessionID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let windowID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let workspaceID = UUID(uuidString: "33333333-3333-3333-3333-333333333333")!

        let env = SurfaceEnvironment.session(
            sessionID: sessionID,
            windowID: windowID,
            workspaceID: workspaceID,
            socketPath: "/tmp/agterm.sock",
            programVersion: "0.12.0"
        )

        #expect(env == [
            "AGTERM_ENABLED": "1",
            "AGTERM_SESSION_ID": "11111111-1111-1111-1111-111111111111",
            "AGTERM_WINDOW_ID": "22222222-2222-2222-2222-222222222222",
            "AGTERM_WORKSPACE_ID": "33333333-3333-3333-3333-333333333333",
            "AGTERM_SOCKET": "/tmp/agterm.sock",
            "TERM_PROGRAM": "agterm",
            "TERM_PROGRAM_VERSION": "0.12.0",
        ])
    }

    @Test func sessionEnvironmentInjectsPaneTokenWhenGiven() {
        let sessionID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!

        let env = SurfaceEnvironment.session(
            sessionID: sessionID,
            windowID: nil,
            workspaceID: nil,
            socketPath: "/tmp/agterm.sock",
            programVersion: "0.12.0",
            pane: .right,
            paneToken: "surface-token-abc"
        )

        #expect(env["AGTERM_PANE_ID"] == "surface-token-abc")
        #expect(env["AGTERM_PANE"] == "right")
    }

    /// both factories must always SET the variable. The shipped status hooks drop `--socket` when it is
    /// absent, and `agtermctl` then resolves the default path — another instance's.
    @Test func bothFactoriesAlwaysSetTheSocketVariable() {
        let sessionID = UUID(uuidString: "11111111-1111-1111-1111-111111111111")!
        let windowID = UUID(uuidString: "22222222-2222-2222-2222-222222222222")!
        let unavailable = "/tmp/agterm.sock.unavailable"

        let sessionEnv = SurfaceEnvironment.session(
            sessionID: sessionID,
            windowID: nil,
            workspaceID: nil,
            socketPath: unavailable,
            programVersion: "0.12.0"
        )
        let quickEnv = SurfaceEnvironment.quickTerminal(
            socketPath: unavailable,
            programVersion: "0.12.0"
        )

        #expect(sessionEnv["AGTERM_SOCKET"] == unavailable)
        #expect(quickEnv["AGTERM_SOCKET"] == unavailable)
    }
}
