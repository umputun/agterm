import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherSessionProgressTests {
    private func args(_ mode: String?, _ percent: Int? = nil, pane: String? = nil, paneID: String? = nil) -> ControlArgs {
        var args = ControlArgs(mode: mode, pane: pane, paneID: paneID)
        args.percent = percent
        return args
    }

    @Test(arguments: [
        ("set", 42, ProgressReport.update(PaneProgress(state: .set, percent: 42))),
        ("set", 0, .update(PaneProgress(state: .set, percent: 0))),
        ("set", 100, .update(PaneProgress(state: .set, percent: 100))),
        ("pause", nil, .update(PaneProgress(state: .pause, percent: nil))),
        ("pause", 30, .update(PaneProgress(state: .pause, percent: 30))),
        ("error", nil, .update(PaneProgress(state: .error, percent: nil))),
        ("error", 58, .update(PaneProgress(state: .error, percent: 58))),
        ("indeterminate", nil, .update(PaneProgress(state: .indeterminate, percent: nil))),
        ("clear", nil, .remove),
    ] as [(String, Int?, ProgressReport)])
    func eachVerbMapsToItsReport(mode: String, percent: Int?, report: ProgressReport) async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionProgress, target: "s",
                                                                                         args: args(mode, percent)))
        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.sessionProgress(target: "s", window: nil, ControlProgressWrite(report: report))])
    }

    @Test(arguments: [
        ("set", nil, "session.progress: set requires a percent"),
        ("set", 101, "session.progress: percent must be 0...100"),
        ("pause", -1, "session.progress: percent must be 0...100"),
        ("indeterminate", 5, "session.progress: indeterminate takes no percent"),
        ("clear", 0, "session.progress: clear takes no percent"),
        ("done", nil, "session.progress: invalid mode: done (set|pause|error|indeterminate|clear)"),
    ] as [(String, Int?, String)])
    func refusesBadArgumentsBeforeTheAction(mode: String, percent: Int?, error: String) async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionProgress, args: args(mode, percent)))
        #expect(response == ControlResponse(ok: false, error: error))
        #expect(actions.calls.isEmpty)
    }

    @Test func refusesAnUnknownSlotName() async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionProgress,
                                                                                         args: args("clear", pane: "hud")))
        #expect(response?.error == "session.progress: invalid pane: hud (left|right|scratch|overlay|overlay-left|overlay-right)")
        #expect(actions.calls.isEmpty)
    }

    @Test func refusesAMissingMode() async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionProgress))
        #expect(response?.error == "session.progress: invalid mode:  (set|pause|error|indeterminate|clear)")
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: [
        (nil, nil, ControlProgressWrite(report: .remove)),
        ("split", nil, ControlProgressWrite(report: .remove, pane: .split)),
        ("overlay-right", nil, ControlProgressWrite(report: .remove, pane: .overlayRight)),
        ("scratch", "", ControlProgressWrite(report: .remove, pane: .scratch)),
        ("right", "abc", ControlProgressWrite(report: .remove, pane: .split, paneID: "abc")),
    ] as [(String?, String?, ControlProgressWrite)])
    func passesTheSlotAndANonemptyPaneID(pane: String?, paneID: String?, write: ControlProgressWrite) async {
        let actions = MockControlActions()
        _ = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionProgress, target: "s",
                                                                              args: args("clear", pane: pane, paneID: paneID)))
        #expect(actions.calls == [.sessionProgress(target: "s", window: nil, write)])
    }

    @Test func requestEncodesItsWireShape() throws {
        let request = ControlRequest(cmd: .sessionProgress, target: "s1", args: args("set", 7, pane: "scratch"))
        let json = try String(decoding: JSONEncoder().encode(request), as: UTF8.self)
        #expect(json.contains("\"cmd\":\"session.progress\""))
        #expect(json.contains("\"percent\":7"))
        #expect(try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8)) == request)
    }
}
