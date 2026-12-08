import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ControlDispatcherTests {
    @Test func treeRoutesThroughActionsWithWindowArgument() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        let tree = ControlTree(workspaces: [
            ControlWorkspaceNode(id: "workspace", name: "Workspace", active: true, sessions: [])
        ])
        actions.nextTreeResponse = ControlResponse(ok: true, result: ControlResult(tree: tree))

        let response = await dispatcher.dispatch(ControlRequest(cmd: .tree, args: ControlArgs(window: "abc")))

        #expect(response == ControlResponse(ok: true, result: ControlResult(tree: tree)))
        #expect(actions.calls == [.tree(window: "abc")])
    }

    @Test func sidebarVisibilityParsesModesAndKeepsExactResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSidebarVisibilityResponse = ControlResponse(ok: true)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sidebar, args: ControlArgs(mode: "hide")))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.sidebarVisibility(.off)])
    }

    @Test func sidebarVisibilityDefaultsToToggle() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        _ = await dispatcher.dispatch(ControlRequest(cmd: .sidebar))

        #expect(actions.calls == [.sidebarVisibility(.toggle)])
    }

    @Test func sidebarVisibilityRejectsInvalidModeWithoutCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sidebar, args: ControlArgs(mode: "yes")))

        #expect(response == ControlResponse(ok: false, error: "invalid sidebar mode: yes"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sidebarViewModeParsesModesAndKeepsExactResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSidebarViewModeResponse = ControlResponse(ok: true)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sidebarMode, args: ControlArgs(mode: "flagged")))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.sidebarViewMode(.flagged)])
    }

    @Test func sidebarViewModeDefaultsToToggle() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        _ = await dispatcher.dispatch(ControlRequest(cmd: .sidebarMode))

        #expect(actions.calls == [.sidebarViewMode(.toggle)])
    }

    @Test func sidebarViewModeRejectsInvalidModeWithoutCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sidebarMode, args: ControlArgs(mode: "wide")))

        #expect(response == ControlResponse(ok: false, error: "invalid sidebar mode: wide"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sidebarExpandAndCollapseRouteWithWindowArgument() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextExpandResponse = ControlResponse(ok: true)
        actions.nextCollapseResponse = ControlResponse(ok: false, error: "window not open - window.select it first")

        let expand = await dispatcher.dispatch(ControlRequest(cmd: .sidebarExpand, args: ControlArgs(window: "win")))
        let collapse = await dispatcher.dispatch(ControlRequest(cmd: .sidebarCollapse, args: ControlArgs(window: "win")))

        #expect(expand == ControlResponse(ok: true))
        #expect(collapse == ControlResponse(ok: false, error: "window not open - window.select it first"))
        #expect(actions.calls == [.expand(window: "win"), .collapse(window: "win")])
    }

    @Test func sessionNewRoutesValidatedOptions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionNewResponse = ControlResponse(ok: true, result: ControlResult(id: "new-session"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew,
            args: ControlArgs(name: "api", cwd: "/tmp", workspaceName: "servers", createWorkspace: true,
                              command: "top", window: "win")
        ))

        let options = ControlSessionCreateOptions(window: "win", cwd: "/tmp", workspace: nil,
                                                  workspaceName: "servers", createWorkspace: true,
                                                  command: "top", name: "api")
        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "new-session")))
        #expect(actions.calls == [.sessionNew(options)])
    }

    @Test func sessionNewRoutesNoSelect() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionNewResponse = ControlResponse(ok: true, result: ControlResult(id: "bg-session"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew, args: ControlArgs(noSelect: true)
        ))

        let options = ControlSessionCreateOptions(window: nil, cwd: nil, workspace: nil, workspaceName: nil,
                                                  createWorkspace: nil, command: nil, name: nil, noSelect: true)
        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "bg-session")))
        #expect(actions.calls == [.sessionNew(options)])
    }

    @Test func sessionNewRejectsAmbiguousWorkspaceArguments() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew,
            args: ControlArgs(workspace: "active", workspaceName: "servers")
        ))

        #expect(response == ControlResponse(ok: false, error: "use either --workspace or --workspace-name, not both"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionNewThreadsWaitWithCommand() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionNewResponse = ControlResponse(ok: true, result: ControlResult(id: "held"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew,
            args: ControlArgs(command: "make test", wait: true)
        ))

        let options = ControlSessionCreateOptions(window: nil, cwd: nil, workspace: nil, workspaceName: nil,
                                                  createWorkspace: nil, command: "make test", wait: true, name: nil)
        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "held")))
        #expect(actions.calls == [.sessionNew(options)])
    }

    @Test func sessionNewRejectsWaitWithoutCommand() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew,
            args: ControlArgs(wait: true)
        ))

        #expect(response == ControlResponse(ok: false, error: "--wait requires --command"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionNewRejectsCreateWorkspaceWithoutName() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew,
            args: ControlArgs(createWorkspace: true)
        ))

        #expect(response == ControlResponse(ok: false, error: "--create-workspace requires --workspace-name"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionDuplicateRoutesTargetAndWindow() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionDuplicateResponse = ControlResponse(ok: true, result: ControlResult(id: "dupe"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionDuplicate, target: "abc", args: ControlArgs(window: "win")
        ))

        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "dupe")))
        #expect(actions.calls == [.sessionDuplicate(target: "abc", window: "win")])
    }

    // `session.duplicate` takes no options — the target names its own workspace and cwd.
    @Test func sessionDuplicateRoutesWithoutArgs() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sessionDuplicate))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.sessionDuplicate(target: nil, window: nil)])
    }

    @Test func sessionNewRoutesPlacementOptions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionNewResponse = ControlResponse(ok: true, result: ControlResult(id: "new-session"))

        let after = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew,
            args: ControlArgs(after: "active")
        ))
        let before = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew,
            args: ControlArgs(before: "anchor")
        ))

        #expect(after == ControlResponse(ok: true, result: ControlResult(id: "new-session")))
        #expect(before == ControlResponse(ok: true, result: ControlResult(id: "new-session")))
        #expect(actions.calls == [
            .sessionNew(ControlSessionCreateOptions(window: nil, cwd: nil, workspace: nil, workspaceName: nil,
                                                    createWorkspace: nil, command: nil, name: nil, after: "active")),
            .sessionNew(ControlSessionCreateOptions(window: nil, cwd: nil, workspace: nil, workspaceName: nil,
                                                    createWorkspace: nil, command: nil, name: nil, before: "anchor"))
        ])
    }

    @Test func sessionNewRejectsConflictingPlacementArguments() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let bothAnchors = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew,
            args: ControlArgs(after: "a", before: "b")
        ))
        let anchorAndWorkspace = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew,
            args: ControlArgs(workspace: "dest", after: "a")
        ))
        let anchorAndWorkspaceName = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionNew,
            args: ControlArgs(workspaceName: "servers", before: "a")
        ))

        #expect(bothAnchors == ControlResponse(ok: false, error: "use either --after or --before, not both"))
        #expect(anchorAndWorkspace == ControlResponse(
            ok: false, error: "session.new takes --after/--before or a workspace, not both"))
        #expect(anchorAndWorkspaceName == ControlResponse(
            ok: false, error: "session.new takes --after/--before or a workspace, not both"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionMoveRoutesPlacementForms() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let after = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            target: "session",
            args: ControlArgs(window: "win", after: "anchor")
        ))
        let before = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            target: "session",
            args: ControlArgs(before: "anchor")
        ))

        #expect(after == ControlResponse(ok: true))
        #expect(before == ControlResponse(ok: true))
        #expect(actions.calls == [
            .sessionMove(target: "session", window: "win", .place(anchor: "anchor", after: true)),
            .sessionMove(target: "session", window: nil, .place(anchor: "anchor", after: false))
        ])
    }

    @Test func sessionMoveRejectsConflictingPlacementForms() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let bothAnchors = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            target: "active",
            args: ControlArgs(after: "a", before: "b")
        ))
        let anchorAndTo = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            target: "active",
            args: ControlArgs(to: "up", after: "a")
        ))
        let anchorAndWorkspace = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            target: "active",
            args: ControlArgs(workspace: "dest", before: "a")
        ))

        #expect(bothAnchors == ControlResponse(ok: false, error: "use either --after or --before, not both"))
        #expect(anchorAndTo == ControlResponse(
            ok: false, error: "session.move takes --after/--before or --to, not both"))
        #expect(anchorAndWorkspace == ControlResponse(
            ok: false, error: "session.move takes --after/--before or a workspace, not both"))
        #expect(actions.calls.isEmpty)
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

    @Test func sessionGoAndRenameRejectInvalidInputsWithoutCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let missingDirection = await dispatcher.dispatch(ControlRequest(cmd: .sessionGo))
        let badDirection = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionGo,
            args: ControlArgs(to: "sideways")
        ))
        let zeroPosition = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionGo,
            args: ControlArgs(to: "0")
        ))
        let missingName = await dispatcher.dispatch(ControlRequest(cmd: .sessionRename, target: "session"))

        let usage = ControlResponse(ok: false, error: "session.go requires --to next|prev|first|last|next-attention|prev-attention|back|forward|N")
        #expect(missingDirection == usage)
        #expect(badDirection == usage)
        #expect(zeroPosition == usage)
        #expect(missingName == ControlResponse(ok: false, error: "session.rename requires a name"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionGoRoutesHistoryDirections() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let back = await dispatcher.dispatch(ControlRequest(cmd: .sessionGo, args: ControlArgs(window: "win", to: "back")))
        let forward = await dispatcher.dispatch(ControlRequest(cmd: .sessionGo, args: ControlArgs(to: "forward")))

        #expect(back == ControlResponse(ok: true))
        #expect(forward == ControlResponse(ok: true))
        #expect(actions.calls == [.sessionGo(window: "win", .back), .sessionGo(window: nil, .forward)])
    }

    @Test func sessionGoRoutesAPosition() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sessionGo, args: ControlArgs(window: "win", to: "3")))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.sessionGo(window: "win", .position(3))])
    }

    @Test func workspaceCommandsRouteThroughActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let created = await dispatcher.dispatch(ControlRequest(
            cmd: .workspaceNew,
            args: ControlArgs(name: "api", window: "win")
        ))
        let selected = await dispatcher.dispatch(ControlRequest(
            cmd: .workspaceSelect,
            target: "workspace",
            args: ControlArgs(window: "win")
        ))
        let renamed = await dispatcher.dispatch(ControlRequest(
            cmd: .workspaceRename,
            target: "workspace",
            args: ControlArgs(name: "  renamed  ")
        ))
        let deleted = await dispatcher.dispatch(ControlRequest(cmd: .workspaceDelete, target: "workspace"))

        #expect(created == ControlResponse(ok: true))
        #expect(selected == ControlResponse(ok: true))
        #expect(renamed == ControlResponse(ok: true))
        #expect(deleted == ControlResponse(ok: true))
        #expect(actions.calls == [
            .workspaceNew(window: "win", "api", collapsed: false),
            .workspaceSelect(target: "workspace", window: "win"),
            .workspaceRename(target: "workspace", window: nil, "renamed"),
            .workspaceDelete(target: "workspace", window: nil)
        ])
    }

    @Test func workspaceGoRoutesBothDirectionsThroughActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let next = await dispatcher.dispatch(ControlRequest(cmd: .workspaceGo, args: ControlArgs(window: "win", to: "next")))
        let prev = await dispatcher.dispatch(ControlRequest(cmd: .workspaceGo, args: ControlArgs(to: "prev")))
        let spelled = await dispatcher.dispatch(ControlRequest(cmd: .workspaceGo, args: ControlArgs(to: "previous")))

        #expect(next == ControlResponse(ok: true))
        #expect(prev == ControlResponse(ok: true))
        #expect(spelled == ControlResponse(ok: true))
        #expect(actions.calls == [
            .workspaceGo(window: "win", .next),
            .workspaceGo(window: nil, .previous),
            .workspaceGo(window: nil, .previous)
        ])
    }

    @Test func workspaceGoRejectsMissingOrUnknownDirectionWithoutCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let missing = await dispatcher.dispatch(ControlRequest(cmd: .workspaceGo))
        let unknown = await dispatcher.dispatch(ControlRequest(cmd: .workspaceGo, args: ControlArgs(to: "sideways")))
        // session.go accepts these two, workspace.go does not — a workspace has no ends to jump to
        let sessionOnly = await dispatcher.dispatch(ControlRequest(cmd: .workspaceGo, args: ControlArgs(to: "first")))

        #expect(missing == ControlResponse(ok: false, error: "workspace.go requires --to next|prev"))
        #expect(unknown == ControlResponse(ok: false, error: "workspace.go requires --to next|prev"))
        #expect(sessionOnly == ControlResponse(ok: false, error: "workspace.go requires --to next|prev"))
        #expect(actions.calls.isEmpty)
    }

    @Test func workspaceRenameRejectsMissingOrBlankNameWithoutCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let missing = await dispatcher.dispatch(ControlRequest(cmd: .workspaceRename, target: "workspace"))
        let blank = await dispatcher.dispatch(ControlRequest(
            cmd: .workspaceRename,
            target: "workspace",
            args: ControlArgs(name: "   ")
        ))

        #expect(missing == ControlResponse(ok: false, error: "workspace.rename requires a name"))
        #expect(blank == ControlResponse(ok: false, error: "workspace.rename requires a name"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionMoveRoutesReorderAndWorkspaceForms() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let reorder = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            target: "session",
            args: ControlArgs(window: "win", to: "top")
        ))
        let workspace = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            target: "session",
            args: ControlArgs(workspace: "dest")
        ))

        #expect(reorder == ControlResponse(ok: true))
        #expect(workspace == ControlResponse(ok: true))
        #expect(actions.calls == [
            .sessionMove(target: "session", window: "win", .reorder(.top)),
            .sessionMove(target: "session", window: nil, .workspace("dest"))
        ])
    }

    @Test func sessionMoveRoutesBatchWorkspaceAndPlacementForms() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let workspace = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            args: ControlArgs(targets: ["a", "b"], workspace: "dest", window: "win")
        ))
        let after = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            args: ControlArgs(targets: ["a", "b"], after: "anchor")
        ))
        let reorder = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            args: ControlArgs(targets: ["a", "b"], to: "up")
        ))

        #expect(workspace == ControlResponse(ok: true))
        #expect(after == ControlResponse(ok: true))
        #expect(reorder == ControlResponse(
            ok: false,
            error: "session.move --target can be repeated only with a workspace or --after/--before"
        ))
        #expect(actions.calls == [
            .sessionMoveBatch(targets: ["a", "b"], window: "win", .workspace("dest")),
            .sessionMoveBatch(targets: ["a", "b"], window: nil, .place(anchor: "anchor", after: true))
        ])
    }

    @Test func sessionMoveNormalizesOneArrayTargetToSingularAction() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let workspace = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            args: ControlArgs(targets: ["a"], workspace: "dest", window: "win")
        ))
        let after = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            args: ControlArgs(targets: ["b"], after: "anchor")
        ))

        #expect(workspace == ControlResponse(ok: true))
        #expect(after == ControlResponse(ok: true))
        #expect(actions.calls == [
            .sessionMove(target: "a", window: "win", .workspace("dest")),
            .sessionMove(target: "b", window: nil, .place(anchor: "anchor", after: true)),
        ])
    }

    @Test func sessionMoveRejectsInvalidForms() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let missing = await dispatcher.dispatch(ControlRequest(cmd: .sessionMove, target: "active"))
        let both = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            target: "active",
            args: ControlArgs(workspace: "active", to: "up")
        ))
        let badDirection = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionMove,
            target: "active",
            args: ControlArgs(to: "sideways")
        ))

        #expect(missing == ControlResponse(ok: false, error: "session.move requires --to or a workspace"))
        #expect(both == ControlResponse(ok: false, error: "session.move takes either --to or a workspace, not both"))
        #expect(badDirection == ControlResponse(ok: false, error: "session.move --to must be up|down|top|bottom"))
        #expect(actions.calls.isEmpty)
    }

    @Test func workspaceMoveRoutesDirectionAndRejectsInvalidForms() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let moved = await dispatcher.dispatch(ControlRequest(
            cmd: .workspaceMove,
            target: "workspace",
            args: ControlArgs(window: "win", to: "bottom")
        ))
        let missing = await dispatcher.dispatch(ControlRequest(cmd: .workspaceMove, target: "workspace"))
        let bad = await dispatcher.dispatch(ControlRequest(
            cmd: .workspaceMove,
            target: "workspace",
            args: ControlArgs(to: "sideways")
        ))

        #expect(moved == ControlResponse(ok: true))
        #expect(missing == ControlResponse(ok: false, error: "workspace.move requires --to"))
        #expect(bad == ControlResponse(ok: false, error: "workspace.move --to must be up|down|top|bottom"))
        #expect(actions.calls == [.workspaceMove(target: "workspace", window: "win", .bottom)])
    }

    @Test func workspaceCollapseAndExpandRouteExpandedFlag() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let collapsed = await dispatcher.dispatch(ControlRequest(
            cmd: .workspaceCollapse, target: "workspace", args: ControlArgs(window: "win")
        ))
        let expanded = await dispatcher.dispatch(ControlRequest(
            cmd: .workspaceExpand, target: "active"
        ))

        #expect(collapsed == ControlResponse(ok: true))
        #expect(expanded == ControlResponse(ok: true))
        #expect(actions.calls == [
            .workspaceExpansion(target: "workspace", window: "win", expanded: false),
            .workspaceExpansion(target: "active", window: nil, expanded: true)
        ])
    }

    @Test func workspaceNewRoutesCollapsedFlag() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let created = await dispatcher.dispatch(ControlRequest(
            cmd: .workspaceNew, args: ControlArgs(name: "api", collapsed: true, window: "win")
        ))

        #expect(created == ControlResponse(ok: true))
        #expect(actions.calls == [.workspaceNew(window: "win", "api", collapsed: true)])
    }

    @Test func splitScratchFocusAndResizeRouteParsedInputs() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let split = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionSplit,
            target: "session",
            args: ControlArgs(mode: "off", axis: "horizontal", window: "win")
        ))
        let splitClose = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionSplitClose,
            target: "session",
            args: ControlArgs(window: "win")
        ))
        let scratch = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionScratch,
            target: "session",
            args: ControlArgs(mode: "on", command: "htop")
        ))
        let followed = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionScratch,
            target: "session",
            args: ControlArgs(mode: "on", follow: true)
        ))
        let focus = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionFocus,
            target: "session",
            args: ControlArgs(pane: "right")
        ))
        let resize = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionResize,
            target: "session",
            args: ControlArgs(window: "win", ratioDelta: -0.1)
        ))

        #expect(split == ControlResponse(ok: true))
        #expect(splitClose == ControlResponse(ok: true))
        #expect(scratch == ControlResponse(ok: true))
        #expect(followed == ControlResponse(ok: true))
        #expect(focus == ControlResponse(ok: true))
        #expect(resize == ControlResponse(ok: true))
        #expect(actions.calls == [
            .sessionSplit(target: "session", window: "win", "off", .topBottom),
            .sessionSplitClose(target: "session", window: "win"),
            .sessionScratch(target: "session", window: nil, "on", command: "htop", follow: false),
            .sessionScratch(target: "session", window: nil, "on", command: nil, follow: true),
            .sessionFocus(target: "session", window: nil, "right"),
            .sessionResize(target: "session", window: "win", .delta(-0.1))
        ])
    }

    @Test func sessionSwapRoutesTargetAndWindow() async {
        let actions = MockControlActions()
        actions.nextSessionSwapResponse = ControlResponse(ok: true, result: ControlResult(id: "session-id"))

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .sessionSwap,
            target: "session",
            args: ControlArgs(window: "win")
        ))

        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "session-id")))
        #expect(actions.calls == [.sessionSwap(target: "session", window: "win")])
    }

    @Test func sessionLeadParsesThePaneOnceAndRoutesIt() async {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .sessionLead, target: "session", args: ControlArgs(window: "win", pane: "split")))
        let bare = await ControlDispatcher(actions: actions).dispatch(ControlRequest(cmd: .sessionLead, target: "active"))

        #expect(response?.ok == true)
        #expect(bare?.ok == true)
        #expect(actions.calls == [.sessionLead(target: "session", window: "win", pane: .right),
                                  .sessionLead(target: "active", window: nil, pane: nil)])
    }

    @Test func sessionLeadRoutesAPaneIdentityToItsOwnAction() async {
        let actions = MockControlActions()
        let identity = UUID()

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .sessionLead, target: "session", args: ControlArgs(window: "win", pane: identity.uuidString.lowercased())))

        #expect(response?.ok == true)
        #expect(actions.calls == [.sessionLeadIdentity(target: "session", window: "win", identity: identity)])
    }

    @Test func sessionLeadRejectsAnUnknownPaneBeforeDispatch() async {
        let actions = MockControlActions()

        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .sessionLead, target: "session", args: ControlArgs(pane: "middle")))

        #expect(response == ControlResponse(ok: false, error: "invalid pane: middle"))
        #expect(actions.calls.isEmpty)
    }

    @Test func splitRejectsAnUnknownAxisBeforeDispatch() async {
        let actions = MockControlActions()
        let response = await ControlDispatcher(actions: actions).dispatch(ControlRequest(
            cmd: .sessionSplit, args: ControlArgs(mode: "toggle", axis: "diagonal")))
        #expect(response == ControlResponse(ok: false,
                                           error: "invalid split axis: diagonal (vertical|horizontal)"))
        #expect(actions.calls.isEmpty)
    }

    @Test func resizeRejectsInvalidInputs() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let missingResize = await dispatcher.dispatch(ControlRequest(cmd: .sessionResize, args: ControlArgs()))
        let bothResize = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionResize,
            args: ControlArgs(ratio: 0.7, ratioDelta: 0.1)
        ))

        #expect(missingResize == ControlResponse(
            ok: false,
            error: "session.resize requires --split-ratio, --grow-left, or --grow-right"
        ))
        #expect(bothResize == ControlResponse(
            ok: false,
            error: "session.resize: --split-ratio is mutually exclusive with --grow-left/--grow-right"
        ))
        #expect(actions.calls.isEmpty)
    }

    @Test func fontCommandsRouteActionsWithTargetAndWindow() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextFontResponse = ControlResponse(ok: true, result: ControlResult(id: "session"))

        let inc = await dispatcher.dispatch(ControlRequest(
            cmd: .fontInc,
            target: "session",
            args: ControlArgs(window: "win")
        ))
        let dec = await dispatcher.dispatch(ControlRequest(cmd: .fontDec, target: "session"))
        let reset = await dispatcher.dispatch(ControlRequest(cmd: .fontReset, target: "session"))

        #expect(inc == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(dec == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(reset == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(actions.calls == [
            .font(target: "session", window: "win", pane: nil, "increase_font_size:1"),
            .font(target: "session", window: nil, pane: nil, "decrease_font_size:1"),
            .font(target: "session", window: nil, pane: nil, "reset_font_size")
        ])
    }

    @Test func fontCommandsThreadPane() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextFontResponse = ControlResponse(ok: true, result: ControlResult(id: "session"))

        _ = await dispatcher.dispatch(ControlRequest(cmd: .fontDec, target: "session",
                                                     args: ControlArgs(pane: "right")))
        _ = await dispatcher.dispatch(ControlRequest(cmd: .fontInc, target: "session",
                                                     args: ControlArgs(window: "win", pane: "scratch")))
        _ = await dispatcher.dispatch(ControlRequest(cmd: .fontReset, target: "session",
                                                     args: ControlArgs(pane: "left")))

        #expect(actions.calls == [
            .font(target: "session", window: nil, pane: .right, "decrease_font_size:1"),
            .font(target: "session", window: "win", pane: .scratch, "increase_font_size:1"),
            .font(target: "session", window: nil, pane: .left, "reset_font_size")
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

    // the extent is parsed before the pane, so adding a pane error to an already-bad extent must not change
    // which error a caller sees first. `session.overlay.text` pins the same order.
    @Test func sessionTextReportsAnExtentErrorBeforeAPaneOne() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionText, target: "s", args: ControlArgs(pane: "middle", all: true, lines: 5)))

        #expect(response == ControlResponse(ok: false, error: "use either --all or --lines, not both"))
        #expect(actions.calls.isEmpty)
    }

    @Test func keymapAndConfigReloadWrapDiagnosticCounts() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextKeymapResponse = ControlResponse(ok: true, result: ControlResult(count: 2))
        actions.nextConfigResponse = ControlResponse(ok: true, result: ControlResult(count: 3))

        let keymap = await dispatcher.dispatch(ControlRequest(cmd: .keymapReload))
        let config = await dispatcher.dispatch(ControlRequest(cmd: .configReload))

        #expect(keymap == ControlResponse(ok: true, result: ControlResult(count: 2)))
        #expect(config == ControlResponse(ok: true, result: ControlResult(count: 3)))
        #expect(actions.calls == [.keymapReload, .configReload])
    }

    @Test func keymapRunPassesTheNameUntrimmedWithItsTarget() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .keymapRun, target: "abc", args: ControlArgs(name: " lazy git ", window: "w1")))

        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "sess")))
        #expect(actions.calls == [.keymapRun(name: " lazy git ", target: "abc", window: "w1")])
    }

    @Test(arguments: [nil, ControlArgs(), ControlArgs(name: "")] as [ControlArgs?])
    func keymapRunRefusesAMissingName(args: ControlArgs?) async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .keymapRun, args: args))

        #expect(response == ControlResponse(ok: false, error: "keymap.run requires a command name"))
        #expect(actions.calls.isEmpty)
    }

    @Test func keymapListRoutesToActionsAndKeepsThePayload() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        let payload = ControlKeymap.project(keymap: Keymap(builtinOverrides: [:], commands: []),
                                            diagnostics: [], path: "/tmp/keymap.conf",
                                            menu: [ControlKeymapMenuItem(menu: "File", title: "Close Session",
                                                                         chord: "cmd+w", selector: "menuAction:")])
        actions.nextKeymapListResponse = ControlResponse(ok: true, result: ControlResult(keymap: payload))

        let response = await dispatcher.dispatch(ControlRequest(cmd: .keymapList))

        #expect(response == ControlResponse(ok: true, result: ControlResult(keymap: payload)))
        #expect(actions.calls == [.keymapList])
    }

    // keymap.list is a pure read: a target or args a caller attaches are ignored, not rejected.
    @Test func keymapListIgnoresTargetAndArgs() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .keymapList, target: "active",
                                                                args: ControlArgs(window: "w1")))

        #expect(response?.ok == true)
        #expect(actions.calls == [.keymapList])
    }

    @Test func hooksReloadAndListRouteToActionsAndKeepPayloads() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        let payload = ControlHooks(path: "/tmp/hooks.conf", diagnostics: [],
                                   hooks: [ControlHookEntry(kind: "status", command: "~/s.sh", line: 1)])
        actions.nextHooksReloadResponse = ControlResponse(ok: true, result: ControlResult(count: 1))
        actions.nextHooksListResponse = ControlResponse(ok: true, result: ControlResult(hooks: payload))

        let reload = await dispatcher.dispatch(ControlRequest(cmd: .hooksReload))
        let list = await dispatcher.dispatch(ControlRequest(cmd: .hooksList))

        #expect(reload == ControlResponse(ok: true, result: ControlResult(count: 1)))
        #expect(list == ControlResponse(ok: true, result: ControlResult(hooks: payload)))
        #expect(actions.calls == [.hooksReload, .hooksList])
    }

    @Test func hooksCommandsRefuseATargetOrWindowBeforeAnyAction() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let targeted = await dispatcher.dispatch(ControlRequest(cmd: .hooksReload, target: "active"))
        let windowed = await dispatcher.dispatch(ControlRequest(cmd: .hooksList, args: ControlArgs(window: "w1")))

        #expect(targeted == ControlResponse(ok: false, error: "hooks.reload takes no target or --window"))
        #expect(windowed == ControlResponse(ok: false, error: "hooks.list takes no target or --window"))
        #expect(actions.calls.isEmpty)
    }

    @Test func unsupportedMessageNamesTheHooksCommand() {
        #expect(ControlActionsUnsupported.message("hooks.reload") == "hooks.reload is not supported on this platform")
        #expect(ControlActionsUnsupported.message("hooks.list") == "hooks.list is not supported on this platform")
    }

    @Test func versionRoutesToActionsAndKeepsTheIdentity() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        let identity = AppIdentity(version: "0.24.0", commit: "a1b2c3d")
        actions.nextVersionResponse = ControlResponse(ok: true, result: ControlResult(app: identity))

        let response = await dispatcher.dispatch(ControlRequest(cmd: .version))

        #expect(response?.result?.app == identity)
        #expect(actions.calls == [.version])
    }

    // app-global like keymap.list: a target or window a caller attaches is ignored, never resolved.
    @Test func versionIgnoresTargetAndWindow() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .version, target: "active",
                                                                args: ControlArgs(window: "w1")))

        #expect(response?.ok == true)
        #expect(actions.calls == [.version])
    }

    @Test func notifyRequiresBodyBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let missing = await dispatcher.dispatch(ControlRequest(cmd: .notify, target: "session"))
        let empty = await dispatcher.dispatch(ControlRequest(
            cmd: .notify,
            target: "session",
            args: ControlArgs(body: "")
        ))

        #expect(missing == ControlResponse(ok: false, error: "notify requires a body"))
        #expect(empty == ControlResponse(ok: false, error: "notify requires a body"))
        #expect(actions.calls.isEmpty)
    }

    @Test func notifyRoutesBodyTitleTargetAndWindow() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextNotifyResponse = ControlResponse(ok: true, result: ControlResult(id: "session"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .notify,
            target: "session",
            args: ControlArgs(window: "win", title: "Build", body: "done")
        ))

        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(actions.calls == [
            .notify(target: "session", window: "win", title: "Build", body: "done")
        ])
    }

    @Test func themeSetRoutesAndEchoesActionResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextThemeSetResponse = ControlResponse(ok: true, result: ControlResult(theme: "Dracula"))

        let set = await dispatcher.dispatch(ControlRequest(
            cmd: .themeSet,
            args: ControlArgs(name: "Dracula")
        ))

        #expect(set == ControlResponse(ok: true, result: ControlResult(theme: "Dracula")))
        #expect(actions.calls == [.themeSet("Dracula")])
    }

    @Test func themeSetKeepsExactActionErrorResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextThemeSetResponse = ControlResponse(ok: false, error: "unknown theme: NotARealTheme")

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .themeSet,
            args: ControlArgs(name: "NotARealTheme")
        ))

        #expect(response == ControlResponse(ok: false, error: "unknown theme: NotARealTheme"))
        #expect(actions.calls == [.themeSet("NotARealTheme")])
    }

    @Test func themeListReturnsCurrentThemeAndAvailableThemes() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextThemeListResponse = ControlResponse(
            ok: true,
            result: ControlResult(theme: "Dracula", themes: ["Dracula", "Nord"])
        )

        let response = await dispatcher.dispatch(ControlRequest(cmd: .themeList))

        #expect(response == ControlResponse(
            ok: true,
            result: ControlResult(theme: "Dracula", themes: ["Dracula", "Nord"])
        ))
        #expect(actions.calls == [.themeList])
    }

    @Test func sessionTypeRequiresTextBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sessionType, target: "session"))

        #expect(response == ControlResponse(ok: false, error: "session.type requires text"))
        #expect(actions.calls.isEmpty)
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

    @Test func sessionTypeRoutesParsedOptionsAndEchoesActionResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionTypeResponse = ControlResponse(ok: false, error: "session not realized")

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionType,
            target: "session",
            args: ControlArgs(text: "ls\n", select: true, window: "win", pane: "scratch")
        ))

        #expect(response == ControlResponse(ok: false, error: "session not realized"))
        #expect(actions.calls == [
            .sessionType(target: "session", window: "win",
                         ControlSessionTypeOptions(text: "ls\n", select: true, pane: .scratch))
        ])
    }

    @Test func sessionCopyRoutesTargetAndWindow() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionCopyResponse = ControlResponse(ok: true, result: ControlResult(text: "selected"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionCopy,
            target: "session",
            args: ControlArgs(window: "win")
        ))

        #expect(response == ControlResponse(ok: true, result: ControlResult(text: "selected")))
        #expect(actions.calls == [.sessionCopy(target: "session", window: "win")])
    }

    @Test func sessionCopyKeepsExactActionErrorResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionCopyResponse = ControlResponse(ok: false, error: "no selection")

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sessionCopy, target: "session"))

        #expect(response == ControlResponse(ok: false, error: "no selection"))
        #expect(actions.calls == [.sessionCopy(target: "session", window: nil)])
    }

    @Test func sessionPasteRoutesTargetAndWindow() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionPasteResponse = ControlResponse(ok: true, result: ControlResult(id: "session"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionPaste, target: "session", args: ControlArgs(window: "win")))

        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(actions.calls == [.sessionPaste(target: "session", window: "win", pane: nil)])
    }

    // an omitted `pane` must stay nil rather than becoming a default: the action reads nil as the main pane
    // through `addressableSurface`, which is what every pre-`--pane` caller got.
    @Test func sessionPasteRoutesPane() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionPasteResponse = ControlResponse(ok: true, result: ControlResult(id: "session"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionPaste, target: "session", args: ControlArgs(pane: "right")))

        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(actions.calls == [.sessionPaste(target: "session", window: nil, pane: .right)])
    }

    // the aliases the CLI's `validate()` accepts have to reach the surface, so the pane is parsed HERE rather
    // than matched as a spelling in the app: `session paste --pane split` used to validate and then fail.
    @Test func sessionPasteAcceptsThePaneAliases() async {
        for (spelling, expected) in [("primary", StatusPane.left), ("top", .left),
                                     ("split", .right), ("bottom", .right), ("scratch", .scratch)] {
            let actions = MockControlActions()
            let dispatcher = ControlDispatcher(actions: actions)
            actions.nextSessionPasteResponse = ControlResponse(ok: true, result: ControlResult(id: "session"))

            _ = await dispatcher.dispatch(ControlRequest(
                cmd: .sessionPaste, target: "session", args: ControlArgs(pane: spelling)))

            #expect(actions.calls == [.sessionPaste(target: "session", window: nil, pane: expected)],
                    "--pane \(spelling) must resolve to \(expected)")
        }
    }

    // a raw socket client runs no `validate()`, so the rejection is the dispatcher's, and it is the same
    // pinned string the CLI throws. The action must not be reached.
    @Test func sessionPasteRejectsAnUnknownPaneWithoutCallingTheAction() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionPaste, target: "session", args: ControlArgs(pane: "other")))

        #expect(response == ControlResponse(ok: false, error: "--pane must be left, right, or scratch"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionPasteTextRoutesTextPaneAndPaneID() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionPasteResponse = ControlResponse(ok: true, result: ControlResult(id: "session"))
        var args = ControlArgs(text: "a\nb", pane: "split", paneID: "P")
        args.window = "win"

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sessionPasteText, target: "session", args: args))

        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(actions.calls == [.sessionPasteText(target: "session", window: "win", pane: .right, paneID: "P", text: "a\nb")])
    }

    @Test(arguments: [
        (nil, nil, "session.paste.text requires text"),
        ("", nil, "session.paste.text requires text"),
        ("a\u{0}b", nil, "text must not contain a NUL byte"),
        ("a", "other", "--pane must be left, right, or scratch"),
    ] as [(String?, String?, String)])
    func sessionPasteTextRefusesWithoutCallingTheAction(text: String?, pane: String?, error: String) async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .sessionPasteText, target: "session",
                                                                args: ControlArgs(text: text, pane: pane)))

        #expect(response == ControlResponse(ok: false, error: error))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionSelectAllRoutesTargetAndWindow() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionSelectAllResponse = ControlResponse(ok: true, result: ControlResult(id: "session"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionSelectAll, target: "session", args: ControlArgs(window: "win")))

        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(actions.calls == [.sessionSelectAll(target: "session", window: "win")])
    }

    @Test func sessionBackgroundRoutesParsedTextImageColorAndClearForms() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionBackgroundResponse = ControlResponse(ok: true, result: ControlResult(id: "session"))

        let text = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            target: "session",
            args: ControlArgs(text: "DRAFT", mode: "text", window: "win", color: "#ff0000",
                              opacity: 0.15, fit: "contain", position: "top-left")
        ))
        let image = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            target: "session",
            args: ControlArgs(mode: "image", path: "/tmp/bg.png", fit: "cover",
                              position: "bottom-right", repeats: true)
        ))
        let color = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            target: "session",
            args: ControlArgs(mode: "color", color: "#102030")
        ))
        let clear = await dispatcher.dispatch(ControlRequest(cmd: .sessionBackground, target: "session"))

        let textWatermark = BackgroundWatermark(kind: .text, text: "DRAFT", colorHex: "#ff0000",
                                                opacity: 0.15, fit: .contain, position: .topLeft)
        let imageWatermark = BackgroundWatermark(kind: .image, imagePath: "/tmp/bg.png",
                                                 fit: .cover, position: .bottomRight, repeats: true)
        let colorWatermark = BackgroundWatermark(kind: .color, colorHex: "#102030")
        #expect(text == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(image == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(color == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(clear == ControlResponse(ok: true, result: ControlResult(id: "session")))
        #expect(actions.calls == [
            .sessionBackground(target: "session", window: "win",
                               ControlSessionBackgroundOptions(watermark: textWatermark)),
            .sessionBackground(target: "session", window: nil,
                               ControlSessionBackgroundOptions(watermark: imageWatermark)),
            .sessionBackground(target: "session", window: nil,
                               ControlSessionBackgroundOptions(watermark: colorWatermark)),
            .sessionBackground(target: "session", window: nil,
                               ControlSessionBackgroundOptions(watermark: nil))
        ])
    }

    @Test(arguments: [("left", StatusPane.left), ("split", .right), ("bottom", .right), ("scratch", .scratch)])
    func sessionBackgroundPassesTheParsedPane(raw: String, pane: StatusPane) async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionBackgroundResponse = ControlResponse(ok: true, result: ControlResult(id: "session"))

        _ = await dispatcher.dispatch(ControlRequest(cmd: .sessionBackground, target: "session",
                                                     args: ControlArgs(mode: "clear", pane: raw)))

        #expect(actions.calls == [.sessionBackground(target: "session", window: nil,
                                                     ControlSessionBackgroundOptions(watermark: nil, pane: pane))])
    }

    @Test func sessionBackgroundRejectsAnUnknownPaneBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground, args: ControlArgs(mode: "color", pane: "middle", color: "#102030")))

        #expect(response == ControlResponse(ok: false, error: "--pane must be left, right, or scratch"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionBackgroundRejectsInvalidInputsBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        let tooLong = String(repeating: "x", count: WatermarkConfig.maxTextLength + 1)

        let badFit = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(mode: "image", path: "/tmp/bg.png", fit: "wide")
        ))
        let badPosition = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(mode: "image", path: "/tmp/bg.png", position: "middle")
        ))
        let badOpacity = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(mode: "image", path: "/tmp/bg.png", opacity: 1.5)
        ))
        let missingPath = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(mode: "image")
        ))
        let controlPath = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(mode: "image", path: "/tmp/bg\n.png")
        ))
        let missingText = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(mode: "text")
        ))
        let longText = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(text: tooLong, mode: "text")
        ))
        let badTextColor = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(text: "DRAFT", mode: "text", color: "red")
        ))
        let missingColor = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(mode: "color")
        ))
        let badColor = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(mode: "color", color: "blue")
        ))
        let badMode = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionBackground,
            args: ControlArgs(mode: "pattern")
        ))

        #expect(badFit == ControlResponse(ok: false, error: "invalid fit: wide (contain|cover|stretch|none)"))
        #expect(badPosition == ControlResponse(ok: false, error: "invalid position: middle"))
        #expect(badOpacity == ControlResponse(ok: false, error: "invalid opacity: 1.5 (0.0-1.0)"))
        #expect(missingPath == ControlResponse(ok: false, error: "session.background image requires a path"))
        #expect(controlPath == ControlResponse(ok: false, error: "image path must not contain control characters"))
        #expect(missingText == ControlResponse(ok: false, error: "session.background text requires text"))
        #expect(longText == ControlResponse(
            ok: false,
            error: "session.background text too long (max \(WatermarkConfig.maxTextLength) characters)"
        ))
        #expect(badTextColor == ControlResponse(ok: false, error: "invalid color: red (#rrggbb)"))
        #expect(missingColor == ControlResponse(ok: false, error: "session.background color requires a color"))
        #expect(badColor == ControlResponse(ok: false, error: "invalid color: blue (#rrggbb)"))
        #expect(badMode == ControlResponse(
            ok: false,
            error: "invalid background mode: pattern (image|text|color|clear)"
        ))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionTextRoutesOptionsAndKeepsExactActionResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionTextResponse = ControlResponse(ok: true, result: ControlResult(text: "line\n"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionText,
            target: "session",
            args: ControlArgs(window: "win", pane: "scratch", paneID: "stable-token", lines: 10)
        ))

        #expect(response == ControlResponse(ok: true, result: ControlResult(text: "line\n")))
        #expect(actions.calls == [
            .sessionText(target: "session", window: "win",
                         ControlSessionTextOptions(pane: .scratch, paneID: "stable-token",
                                                   all: false, lines: 10))
        ])
    }

    @Test func sessionTextRejectsInvalidLineOptionsBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let both = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionText,
            args: ControlArgs(all: true, lines: 5)
        ))
        let zero = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionText,
            args: ControlArgs(lines: 0)
        ))

        #expect(both == ControlResponse(ok: false, error: "use either --all or --lines, not both"))
        #expect(zero == ControlResponse(ok: false, error: "--lines must be greater than 0"))
        #expect(actions.calls.isEmpty)
    }

    @Test func restoreClearRoutesThroughActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextRestoreClearResponse = ControlResponse(ok: true)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .restoreClear))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [.restoreClear])
    }

    @Test func restoreCaptureRoutesThroughActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextRestoreCaptureResponse = ControlResponse(ok: true, result: ControlResult(count: 3))

        let response = await dispatcher.dispatch(ControlRequest(cmd: .restoreCapture))

        #expect(response == ControlResponse(ok: true, result: ControlResult(count: 3)))
        #expect(actions.calls == [.restoreCapture])
    }

    @Test func quickRoutesRawModeAndKeepsActionResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextQuickResponse = ControlResponse(ok: false, error: "invalid quick mode: maybe")

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .quick,
            args: ControlArgs(mode: "maybe")
        ))

        #expect(response == ControlResponse(ok: false, error: "invalid quick mode: maybe"))
        #expect(actions.calls == [.quick("maybe")])
    }

    @Test func quickTypeRoutesTextAndKeepsActionResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextQuickTypeResponse = ControlResponse(ok: false, error: "quick terminal not open")

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .quickType,
            args: ControlArgs(text: "hello")
        ))

        #expect(response == ControlResponse(ok: false, error: "quick terminal not open"))
        #expect(actions.calls == [.quickType(text: "hello")])
    }

    @Test func quickTypeRequiresTextBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .quickType))

        #expect(response == ControlResponse(ok: false, error: "quick.type requires text"))
        #expect(actions.calls.isEmpty)
    }

    @Test func quickTypeRejectsNulBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .quickType, args: ControlArgs(text: "safe\u{0}danger\n")
        ))

        #expect(response == ControlResponse(ok: false, error: "text must not contain a NUL byte"))
        #expect(actions.calls.isEmpty)
    }

    @Test func quickTextRoutesOptionsAndKeepsExactActionResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextQuickTextResponse = ControlResponse(ok: true, result: ControlResult(text: "line\n"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .quickText,
            args: ControlArgs(lines: 10)
        ))

        #expect(response == ControlResponse(ok: true, result: ControlResult(text: "line\n")))
        #expect(actions.calls == [.quickText(all: false, lines: 10)])
    }

    @Test func quickTextRoutesAllFlagOnTheSuccessPath() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextQuickTextResponse = ControlResponse(ok: true, result: ControlResult(text: "full\n"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .quickText,
            args: ControlArgs(all: true)
        ))

        #expect(response == ControlResponse(ok: true, result: ControlResult(text: "full\n")))
        #expect(actions.calls == [.quickText(all: true, lines: nil)])
    }

    @Test func quickTextRejectsInvalidLineOptionsBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let both = await dispatcher.dispatch(ControlRequest(
            cmd: .quickText,
            args: ControlArgs(all: true, lines: 5)
        ))
        let zero = await dispatcher.dispatch(ControlRequest(
            cmd: .quickText,
            args: ControlArgs(lines: 0)
        ))

        #expect(both == ControlResponse(ok: false, error: "use either --all or --lines, not both"))
        #expect(zero == ControlResponse(ok: false, error: "--lines must be greater than 0"))
        #expect(actions.calls.isEmpty)
    }

    @Test func surfaceZoomParsesModeAndRoutesTargetWindow() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSurfaceZoomResponse = ControlResponse(ok: true, result: ControlResult(id: "surface:s1:right"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .surfaceZoom,
            target: "surface:s1:right",
            args: ControlArgs(mode: "show", window: "win")
        ))

        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "surface:s1:right")))
        #expect(actions.calls == [.surfaceZoom(target: "surface:s1:right", window: "win", .on)])
    }

    @Test func surfaceZoomDefaultsToToggle() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        _ = await dispatcher.dispatch(ControlRequest(cmd: .surfaceZoom))

        #expect(actions.calls == [.surfaceZoom(target: nil, window: nil, .toggle)])
    }

    @Test func surfaceZoomRejectsInvalidModeWithoutCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(cmd: .surfaceZoom, args: ControlArgs(mode: "zoom")))

        #expect(response == ControlResponse(ok: false, error: "invalid surface zoom mode: zoom"))
        #expect(actions.calls.isEmpty)
    }

    @Test func surfaceCursorRoutesTargetAndWindow() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSurfaceCursorResponse = ControlResponse(
            ok: true, result: ControlResult(id: "surface:s1:right", cursor: ControlCursor(column: 7))
        )

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .surfaceCursor,
            target: "surface:s1:right",
            args: ControlArgs(window: "win")
        ))

        #expect(response == ControlResponse(
            ok: true, result: ControlResult(id: "surface:s1:right", cursor: ControlCursor(column: 7))
        ))
        #expect(actions.calls == [.surfaceCursor(target: "surface:s1:right", window: "win")])
    }

    @Test func surfaceCursorDefaultsTargetAndWindowToNil() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        _ = await dispatcher.dispatch(ControlRequest(cmd: .surfaceCursor))

        #expect(actions.calls == [.surfaceCursor(target: nil, window: nil)])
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

    @Test func dashboardOpenRoutesTargetsWindowAndFixedFontMode() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextDashboardResponse = ControlResponse(ok: true, result: ControlResult(id: "win"))

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard,
            args: ControlArgs(targets: ["a", "b"], window: "win", fontSize: 14)
        ))

        #expect(response == ControlResponse(ok: true, result: ControlResult(id: "win")))
        #expect(actions.calls == [
            .dashboard(targets: ["a", "b"], window: "win", close: false, fontMode: .fixed(14), mru: false)
        ])
    }

    @Test func dashboardOpenBuildsAutoAndUntouchedFontModes() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let auto = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard, args: ControlArgs(targets: ["a"], autoSize: true)))
        let untouched = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard, args: ControlArgs(targets: ["a", "b"])))

        #expect(auto == ControlResponse(ok: true))
        #expect(untouched == ControlResponse(ok: true))
        #expect(actions.calls == [
            .dashboard(targets: ["a"], window: nil, close: false, fontMode: .auto, mru: false),
            .dashboard(targets: ["a", "b"], window: nil, close: false, fontMode: .untouched, mru: false)
        ])
    }

    @Test func dashboardCloseRoutesWithCloseTrueAndNoFontMode() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard, args: ControlArgs(window: "win", close: true)))

        #expect(response == ControlResponse(ok: true))
        #expect(actions.calls == [
            .dashboard(targets: [], window: "win", close: true, fontMode: .untouched, mru: false)
        ])
    }

    @Test func dashboardForwardsAllTargetsWithoutCapping() async {
        // the 9-cell cap counts PANES and lives app-side (a split session expands to two cells), so the
        // dispatcher forwards all raw ids untouched and appends no drop text.
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        let ids = (1...11).map { "s\($0)" }

        let response = await dispatcher.dispatch(ControlRequest(cmd: .dashboard, args: ControlArgs(targets: ids)))
        #expect(response?.ok == true)
        #expect(response?.result?.text == nil, "the dispatcher no longer caps or reports a drop")
        #expect(actions.calls == [
            .dashboard(targets: ids, window: nil, close: false, fontMode: .untouched, mru: false)
        ])

        // the dispatcher post-processes nothing: the app-side text rides through verbatim.
        actions.nextDashboardResponse = ControlResponse(ok: true, result: ControlResult(text: "unresolved: s3"))
        let passed = await dispatcher.dispatch(ControlRequest(cmd: .dashboard, args: ControlArgs(targets: ids)))
        #expect(passed?.result?.text == "unresolved: s3")
    }

    @Test func dashboardRejectsInvalidInputsBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let emptyOpen = await dispatcher.dispatch(ControlRequest(cmd: .dashboard))
        let bothFonts = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard, args: ControlArgs(targets: ["a"], fontSize: 12, autoSize: true)))
        let zeroFont = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard, args: ControlArgs(targets: ["a"], fontSize: 0)))
        let negativeFont = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard, args: ControlArgs(targets: ["a"], fontSize: -3)))
        let nonFiniteFont = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard, args: ControlArgs(targets: ["a"], fontSize: Double.nan)))
        let closeWithIds = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard, args: ControlArgs(targets: ["a"], close: true)))
        let closeWithFont = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard, args: ControlArgs(close: true, fontSize: 12)))
        let closeWithAutoSize = await dispatcher.dispatch(ControlRequest(
            cmd: .dashboard, args: ControlArgs(close: true, autoSize: true)))

        #expect(emptyOpen == ControlResponse(ok: false, error: "dashboard requires at least one session id"))
        #expect(bothFonts == ControlResponse(
            ok: false, error: "dashboard: --font-size is mutually exclusive with --auto-size"))
        #expect(zeroFont == ControlResponse(ok: false, error: "dashboard --font-size must be a positive number"))
        #expect(negativeFont == ControlResponse(ok: false, error: "dashboard --font-size must be a positive number"))
        #expect(nonFiniteFont == ControlResponse(ok: false, error: "dashboard --font-size must be a positive number"))
        #expect(closeWithIds == ControlResponse(ok: false, error: "dashboard --close takes no ids, --mru, or font options"))
        #expect(closeWithFont == ControlResponse(ok: false, error: "dashboard --close takes no ids, --mru, or font options"))
        #expect(closeWithAutoSize == ControlResponse(ok: false, error: "dashboard --close takes no ids, --mru, or font options"))
        #expect(actions.calls.isEmpty)
    }

    @Test func sessionSearchRoutesRawInputsAndKeepsActionResponse() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextSessionSearchResponse = ControlResponse(
            ok: true,
            result: ControlResult(text: "2 of 5", count: 5)
        )

        let response = await dispatcher.dispatch(ControlRequest(
            cmd: .sessionSearch,
            target: "session",
            args: ControlArgs(text: "needle", window: "win", to: "next")
        ))

        #expect(response == ControlResponse(ok: true, result: ControlResult(text: "2 of 5", count: 5)))
        #expect(actions.calls == [
            .sessionSearch(target: "session", window: "win", text: "needle", to: "next")
        ])
    }

    @Test func windowLifecycleAndListCommandsRouteThroughActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        let windows = [
            ControlWindowNode(id: "win-a", name: "Main", open: true, active: true),
            ControlWindowNode(id: "win-b", name: "Build", open: false, active: false)
        ]
        actions.nextWindowNewResponse = ControlResponse(ok: true, result: ControlResult(id: "win-b"))
        actions.nextWindowListResponse = ControlResponse(ok: true, result: ControlResult(windows: windows))
        actions.nextWindowSelectResponse = ControlResponse(ok: true, result: ControlResult(id: "win-b"))
        actions.nextWindowCloseResponse = ControlResponse(ok: true, result: ControlResult(id: "win-b"))
        actions.nextWindowDeleteResponse = ControlResponse(ok: false, error: "cannot delete last window")

        let created = await dispatcher.dispatch(ControlRequest(
            cmd: .windowNew,
            args: ControlArgs(name: "Build")
        ))
        let parked = await dispatcher.dispatch(ControlRequest(
            cmd: .windowNew,
            args: ControlArgs(name: "Parked", minimized: true)
        ))
        let listed = await dispatcher.dispatch(ControlRequest(cmd: .windowList))
        let selected = await dispatcher.dispatch(ControlRequest(cmd: .windowSelect, target: "win-b"))
        let closed = await dispatcher.dispatch(ControlRequest(cmd: .windowClose, target: "win-b"))
        let deleted = await dispatcher.dispatch(ControlRequest(cmd: .windowDelete, target: "win-b"))

        #expect(created == ControlResponse(ok: true, result: ControlResult(id: "win-b")))
        #expect(parked == ControlResponse(ok: true, result: ControlResult(id: "win-b")))
        #expect(listed == ControlResponse(ok: true, result: ControlResult(windows: windows)))
        #expect(selected == ControlResponse(ok: true, result: ControlResult(id: "win-b")))
        #expect(closed == ControlResponse(ok: true, result: ControlResult(id: "win-b")))
        #expect(deleted == ControlResponse(ok: false, error: "cannot delete last window"))
        #expect(actions.calls == [
            .windowNew("Build", minimized: false),
            .windowNew("Parked", minimized: true),
            .windowList,
            .windowSelect(target: "win-b"),
            .windowClose(target: "win-b"),
            .windowDelete(target: "win-b")
        ])
    }

    @Test func windowGoRoutesBothDirectionsThroughActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextWindowGoResponse = ControlResponse(ok: true, result: ControlResult(id: "win-b"))

        let next = await dispatcher.dispatch(ControlRequest(cmd: .windowGo, args: ControlArgs(to: "next")))
        let prev = await dispatcher.dispatch(ControlRequest(cmd: .windowGo, args: ControlArgs(to: "prev")))
        let spelled = await dispatcher.dispatch(ControlRequest(cmd: .windowGo, args: ControlArgs(to: "previous")))

        #expect(next == ControlResponse(ok: true, result: ControlResult(id: "win-b")))
        #expect(prev == next)
        #expect(spelled == next)
        #expect(actions.calls == [.windowGo(.next), .windowGo(.previous), .windowGo(.previous)])
    }

    @Test func windowGoIgnoresAWindowArgumentAndRejectsABadDirection() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        // app-global: there is no per-window scope to carry, so `--window` cannot narrow the step
        let scoped = await dispatcher.dispatch(ControlRequest(cmd: .windowGo, args: ControlArgs(window: "win", to: "next")))
        #expect(actions.calls == [.windowGo(.next)])

        let missing = await dispatcher.dispatch(ControlRequest(cmd: .windowGo))
        let unknown = await dispatcher.dispatch(ControlRequest(cmd: .windowGo, args: ControlArgs(to: "sideways")))
        let sessionOnly = await dispatcher.dispatch(ControlRequest(cmd: .windowGo, args: ControlArgs(to: "first")))

        #expect(scoped == ControlResponse(ok: true))
        #expect(missing == ControlResponse(ok: false, error: "window.go requires --to next|prev"))
        #expect(unknown == missing)
        #expect(sessionOnly == missing)
        #expect(actions.calls == [.windowGo(.next)])
    }

    @Test func windowCommandsRouteParsedInputsAndKeepActionResponses() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextWindowRenameResponse = ControlResponse(ok: true, result: ControlResult(id: "win"))
        actions.nextWindowResizeResponse = ControlResponse(ok: true, result: ControlResult(id: "win"))
        actions.nextWindowMoveResponse = ControlResponse(ok: true, result: ControlResult(id: "win"))
        actions.nextWindowZoomResponse = ControlResponse(ok: false, error: "window not open — window.select it first")

        let renamed = await dispatcher.dispatch(ControlRequest(
            cmd: .windowRename,
            target: "9f3c",
            args: ControlArgs(name: "  Renamed  ")
        ))
        let resized = await dispatcher.dispatch(ControlRequest(
            cmd: .windowResize,
            target: "9f3c",
            args: ControlArgs(width: 1200, height: 800)
        ))
        let moved = await dispatcher.dispatch(ControlRequest(
            cmd: .windowMove,
            target: "9f3c",
            args: ControlArgs(x: 100, y: 50, display: 1)
        ))
        let zoomed = await dispatcher.dispatch(ControlRequest(cmd: .windowZoom, target: "9f3c"))
        actions.nextWindowFullscreenResponse = ControlResponse(ok: true, result: ControlResult(id: "win"))
        let fullscreen = await dispatcher.dispatch(ControlRequest(cmd: .windowFullscreen, target: "9f3c"))
        actions.nextWindowMinimizeResponse = ControlResponse(ok: true, result: ControlResult(id: "win"))
        let minimized = await dispatcher.dispatch(ControlRequest(
            cmd: .windowMinimize,
            target: "9f3c",
            args: ControlArgs(mode: "on")
        ))
        // an omitted mode is the toggle default, matching the other mode-bearing commands
        let toggled = await dispatcher.dispatch(ControlRequest(cmd: .windowMinimize, target: "9f3c"))

        #expect(renamed == ControlResponse(ok: true, result: ControlResult(id: "win")))
        #expect(resized == ControlResponse(ok: true, result: ControlResult(id: "win")))
        #expect(moved == ControlResponse(ok: true, result: ControlResult(id: "win")))
        #expect(zoomed == ControlResponse(ok: false, error: "window not open — window.select it first"))
        #expect(fullscreen == ControlResponse(ok: true, result: ControlResult(id: "win")))
        #expect(minimized == ControlResponse(ok: true, result: ControlResult(id: "win")))
        #expect(toggled == ControlResponse(ok: true, result: ControlResult(id: "win")))
        #expect(actions.calls == [
            .windowRename(target: "9f3c", "Renamed"),
            .windowResize(target: "9f3c", width: 1200, height: 800),
            .windowMove(target: "9f3c", x: 100, y: 50, display: 1),
            .windowZoom(target: "9f3c"),
            .windowFullscreen(target: "9f3c"),
            .windowMinimize(target: "9f3c", mode: .on),
            .windowMinimize(target: "9f3c", mode: .toggle)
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

    @Test func windowRemoteOpenPassesTheOriginWindowAndDropsABlankOne() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        var named = ControlArgs(host: "mac")
        named.originWindow = " 6f1c "
        var blank = ControlArgs(host: "mac")
        blank.originWindow = " "

        _ = await dispatcher.dispatch(ControlRequest(cmd: .windowRemoteOpen, args: named))
        _ = await dispatcher.dispatch(ControlRequest(cmd: .windowRemoteOpen, args: blank))

        #expect(actions.calls == [.windowRemoteOpen(host: "mac", originWindow: "6f1c"), .windowRemoteOpen(host: "mac", originWindow: nil)])
    }

    @Test func windowCommandsRejectInvalidInputsBeforeCallingActions() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)

        let missingName = await dispatcher.dispatch(ControlRequest(cmd: .windowRename, target: "win"))
        let blankName = await dispatcher.dispatch(ControlRequest(
            cmd: .windowRename,
            target: "win",
            args: ControlArgs(name: "   ")
        ))
        let missingResize = await dispatcher.dispatch(ControlRequest(
            cmd: .windowResize,
            target: "win",
            args: ControlArgs(width: 1200)
        ))
        let badResize = await dispatcher.dispatch(ControlRequest(
            cmd: .windowResize,
            target: "win",
            args: ControlArgs(width: 0, height: 800)
        ))
        let missingMoveY = await dispatcher.dispatch(ControlRequest(
            cmd: .windowMove,
            target: "win",
            args: ControlArgs(x: 100)
        ))
        let badMinimizeMode = await dispatcher.dispatch(ControlRequest(
            cmd: .windowMinimize,
            target: "win",
            args: ControlArgs(mode: "hide")
        ))

        #expect(missingName == ControlResponse(ok: false, error: "window.rename requires a name"))
        #expect(blankName == ControlResponse(ok: false, error: "window.rename requires a name"))
        #expect(missingResize == ControlResponse(ok: false, error: "window.resize requires positive width and height"))
        #expect(badResize == ControlResponse(ok: false, error: "window.resize requires positive width and height"))
        #expect(missingMoveY == ControlResponse(ok: false, error: "window.move requires x and y"))
        #expect(badMinimizeMode == ControlResponse(ok: false, error: "invalid window minimize mode: hide"))
        #expect(actions.calls.isEmpty)
    }

    @Test func windowCommandsKeepHostSideLookupAndPlatformErrors() async {
        let actions = MockControlActions()
        let dispatcher = ControlDispatcher(actions: actions)
        actions.nextWindowRenameResponse = ControlResponse(ok: false, error: "no such window: missing")
        actions.nextWindowMoveResponse = ControlResponse(ok: false, error: "display 3 out of range (have 1)")

        let missingWindow = await dispatcher.dispatch(ControlRequest(
            cmd: .windowRename,
            target: "missing",
            args: ControlArgs(name: "Renamed")
        ))
        let badDisplay = await dispatcher.dispatch(ControlRequest(
            cmd: .windowMove,
            target: "win",
            args: ControlArgs(x: 100, y: 50, display: 3)
        ))

        #expect(missingWindow == ControlResponse(ok: false, error: "no such window: missing"))
        #expect(badDisplay == ControlResponse(ok: false, error: "display 3 out of range (have 1)"))
        #expect(actions.calls == [
            .windowRename(target: "missing", "Renamed"),
            .windowMove(target: "win", x: 100, y: 50, display: 3)
        ])
    }

}
