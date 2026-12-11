import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherSessionCloseTests {
    @Test func aHostWithoutTheUndoableFormsRefusesRatherThanHardClosing() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let single = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionClose, target: "a", args: ControlArgs(window: "win", undoable: true)))
        let batch = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionClose, target: "a", args: ControlArgs(targets: ["a", "b"], undoable: true)))

        let refusal = ControlResponse(ok: false, error: "session.close --undoable is not supported by this control host")
        #expect(single == refusal)
        #expect(batch == refusal)
        #expect(actions.calls.isEmpty)
    }

    @Test func terminateWithAnEmptyBatchIsRefusedBeforeAnyAction() async {
        let actions = MockControlActions()

        let empty = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionTerminate, args: ControlArgs(targets: [])))

        #expect(empty == ControlResponse(ok: false, error: "session.terminate requires at least one --target"))
        #expect(actions.calls.isEmpty)
    }
}
