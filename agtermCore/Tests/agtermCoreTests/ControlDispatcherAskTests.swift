import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherAskTests {
    @Test(arguments: [(Optional("right"), Optional<String>.none), (nil, "pane-id")])
    func terminalPaneSelectorsReachHostWithoutSession(pane: String?, paneID: String?) async throws {
        let actions = MockControlActions()
        let args = ControlArgs(buttons: [ControlAskButton(id: "yes", label: "Yes")], pane: pane, paneID: paneID, title: "Choose")
        _ = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: args))
        guard case let .askOpen(ask, target, _, placement, _) = try #require(actions.calls.first) else {
            Issue.record("expected ask.open")
            return
        }
        #expect(ask.style == .terminal)
        #expect(target == nil)
        #expect(placement.pane == pane.flatMap(OverlayPane.init(controlName:)))
        #expect(placement.paneID == paneID)
    }

    @Test(arguments: [0, -1, 86400.5, .infinity, .nan] as [Double])
    func anInvalidTimeoutNeverReachesTheHost(timeout: Double) async {
        let actions = MockControlActions()
        var args = ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], title: "Choose")
        args.timeout = timeout

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: args))

        #expect(response == ControlResponse(ok: false, error: ControlInteraction.timeoutError))
        #expect(actions.calls.isEmpty)
    }

    private func agentArgs(pane: String? = nil, paneID: String? = "pane-id", style: String? = nil, message: String? = nil) -> ControlArgs {
        ControlArgs(message: message, buttons: [ControlAskButton(id: "send", label: "Send")], style: style, window: "w",
                    pane: pane, paneID: paneID, title: "Where?")
    }

    @Test func anAgentAskReachesTheHostWithItsToken() async throws {
        let actions = MockControlActions()
        var args = agentArgs(pane: "right")
        args.token = "lead"
        args.timeout = 30

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askAgent, target: "session", args: args))

        #expect(response == ControlResponse(ok: true))
        guard case let .askAgent(ask, target, window, placement, token) = try #require(actions.calls.first) else {
            Issue.record("expected ask.agent")
            return
        }
        #expect(ask.title == "Where?")
        #expect(ask.deadline != nil)
        #expect(target == "session")
        #expect(window == "w")
        #expect(placement == ControlAskPlacement(pane: .right, paneID: "pane-id"))
        #expect(token == "lead")
    }

    @Test func theAgentAskTokenRoundTripsAndIsAbsentFromOtherReplies() throws {
        var args = agentArgs()
        args.token = "lead"
        let request = ControlRequest(cmd: .askAgent, target: "session-id", args: args)
        #expect(try JSONDecoder().decode(ControlRequest.self, from: JSONEncoder().encode(request)) == request)
        var result = ControlResult(id: "ask-id")
        result.token = "lead"
        #expect(try JSONDecoder().decode(ControlResult.self, from: JSONEncoder().encode(result)) == result)
        #expect(!String(decoding: try JSONEncoder().encode(ControlResult(id: "ask-id")), as: UTF8.self).contains("token"))
    }

    @Test func anAgentAskNeedsAPaneAndTheTerminalStyle() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        func reply(_ args: ControlArgs?) async -> String? {
            await dispatcher.dispatch(ControlRequest(cmd: .askAgent, target: "session", args: args))?.error
        }

        #expect(await reply(agentArgs(paneID: nil)) == "ask.agent requires a pane")
        #expect(await reply(agentArgs(style: "gui")) == "ask.agent takes only the terminal style")
        #expect(await reply(ControlArgs(paneID: "p", title: "Where?")) == "ask.agent requires buttons")
        #expect(await reply(nil) == "ask.agent requires a title")
        #expect(actions.calls.isEmpty)
    }

    @Test func anAgentAskCarriesItsContextWithinTheByteCapAndWithoutControls() async throws {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        func reply(_ context: String, command: Command = .askAgent) async -> ControlResponse? {
            var args = agentArgs()
            args.context = context
            return await dispatcher.dispatch(ControlRequest(cmd: command, target: "session", args: args))
        }
        let full = String(repeating: "é", count: PendingAsk.maxContextBytes / 2)

        #expect(await reply("Two ways:\n\t- ship\n\t- wait")?.ok == true)
        #expect(await reply(full)?.ok == true)
        guard case let .askAgent(ask, _, _, _, _) = try #require(actions.calls.first) else {
            Issue.record("expected ask.agent")
            return
        }
        #expect(ask.context == "Two ways:\n\t- ship\n\t- wait")
        #expect(await reply(full + "e")?.error == "ask context must be at most \(PendingAsk.maxContextBytes) bytes")
        for control in ["\u{1b}[31m", "\r", "\u{85}", "\u{7f}"] {
            #expect(await reply("a\(control)b")?.error == "ask context must not contain control characters")
        }
        #expect(await reply("text", command: .askOpen)?.error == "only ask.agent takes a context")
        #expect(actions.calls.count == 2)
    }

    @Test func anAskMessageMaySpanEightLines() async {
        for command in [Command.askOpen, .askAgent] {
            let actions = MockControlActions()
            let dispatcher = ControlDispatcher(actions: actions)
            func reply(_ message: String) async -> ControlResponse? {
                await dispatcher.dispatch(ControlRequest(cmd: command, args: agentArgs(message: message)))
            }
            let eight = Array(repeating: "line", count: 8).joined(separator: "\n")

            #expect(await reply(eight)?.ok == true)
            #expect(await reply(eight + "\nmore")?.error == "ask message must be at most 8 lines")
            #expect(await reply("a\tb")?.error == "ask text must not contain control characters")
            #expect(await reply("a\rb")?.error == "ask text must not contain control characters")
            #expect(await reply("a\u{1b}[31m")?.error == "ask text must not contain control characters")
            #expect(actions.calls.count == 1)
        }
    }

    @Test func aTimeoutBecomesTheAsksDeadline() async throws {
        let actions = MockControlActions()
        var args = ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], title: "Choose")
        args.timeout = 30
        let before = Date()

        _ = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: args))

        guard case let .askOpen(ask, _, _, _, _) = try #require(actions.calls.first) else {
            Issue.record("expected ask.open")
            return
        }
        let deadline = try #require(ask.deadline)
        #expect(deadline.timeIntervalSince(before) >= 30)
        #expect(deadline.timeIntervalSince(before) < 31)
    }

    @Test(arguments: [-1, 0, 9, 101, Int.max])
    func invalidWidthNeverReachesHost(width: Int) async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: ControlArgs(
            buttons: [ControlAskButton(id: "ok", label: "OK")], title: "Choose", width: width
        )))
        #expect(response == ControlResponse(ok: false, error: "width must be 10 to 100"))
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: [10, 50, 100])
    func fixedWidthReachesHost(width: Int) async throws {
        let actions = MockControlActions()
        _ = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: ControlArgs(
            buttons: [ControlAskButton(id: "ok", label: "OK")], title: "Choose", width: width
        )))
        guard case let .askOpen(ask, _, _, _, _) = try #require(actions.calls.first) else {
            Issue.record("expected ask.open")
            return
        }
        #expect(ask.width == width)
    }

    @Test(arguments: ["", "GUI", "other"])
    func invalidStyleOrAlignmentNeverReachesTheHost(value: String) async {
        for args in [ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], style: value, title: "Choose"),
                     ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], align: value, title: "Choose")] {
            let actions = MockControlActions()
            let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: args))
            #expect(response == ControlResponse(ok: false, error: args.style == nil ? "unknown align" : "unknown style"))
            #expect(actions.calls.isEmpty)
        }
    }

    @Test(arguments: ControlAskStyle.allCases, ControlAskAlignment.allCases)
    func decorationReachesHost(style: ControlAskStyle, align: ControlAskAlignment) async throws {
        let actions = MockControlActions()
        _ = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: ControlArgs(
            buttons: [ControlAskButton(id: "ok", label: "OK")], style: style.rawValue, align: align.rawValue, title: "Choose"
        )))
        guard case let .askOpen(ask, _, _, _, _) = try #require(actions.calls.first) else {
            Issue.record("expected ask.open")
            return
        }
        #expect(ask.style == style)
        #expect(ask.align == align)
    }

    @Test(arguments: [
        (ControlArgs(), "ask.open requires a title"),
        (ControlArgs(title: ""), "ask.open requires a title"),
        (ControlArgs(title: "  "), "ask.open requires a title"),
        (ControlArgs(title: "\t\n"), "ask.open requires a title"),
        (ControlArgs(title: "Choose"), "ask.open requires buttons"),
        (ControlArgs(buttons: [], title: "Choose"), "ask.open requires at least one button"),
        (ControlArgs(buttons: (0..<7).map { ControlAskButton(id: "\($0)", label: "Button \($0)") }, title: "Choose"),
         "too many buttons (max 6)"),
        (ControlArgs(buttons: [ControlAskButton(id: "empty", label: "")], title: "Choose"),
         "ask button label must not be empty"),
        (ControlArgs(buttons: [ControlAskButton(id: "same", label: "First"), ControlAskButton(id: "same", label: "Second")],
                     title: "Choose"), "ask button ids must be unique"),
        (ControlArgs(buttons: [ControlAskButton(id: "yes", label: "Yes")], title: "Bad\ntitle"),
         "ask text must not contain control characters"),
        (ControlArgs(message: "Bad\tmessage", buttons: [ControlAskButton(id: "yes", label: "Yes")], title: "Choose"),
         "ask text must not contain control characters"),
        (ControlArgs(buttons: [ControlAskButton(id: "yes", label: "Bad\u{7f}label")], title: "Choose"),
         "ask text must not contain control characters"),
        (ControlArgs(buttons: [ControlAskButton(id: "yes", label: "Yes")], defaultButton: "missing", title: "Choose"),
         "unknown default button: missing"),
        (ControlArgs(buttons: [ControlAskButton(id: "yes", label: "Yes")], destructiveButton: "missing", title: "Choose"),
         "unknown destructive button: missing"),
        (ControlArgs(buttons: [ControlAskButton(id: "delete", label: "Delete")],
                     defaultButton: "delete", destructiveButton: "delete", title: "Choose"),
         "default button must not be destructive"),
        (ControlArgs(buttons: [ControlAskButton(id: "one", label: "One", hotkey: "y"),
                              ControlAskButton(id: "two", label: "Two", hotkey: "Y")], title: "Choose"),
         "ask button hotkeys must be unique"),
    ])
    func invalidOpenDoesNotReachHost(args: ControlArgs, error: String) async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: args))

        #expect(response == ControlResponse(ok: false, error: error))
        #expect(actions.calls.isEmpty)
    }

    @Test func openWithoutArgsDoesNotReachHost() async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen))

        #expect(response == ControlResponse(ok: false, error: "ask.open requires a title"))
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: ["", "yes", "1", "!", " ", "\r", "\t", "\u{1b}", "→", "é", "a\u{301}", "🦊"])
    func hotkeysMustBeSingleASCIILetters(hotkey: String) async {
        let actions = MockControlActions()
        let args = ControlArgs(buttons: [ControlAskButton(id: "yes", label: "Yes", hotkey: hotkey)], title: "Choose")
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: args))

        #expect(response == ControlResponse(ok: false, error: "ask button hotkey must be one ASCII letter"))
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: [(Optional("right"), Optional<String>.none), (nil, "pane-id"), (nil, "")])
    func guiPaneSelectorsRequireSession(pane: String?, paneID: String?) async {
        let actions = MockControlActions()
        let args = ControlArgs(buttons: [ControlAskButton(id: "yes", label: "Yes")],
                               style: "gui", pane: pane, paneID: paneID, title: "Choose")
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: args))

        #expect(response == ControlResponse(ok: false, error: "--pane requires a session"))
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: ["", "scratch", "overlay", "unknown", "RIGHT"])
    func invalidPaneDoesNotReachHost(pane: String) async {
        let actions = MockControlActions()
        let args = ControlArgs(buttons: [ControlAskButton(id: "yes", label: "Yes")], pane: pane, title: "Choose")
        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .askOpen, target: "active", args: args)
        )

        #expect(response == ControlResponse(ok: false, error: "--pane must be left or right"))
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: [(Command.askResult, "ask.result requires an ask id"), (.askCancel, "ask.cancel requires an ask id")])
    func lookupsRequireAnAskID(command: Command, error: String) async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: command))

        #expect(response == ControlResponse(ok: false, error: error))
        #expect(actions.calls.isEmpty)
    }

    @Test func validOpenPreservesFieldsAndNormalizesHotkeys() async throws {
        let actions = MockControlActions()
        let expected = ControlResponse(ok: true, result: ControlResult(id: "ask-id", pane: "right"))
        actions.nextAskOpenResponse = expected
        let args = ControlArgs(
            follow: true, message: "Changes are unsaved.",
            buttons: [
                ControlAskButton(id: "Save", label: "Save", hotkey: "S"),
                ControlAskButton(id: "cancel", label: "Not now", hotkey: "n"),
                ControlAskButton(id: "delete", label: "Delete"),
            ],
            defaultButton: "Save", destructiveButton: "delete", style: "gui", align: "center",
            window: "window-id", pane: "right", paneID: "pane-id", title: "  Choose  "
        )
        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .askOpen, target: "session-id", args: args)
        )

        #expect(response == expected)
        #expect(actions.calls.count == 1)
        guard case let .askOpen(ask, target, window, placement, follow) = try #require(actions.calls.first) else {
            Issue.record("expected ask.open host call")
            return
        }
        #expect(UUID(uuidString: ask.id) != nil)
        #expect(ask.title == "  Choose  ")
        #expect(ask.message == "Changes are unsaved.")
        #expect(ask.buttons == [
            ControlAskButton(id: "Save", label: "Save", hotkey: "s"),
            ControlAskButton(id: "cancel", label: "Not now", hotkey: "n"),
            ControlAskButton(id: "delete", label: "Delete"),
        ])
        #expect(ask.defaultID == "Save")
        #expect(ask.style == .gui)
        #expect(ask.align == .center)
        #expect(ask.destructiveID == "delete")
        #expect(ask.anchor == nil)
        #expect(target == "session-id")
        #expect(window == "window-id")
        #expect(placement == ControlAskPlacement(pane: .right, paneID: "pane-id"))
        #expect(follow)
    }

    @Test(arguments: [1, 6])
    func validButtonCountsLeaveOmittedOptionsUnset(count: Int) async throws {
        let actions = MockControlActions()
        let buttons = (0..<count).map { ControlAskButton(id: "\($0)", label: "Button \($0)") }
        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .askOpen, args: ControlArgs(buttons: buttons, title: "Choose"))
        )

        #expect(response == ControlResponse(ok: true))
        guard case let .askOpen(ask, target, window, placement, follow) = try #require(actions.calls.first) else {
            Issue.record("expected ask.open host call")
            return
        }
        #expect(ask.buttons == buttons)
        #expect(ask.message == nil)
        #expect(ask.defaultID == nil)
        #expect(ask.style == .terminal)
        #expect(ask.align == .right)
        #expect(ask.width == nil)
        #expect(ask.destructiveID == nil)
        #expect(ask.anchor == nil)
        #expect(target == nil)
        #expect(window == nil)
        #expect(placement == ControlAskPlacement())
        #expect(!follow)
    }

    @Test(arguments: [("left", OverlayPane.left), ("primary", .left), ("top", .left),
                      ("right", .right), ("split", .right), ("bottom", .right)])
    func paneAliasesReachHostAsCanonicalRoles(raw: String, expected: OverlayPane) async throws {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .askOpen, target: "active",
            args: ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], pane: raw, title: "Choose")
        ))

        #expect(response == ControlResponse(ok: true))
        guard case let .askOpen(_, target, _, placement, _) = try #require(actions.calls.first) else {
            Issue.record("expected ask.open host call")
            return
        }
        #expect(target == "active")
        #expect(placement.pane == expected)
    }

    @Test func paneIDPassesThroughWithoutAPaneFallback() async throws {
        let actions = MockControlActions()
        _ = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .askOpen, target: "session-id",
            args: ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], paneID: "identity", title: "Choose")
        ))
        guard case let .askOpen(_, target, _, placement, _) = try #require(actions.calls.first) else {
            Issue.record("expected ask.open host call")
            return
        }
        #expect(target == "session-id")
        #expect(placement == ControlAskPlacement(paneID: "identity"))
    }

    @Test func cancelLabelIsAnOrdinaryDefaultButton() async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .askOpen,
            args: ControlArgs(buttons: [ControlAskButton(id: "cancel", label: "Cancel")],
                              defaultButton: "cancel", title: "Choose")
        ))
        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls.count == 1)
    }

    @Test func repeatedOpenGeneratesDistinctRequestIDs() async throws {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        let request = ControlRequest(cmd: .askOpen,
                                     args: ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], title: "Choose"))
        _ = await dispatcher.dispatch(request)
        _ = await dispatcher.dispatch(request)
        #expect(actions.calls.count == 2)
        guard case let .askOpen(first, _, _, _, _) = try #require(actions.calls.first),
              case let .askOpen(second, _, _, _, _) = try #require(actions.calls.last) else {
            Issue.record("expected two ask.open host calls")
            return
        }
        #expect(first.id != second.id)
    }

    @Test func openReturnsHostFailureUnchanged() async {
        let actions = MockControlActions()
        let expected = ControlResponse(ok: false, error: "ask already pending")
        actions.nextAskOpenResponse = expected
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .askOpen, args: ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], title: "Choose")
        ))
        #expect(response == expected)
        #expect(actions.calls.count == 1)
    }

    @Test(arguments: [
        ControlResponse(ok: true, result: ControlResult(ask: ControlAskResult(result: .pending))),
        ControlResponse(ok: true, result: ControlResult(ask: ControlAskResult(result: .answered, id: "ok", label: "OK", index: 0))),
        ControlResponse(ok: true, result: ControlResult(ask: ControlAskResult(result: .cancelled))),
        ControlResponse(ok: false, error: "unknown ask: ask-id"),
    ])
    func resultRoutesIDAndPreservesHostResponse(expected: ControlResponse) async {
        let actions = MockControlActions()
        actions.nextAskResultResponse = expected
        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .askResult, target: "ask-id", args: ControlArgs(window: "window-id"))
        )
        #expect(response == expected)
        #expect(actions.calls == [.askResult(target: "ask-id", window: "window-id")])
    }

    @Test(arguments: [ControlResponse(ok: true), ControlResponse(ok: false, error: "unknown ask: ask-id")])
    func cancelRoutesIDAndPreservesHostResponse(expected: ControlResponse) async {
        let actions = MockControlActions()
        actions.nextAskCancelResponse = expected
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askCancel, target: "ask-id"))
        #expect(response == expected)
        #expect(actions.calls == [.askCancel(target: "ask-id", window: nil)])
    }

    @Test func formWithoutButtonsGetsOKAndCancelWithOKDefault() async throws {
        let ask = try #require(await openedAsk(ControlArgs(title: "Name", input: "line")))
        #expect(ask.buttons == [ControlAskButton(id: "ok", label: "OK"), ControlAskButton(id: "cancel", label: "Cancel")])
        #expect(ask.defaultID == "ok")
        #expect(ask.cancelID == "cancel")
        #expect(ask.form == .input(AskInputForm(mode: .line)))
    }

    @Test func callerButtonsReplaceTheDefaultsAndCancelMayBeTheDefault() async throws {
        let args = ControlArgs(buttons: [ControlAskButton(id: "save", label: "Save"), ControlAskButton(id: "skip", label: "Skip")],
                               defaultButton: "skip", title: "Name", value: "x", cancelButton: "skip", input: "multiline")
        let ask = try #require(await openedAsk(args))
        #expect(ask.buttons.map(\.id) == ["save", "skip"])
        #expect(ask.defaultID == "skip")
        #expect(ask.cancelID == "skip")
        #expect(ask.form == .input(AskInputForm(mode: .multiline, value: "x")))
    }

    @Test func plainAskStillRequiresButtonsAndHasNoCancelRole() async throws {
        #expect(await rejection(ControlArgs(title: "Go?")) == "ask.open requires buttons")
        let ask = try #require(await openedAsk(ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], title: "Go?")))
        #expect(ask.form == nil)
        #expect(ask.cancelID == nil)
        #expect(ask.defaultID == nil)
    }

    @Test func choicesReachHostWithSubtitlesAndCheckedIDs() async throws {
        let choices = [ControlAskChoice(id: "398", label: "issue #398", subtitle: "waits on you\nhttps://example.com/398"),
                       ControlAskChoice(id: "395", label: "PR #395")]
        let ask = try #require(await openedAsk(ControlArgs(title: "Pick", choices: choices, multiple: true, checked: ["395"])))
        #expect(ask.form == .choices(AskChoiceForm(choices: choices, multiple: true, checked: ["395"])))
    }

    @Test func otherPlaceholderReachesHostWithTheChoices() async throws {
        let choices = [ControlAskChoice(id: "a", label: "A")]
        let ask = try #require(await openedAsk(ControlArgs(title: "Pick", choices: choices, other: "Something else")))
        #expect(ask.form == .choices(AskChoiceForm(choices: choices, other: "Something else")))
    }

    @Test(arguments: [
        (ControlArgs(title: "T", input: "line", other: "x"), "other requires choices"),
        (ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], title: "T", other: "x"), "other requires choices"),
        (ControlArgs(title: "T", choices: [ControlAskChoice(id: "a", label: "A")], other: "  "), "ask other placeholder must not be blank"),
        (ControlArgs(title: "T", choices: [ControlAskChoice(id: "a", label: "A")], other: "a\tb"), "ask text must not contain control characters"),
    ])
    func invalidOtherNeverReachesHost(args: ControlArgs, error: String) async {
        #expect(await rejection(args) == error)
    }

    @Test(arguments: [
        (ControlArgs(title: "T", input: "line", choices: [ControlAskChoice(id: "a", label: "A")]), "input and choices are exclusive"),
        (ControlArgs(title: "T", input: "wide"), "unknown input"),
        (ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], title: "T", value: "x"), "value requires input"),
        (ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK")], title: "T", placeholder: "x"), "placeholder requires input"),
        (ControlArgs(title: "T", input: "line", checked: ["a"]), "checked requires choices"),
        (ControlArgs(title: "T", input: "line", multiple: true), "multiple requires choices"),
        (ControlArgs(title: "T", choices: []), "ask choices must be 1 to 50"),
        (ControlArgs(title: "T", choices: [ControlAskChoice(id: "a", label: "")]), "ask choice label must not be empty"),
        (ControlArgs(title: "T", choices: [ControlAskChoice(id: "a", label: "A"), ControlAskChoice(id: "a", label: "B")]),
         "ask choice ids must be unique"),
        (ControlArgs(title: "T", choices: [ControlAskChoice(id: "a", label: "A")], checked: ["b"]), "unknown checked choice: b"),
        (ControlArgs(title: "T", choices: [ControlAskChoice(id: "a", label: "A")], multiple: true, checked: ["a", "a"]),
         "ask checked ids must be unique"),
        (ControlArgs(title: "T", choices: [ControlAskChoice(id: "a", label: "A"), ControlAskChoice(id: "b", label: "B")],
                     checked: ["a", "b"]), "radio choices accept one checked id"),
        (ControlArgs(title: "T", cancelButton: "nope", input: "line"), "unknown cancel button: nope"),
        (ControlArgs(buttons: [ControlAskButton(id: "ok", label: "OK", hotkey: "o")], title: "T", input: "line"),
         "ask input does not take hotkeys"),
    ])
    func invalidFormNeverReachesHost(args: ControlArgs, error: String) async {
        #expect(await rejection(args) == error)
    }

    @Test(arguments: [
        ControlArgs(title: "T", value: "a\tb", input: "line"),
        ControlArgs(title: "T", value: "a\nb", input: "line"),
        ControlArgs(title: "T", value: "a\u{7}b", input: "multiline"),
        ControlArgs(title: "T", input: "multiline", placeholder: "a\nb"),
        ControlArgs(title: "T", choices: [ControlAskChoice(id: "a", label: "A\nB")]),
        ControlArgs(title: "T", choices: [ControlAskChoice(id: "a", label: "A", subtitle: "x\ty")]),
    ])
    func controlCharactersOutsideTheirAllowedFieldsAreRejected(args: ControlArgs) async {
        #expect(await rejection(args) == "ask text must not contain control characters")
    }

    @Test func multilineValueAndSubtitleKeepTheirAllowedControls() async throws {
        let input = try #require(await openedAsk(ControlArgs(title: "T", value: "a\nb\tc", input: "multiline")))
        #expect(input.form == .input(AskInputForm(mode: .multiline, value: "a\nb\tc")))
        let list = try #require(await openedAsk(ControlArgs(title: "T", choices: [ControlAskChoice(id: "a", label: "A", subtitle: "x\ny")])))
        #expect(list.form != nil)
    }

    @Test func valueIsCappedInUTF8Bytes() async throws {
        let fits = String(repeating: "é", count: AskInputForm.maxTextBytes / 2)
        #expect(try await openedAsk(ControlArgs(title: "T", value: fits, input: "line")) != nil)
        #expect(await rejection(ControlArgs(title: "T", value: fits + "x", input: "line")) == "ask text too long (max 65536 bytes)")
    }

    @Test func fiftyChoicesAreAcceptedAndFiftyOneRejected() async throws {
        let fifty = (0..<50).map { ControlAskChoice(id: "\($0)", label: "item \($0)") }
        #expect(try await openedAsk(ControlArgs(title: "T", choices: fifty)) != nil)
        #expect(await rejection(ControlArgs(title: "T", choices: fifty + [ControlAskChoice(id: "x", label: "x")]))
            == "ask choices must be 1 to 50")
    }

    private func openedAsk(_ args: ControlArgs) async throws -> PendingAsk? {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: args))
        guard response?.ok == true, case let .askOpen(ask, _, _, _, _) = try #require(actions.calls.first) else { return nil }
        return ask
    }

    private func rejection(_ args: ControlArgs) async -> String? {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .askOpen, args: args))
        #expect(actions.calls.isEmpty)
        return response?.ok == false ? response?.error : nil
    }
}
