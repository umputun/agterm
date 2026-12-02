import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherCompanionsTests {
    @Test func companionNewRoutesItsOptionsAndTint() async {
        let actions = MockControlActions()
        let request = ControlRequest(cmd: .sessionCompanionNew, target: "p1", args: ControlArgs(
            name: "logs", cwd: "/tmp", noSelect: true, command: "tail -f log", wait: true, window: "win", tint: "red"))

        let response = await ControlDispatcher(actions: actions).dispatch(request)

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.companionNew(target: "p1", options: CompanionOptions(
            cwd: "/tmp", command: "tail -f log", name: "logs", wait: true, select: false,
            tint: SidebarTint(color: .red)), window: "win")])
    }

    @Test(arguments: [
        ControlArgs(workspace: "w"), ControlArgs(workspaceName: "w"), ControlArgs(createWorkspace: true),
        ControlArgs(after: "a"), ControlArgs(before: "b"),
    ])
    func companionNewRefusesWorkspaceAndPlacement(args: ControlArgs) async {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .sessionCompanionNew, target: "p1", args: args))

        #expect(response?.error == "a companion takes no workspace or placement: it lands under its parent")
        #expect(actions.calls.isEmpty)
    }

    @Test func companionNewRefusesWaitWithoutCommandAndABadTintBeforeCreating() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let wait = await dispatcher.dispatch(ControlRequest(cmd: .sessionCompanionNew, args: ControlArgs(wait: true)))
        let tint = await dispatcher.dispatch(ControlRequest(cmd: .sessionCompanionNew, args: ControlArgs(tint: "mauve")))

        #expect(wait?.error == "--wait requires --command")
        #expect(tint?.ok == false)
        #expect(actions.calls.isEmpty)
    }

    @Test func companionDuplicateRoutesTargetAndWindow() async throws {
        let actions = MockControlActions()

        let dispatcher = ControlDispatcher(actions: actions)
        let response = await dispatcher.dispatch(
            ControlRequest(cmd: .sessionCompanionDuplicate, target: "p1", args: ControlArgs(window: "win")))
        _ = await dispatcher.dispatch(ControlRequest(cmd: .sessionCompanionDuplicate, args: ControlArgs(noSelect: true)))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.companionDuplicate(target: "p1", window: "win", select: true),
                                  .companionDuplicate(target: nil, window: nil, select: false)])
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: Data(#"{"cmd":"session.companion.duplicate"}"#.utf8))
        #expect(decoded.cmd == .sessionCompanionDuplicate)
    }

    @Test(arguments: [Bool?.none, true])
    func companionPageAttachRoutesTargetWindowAndTheViewersSupport(_ accepts: Bool?) async {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .sessionCompanionPageAttach, target: "pg", args: ControlArgs(window: "win", acceptFiles: accepts)))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.companionPageAttach(target: "pg", window: "win", acceptsFiles: accepts == true)])
    }

    @Test func sessionCollapseAndExpandRouteExpandedFlag() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let collapsed = await dispatcher.dispatch(ControlRequest(cmd: .sessionCollapse, target: "p1", args: ControlArgs(window: "win")))
        let expanded = await dispatcher.dispatch(ControlRequest(cmd: .sessionExpand, target: "active"))

        #expect(collapsed == ControlResponse(ok: true))
        #expect(expanded == ControlResponse(ok: true))
        #expect(actions.calls == [
            .sessionExpansion(target: "p1", window: "win", expanded: false),
            .sessionExpansion(target: "active", window: nil, expanded: true),
        ])
    }

    @Test func companionNewRawStringMapsToItsCommand() throws {
        let request = try JSONDecoder().decode(ControlRequest.self, from: Data(#"{"cmd":"session.companion.new","target":"p1"}"#.utf8))
        #expect(request.cmd == .sessionCompanionNew)
        #expect(request.target == "p1")
    }

    @Test func parentAndClosedRoundTripAndAreOmittedWhenUnset() throws {
        let result = ControlResult(id: "c1", parent: "p1", closed: ["p1", "c1"])
        #expect(try JSONDecoder().decode(ControlResult.self, from: JSONEncoder().encode(result)) == result)
        let bare = try String(decoding: JSONEncoder().encode(ControlResult(id: "s1")), as: UTF8.self)
        #expect(!bare.contains("parent"))
        #expect(!bare.contains("closed"))
    }

    @Test func sessionCollapseExpandRawStringsMapToCommands() throws {
        let collapse = try JSONDecoder().decode(ControlRequest.self, from: Data(#"{"cmd":"session.collapse","target":"9f3c"}"#.utf8))
        let expand = try JSONDecoder().decode(ControlRequest.self, from: Data(#"{"cmd":"session.expand"}"#.utf8))
        #expect(collapse.cmd == .sessionCollapse)
        #expect(collapse.target == "9f3c")
        #expect(expand.cmd == .sessionExpand)
    }

    @Test func companionPageRoutesAFullSizePage() async {
        let actions = MockControlActions()
        let request = ControlRequest(cmd: .sessionCompanionPage, target: "p1", args: ControlArgs(
            follow: true, window: "win", color: "#112233", html: "/tmp/a/page.html", javascript: true))

        let response = await ControlDispatcher(actions: actions).dispatch(request)

        #expect(response == ControlResponse(ok: true))
        guard case .companionPage(let target, let window, let options)? = actions.calls.first else {
            Issue.record("no page companion call: \(actions.calls)")
            return
        }
        #expect(target == "p1")
        #expect(window == "win")
        #expect(options.page == .file(path: "/tmp/a/page.html", grantRoot: nil))
        #expect(options.pane == nil && options.sizePercent == nil && options.follow && options.javascript)
        #expect(options.backgroundColor == "#112233")
    }

    @Test(arguments: [
        ControlArgs(pane: "right", html: "/tmp/p.html"), ControlArgs(sizePercent: 50, html: "/tmp/p.html"),
        ControlArgs(width: 300, html: "/tmp/p.html"), ControlArgs(command: "top"),
    ])
    func companionPageRefusesAProgramOrAnythingButFullSize(args: ControlArgs) async {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .sessionCompanionPage, target: "p1", args: args))

        #expect(response?.ok == false)
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: [Command.sessionCompanionPage, .sessionPage])
    func aPageRowCarriesAcceptFiles(_ cmd: Command) async {
        let actions = MockControlActions()
        let request = ControlRequest(cmd: cmd, target: "p1", args: ControlArgs(html: "/tmp/a/page.html", javascript: true,
                                                                               acceptFiles: true))

        let response = await ControlDispatcher(actions: actions).dispatch(request)

        #expect(response == ControlResponse(ok: true))
        let options: ControlSessionOverlayOpenOptions? = switch actions.calls.first {
        case .companionPage(_, _, let options)?, .pageSession(_, _, let options)?: options
        default: nil
        }
        #expect(options?.acceptFiles == true)
        #expect(options?.javascript == true)
    }

    @Test(arguments: [Command.sessionCompanionPage, .sessionPage])
    func aPageRowRefusesAcceptFilesWithoutAJavaScriptFilePage(_ cmd: Command) async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let noJS = await dispatcher.dispatch(ControlRequest(cmd: cmd, target: "p1", args: ControlArgs(
            html: "/tmp/a/page.html", acceptFiles: true)))
        let url = await dispatcher.dispatch(ControlRequest(cmd: cmd, target: "p1", args: ControlArgs(
            url: "https://example.com/", javascript: true, acceptFiles: true)))

        #expect(noJS == ControlResponse(ok: false, error: OverlayHtmlError.acceptFilesRequiresJS))
        #expect(url == ControlResponse(ok: false, error: OverlayHtmlError.acceptFilesRequiresHtml))
        #expect(actions.calls.isEmpty)
    }

    @Test func companionPageRawStringMapsToItsCommand() throws {
        let request = try JSONDecoder().decode(ControlRequest.self, from: Data(#"{"cmd":"session.companion.page","target":"p1"}"#.utf8))
        #expect(request.cmd == .sessionCompanionPage)
    }

    @Test func pageSessionRoutesAFullSizePageWithItsGrant() async {
        let actions = MockControlActions()
        let request = ControlRequest(cmd: .sessionPage, target: "p1", args: ControlArgs(
            cwd: "/tmp/a", follow: true, window: "win", color: "#112233", html: "/tmp/a/page.html", javascript: true))

        let response = await ControlDispatcher(actions: actions).dispatch(request)

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.pageSession(target: "p1", window: "win", options: ControlSessionOverlayOpenOptions(
            command: "", cwd: nil, wait: false, sizePercent: nil, backgroundColor: "#112233", follow: true,
            page: .file(path: "/tmp/a/page.html", grantRoot: "/tmp/a"), javascript: true))])
    }

    @Test func pageSessionRoutesAURLPage() async throws {
        let actions = MockControlActions()

        _ = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .sessionPage, args: ControlArgs(url: "https://example.com/", persistent: true)))

        guard case .pageSession(let target, _, let options)? = actions.calls.first else {
            Issue.record("no page session call: \(actions.calls)")
            return
        }
        #expect(target == nil)
        #expect(options.page == .url(try #require(URL(string: "https://example.com/"))))
        #expect(options.persistent && !options.follow)
    }

    @Test(arguments: [
        (ControlArgs(command: "top"), OverlayHtmlError.pageSessionNeedsPage),
        (ControlArgs(image: "/tmp/a.png"), OverlayHtmlError.pageSessionNeedsPage),
        (ControlArgs(markdownFile: "/tmp/r.md"), OverlayHtmlError.pageSessionNeedsPage),
        (ControlArgs(textFile: "/tmp/a.go"), OverlayHtmlError.pageSessionNeedsPage),
        (ControlArgs(pdf: "/tmp/a.pdf"), OverlayHtmlError.pageSessionNeedsPage),
        (ControlArgs(pane: "right", html: "/tmp/p.html"), "a page session is full size: it takes no --pane, --size-percent, --width or --height"),
        (ControlArgs(sizePercent: 50, html: "/tmp/p.html"), "a page session is full size: it takes no --pane, --size-percent, --width or --height"),
        (ControlArgs(height: 300, html: "/tmp/p.html"), "a page session is full size: it takes no --pane, --size-percent, --width or --height"),
        (ControlArgs(color: "red", html: "/tmp/p.html"), "invalid color: red (#rrggbb)"),
    ])
    func pageSessionRefusesAnythingButAFullSizeFileOrURLPage(args: ControlArgs, error: String) async {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionPage, target: "p1", args: args))

        #expect(response == ControlResponse(ok: false, error: error))
        #expect(actions.calls.isEmpty)
    }

    @Test func pageSessionRawStringMapsToItsCommand() throws {
        let request = try JSONDecoder().decode(ControlRequest.self, from: Data(#"{"cmd":"session.page","target":"p1"}"#.utf8))
        #expect(request.cmd == .sessionPage)
    }

    @Test func companionConvertRoutesTargetAndWindow() async throws {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(
            ControlRequest(cmd: .sessionCompanionConvert, target: "s1", args: ControlArgs(window: "win")))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.companionConvert(target: "s1", window: "win")])
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: Data(#"{"cmd":"session.companion.convert"}"#.utf8))
        #expect(decoded.cmd == .sessionCompanionConvert)
    }

    @Test func companionMoveRoutesParentIndexAndWindow() async throws {
        let actions = MockControlActions()
        var args = ControlArgs(window: "win")
        args.parent = " p2 "
        args.index = 1

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionCompanionMove, target: "c1", args: args))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.companionMove(target: "c1", parent: "p2", index: 1, window: "win")])
        #expect(!ControlDispatcher.refusesArguments(ControlRequest(cmd: .sessionCompanionMove, target: "c1", args: args)))
        let decoded = try JSONDecoder().decode(ControlRequest.self, from: Data(
            #"{"cmd":"session.companion.move","target":"c1","args":{"parent":"p2","index":0}}"#.utf8))
        #expect(decoded.cmd == .sessionCompanionMove)
        #expect(decoded.args?.parent == "p2")
        #expect(decoded.args?.index == 0)
    }

    nonisolated private static func moveArgs(parent: String?, index: Int? = nil, workspace: String? = nil) -> ControlArgs {
        var args = ControlArgs(workspace: workspace)
        args.parent = parent
        args.index = index
        return args
    }

    @Test(arguments: [
        (moveArgs(parent: nil), "session.companion.move needs a parent"),
        (moveArgs(parent: "  "), "session.companion.move needs a parent"),
        (moveArgs(parent: "p2", index: -1), "index must be 0 or more"),
        (moveArgs(parent: "p2", workspace: "w1"), "session.companion.move takes no workspace, --to, --after or --before"),
    ])
    func companionMoveRefusesBadArgumentsBeforeActing(args: ControlArgs, error: String) async {
        let actions = MockControlActions()
        let request = ControlRequest(cmd: .sessionCompanionMove, target: "c1", args: args)

        let response = await ControlDispatcher(actions: actions).dispatch(request)

        #expect(response == ControlResponse(ok: false, error: error))
        #expect(ControlDispatcher.refusesArguments(request))
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: [ControlArgs(to: "up"), ControlArgs(after: "a"), ControlArgs(before: "b"), ControlArgs(targets: ["c1", "c2"]),
                      ControlArgs(targets: ["c1"]), ControlArgs(targets: [])])
    func companionMoveRefusesPlacementAndTargetLists(args: ControlArgs) async {
        let actions = MockControlActions()
        var args = args
        args.parent = "p2"
        let request = ControlRequest(cmd: .sessionCompanionMove, target: "c1", args: args)

        let response = await ControlDispatcher(actions: actions).dispatch(request)

        #expect(response?.ok == false)
        #expect(ControlDispatcher.refusesArguments(request))
        #expect(actions.calls.isEmpty)
    }

    @Test(arguments: [
        (ControlArgs(), ControlCompanionPromotion.afterOwnGroup),
        (ControlArgs(workspace: "w1"), .workspace("w1")),
        (ControlArgs(after: "a1"), .beside("a1", after: true)),
        (ControlArgs(before: "b1"), .beside("b1", after: false)),
    ])
    func companionPromoteRoutesItsPlacement(args: ControlArgs, placement: ControlCompanionPromotion) async {
        let actions = MockControlActions()
        var args = args
        args.window = "win"

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionCompanionPromote, target: "c1", args: args))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.companionPromote(target: "c1", placement: placement, window: "win")])
    }

    nonisolated private static func promoteArgs(_ edit: (inout ControlArgs) -> Void) -> ControlArgs {
        var args = ControlArgs()
        edit(&args)
        return args
    }

    @Test(arguments: [
        (promoteArgs { $0.parent = "p2" }, "session.companion.promote takes no --parent, --index or --to"),
        (promoteArgs { $0.index = 0 }, "session.companion.promote takes no --parent, --index or --to"),
        (promoteArgs { $0.to = "up" }, "session.companion.promote takes no --parent, --index or --to"),
        (promoteArgs { $0.targets = ["c1"] }, "session.companion.promote moves one session, named by target"),
        (promoteArgs { $0.workspace = "w1"; $0.after = "a1" }, "session.companion.promote takes one of a workspace, --after or --before"),
        (promoteArgs { $0.after = "a1"; $0.before = "b1" }, "session.companion.promote takes one of a workspace, --after or --before"),
    ])
    func companionPromoteRefusesBadArgumentsBeforeActing(args: ControlArgs, error: String) async {
        let actions = MockControlActions()
        let request = ControlRequest(cmd: .sessionCompanionPromote, target: "c1", args: args)

        let response = await ControlDispatcher(actions: actions).dispatch(request)

        #expect(response == ControlResponse(ok: false, error: error))
        #expect(ControlDispatcher.refusesArguments(request))
        #expect(actions.calls.isEmpty)
    }
}
