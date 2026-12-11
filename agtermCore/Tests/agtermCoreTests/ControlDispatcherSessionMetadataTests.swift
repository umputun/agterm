import Foundation
import Testing
@testable import agtermCore

// Dispatcher coverage for the session commands carrying per-session METADATA — flag, context, seen, status
// and restore — mirroring the `SessionMetadataCommands` split on the CLI side. Split out of
// `ControlDispatcherTests.swift` for the file size limit.
@MainActor
struct ControlDispatcherSessionMetadataTests {
    @Test func sessionRestoreRejectsControlCharactersAndBadPane() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let newline = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionRestore, target: "session",
            args: ControlArgs(mode: "set", command: "echo one\necho two")
        ))
        let tab = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionRestore, target: "session",
            args: ControlArgs(mode: "set", command: "echo\tone")
        ))
        let badPane = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionRestore, target: "session",
            args: ControlArgs(mode: "set", command: "htop", pane: "middle")
        ))

        // the message names the whole control-character class, so a tab rejection is not called multi-line.
        #expect(newline == ControlResponse(ok: false, error: "command must not contain control characters"))
        #expect(tab == ControlResponse(ok: false, error: "command must not contain control characters"))
        #expect(badPane == ControlResponse(ok: false, error: "--pane must be left, right, or scratch"))
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: [
        (ControlArgs(command: "", paneID: "token"), "session.restart takes a non-empty command, or none to replay"),
        (ControlArgs(command: "   ", paneID: "token"), "session.restart takes a non-empty command, or none to replay"),
        (ControlArgs(command: "a\nb", paneID: "token"), "command must not contain control characters"),
        (ControlArgs(command: "cld", pane: "middle"), "--pane must be left, right, or scratch"),
        (ControlArgs(command: "cld", pane: "scratch"), "session.restart does not address the scratch pane"),
        (ControlArgs(command: "cld"), "session.restart requires --pane-id or --pane"),
        (ControlArgs(command: "cld", paneID: ""), "session.restart requires --pane-id or --pane"),
        (ControlArgs(command: String(repeating: "a", count: ControlSessionRestartOptions.maxCommandBytes + 1),
                     paneID: "token"),
         "command too long (max \(ControlSessionRestartOptions.maxCommandBytes) bytes)")
    ])
    func sessionRestartRejectsBeforeTheHost(args: ControlArgs, error: String) async {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .sessionRestart, target: "session", args: args))

        #expect(response == ControlResponse(ok: false, error: error))
        #expect(actions.calls.isEmpty)
    }
}
