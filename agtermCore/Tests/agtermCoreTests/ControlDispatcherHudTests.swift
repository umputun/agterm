import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherHudTests {
    @Test func rejectsControlCharactersInMessageAndDetailWithoutCallingHost() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let escape = await dispatcher.dispatch(ControlRequest(cmd: .sessionHudOpen,
                                                              args: ControlArgs(message: "paint\u{1b}[2Jme")))
        let newline = await dispatcher.dispatch(ControlRequest(cmd: .sessionHudOpen,
                                                               args: ControlArgs(message: "two\nlines")))
        let detail = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionHudUpdate,
            args: ControlArgs(message: "fine", detail: "bad\u{7f}")
        ))

        let expected = ControlResponse(ok: false, error: "hud text must not contain control characters")
        #expect(escape == expected)
        #expect(newline == expected)
        #expect(detail == expected)
        #expect(actions.calls.isEmpty)
    }
}
