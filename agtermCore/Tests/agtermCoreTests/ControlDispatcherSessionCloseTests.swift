import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherSessionCloseTests {
    @Test func checkedCloseRoundTripsAndAnUnsupportedHostRefusesIt() async throws {
        let actions = MockControlActions()
        let id = UUID().uuidString
        let request = ControlRequest(cmd: .sessionCloseChecked, target: id, args: ControlArgs(window: UUID().uuidString, expectCompanions: [UUID().uuidString]))
        let wire = try JSONEncoder().encode(request)
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: wire)

        #expect(decoded == request)
        #expect(String(decoding: wire, as: UTF8.self).contains("session.close.checked"))
        let denied = await ControlDispatcher(actions: actions).dispatch(decoded)
        #expect(denied?.ok == false)
        #expect(denied?.error?.contains("not supported") == true)
        #expect(actions.calls.isEmpty)
    }

    @Test func checkedCloseRequiresFullSessionAndWindowUUIDsAndACompanionList() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        let id = UUID().uuidString
        let window = UUID().uuidString
        let expected = ControlArgs(window: window, expectCompanions: [])
        let requests = [ControlRequest(cmd: .sessionCloseChecked, args: expected),
                        ControlRequest(cmd: .sessionCloseChecked, target: "active", args: expected),
                        ControlRequest(cmd: .sessionCloseChecked, target: id, args: ControlArgs(window: window)),
                        ControlRequest(cmd: .sessionCloseChecked, target: id, args: ControlArgs(expectCompanions: [])),
                        ControlRequest(cmd: .sessionCloseChecked, target: id, args: ControlArgs(window: "active", expectCompanions: [])),
                        ControlRequest(cmd: .sessionCloseChecked, target: id, args: ControlArgs(targets: [id], window: window, expectCompanions: [])),
                        ControlRequest(cmd: .sessionCloseChecked, target: id, args: ControlArgs(window: window, undoable: true, expectCompanions: []))]
        for request in requests {
            let reply = await dispatcher.dispatch(request)
            #expect(reply?.ok == false)
            #expect(reply?.error?.contains("not supported") != true)
        }
        #expect(actions.calls.isEmpty)
    }

    @Test func malformedCompanionUUIDNamesTheField() async throws {
        let actions = MockControlActions()
        let id = UUID().uuidString
        let window = UUID().uuidString
        let wire = #"{"cmd":"session.close.checked","target":"\#(id)","args":{"window":"\#(window)","expectCompanions":["not-a-uuid"]}}"#
        let request = try JSONDecoder().decode(ControlRequest.self, from: Data(wire.utf8))

        let reply = await ControlDispatcher(actions: actions).dispatch(request)

        #expect(reply == ControlResponse(ok: false, error: "session.close.checked requires full UUIDs in expectCompanions"))
        #expect(actions.calls.isEmpty)
    }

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
