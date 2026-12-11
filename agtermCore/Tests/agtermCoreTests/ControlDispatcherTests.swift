import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherTests {
    @Test func sessionSelectGoCloseAndRenameRouteThroughActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let selected = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionSelect,
            target: "session",
            args: ControlArgs(window: "win")
        ))
        let navigated = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionGo,
            args: ControlArgs(window: "win", to: "next-attention")
        ))
        let closed = await dispatcher.dispatch(ControlRequest(cmd: .sessionClose, target: "session"))
        let renamed = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionRename,
            target: "session",
            args: ControlArgs(name: "api")
        ))
        let revealed = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionReveal,
            target: "session",
            args: ControlArgs(window: "win")
        ))

        #expect(selected == ControlResponse(ok: true))
        #expect(navigated == ControlResponse(ok: true))
        #expect(closed == ControlResponse(ok: true))
        #expect(renamed == ControlResponse(ok: true))
        #expect(revealed == ControlResponse(ok: true))
        #expect(actions.calls == [
            .sessionSelect(target: "session", window: "win"),
            .sessionGo(window: "win", .nextAttention),
            .sessionClose(target: "session", window: nil),
            .sessionRename(target: "session", window: nil, "api"),
            .sessionReveal(target: "session", window: "win")
        ])
    }

    @Test func sessionCloseRoutesBatchTargets() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let closed = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionClose,
            args: ControlArgs(targets: ["a", "b"], window: "win")
        ))
        let empty = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionClose,
            args: ControlArgs(targets: [])
        ))

        #expect(closed == ControlResponse(ok: true))
        #expect(empty == ControlResponse(ok: false, error: "session.close requires at least one --target"))
        #expect(actions.calls == [
            .sessionCloseBatch(targets: ["a", "b"], window: "win")
        ])
    }

    // `validatePaneArgument` has always accepted the role and position aliases, but the app matched raw
    // spellings, so `--pane split` validated on the client and then failed on the server. The parse lives in
    // the dispatcher now, and these are the spellings it has to canonicalize for every pane-taking command.
    @Test func paneTakingCommandsCanonicalizeTheAliases() async {
        let aliases: [(String, StatusPane)] = [("left", .left), ("primary", .left), ("top", .left),
                                               ("right", .right), ("split", .right), ("bottom", .right),
                                               ("scratch", .scratch)]
        for (spelling, expected) in aliases {
            let actions = MockControlActions()
            let dispatcher = ControlDispatcher(actions: actions)

            _ = await dispatcher.dispatch(ControlRequest(cmd: .sessionType, target: "s",
                                                         args: ControlArgs(text: "x", pane: spelling)))
            _ = await dispatcher.dispatch(ControlRequest(cmd: .sessionText, target: "s",
                                                         args: ControlArgs(pane: spelling)))
            _ = await dispatcher.dispatch(ControlRequest(cmd: .fontInc, target: "s",
                                                         args: ControlArgs(pane: spelling)))

            #expect(actions.calls == [
                .sessionType(target: "s", window: nil,
                             ControlSessionTypeOptions(text: "x", select: false, pane: expected)),
                .sessionText(target: "s", window: nil,
                             ControlSessionTextOptions(pane: expected, all: false, lines: nil)),
                .font(target: "s", window: nil, pane: expected, "increase_font_size:1")
            ], "--pane \(spelling) must resolve to \(expected) on every command that takes it")
        }
    }

    // a raw socket client runs no `validate()`, so the rejection is the dispatcher's. Parsing the value moved
    // there, but the wording these three have answered since they shipped did not, so it stays
    // `invalid pane: <value>` rather than `session.status`'s pinned string. The action must not be reached.
    @Test func paneTakingCommandsRejectAnUnknownPaneWithoutCallingTheAction() async {
        let requests: [ControlRequest] = [
            ControlRequest(cmd: .sessionType, target: "s", args: ControlArgs(text: "x", pane: "middle")),
            ControlRequest(cmd: .sessionText, target: "s", args: ControlArgs(pane: "middle")),
            ControlRequest(cmd: .fontInc, target: "s", args: ControlArgs(pane: "middle")),
            ControlRequest(cmd: .fontDec, target: "s", args: ControlArgs(pane: "middle")),
            ControlRequest(cmd: .fontReset, target: "s", args: ControlArgs(pane: "middle"))
        ]
        for request in requests {
            let actions = MockControlActions()
            let dispatcher = ControlDispatcher(actions: actions)

            let response = await dispatcher.dispatch(request)

            #expect(response == ControlResponse(ok: false, error: "invalid pane: middle"),
                    "\(request.cmd.rawValue) must answer its own pane rejection")
            #expect(actions.calls.isEmpty, "\(request.cmd.rawValue) must not reach the action")
        }
    }

    @Test func sessionTypeRejectsNulBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionType, target: "session",
            args: ControlArgs(text: "safe\u{0}danger\n")
        ))

        #expect(response == ControlResponse(ok: false, error: "text must not contain a NUL byte"))
        // no action call is what pins #455: the pre-fix path typed "safe" and still sent the Return.
        #expect(actions.calls.isEmpty)
    }

    @Test func surfaceCursorAndSessionTypeForwardThePaneID() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        _ = await dispatcher.dispatch(ControlRequest(cmd: .surfaceCursor, target: "s1", args: ControlArgs(paneID: "tok")))
        _ = await dispatcher.dispatch(ControlRequest(cmd: .sessionType, target: "s1",
                                                     args: ControlArgs(text: "x", pane: "right", paneID: "tok")))

        #expect(actions.calls == [
            .surfaceCursor(target: "s1", window: nil, paneID: "tok"),
            .sessionType(target: "s1", window: nil,
                         ControlSessionTypeOptions(text: "x", select: false, pane: .right, paneID: "tok")),
        ])
    }

    @Test func windowRemoteOpenPassesATrimmedHostAndRefusesOneSshCannotTake() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextWindowRemoteOpenResponse = ControlResponse(ok: true, result: ControlResult(id: "win"))

        let opened = await dispatcher.dispatch(ControlRequest(cmd: .windowRemoteOpen, args: ControlArgs(host: " buildbox ")))
        let missing = await dispatcher.dispatch(ControlRequest(cmd: .windowRemoteOpen))
        let option = await dispatcher.dispatch(ControlRequest(cmd: .windowRemoteOpen, args: ControlArgs(host: "-oProxyCommand=x")))
        let spaced = await dispatcher.dispatch(ControlRequest(cmd: .windowRemoteOpen, args: ControlArgs(host: "a b")))

        #expect(opened == ControlResponse(ok: true, result: ControlResult(id: "win")))
        #expect(missing?.error == "window.remote.open requires a host")
        #expect(option?.error == "window.remote.open: not a host ssh can be given")
        #expect(spaced?.error == "window.remote.open: not a host ssh can be given")
        #expect(actions.calls == [.windowRemoteOpen(host: "buildbox", originWindow: nil)])
    }
}
