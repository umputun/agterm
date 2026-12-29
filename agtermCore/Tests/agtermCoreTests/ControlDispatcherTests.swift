import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherTests {
    @Test func actionRunIgnoresNullParams() async throws {
        let actions = MockControlActions()
        let json = #"{"cmd":"action.run","args":{"name":"toggle_sidebar","params":null}}"#
        let request = try JSONDecoder().decode(ControlRequest.self, from: Data(json.utf8))
        #expect(await ControlDispatcher(actions: actions).dispatch(request)?.ok == true)
        #expect(actions.calls == [.actionRun(.toggleSidebar)])
    }

    @Test func actionsUseTheCurrentUIAndRejectExplicitAddresses() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        let args = ControlArgs(name: "toggle_split")
        let result = await dispatcher.dispatch(ControlRequest(cmd: .actionRun, args: args))
        #expect(result?.ok == true)
        for request in [ControlRequest(cmd: .actionRun, target: "abc", args: args),
                        ControlRequest(cmd: .actionRun, args: ControlArgs(name: "toggle_split", window: "abc")),
                        ControlRequest(cmd: .actionRun, args: ControlArgs(name: "unknown")),
                        ControlRequest(cmd: .actionRun)] {
            let refused = await dispatcher.dispatch(request)
            #expect(refused?.ok == false)
        }
        #expect(actions.calls == [.actionRun(.toggleSplit)])
    }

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

    // a command its handler does not expect ends the app with every terminal in it
    @Test(arguments: [
        "{}",
        #"""
        {"mode":"?","pane":"?","paneID":"?","to":"?","axis":"?","status":"?","tint":"?","text":"a\u0000b","lines":-1,"limit":-1,
        "sizePercent":0,"percent":900,"width":-5,"height":-5,"ratio":9,"position":"?","page":"?","run":"?","kinds":["?"],
        "spinner":"?","context":"a\nb","title":"t","query":"","host":"-x","opacity":9}
        """#,
        #"""
        {"mode":"toggle","pane":"left","to":"next","status":"active","tint":"red","text":"a","lines":5,"sizePercent":50,
        "width":100,"height":100,"x":1,"y":1,"sidebarWidth":200,"ratio":0.5,"name":"n","title":"t","body":"b","message":"m",
        "query":"q","host":"box","value":"v","command":"top","workspace":"w","html":"/tmp/a.html","prompt":"p",
        "items":[{"id":"a","label":"A"}],"identity":"left","context":"c"}
        """#,
        #"""
        {"mode":"on","to":"top","name":"n","input":"line","choices":[{"id":"a","label":"A"}],"title":"t","full":true,"all":true,
        "buttons":[{"id":"y","label":"Y","hotkey":"y"}],"parent":"p","image":"/tmp/a.png","current":true,"percent":40,
        "before":"b","close":true}
        """#,
        #"""
        {"pdf":"/tmp/a.pdf","targets":["a","b"],"workspace":"w","kinds":["status"],"run":"8B0B4B57-6E0B-4B7E-9B34-0D2C3B0E9E7A",
        "after":"1","input":"text","buttons":[{"id":"y","label":"Y"}],"title":"t","mode":"show"}
        """#
    ])
    func everyCommandIsAnsweredWhateverItsArguments(json: String) async throws {
        let args = try JSONDecoder().decode(ControlArgs.self, from: Data(json.utf8))
        let dispatcher = ControlDispatcher(actions: MockControlActions(), bus: MessageBus())
        for command in Command.allCases where command != .debugAppearance {
            let reply = await dispatcher.dispatch(ControlRequest(cmd: command, target: "session", args: args))
            #expect(reply != nil, "\(command)")
        }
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

    // an agterm-linux host that implements only the unpinned run must refuse a pinned one, never run it in the focused pane
    @Test func aHostThatCannotPlacePanesRefusesAPinnedCustomCommand() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let pinned = await dispatcher.dispatch(ControlRequest(cmd: .keymapRunPane, target: "a", args: ControlArgs(name: "Deploy", paneID: "P")))
        #expect(pinned == ControlResponse(ok: false, error: ControlActionsUnsupported.message("keymap.run.pane")))
        #expect(actions.calls.isEmpty)

        let plain = await dispatcher.dispatch(ControlRequest(cmd: .keymapRun, target: "a", args: ControlArgs(name: "Deploy")))
        #expect(plain?.ok == true)
    }
}
