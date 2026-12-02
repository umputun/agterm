import ArgumentParser
import Foundation
import Testing
import agtermCore
@testable import agtermctlKit

struct CommandsTests {
    /// Parse argv into a subcommand and build its `ControlRequest`. Throws if parsing or request-building fails.
    private func request(_ argv: [String]) throws -> ControlRequest {
        let parsed = try Agtermctl.parseAsRoot(argv)
        guard let command = parsed as? any RequestCommand else {
            throw SocketClientError("parsed \(argv) is not a RequestCommand")
        }
        return try command.makeRequest()
    }

    /// Parses argv expecting a validation failure and returns the user-facing message, or nil when it parses.
    private func validationMessage(_ argv: [String]) -> String? {
        do {
            _ = try Agtermctl.parseAsRoot(argv)
            return nil
        } catch {
            return Agtermctl.message(for: error)
        }
    }

    private func requestErrorMessage(_ build: () throws -> ControlRequest) -> String? {
        do {
            _ = try build()
            return nil
        } catch {
            return Agtermctl.message(for: error)
        }
    }

    @Test func tree() throws {
        #expect(try request(["tree"]) == ControlRequest(cmd: .tree))
    }

    @Test func workspaceNewWithName() throws {
        #expect(try request(["workspace", "new", "Work"]) == ControlRequest(cmd: .workspaceNew, args: ControlArgs(name: "Work")))
    }

    @Test func workspaceNewWithoutName() throws {
        #expect(try request(["workspace", "new"]) == ControlRequest(cmd: .workspaceNew, args: ControlArgs(name: nil)))
    }

    @Test func workspaceNewCollapsed() throws {
        let expected = ControlRequest(cmd: .workspaceNew, args: ControlArgs(name: "Work", collapsed: true))
        #expect(try request(["workspace", "new", "Work", "--collapsed"]) == expected)
    }

    @Test func workspaceRename() throws {
        let expected = ControlRequest(cmd: .workspaceRename, target: "9f3c", args: ControlArgs(name: "Renamed"))
        #expect(try request(["workspace", "rename", "Renamed", "--target", "9f3c"]) == expected)
    }

    @Test func workspaceDeleteDefaultsActive() throws {
        #expect(try request(["workspace", "delete"]) == ControlRequest(cmd: .workspaceDelete, target: "active"))
    }

    @Test func workspaceSelect() throws {
        #expect(try request(["workspace", "select", "--target", "ab"]) == ControlRequest(cmd: .workspaceSelect, target: "ab"))
    }

    @Test func workspaceGo() throws {
        #expect(try request(["workspace", "go", "--to", "next"]) == ControlRequest(cmd: .workspaceGo, args: ControlArgs(to: "next")))
        let windowed = ControlRequest(cmd: .workspaceGo, args: ControlArgs(window: "w1", to: "prev"))
        #expect(try request(["workspace", "go", "--to", "prev", "--window", "w1"]) == windowed)
    }

    // relative to what is current, so unlike its `workspace.*` siblings it carries no target at all
    @Test func workspaceGoTakesNoTarget() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["workspace", "go", "--to", "next", "--target", "ab"]) }
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["workspace", "go"]) }
    }

    @Test func workspaceMove() throws {
        let expected = ControlRequest(cmd: .workspaceMove, target: "active", args: ControlArgs(to: "top"))
        #expect(try request(["workspace", "move", "--to", "top"]) == expected)
    }

    @Test func workspaceMoveRequiresToFails() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["workspace", "move"]) }
    }

    @Test func workspaceFocusDefaultsToggle() throws {
        #expect(try request(["workspace", "focus"]) == ControlRequest(cmd: .workspaceFocus, target: "active", args: ControlArgs(mode: "toggle")))
    }

    @Test func workspaceFocusOnWithTarget() throws {
        let expected = ControlRequest(cmd: .workspaceFocus, target: "9f3c", args: ControlArgs(mode: "on"))
        #expect(try request(["workspace", "focus", "on", "--target", "9f3c"]) == expected)
    }

    @Test func workspaceFocusAddWithTarget() throws {
        let expected = ControlRequest(cmd: .workspaceFocus, target: "9f3c", args: ControlArgs(mode: "add"))
        #expect(try request(["workspace", "focus", "add", "--target", "9f3c"]) == expected)
    }

    @Test func workspaceFocusRejectsBadMode() {
        // pin the exact allCases-derived message so an unrelated parse failure can't pass for it.
        #expect(validationMessage(["workspace", "focus", "sideways"]) == "mode must be one of: on, off, toggle, add")
    }

    @Test func workspaceFocusHelpListsEveryModeAndWhatItDoesToTheFilter() {
        // the abstract lists the raw values on its own, so asserting those alone would pass over a rotted
        // hand-written argument help — assert each mode's whole clause instead.
        let help = Workspace.Focus.helpMessage(columns: 400)
        for mode in ControlWorkspaceFocusMode.allCases {
            #expect(help.contains(mode.rawValue), "workspace focus help should list \(mode.rawValue), got: \(help)")
            #expect(help.contains(mode.helpSummary),
                    "workspace focus help should explain \(mode.rawValue)'s filter effect, got: \(help)")
        }
    }

    @Test func workspaceFilterDefaultsToggle() throws {
        #expect(try request(["workspace", "filter"]) == ControlRequest(cmd: .workspaceFilter, args: ControlArgs(mode: "toggle")))
    }

    @Test func workspaceFilterOn() throws {
        #expect(try request(["workspace", "filter", "on"]) == ControlRequest(cmd: .workspaceFilter, args: ControlArgs(mode: "on")))
    }

    @Test func workspaceFilterOff() throws {
        #expect(try request(["workspace", "filter", "off"]) == ControlRequest(cmd: .workspaceFilter, args: ControlArgs(mode: "off")))
    }

    @Test func workspaceFilterThreadsWindow() throws {
        let expected = ControlRequest(cmd: .workspaceFilter, args: ControlArgs(mode: "on", window: "win"))
        #expect(try request(["workspace", "filter", "on", "--window", "win"]) == expected)
    }

    @Test func workspaceFilterRejectsBadMode() {
        #expect(validationMessage(["workspace", "filter", "sideways"]) == "mode must be on, off, or toggle")
    }

    @Test func workspaceFilterTakesNoTarget() {
        // carrying only ClientOptions is what makes --target unknown here.
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["workspace", "filter", "on", "--target", "9f3c"]) }
    }

    @Test func workspaceCollapseDefaultsActive() throws {
        #expect(try request(["workspace", "collapse"]) == ControlRequest(cmd: .workspaceCollapse, target: "active"))
    }

    @Test func workspaceExpandWithTarget() throws {
        #expect(try request(["workspace", "expand", "--target", "9f3c"]) == ControlRequest(cmd: .workspaceExpand, target: "9f3c"))
    }

    @Test func workspaceCollapseThreadsWindow() throws {
        let expected = ControlRequest(cmd: .workspaceCollapse, target: "9f3c", args: ControlArgs(window: "win"))
        #expect(try request(["workspace", "collapse", "--target", "9f3c", "--window", "win"]) == expected)
    }

    @Test func workspaceExpandThreadsWindow() throws {
        let expected = ControlRequest(cmd: .workspaceExpand, target: "active", args: ControlArgs(window: "win"))
        #expect(try request(["workspace", "expand", "--window", "win"]) == expected)
    }

    @Test func sessionNewWithCwdAndWorkspace() throws {
        let expected = ControlRequest(cmd: .sessionNew, args: ControlArgs(cwd: "/tmp", workspace: "ws1"))
        #expect(try request(["session", "new", "--cwd", "/tmp", "--workspace", "ws1"]) == expected)
    }

    @Test func sessionNewWithWorkspaceName() throws {
        let expected = ControlRequest(cmd: .sessionNew, args: ControlArgs(workspaceName: "servers"))
        #expect(try request(["session", "new", "--workspace-name", "servers"]) == expected)
    }

    @Test func sessionNewWithCreateWorkspace() throws {
        let expected = ControlRequest(cmd: .sessionNew, args: ControlArgs(workspaceName: "servers", createWorkspace: true))
        #expect(try request(["session", "new", "--workspace-name", "servers", "--create-workspace"]) == expected)
    }

    @Test func sessionNewWithNoSelect() throws {
        let expected = ControlRequest(cmd: .sessionNew, args: ControlArgs(noSelect: true))
        #expect(try request(["session", "new", "--no-select"]) == expected)
    }

    @Test func sessionNewWithCommandWait() throws {
        let expected = ControlRequest(cmd: .sessionNew, args: ControlArgs(command: "make test", wait: true))
        #expect(try request(["session", "new", "--command", "make test", "--wait"]) == expected)
    }

    @Test func sessionNewRejectsWaitWithoutCommand() {
        #expect(validationMessage(["session", "new", "--wait"]) == "--wait requires --command")
    }

    @Test func sessionNewRejectsWorkspaceAndWorkspaceName() {
        #expect(validationMessage(["session", "new", "--workspace", "active", "--workspace-name", "servers"])
            == "use either --workspace or --workspace-name, not both")
    }

    @Test func sessionNewRequiresWorkspaceNameForCreateWorkspace() {
        #expect(validationMessage(["session", "new", "--create-workspace"]) == "--create-workspace requires --workspace-name")
    }

    @Test func sessionNewAfter() throws {
        let expected = ControlRequest(cmd: .sessionNew, args: ControlArgs(after: "active"))
        #expect(try request(["session", "new", "--after", "active"]) == expected)
    }

    @Test func sessionNewBefore() throws {
        let expected = ControlRequest(cmd: .sessionNew, args: ControlArgs(before: "s1"))
        #expect(try request(["session", "new", "--before", "s1"]) == expected)
    }

    @Test func sessionNewRejectsAfterAndBefore() {
        #expect(validationMessage(["session", "new", "--after", "a", "--before", "b"])
            == "use either --after or --before, not both")
    }

    @Test func sessionNewRejectsAfterAndWorkspace() {
        #expect(validationMessage(["session", "new", "--after", "a", "--workspace", "ws1"])
            == "session.new takes --after/--before or a workspace, not both")
    }

    @Test func sessionNewRejectsBeforeAndWorkspaceName() {
        #expect(validationMessage(["session", "new", "--before", "a", "--workspace-name", "servers"])
            == "session.new takes --after/--before or a workspace, not both")
    }

    @Test func sessionDuplicateTargetsExplicitSession() throws {
        let expected = ControlRequest(cmd: .sessionDuplicate, target: "9f3c")
        #expect(try request(["session", "duplicate", "--target", "9f3c"]) == expected)
    }

    @Test func sessionDuplicateDefaultsToActive() throws {
        let expected = ControlRequest(cmd: .sessionDuplicate, target: "active")
        #expect(try request(["session", "duplicate"]) == expected)
    }

    @Test func sessionClose() throws {
        #expect(try request(["session", "close", "--target", "x"]) == ControlRequest(cmd: .sessionClose, target: "x"))
    }

    @Test func sessionCloseMultipleTargets() throws {
        let expected = ControlRequest(cmd: .sessionClose, target: "a", args: ControlArgs(targets: ["a", "b"]))
        #expect(try request(["session", "close", "--target", "a", "--target", "b"]) == expected)
    }

    @Test func sessionSelectDefaultsActive() throws {
        #expect(try request(["session", "select"]) == ControlRequest(cmd: .sessionSelect, target: "active"))
    }

    @Test func sessionSeenDefaultsActive() throws {
        #expect(try request(["session", "seen"]) == ControlRequest(cmd: .sessionSeen, target: "active"))
    }

    @Test func sessionSeenTargetAndWindow() throws {
        let expected = ControlRequest(cmd: .sessionSeen, target: "x", args: ControlArgs(window: "win"))
        #expect(try request(["session", "seen", "--target", "x", "--window", "win"]) == expected)
    }

    @Test func sessionRename() throws {
        let expected = ControlRequest(cmd: .sessionRename, target: "active", args: ControlArgs(name: "build"))
        #expect(try request(["session", "rename", "build"]) == expected)
    }

    @Test func sessionMove() throws {
        let expected = ControlRequest(cmd: .sessionMove, target: "s1", args: ControlArgs(workspace: "ws2"))
        #expect(try request(["session", "move", "ws2", "--target", "s1"]) == expected)
    }

    @Test func sessionMoveMultipleTargetsToWorkspace() throws {
        let expected = ControlRequest(cmd: .sessionMove, target: "s1",
                                      args: ControlArgs(targets: ["s1", "s2"], workspace: "ws2"))
        #expect(try request(["session", "move", "ws2", "--target", "s1", "--target", "s2"]) == expected)
    }

    @Test func sessionMoveReorder() throws {
        let expected = ControlRequest(cmd: .sessionMove, target: "active", args: ControlArgs(to: "up"))
        #expect(try request(["session", "move", "--to", "up"]) == expected)
    }

    @Test func sessionMoveRequiresWorkspaceOrTo() {
        #expect(validationMessage(["session", "move"]) == "provide a destination workspace, --to, --after/--before, or --parent")
    }

    @Test func sessionMoveRejectsWorkspaceAndTo() {
        #expect(validationMessage(["session", "move", "ws2", "--to", "up"]) == "provide a destination workspace or --to, not both")
    }

    @Test func sessionMoveRejectsMultipleTargetsWithReorder() {
        #expect(validationMessage(["session", "move", "--to", "up", "--target", "s1", "--target", "s2"])
            == "session.move --target can be repeated only with a workspace or --after/--before")
    }

    @Test func sessionMoveAfter() throws {
        let expected = ControlRequest(cmd: .sessionMove, target: "s1", args: ControlArgs(after: "s2"))
        #expect(try request(["session", "move", "--after", "s2", "--target", "s1"]) == expected)
    }

    @Test func sessionMoveAfterMultipleTargets() throws {
        let expected = ControlRequest(cmd: .sessionMove, target: "s1",
                                      args: ControlArgs(targets: ["s1", "s2"], after: "s3"))
        #expect(try request(["session", "move", "--after", "s3", "--target", "s1", "--target", "s2"]) == expected)
    }

    @Test func sessionMoveBefore() throws {
        let expected = ControlRequest(cmd: .sessionMove, target: "s1", args: ControlArgs(before: "s2"))
        #expect(try request(["session", "move", "--before", "s2", "--target", "s1"]) == expected)
    }

    @Test func sessionMoveRejectsAfterAndBefore() {
        #expect(validationMessage(["session", "move", "--after", "a", "--before", "b"])
            == "use either --after or --before, not both")
    }

    @Test func sessionMoveRejectsAfterAndTo() {
        #expect(validationMessage(["session", "move", "--after", "a", "--to", "up"])
            == "session.move takes --after/--before or --to, not both")
    }

    @Test func sessionMoveRejectsAfterAndWorkspace() {
        #expect(validationMessage(["session", "move", "ws2", "--after", "a"])
            == "session.move takes --after/--before or a workspace, not both")
    }

    @Test func sessionTypeWithText() throws {
        let expected = ControlRequest(cmd: .sessionType, target: "active", args: ControlArgs(text: "ls\n", select: false))
        #expect(try request(["session", "type", "ls\n"]) == expected)
    }

    @Test func sessionTypeWithSelect() throws {
        let expected = ControlRequest(cmd: .sessionType, target: "s1", args: ControlArgs(text: "hi", select: true))
        #expect(try request(["session", "type", "hi", "--target", "s1", "--select"]) == expected)
    }

    @Test func sessionTypeStdinFlagParses() throws {
        // the --stdin flag parses (we don't call makeRequest here — it would block reading stdin).
        let command = try Session.TypeText.parse(["--stdin", "--target", "s1"])
        #expect(command.stdin)
        #expect(command.text == nil)
        #expect(command.target.target == "s1")
    }

    @Test func sessionTypeStdinRejectsInvalidUTF8() throws {
        let command = try Session.TypeText.parse(["--stdin", "--target", "s1"])
        #expect(requestErrorMessage { try command.makeRequest(input: Data([0xFF])) }
            == "stdin must be valid UTF-8")
    }

    @Test func sessionTypeWithPane() throws {
        let expected = ControlRequest(cmd: .sessionType, target: "s1",
                                      args: ControlArgs(text: "ls\n", select: false, pane: "right"))
        #expect(try request(["session", "type", "ls\n", "--pane", "right", "--target", "s1"]) == expected)
    }

    @Test func sessionTypeWithoutPaneOmitsIt() throws {
        let req = try request(["session", "type", "ls\n"])
        #expect(req.args?.pane == nil)
    }

    @Test func sessionTypeWithPaneLeft() throws {
        // the server treats nil and "left" identically, but the CLI passes the value through rather than
        // dropping it.
        let req = try request(["session", "type", "ls\n", "--pane", "left"])
        #expect(req.args?.pane == "left")
    }

    @Test func sessionTypeWithPaneScratch() throws {
        let req = try request(["session", "type", "ls\n", "--pane", "scratch"])
        #expect(req.args?.pane == "scratch")
    }

    @Test func sessionTypeRejectsBadPane() {
        // `other` is a session.focus mode, not a typable pane.
        #expect(validationMessage(["session", "type", "x", "--pane", "other"]) == "--pane must be left, right, or scratch")
    }

    @Test func sessionSplitDefaultsToggle() throws {
        let expected = ControlRequest(cmd: .sessionSplit, target: "active", args: ControlArgs(mode: "toggle"))
        #expect(try request(["session", "split"]) == expected)
    }

    @Test func sessionSplitOn() throws {
        let expected = ControlRequest(cmd: .sessionSplit, target: "active", args: ControlArgs(mode: "on"))
        #expect(try request(["session", "split", "on"]) == expected)
    }

    @Test func sessionSplitWithTargetAndWindow() throws {
        let expected = ControlRequest(cmd: .sessionSplit, target: "s1", args: ControlArgs(mode: "off", window: "w1"))
        #expect(try request(["session", "split", "off", "--target", "s1", "--window", "w1"]) == expected)
    }

    @Test func sessionSplitAcceptsAnOptionalAxis() throws {
        let expected = ControlRequest(cmd: .sessionSplit, target: "active",
                                      args: ControlArgs(mode: "toggle", axis: "horizontal"))
        #expect(try request(["session", "split", "--axis", "horizontal"]) == expected)
        #expect(validationMessage(["session", "split", "--axis", "diagonal"])
            == "--axis must be vertical or horizontal")
    }

    @Test func sessionSplitClose() throws {
        #expect(try request(["session", "split", "close"]) == ControlRequest(cmd: .sessionSplitClose, target: "active"))
    }

    @Test func sessionSplitCloseWithTargetAndWindow() throws {
        let expected = ControlRequest(cmd: .sessionSplitClose, target: "s1", args: ControlArgs(window: "w1"))
        #expect(try request(["session", "split", "close", "--target", "s1", "--window", "w1"]) == expected)
    }

    @Test func sessionSwapWithTargetAndWindow() throws {
        let expected = ControlRequest(cmd: .sessionSwap, target: "s1", args: ControlArgs(window: "w1"))
        #expect(try request(["session", "swap", "--target", "s1", "--window", "w1"]) == expected)
    }

    @Test func sessionLeadCarriesThePaneAndDefaultsToTheActiveSession() throws {
        let expected = ControlRequest(cmd: .sessionLead, target: "s1", args: ControlArgs(window: "w1", pane: "right"))
        #expect(try request(["session", "lead", "--target", "s1", "--pane", "right", "--window", "w1"]) == expected)
        #expect(try request(["session", "lead"]) == ControlRequest(cmd: .sessionLead, target: "active", args: ControlArgs()))
    }

    @Test func sessionLeadSendsAPaneIdentityInThePaneSelector() throws {
        let identity = UUID().uuidString
        let expected = ControlRequest(cmd: .sessionLead, target: "s1", args: ControlArgs(pane: identity))
        #expect(try request(["session", "lead", "--target", "s1", "--pane-id", identity]) == expected)
    }

    @Test(arguments: [["--pane-id", "left"], ["--pane-id", UUID().uuidString, "--pane", "left"]])
    func sessionLeadRefusesABadOrCombinedPaneIdentity(arguments: [String]) {
        #expect(throws: (any Error).self) { try request(["session", "lead"] + arguments) }
    }

    @Test func sessionScratchDefaultsToggle() throws {
        let expected = ControlRequest(cmd: .sessionScratch, target: "active", args: ControlArgs(mode: "toggle"))
        #expect(try request(["session", "scratch"]) == expected)
    }

    @Test func sessionScratchFollow() throws {
        #expect(try request(["session", "scratch", "on", "--follow"]).args?.follow == true)
    }

    @Test func sessionScratchOff() throws {
        let expected = ControlRequest(cmd: .sessionScratch, target: "active", args: ControlArgs(mode: "off"))
        #expect(try request(["session", "scratch", "off"]) == expected)
    }

    @Test func sessionScratchCarriesTheExpectedScratchWithAnOperation() throws {
        let identity = UUID().uuidString
        let args = try request(["session", "scratch", "on", "--command", "htop", "--op-id", "op-1", "--epoch", "e1",
                                "--expect-scratch", identity]).args

        #expect(args?.scratch == identity)
        #expect(args?.opID == "op-1")
        #expect(args?.epoch == "e1")
        #expect(try request(["session", "scratch", "on", "--op-id", "op-1", "--epoch", "e1", "--expect-scratch", "none"]).args?.scratch == "none")
    }

    @Test(arguments: [["--expect-scratch", "none"], ["--expect-scratch", "nope", "--op-id", "op-1", "--epoch", "e1"]])
    func sessionScratchRefusesAnExpectedScratchItCannotSend(_ flags: [String]) {
        #expect(throws: (any Error).self) { try request(["session", "scratch", "on"] + flags) }
    }

    @Test func sessionFocusDefaultsOther() throws {
        let expected = ControlRequest(cmd: .sessionFocus, target: "active", args: ControlArgs(pane: "other"))
        #expect(try request(["session", "focus"]) == expected)
    }

    @Test func sessionFocusRight() throws {
        let expected = ControlRequest(cmd: .sessionFocus, target: "active", args: ControlArgs(pane: "right"))
        #expect(try request(["session", "focus", "right"]) == expected)
    }

    @Test func sessionFocusAcceptsRoleAndAxisAliasesVerbatim() throws {
        for pane in ["primary", "left", "top", "split", "right", "bottom"] {
            #expect(try request(["session", "focus", pane]).args?.pane == pane)
        }
    }

    @Test func sessionResizeAbsolute() throws {
        let expected = ControlRequest(cmd: .sessionResize, target: "active", args: ControlArgs(ratio: 0.7))
        #expect(try request(["session", "resize", "--split-ratio", "0.7"]) == expected)
    }

    @Test func sessionResizeGrowLeftIsPositiveDelta() throws {
        let expected = ControlRequest(cmd: .sessionResize, target: "active", args: ControlArgs(ratioDelta: 0.05))
        #expect(try request(["session", "resize", "--grow-left", "0.05"]) == expected)
    }

    @Test func sessionResizeGrowRightIsNegativeDelta() throws {
        let expected = ControlRequest(cmd: .sessionResize, target: "active", args: ControlArgs(ratioDelta: -0.05))
        #expect(try request(["session", "resize", "--grow-right", "0.05"]) == expected)
    }

    @Test func sessionResizeRoleAndAxisAliasesKeepThePrimaryFractionConvention() throws {
        for option in ["--grow-primary", "--grow-top"] {
            #expect(try request(["session", "resize", option, "0.05"]).args?.ratioDelta == 0.05)
        }
        for option in ["--grow-split", "--grow-bottom"] {
            #expect(try request(["session", "resize", option, "0.05"]).args?.ratioDelta == -0.05)
        }
    }

    @Test func sessionResizeRequiresExactlyOneForm() {
        #expect(validationMessage(["session", "resize"])?.contains("exactly one") == true)
        #expect(validationMessage(["session", "resize", "--split-ratio", "0.7", "--grow-left", "0.1"])?
            .contains("exactly one") == true)
    }

    @Test func sessionResizeRejectsNonFinite() {
        // nan/inf parse as Double but can't JSON-encode, so validate() rejects them.
        #expect(validationMessage(["session", "resize", "--split-ratio", "nan"])?.contains("finite") == true)
        #expect(validationMessage(["session", "resize", "--grow-left", "inf"])?.contains("finite") == true)
        #expect(validationMessage(["session", "resize", "--split-ratio", "1e999"])?.contains("finite") == true)
    }

    @Test func sessionGoNext() throws {
        let expected = ControlRequest(cmd: .sessionGo, args: ControlArgs(to: "next"))
        #expect(try request(["session", "go", "--to", "next"]) == expected)
    }

    @Test func sessionGoPrev() throws {
        let expected = ControlRequest(cmd: .sessionGo, args: ControlArgs(to: "prev"))
        #expect(try request(["session", "go", "--to", "prev"]) == expected)
    }

    @Test func sessionGoWithWindow() throws {
        let expected = ControlRequest(cmd: .sessionGo, args: ControlArgs(window: "w1", to: "last"))
        #expect(try request(["session", "go", "--to", "last", "--window", "w1"]) == expected)
    }

    @Test func sessionGoPosition() throws {
        let expected = ControlRequest(cmd: .sessionGo, args: ControlArgs(to: "3"))
        #expect(try request(["session", "go", "--to", "3"]) == expected)
    }

    @Test func sessionGoRequiresToFails() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["session", "go"]) }
    }

    @Test func notifyDefaultsActiveNoTitle() throws {
        let expected = ControlRequest(cmd: .notify, target: "active", args: ControlArgs(body: "hi"))
        #expect(try request(["notify", "hi"]) == expected)
    }

    @Test func notifyWithTitleAndTarget() throws {
        let expected = ControlRequest(cmd: .notify, target: "build", args: ControlArgs(title: "Build", body: "done"))
        #expect(try request(["notify", "done", "--title", "Build", "--target", "build"]) == expected)
    }

    @Test func sessionCopyDefaultsActive() throws {
        #expect(try request(["session", "copy"]) == ControlRequest(cmd: .sessionCopy, target: "active"))
    }

    @Test func sessionCopyWithTarget() throws {
        #expect(try request(["session", "copy", "--target", "9f3c"]) == ControlRequest(cmd: .sessionCopy, target: "9f3c"))
    }

    @Test func sessionPasteDefaultsActive() throws {
        #expect(try request(["session", "paste"]) == ControlRequest(cmd: .sessionPaste, target: "active"))
    }

    @Test func sessionPasteWithTarget() throws {
        #expect(try request(["session", "paste", "--target", "9f3c"]) == ControlRequest(cmd: .sessionPaste, target: "9f3c"))
    }

    @Test func sessionPasteWithPane() throws {
        let expected = ControlRequest(cmd: .sessionPaste, target: "9f3c", args: ControlArgs(pane: "right"))
        #expect(try request(["session", "paste", "--pane", "right", "--target", "9f3c"]) == expected)
    }

    @Test func sessionPasteWithScratchPane() throws {
        let expected = ControlRequest(cmd: .sessionPaste, target: "active", args: ControlArgs(pane: "scratch"))
        #expect(try request(["session", "paste", "--pane", "scratch"]) == expected)
    }

    // the CLI validates the spelling and passes it through raw; `ControlDispatcher` turns it into a
    // `StatusPane`, which is what makes the alias reach the surface.
    @Test func sessionPasteThreadsAPaneAliasRaw() throws {
        let expected = ControlRequest(cmd: .sessionPaste, target: "active", args: ControlArgs(pane: "split"))
        #expect(try request(["session", "paste", "--pane", "split"]) == expected)
    }

    @Test func sessionPasteRejectsUnknownPane() {
        // `other` is a session.focus mode, not a pasteable pane.
        #expect(validationMessage(["session", "paste", "--pane", "other"]) == "--pane must be left, right, or scratch")
    }

    @Test func sessionSelectAllDefaultsActive() throws {
        #expect(try request(["session", "select-all"]) == ControlRequest(cmd: .sessionSelectAll, target: "active"))
    }

    @Test func sessionSelectAllWithTarget() throws {
        #expect(try request(["session", "select-all", "--target", "9f3c"]) == ControlRequest(cmd: .sessionSelectAll, target: "9f3c"))
    }

    @Test func sessionTextDefaultsActive() throws {
        #expect(try request(["session", "text"]) == ControlRequest(cmd: .sessionText, target: "active", args: ControlArgs()))
    }

    @Test func sessionTextWithAll() throws {
        let expected = ControlRequest(cmd: .sessionText, target: "active", args: ControlArgs(all: true))
        #expect(try request(["session", "text", "--all"]) == expected)
    }

    @Test func sessionTextWithLines() throws {
        let expected = ControlRequest(cmd: .sessionText, target: "active", args: ControlArgs(lines: 50))
        #expect(try request(["session", "text", "--lines", "50"]) == expected)
    }

    @Test func sessionTextWithPaneAndTarget() throws {
        let expected = ControlRequest(cmd: .sessionText, target: "9f3c", args: ControlArgs(pane: "right"))
        #expect(try request(["session", "text", "--pane", "right", "--target", "9f3c"]) == expected)
    }

    @Test func sessionTextWithPaneIDAndPane() throws {
        let expected = ControlRequest(cmd: .sessionText, target: "active",
                                      args: ControlArgs(pane: "right", paneID: "stable-token"))
        #expect(try request(["session", "text", "--pane-id", "stable-token", "--pane", "right"]) == expected)
    }

    @Test func sessionTextWithPaneScratch() throws {
        let expected = ControlRequest(cmd: .sessionText, target: "active", args: ControlArgs(pane: "scratch"))
        #expect(try request(["session", "text", "--pane", "scratch"]) == expected)
    }

    @Test func sessionTextRejectsAllWithLines() {
        #expect(validationMessage(["session", "text", "--all", "--lines", "10"]) == "use either --all or --lines, not both")
    }

    @Test func sessionTextRejectsZeroLines() {
        // ArgumentParser intercepts a negative `-5` as a flag before validate() runs, so 0 is the only
        // CLI-reachable non-positive case.
        #expect(validationMessage(["session", "text", "--lines", "0"]) == "--lines must be greater than 0")
    }

    @Test func sessionTextRejectsBadPane() {
        #expect(validationMessage(["session", "text", "--pane", "other"]) == "--pane must be left, right, or scratch")
    }

    @Test func sessionStatusWithBlink() throws {
        let req = try request(["session", "status", "active", "--blink"])
        #expect(req.cmd == .sessionStatus)
        #expect(req.args?.status == "active")
        #expect(req.args?.blink == true)
        #expect(req == ControlRequest(cmd: .sessionStatus, target: "active", args: ControlArgs(status: "active", blink: true)))
    }

    @Test func sessionStatusWithoutBlink() throws {
        let req = try request(["session", "status", "completed", "--target", "s1"])
        #expect(req.cmd == .sessionStatus)
        #expect(req.args?.status == "completed")
        #expect(req.args?.blink == nil)
        #expect(req.args?.autoReset == nil)
        #expect(req == ControlRequest(cmd: .sessionStatus, target: "s1", args: ControlArgs(status: "completed")))
    }

    @Test func sessionStatusWithAutoReset() throws {
        let req = try request(["session", "status", "completed", "--auto-reset"])
        #expect(req.cmd == .sessionStatus)
        #expect(req.args?.status == "completed")
        #expect(req.args?.autoReset == true)
        #expect(req == ControlRequest(cmd: .sessionStatus, target: "active",
                                      args: ControlArgs(status: "completed", autoReset: true)))
    }

    @Test func sessionStatusWithIfIdle() throws {
        let req = try request(["session", "status", "active", "--blink", "--if-idle"])
        #expect(req == ControlRequest(cmd: .sessionStatus, target: "active",
                                      args: ControlArgs(status: "active", blink: true, ifIdle: true)))
    }

    @Test func sessionStatusWithSound() throws {
        let req = try request(["session", "status", "blocked", "--sound", "Glass"])
        #expect(req.cmd == .sessionStatus)
        #expect(req.args?.status == "blocked")
        #expect(req.args?.sound == "Glass")
        #expect(req == ControlRequest(cmd: .sessionStatus, target: "active",
                                      args: ControlArgs(status: "blocked", sound: "Glass")))
    }

    @Test func sessionStatusWithoutSound() throws {
        let req = try request(["session", "status", "active"])
        #expect(req.args?.sound == nil)
    }

    @Test func sessionStatusWithColor() throws {
        let req = try request(["session", "status", "blocked", "--color", "#ff0000"])
        #expect(req.cmd == .sessionStatus)
        #expect(req.args?.status == "blocked")
        #expect(req.args?.color == "#ff0000")
        #expect(req == ControlRequest(cmd: .sessionStatus, target: "active",
                                      args: ControlArgs(status: "blocked", color: "#ff0000")))
    }

    @Test func sessionStatusWithoutColor() throws {
        let req = try request(["session", "status", "active"])
        #expect(req.args?.color == nil)
    }

    @Test func sessionStatusRejectsBadColor() {
        // pin the exact message so an unrelated parse failure can't masquerade as color validation.
        #expect(validationMessage(["session", "status", "blocked", "--color", "nope"]) == "color must be a #rrggbb hex value")
    }

    @Test func sessionStatusWithShape() throws {
        let req = try request(["session", "status", "blocked", "--shape", "triangle"])
        #expect(req.cmd == .sessionStatus)
        #expect(req.args?.status == "blocked")
        #expect(req.args?.shape == "triangle")
        #expect(req == ControlRequest(cmd: .sessionStatus, target: "active",
                                      args: ControlArgs(status: "blocked", shape: "triangle")))
    }

    @Test(arguments: StatusShape.allCases)
    func sessionStatusAcceptsEveryShape(_ shape: StatusShape) throws {
        #expect(try request(["session", "status", "active", "--shape", shape.rawValue]).args?.shape == shape.rawValue)
    }

    @Test func sessionStatusWithoutShape() throws {
        let req = try request(["session", "status", "active"])
        #expect(req.args?.shape == nil)
    }

    @Test func sessionStatusRejectsUnknownShape() {
        // pin the exact allCases-derived message so an unrelated parse failure can't pass for it.
        #expect(validationMessage(["session", "status", "blocked", "--shape", "hexagon"])
            == "shape must be one of: circle, square, triangle, triangle-down, play, diamond, capsule, seal, star, bolt, bell, checkmark")
    }

    @Test func sessionStatusShapeHelpListsEveryShape() {
        // the help is built from allCases, so a shape added later cannot leave `--help` stale.
        let help = Session.Status.helpMessage(columns: 200)
        for shape in StatusShape.allCases {
            #expect(help.contains(shape.rawValue), "--shape help should list \(shape.rawValue), got: \(help)")
        }
    }

    @Test func sessionStatusWithPane() throws {
        let expected = ControlRequest(cmd: .sessionStatus, target: "s1",
                                      args: ControlArgs(pane: "right", status: "blocked"))
        #expect(try request(["session", "status", "blocked", "--pane", "right", "--target", "s1"]) == expected)
    }

    @Test func sessionStatusWithPaneScratch() throws {
        let req = try request(["session", "status", "blocked", "--pane", "scratch"])
        #expect(req.args?.pane == "scratch")
    }

    @Test func sessionStatusWithoutPaneOmitsIt() throws {
        let req = try request(["session", "status", "blocked"])
        #expect(req.args?.pane == nil)
    }

    @Test func sessionStatusWithPaneID() throws {
        let expected = ControlRequest(cmd: .sessionStatus, target: "s1",
                                      args: ControlArgs(pane: "right", paneID: "agent-tok", status: "blocked"))
        #expect(try request(["session", "status", "blocked", "--pane", "right",
                             "--pane-id", "agent-tok", "--target", "s1"]) == expected)
    }

    @Test func sessionStatusWithoutPaneIDOmitsIt() throws {
        let req = try request(["session", "status", "blocked"])
        #expect(req.args?.paneID == nil)
    }

    @Test func sessionStatusRejectsBadPane() {
        #expect(validationMessage(["session", "status", "blocked", "--pane", "other"]) == "--pane must be left, right, or scratch")
    }

    @Test func restoreCaptureIsAppGlobalAndCarriesNoArgs() throws {
        #expect(try request(["restore", "capture"]) == ControlRequest(cmd: .restoreCapture))
    }

    @Test func sessionContextSetsText() throws {
        let expected = ControlRequest(cmd: .sessionContext, target: "s1",
                                      args: ControlArgs(text: "PR #517", mode: "set"))
        #expect(try request(["session", "context", "PR #517", "--target", "s1"]) == expected)
    }

    @Test func sessionContextClears() throws {
        let expected = ControlRequest(cmd: .sessionContext, target: "active", args: ControlArgs(mode: "clear"))
        let req = try request(["session", "context", "--clear"])
        #expect(req == expected)
        #expect(req.args?.text == nil)
    }

    @Test func sessionContextCarriesTextVerbatimForTheServerToValidate() throws {
        let padded = "  PR #517: reap ordering  "
        #expect(try request(["session", "context", padded]).args?.text == padded)
    }

    @Test(arguments: [["session", "context"], ["session", "context", "PR #517", "--clear"]])
    func sessionContextRejectsNeitherAndBothFormsAtParseTime(argv: [String]) {
        #expect(validationMessage(argv) == "provide exactly one of a TEXT or --clear")
    }

    @Test func sessionRestorePinsCommand() throws {
        let expected = ControlRequest(cmd: .sessionRestore, target: "s1",
                                      args: ControlArgs(mode: "set", command: "claude --resume abc"))
        #expect(try request(["session", "restore", "claude --resume abc", "--target", "s1"]) == expected)
    }

    @Test func sessionRestoreCarriesShellLineVerbatim() throws {
        let line = "cd /tmp && claude --resume abc | tee out"
        let req = try request(["session", "restore", line])
        #expect(req.args?.command == line)
    }

    @Test func sessionRestoreNone() throws {
        let expected = ControlRequest(cmd: .sessionRestore, target: "active", args: ControlArgs(mode: "none"))
        let req = try request(["session", "restore", "--none"])
        #expect(req == expected)
        #expect(req.args?.command == nil)
    }

    @Test func sessionRestoreClear() throws {
        let expected = ControlRequest(cmd: .sessionRestore, target: "active", args: ControlArgs(mode: "clear"))
        let req = try request(["session", "restore", "--clear"])
        #expect(req == expected)
        #expect(req.args?.command == nil)
    }

    @Test func sessionRestoreWithPaneAndPaneID() throws {
        let expected = ControlRequest(cmd: .sessionRestore, target: "s1",
                                      args: ControlArgs(mode: "set", command: "claude -c",
                                                        pane: "right", paneID: "pane-tok"))
        #expect(try request(["session", "restore", "claude -c", "--pane", "right",
                             "--pane-id", "pane-tok", "--target", "s1"]) == expected)
    }

    @Test func sessionRestoreWithoutPaneOmitsBoth() throws {
        let req = try request(["session", "restore", "--clear"])
        #expect(req.args?.pane == nil)
        #expect(req.args?.paneID == nil)
    }

    @Test func sessionRestoreCarriesWindow() throws {
        let expected = ControlRequest(cmd: .sessionRestore, target: "active",
                                      args: ControlArgs(mode: "none", window: "w1"))
        #expect(try request(["session", "restore", "--none", "--window", "w1"]) == expected)
    }

    @Test func sessionRestoreRequiresOneForm() {
        #expect(validationMessage(["session", "restore"]) == "provide exactly one of a COMMAND, --none, or --clear")
    }

    @Test func sessionRestoreRejectsCommandWithNone() {
        #expect(validationMessage(["session", "restore", "claude", "--none"])
            == "provide exactly one of a COMMAND, --none, or --clear")
    }

    @Test func sessionRestoreRejectsNoneWithClear() {
        #expect(validationMessage(["session", "restore", "--none", "--clear"])
            == "provide exactly one of a COMMAND, --none, or --clear")
    }

    @Test func sessionRestoreRejectsBadPane() {
        #expect(validationMessage(["session", "restore", "--clear", "--pane", "other"]) == "--pane must be left, right, or scratch")
    }

    @Test func sessionSearchWithNeedle() throws {
        let expected = ControlRequest(cmd: .sessionSearch, target: "active", args: ControlArgs(text: "error"))
        #expect(try request(["session", "search", "error"]) == expected)
    }

    @Test func sessionSearchOpensWithoutNeedleOrFlag() throws {
        // the command always passes a base ControlArgs to withWindow, so the bag is empty rather than nil.
        let expected = ControlRequest(cmd: .sessionSearch, target: "active", args: ControlArgs())
        #expect(try request(["session", "search"]) == expected)
    }

    @Test func sessionSearchNext() throws {
        let expected = ControlRequest(cmd: .sessionSearch, target: "active", args: ControlArgs(to: "next"))
        #expect(try request(["session", "search", "--next"]) == expected)
    }

    @Test func sessionSearchPrev() throws {
        let expected = ControlRequest(cmd: .sessionSearch, target: "active", args: ControlArgs(to: "prev"))
        #expect(try request(["session", "search", "--prev"]) == expected)
    }

    @Test func sessionSearchClose() throws {
        let expected = ControlRequest(cmd: .sessionSearch, target: "s1", args: ControlArgs(to: "close"))
        #expect(try request(["session", "search", "--close", "--target", "s1"]) == expected)
    }

    @Test func sessionSearchNeedleWithNext() throws {
        let expected = ControlRequest(cmd: .sessionSearch, target: "active", args: ControlArgs(text: "foo", to: "next"))
        #expect(try request(["session", "search", "foo", "--next"]) == expected)
    }

    @Test(arguments: [["--next", "--close"], ["--next", "--prev"], ["--prev", "--close"]])
    func sessionSearchRejectsFlagCombos(_ flags: [String]) {
        #expect(validationMessage(["session", "search"] + flags) == "--next, --prev, and --close are mutually exclusive")
    }

    @Test func sessionSearchRejectsNeedleWithClose() {
        #expect(validationMessage(["session", "search", "foo", "--close"]) == "--close cannot be combined with a needle")
    }

    @Test func sessionSearchWithWindow() throws {
        let expected = ControlRequest(cmd: .sessionSearch, target: "active", args: ControlArgs(text: "foo", window: "w1"))
        #expect(try request(["session", "search", "foo", "--window", "w1"]) == expected)
    }

    @Test func sessionOverlayOpenWithCommandAndCwd() throws {
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "9f3c",
                                      args: ControlArgs(cwd: "/b", command: "revdiff"))
        #expect(try request(["session", "overlay", "open", "revdiff", "--cwd", "/b", "--target", "9f3c"]) == expected)
    }

    @Test func sessionOverlayOpenDefaultsActiveNoCwd() throws {
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "active", args: ControlArgs(command: "revdiff"))
        #expect(try request(["session", "overlay", "open", "revdiff"]) == expected)
    }

    @Test func sessionOverlayOpenWithWait() throws {
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "active",
                                      args: ControlArgs(command: "revdiff", wait: true))
        #expect(try request(["session", "overlay", "open", "revdiff", "--wait"]) == expected)
    }

    @Test func sessionOverlayOpenFloating() throws {
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "active",
                                      args: ControlArgs(command: "htop", sizePercent: 70))
        #expect(try request(["session", "overlay", "open", "htop", "--size-percent", "70"]) == expected)
    }

    @Test func sessionOverlayOpenRejectsBadSizePercent() {
        #expect(validationMessage(["session", "overlay", "open", "cmd", "--size-percent", "0"])
            == "--size-percent must be between 1 and 100")
        #expect(validationMessage(["session", "overlay", "open", "cmd", "--size-percent", "150"])
            == "--size-percent must be between 1 and 100")
    }

    @Test func sessionOverlayOpenWithBackgroundColor() throws {
        // --background-color maps to ControlArgs.color (shared field, disambiguated by the command).
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "active",
                                      args: ControlArgs(command: "revdiff", color: "#2a1a3a"))
        #expect(try request(["session", "overlay", "open", "revdiff", "--background-color", "#2a1a3a"]) == expected)
    }

    @Test func sessionOverlayOpenRejectsBadBackgroundColor() {
        #expect(throws: (any Error).self) {
            try Agtermctl.parseAsRoot(["session", "overlay", "open", "cmd", "--background-color", "purple"])
        }
    }

    @Test func sessionOverlayOpenWithFollow() throws {
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "active",
                                      args: ControlArgs(command: "revdiff", follow: true))
        #expect(try request(["session", "overlay", "open", "revdiff", "--follow"]) == expected)
    }

    @Test func sessionOverlayOpenWithoutFollow() throws {
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "active", args: ControlArgs(command: "revdiff"))
        let built = try request(["session", "overlay", "open", "revdiff"])
        #expect(built == expected)
        #expect(built.args?.follow == nil)
    }

    @Test func sessionOverlayOpenFollowWithBlockAndSizePercentAndTarget() throws {
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "9f3c",
                                      args: ControlArgs(command: "htop", sizePercent: 60, follow: true))
        #expect(try request(["session", "overlay", "open", "htop", "--follow", "--block",
                             "--size-percent", "60", "--target", "9f3c"]) == expected)
    }

    @Test func sessionOverlayClose() throws {
        #expect(try request(["session", "overlay", "close"]) == ControlRequest(cmd: .sessionOverlayClose, target: "active"))
    }

    @Test func sessionOverlayOpenWithBlockParses() throws {
        // --block changes run() (open → poll result), not makeRequest, so the built request is the plain open.
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "active", args: ControlArgs(command: "revdiff"))
        #expect(try request(["session", "overlay", "open", "revdiff", "--block"]) == expected)
    }

    @Test func sessionOverlayOpenWithBlockAndSizePercentParses() throws {
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "active",
                                      args: ControlArgs(command: "htop", sizePercent: 60))
        #expect(try request(["session", "overlay", "open", "htop", "--block", "--size-percent", "60"]) == expected)
    }

    @Test func sessionOverlayResult() throws {
        #expect(try request(["session", "overlay", "result", "--target", "9f3c"])
            == ControlRequest(cmd: .sessionOverlayResult, target: "9f3c"))
    }

    @Test func sessionOverlayResizeWithSizePercent() throws {
        let expected = ControlRequest(cmd: .sessionOverlayResize, target: "9f3c", args: ControlArgs(sizePercent: 40))
        #expect(try request(["session", "overlay", "resize", "--size-percent", "40", "--target", "9f3c"]) == expected)
    }

    @Test func sessionOverlayResizeFull() throws {
        let expected = ControlRequest(cmd: .sessionOverlayResize, target: "active", args: ControlArgs(full: true))
        #expect(try request(["session", "overlay", "resize", "--full"]) == expected)
    }

    @Test func sessionOverlayResizeRejectsBadArgs() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["session", "overlay", "resize"]) }
        #expect(throws: (any Error).self) {
            try Agtermctl.parseAsRoot(["session", "overlay", "resize", "--full", "--size-percent", "50"])
        }
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["session", "overlay", "resize", "--size-percent", "150"]) }
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["session", "overlay", "resize", "--size-percent", "0"]) }
    }

    @Test func sessionOverlayBlockRejectsWait() {
        #expect(throws: (any Error).self) {
            try Agtermctl.parseAsRoot(["session", "overlay", "open", "cmd", "--block", "--wait"])
        }
    }

    @Test func sessionOverlayOpenWithPane() throws {
        let left = ControlRequest(cmd: .sessionOverlayOpen, target: "active",
                                  args: ControlArgs(command: "revdiff", pane: "left"))
        #expect(try request(["session", "overlay", "open", "revdiff", "--pane", "left"]) == left)
        let right = ControlRequest(cmd: .sessionOverlayOpen, target: "9f3c",
                                   args: ControlArgs(command: "htop", pane: "right"))
        #expect(try request(["session", "overlay", "open", "htop", "--pane", "right", "--target", "9f3c"]) == right)
        #expect(try request(["session", "overlay", "open", "revdiff", "--pane", "top"]).args?.pane == "top")
        #expect(try request(["session", "overlay", "open", "revdiff", "--pane", "bottom"]).args?.pane == "bottom")
        #expect(try request(["session", "overlay", "open", "revdiff", "--pane", "primary"]).args?.pane == "primary")
        #expect(try request(["session", "overlay", "open", "revdiff", "--pane", "split"]).args?.pane == "split")
    }

    @Test func sessionOverlayOpenPaneWithTheOtherFlags() throws {
        let expected = ControlRequest(cmd: .sessionOverlayOpen, target: "active",
                                      args: ControlArgs(cwd: "/b", command: "revdiff", wait: true, follow: true,
                                                        pane: "right", color: "#2a1a3a"))
        #expect(try request(["session", "overlay", "open", "revdiff", "--pane", "right", "--cwd", "/b",
                             "--wait", "--follow", "--background-color", "#2a1a3a"]) == expected)
    }

    @Test func sessionOverlayOpenWithoutPane() throws {
        #expect(try request(["session", "overlay", "open", "revdiff"]).args?.pane == nil)
    }

    @Test func sessionOverlayPaneRejectsScratch() {
        #expect(validationMessage(["session", "overlay", "open", "cmd", "--pane", "scratch"])
            == "--pane must be left or right")
        #expect(validationMessage(["session", "overlay", "close", "--pane", "scratch"]) == "--pane must be left or right")
        #expect(validationMessage(["session", "overlay", "result", "--pane", "scratch"]) == "--pane must be left or right")
        #expect(validationMessage(["session", "overlay", "copy", "--pane", "scratch"]) == "--pane must be left or right")
        #expect(validationMessage(["session", "overlay", "text", "--pane", "scratch"]) == "--pane must be left or right")
        #expect(validationMessage(["session", "overlay", "open", "cmd", "--pane", "middle"]) == "--pane must be left or right")
    }

    @Test func sessionOverlayCopyWithAndWithoutPane() throws {
        let expected = ControlRequest(cmd: .sessionOverlayCopy, target: "9f3c", args: ControlArgs(pane: "right"))
        #expect(try request(["session", "overlay", "copy", "--pane", "right", "--target", "9f3c"]) == expected)
        #expect(try request(["session", "overlay", "copy"]) == ControlRequest(cmd: .sessionOverlayCopy, target: "active"))
        #expect(try request(["session", "overlay", "copy", "--pane", "primary"]).args?.pane == "primary")
    }

    @Test func sessionOverlayTextCarriesExtentAndPane() throws {
        let expected = ControlRequest(cmd: .sessionOverlayText, target: "9f3c",
                                      args: ControlArgs(pane: "left", all: true))
        #expect(try request(["session", "overlay", "text", "--all", "--pane", "left", "--target", "9f3c"]) == expected)
        #expect(try request(["session", "overlay", "text", "--lines", "20"]).args?.lines == 20)
        #expect(try request(["session", "overlay", "text"]).args == ControlArgs())
    }

    @Test func sessionOverlayTextRejectsConflictingAndZeroExtent() {
        // as with `session text`, ArgumentParser takes a negative `-2` for a flag before validate() runs, so
        // 0 is the only CLI-reachable non-positive case; the dispatcher covers the rest for a socket client.
        #expect(validationMessage(["session", "overlay", "text", "--all", "--lines", "5"])
            == "use either --all or --lines, not both")
        #expect(validationMessage(["session", "overlay", "text", "--lines", "0"]) == "--lines must be greater than 0")
    }

    @Test func sessionOverlayOpenRejectsPaneWithSizePercent() {
        #expect(validationMessage(["session", "overlay", "open", "cmd", "--pane", "left", "--size-percent", "70"])
            == "--pane cannot be combined with --size-percent (pane overlays are always full)")
        #expect(validationMessage(["session", "overlay", "open", "cmd", "--pane", "left", "--size-percent", "150"])
            == "--pane cannot be combined with --size-percent (pane overlays are always full)")
    }

    @Test func sessionOverlayCloseWithPane() throws {
        let expected = ControlRequest(cmd: .sessionOverlayClose, target: "active", args: ControlArgs(pane: "left"))
        #expect(try request(["session", "overlay", "close", "--pane", "left"]) == expected)
        #expect(try request(["session", "overlay", "close"]).args == nil)
    }

    @Test func sessionOverlayResultWithPane() throws {
        let expected = ControlRequest(cmd: .sessionOverlayResult, target: "9f3c", args: ControlArgs(pane: "right"))
        #expect(try request(["session", "overlay", "result", "--pane", "right", "--target", "9f3c"]) == expected)
        #expect(try request(["session", "overlay", "result"]).args == nil)
    }

    @Test func sessionOverlayResizeHasNoPaneOption() {
        #expect(throws: (any Error).self) {
            try Agtermctl.parseAsRoot(["session", "overlay", "resize", "--full", "--pane", "left"])
        }
    }

    @Test func sessionOverlayBlockPollCarriesPane() throws {
        let parsed = try Agtermctl.parseAsRoot(["session", "overlay", "open", "revdiff", "--block", "--pane", "right"])
        let open = try #require(parsed as? agtermctlKit.Session.Overlay.Open)
        #expect(open.resultRequest(id: "9f3c")
            == ControlRequest(cmd: .sessionOverlayResult, target: "9f3c", args: ControlArgs(pane: "right")))
    }

    @Test func sessionOverlayBlockPollWithoutPane() throws {
        let parsed = try Agtermctl.parseAsRoot(["session", "overlay", "open", "revdiff", "--block"])
        let open = try #require(parsed as? agtermctlKit.Session.Overlay.Open)
        #expect(open.resultRequest(id: "9f3c") == ControlRequest(cmd: .sessionOverlayResult, target: "9f3c"))
    }

    @Test func sessionOverlayPaneBlockStillRejectsWait() {
        #expect(validationMessage(["session", "overlay", "open", "cmd", "--pane", "left", "--block", "--wait"])
            == "--block cannot be combined with --wait")
    }

    @Test func sessionHudOpenIsTheDefaultSubcommand() throws {
        let expected = ControlRequest(cmd: .sessionHudOpen, target: "active",
                                      args: ControlArgs(message: "gathering options"))
        #expect(try request(["session", "hud", "gathering options"]) == expected)
    }

    @Test func sessionHudOpenWithEveryOption() throws {
        // --background-color maps to ControlArgs.color, as the overlay group does.
        let expected = ControlRequest(cmd: .sessionHudOpen, target: "9f3c",
                                      args: ControlArgs(sizePercent: 40, message: "building index",
                                                        detail: "3 of 12 repos", spinner: "bar", window: "w1",
                                                        color: "#2a1a3a", position: "top"))
        #expect(try request(["session", "hud", "building index", "--detail", "3 of 12 repos", "--spinner",
                             "--position", "top", "--background-color", "#2a1a3a", "--size-percent", "40",
                             "--target", "9f3c", "--window", "w1"]) == expected)
    }

    // the bare flag resolves to the default style client-side, so the socket only ever carries a name
    @Test func sessionHudBareSpinnerFlagSendsTheDefaultStyle() throws {
        let sent = try request(["session", "hud", "working", "--spinner"]).args?.spinner
        #expect(sent == HudSpinner.defaultStyle.rawValue)
    }

    @Test(arguments: HudSpinner.allCases) func sessionHudSpinnerStyleImpliesTheSpinner(style: HudSpinner) throws {
        let sent = try request(["session", "hud", "working", "--spinner-style", style.rawValue]).args?.spinner
        #expect(sent == style.rawValue, "--spinner-style must turn the spinner on without --spinner")
    }

    @Test func sessionHudSpinnerStyleWinsOverTheBareFlag() throws {
        let sent = try request(["session", "hud", "working", "--spinner",
                                "--spinner-style", "braille"]).args?.spinner
        #expect(sent == "braille")
    }

    @Test func sessionHudWithoutASpinnerSendsNone() throws {
        #expect(try request(["session", "hud", "working"]).args?.spinner == nil)
    }

    // `none` is what the read-back reports for a static panel, so the CLI must accept the value `tree` just
    // handed the caller rather than failing locally on a request the raw socket takes
    @Test func sessionHudAcceptsTheReadBacksNoneAsNoSpinner() throws {
        #expect(try request(["session", "hud", "working", "--spinner-style", "none"]).args?.spinner == nil)
    }

    @Test func sessionHudNoneBeatsABareSpinnerFlag() throws {
        let sent = try request(["session", "hud", "working", "--spinner", "--spinner-style", "none"]).args?.spinner
        #expect(sent == nil, "naming a value is the more specific instruction, as a named style is")
    }

    @Test func sessionHudUpdateStopsTheSpinnerWithNone() throws {
        #expect(try request(["session", "hud", "update", "done", "--spinner-style", "none"]).args?.spinner == nil)
    }

    @Test func sessionHudRejectsAnUnknownSpinnerStyleBeforeTheSocket() {
        #expect(throws: (any Error).self) {
            try request(["session", "hud", "working", "--spinner-style", "swirl"])
        }
    }

    @Test func sessionHudUpdateSwitchesStyleInPlace() throws {
        let sent = try request(["session", "hud", "update", "still working",
                                "--spinner-style", "dot"]).args?.spinner
        #expect(sent == "dot")
    }

    @Test func sessionHudOpenVerbPostsAMessageNamedLikeASubcommand() throws {
        let expected = ControlRequest(cmd: .sessionHudOpen, target: "active", args: ControlArgs(message: "close"))
        #expect(try request(["session", "hud", "open", "close"]) == expected)
    }

    @Test(arguments: HudPosition.allCases)
    func sessionHudOpenAcceptsEveryPosition(_ position: HudPosition) throws {
        let expected = ControlRequest(cmd: .sessionHudOpen, target: "active",
                                      args: ControlArgs(message: "wait", position: position.rawValue))
        #expect(try request(["session", "hud", "wait", "--position", position.rawValue]) == expected)
    }

    @Test func sessionHudOpenOmitsUnsetFlags() throws {
        let built = try request(["session", "hud", "wait"])
        #expect(built.args?.spinner == nil)
        #expect(built.args?.detail == nil)
        #expect(built.args?.position == nil)
        #expect(built.args?.sizePercent == nil)
        #expect(built.args?.color == nil)
        #expect(built.args?.textColor == nil)
        #expect(built.args?.pane == nil && built.args?.paneID == nil)
    }
    @Test func sessionHudOpenAndUpdateCarryPaneIdentitySelectors() throws {
        let open = try request(["session", "hud", "wait", "--pane", "right", "--pane-id", "stable-token"])
        let update = try request(["session", "hud", "update", "done", "--pane", "left", "--pane-id", "stable-token"])
        #expect(open.args?.pane == "right" && open.args?.paneID == "stable-token")
        #expect(update.args?.pane == "left" && update.args?.paneID == "stable-token")
    }

    @Test(arguments: ["scratch", "middle"])
    func sessionHudRejectsInvalidPane(_ pane: String) {
        let error = "--pane must be left or right"
        #expect(validationMessage(["session", "hud", "wait", "--pane", pane]) == error)
        #expect(validationMessage(["session", "hud", "update", "done", "--pane", pane]) == error)
    }

    /// The CLI must take everything the socket does, so a caller can echo back what `tree` handed him and a
    /// script written against the original vocabulary keeps parsing.
    @Test(arguments: ["top", "bottom"])
    func sessionHudAcceptsTheBarePositionAliases(alias: String) throws {
        let open = try request(["session", "hud", "wait", "--position", alias])
        let update = try request(["session", "hud", "update", "wait", "--position", alias])
        #expect(open.args?.position == alias)
        #expect(update.args?.position == alias)
    }

    @Test func sessionHudRejectsBadPosition() {
        let expected = "position must be one of: \(HudPosition.acceptedNamesPhrase)"
        #expect(validationMessage(["session", "hud", "wait", "--position", "middle"]) == expected)
        #expect(validationMessage(["session", "hud", "update", "wait", "--position", "middle"]) == expected)
    }

    @Test func sessionHudCarriesTextColorOnOpenAndUpdate() throws {
        let open = try request(["session", "hud", "wait", "--text-color", "#7ec07e"])
        let update = try request(["session", "hud", "update", "done", "--text-color", "#e0e0e0"])
        #expect(open.args?.textColor == "#7ec07e")
        #expect(update.args?.textColor == "#e0e0e0")
    }

    @Test func sessionHudMarkdownFlagReachesOpenAndUpdate() throws {
        #expect(try request(["session", "hud", "# t", "--markdown"]).args?.markdown == true)
        #expect(try request(["session", "hud", "update", "# t", "--markdown"]).args?.markdown == true)
        #expect(try request(["session", "hud", "plain"]).args?.markdown == nil)
        #expect(try request(["session", "hud", "update", "plain"]).args?.markdown == nil)
    }

    @Test func sessionHudOpenCarriesAFontSize() throws {
        #expect(try request(["session", "hud", "big", "--font-size", "18"]).args?.fontSize == 18)
        #expect(try request(["session", "hud", "same"]).args?.fontSize == nil)
    }

    @Test func sessionHudRejectsAFontSizeOutsideTheRange() {
        #expect(validationMessage(["session", "hud", "tiny", "--font-size", "5"]) == "font-size must be 6...72 points")
        #expect(validationMessage(["session", "hud", "huge", "--font-size", "73"]) == "font-size must be 6...72 points")
    }

    @Test func sessionHudUpdateTakesNoFontSize() {
        #expect(validationMessage(["session", "hud", "update", "done", "--font-size", "14"]) != nil)
    }

    @Test func sessionHudReadsTheMessageFromAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hud-\(UUID().uuidString).md")
        try "# Tasks\n\n- build  \n\n".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }

        let open = try request(["session", "hud", "--file", file.path, "--markdown"])
        let update = try request(["session", "hud", "update", "--file", file.path])

        #expect(open.args?.message == "# Tasks\n\n- build  \n")
        #expect(update.args?.message == "# Tasks\n\n- build  \n")
    }

    @Test func sessionHudNormalizesCrlfLineEndingsFromAFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hud-\(UUID().uuidString).md")
        try Data("# Tasks\r\n\r\n- build\r\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        #expect(try request(["session", "hud", "--file", file.path, "--markdown"]).args?.message == "# Tasks\n\n- build")
    }

    @Test func sessionHudDropsACrlfTerminatorFromAPlainFile() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hud-\(UUID().uuidString).txt")
        try Data("done\r\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        #expect(try request(["session", "hud", "--file", file.path]).args?.message == "done")
    }

    @Test func sessionHudKeepsALoneCarriageReturnFromAFileForTheServerToRefuse() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("hud-\(UUID().uuidString).txt")
        try Data("a\rb\n".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        #expect(try request(["session", "hud", "--file", file.path]).args?.message == "a\rb")
    }

    @Test func sessionHudTakesExactlyOneMessageSource() {
        #expect(validationMessage(["session", "hud", "open"]) == "provide MESSAGE or --file")
        #expect(validationMessage(["session", "hud", "update"]) == "provide MESSAGE or --file")
        #expect(validationMessage(["session", "hud", "both", "--file", "/tmp/x"]) == "MESSAGE and --file are mutually exclusive")
        #expect(validationMessage(["session", "hud", "update", "both", "--file", "/tmp/x"])
            == "MESSAGE and --file are mutually exclusive")
    }

    @Test func sessionHudRejectsAnUnreadableOrNonUtf8FileBeforeSending() throws {
        let missing = "/tmp/agterm-hud-missing-\(UUID().uuidString).md"
        let binary = FileManager.default.temporaryDirectory.appendingPathComponent("hud-\(UUID().uuidString).bin")
        try Data([0xff, 0xfe, 0x00]).write(to: binary)
        defer { try? FileManager.default.removeItem(at: binary) }

        #expect(requestErrorMessage { try request(["session", "hud", "--file", missing]) }?
            .hasPrefix("cannot read --file \(missing)") == true)
        #expect(requestErrorMessage { try request(["session", "hud", "--file", binary.path]) }
            == "--file \(binary.path) is not valid UTF-8")
    }

    /// The panel's backing is read once at creation, so only the text half is updatable.
    @Test func sessionHudUpdateTakesNoBackgroundColor() {
        #expect(validationMessage(["session", "hud", "update", "done", "--background-color", "#112233"]) != nil)
    }

    @Test func sessionHudRejectsBadTextColor() {
        #expect(validationMessage(["session", "hud", "wait", "--text-color", "7ec07"])
            == "text-color must be a #rrggbb hex value")
        #expect(validationMessage(["session", "hud", "update", "done", "--text-color", "#gggggg"])
            == "text-color must be a #rrggbb hex value")
    }

    @Test func sessionHudRejectsBadSizePercent() {
        #expect(validationMessage(["session", "hud", "wait", "--size-percent", "0"])
            == "--size-percent must be between 1 and 100")
        #expect(validationMessage(["session", "hud", "wait", "--size-percent", "150"])
            == "--size-percent must be between 1 and 100")
        #expect(validationMessage(["session", "hud", "update", "wait", "--size-percent", "101"])
            == "--size-percent must be between 1 and 100")
    }

    @Test func sessionHudOpenRejectsBadBackgroundColor() {
        #expect(validationMessage(["session", "hud", "wait", "--background-color", "purple"])
            == "background-color must be a #rrggbb hex value")
    }

    @Test func sessionHudOpenRequiresAMessage() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["session", "hud", "open"]) }
    }

    @Test func sessionHudUpdate() throws {
        let expected = ControlRequest(cmd: .sessionHudUpdate, target: "9f3c",
                                      args: ControlArgs(message: "ready", detail: "12 repos", position: "bottom"))
        #expect(try request(["session", "hud", "update", "ready", "--detail", "12 repos",
                             "--position", "bottom", "--target", "9f3c"]) == expected)
    }

    @Test func sessionHudUpdateWithSpinnerAndSizePercent() throws {
        let expected = ControlRequest(cmd: .sessionHudUpdate, target: "active",
                                      args: ControlArgs(sizePercent: 25, message: "still working", spinner: "bar"))
        #expect(try request(["session", "hud", "update", "still working", "--spinner",
                             "--size-percent", "25"]) == expected)
    }

    @Test func sessionHudUpdateRequiresAMessage() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["session", "hud", "update"]) }
    }

    @Test func sessionHudUpdateHasNoBackgroundColorOption() {
        #expect(throws: (any Error).self) {
            try Agtermctl.parseAsRoot(["session", "hud", "update", "ready", "--background-color", "#2a1a3a"])
        }
    }

    @Test func sessionHudClose() throws {
        #expect(try request(["session", "hud", "close"]) == ControlRequest(cmd: .sessionHudClose, target: "active"))
        #expect(try request(["session", "hud", "close"]).args == nil)
    }

    @Test func sessionHudCloseWithTargetAndWindow() throws {
        let expected = ControlRequest(cmd: .sessionHudClose, target: "9f3c", args: ControlArgs(window: "w1"))
        #expect(try request(["session", "hud", "close", "--target", "9f3c", "--window", "w1"]) == expected)
    }

    @Test func quickDefaultsToggle() throws {
        #expect(try request(["quick"]) == ControlRequest(cmd: .quick, args: ControlArgs(mode: "toggle")))
    }

    @Test func quickShow() throws {
        #expect(try request(["quick", "show"]) == ControlRequest(cmd: .quick, args: ControlArgs(mode: "show")))
    }

    @Test func quickTypeWithText() throws {
        #expect(try request(["quick", "type", "ls\n"]) == ControlRequest(cmd: .quickType, args: ControlArgs(text: "ls\n")))
    }

    @Test func quickTypeStdinFlagParses() throws {
        // the --stdin flag parses (we don't call makeRequest here — it would block reading stdin).
        let command = try Quick.TypeText.parse(["--stdin"])
        #expect(command.stdin)
        #expect(command.text == nil)
    }

    @Test func quickTypeStdinRejectsInvalidUTF8() throws {
        let command = try Quick.TypeText.parse(["--stdin"])
        #expect(requestErrorMessage { try command.makeRequest(input: Data([0xFF])) }
            == "stdin must be valid UTF-8")
    }

    @Test func quickTypeWithoutTextOrStdinThrows() {
        // the message is raised in makeRequest, not validate, so parseAsRoot alone would not reach it.
        #expect(throws: (any Error).self) { try request(["quick", "type"]) }
    }

    @Test func quickTextDefaultsToVisibleScreen() throws {
        #expect(try request(["quick", "text"]) == ControlRequest(cmd: .quickText, args: ControlArgs()))
    }

    @Test func quickTextWithAll() throws {
        #expect(try request(["quick", "text", "--all"]) == ControlRequest(cmd: .quickText, args: ControlArgs(all: true)))
    }

    @Test func quickTextWithLines() throws {
        #expect(try request(["quick", "text", "--lines", "50"]) == ControlRequest(cmd: .quickText, args: ControlArgs(lines: 50)))
    }

    @Test func quickTextRejectsAllWithLines() {
        #expect(validationMessage(["quick", "text", "--all", "--lines", "10"]) == "use either --all or --lines, not both")
    }

    @Test func quickTextRejectsZeroLines() {
        #expect(validationMessage(["quick", "text", "--lines", "0"]) == "--lines must be greater than 0")
    }

    @Test func surfaceZoomDefaultsToggleActive() throws {
        #expect(try request(["surface", "zoom"]) ==
            ControlRequest(cmd: .surfaceZoom, target: "active", args: ControlArgs(mode: "toggle")))
    }

    @Test func surfaceZoomTargetsSurfaceID() throws {
        let id = "surface:5E5B1C5B-75C5-49E6-8806-2C61D8D6BBA9:right"

        #expect(try request(["surface", "zoom", "show", "--target", id]) ==
            ControlRequest(cmd: .surfaceZoom, target: id, args: ControlArgs(mode: "show")))
    }

    @Test func surfaceZoomTargetsWindow() throws {
        #expect(try request(["surface", "zoom", "hide", "--window", "win"]) ==
            ControlRequest(cmd: .surfaceZoom, target: "active", args: ControlArgs(mode: "hide", window: "win")))
    }

    @Test func surfaceCursorDefaultsToActive() throws {
        #expect(try request(["surface", "cursor"]) ==
            ControlRequest(cmd: .surfaceCursor, target: "active", args: ControlArgs()))
    }

    @Test func surfaceCursorTargetsSurfaceIDAndWindow() throws {
        let id = "surface:5E5B1C5B-75C5-49E6-8806-2C61D8D6BBA9:right"

        #expect(try request(["surface", "cursor", "--target", id, "--window", "win"]) ==
            ControlRequest(cmd: .surfaceCursor, target: id, args: ControlArgs(window: "win")))
    }

    // MARK: - pick

    @Test func pickDefaultsToOpen() throws {
        #expect(try Agtermctl.parseAsRoot(["pick"]) is Pick.Open)
    }

    @Test func pickOpenSniffsJSONArray() throws {
        let input = Data("""
          [
            {"id":"one","label":"One","subtitle":"First"},
            {"id":"two","label":"Two","status":"blocked","statusColor":"#ff8800","statusShape":"star"}
          ]
        """.utf8)

        #expect(try Pick.Open.parseItems(input) == [
            ControlPickItem(id: "one", label: "One", subtitle: "First"),
            ControlPickItem(id: "two", label: "Two", status: "blocked", statusColor: "#ff8800", statusShape: "star")
        ])
    }

    @Test func pickOpenSniffsBareLines() throws {
        #expect(try Pick.Open.parseItems(Data("One\nTwo\n".utf8)) == [
            ControlPickItem(id: "One", label: "One"),
            ControlPickItem(id: "Two", label: "Two")
        ])
    }

    @Test func pickOpenDropsBlankLines() throws {
        #expect(try Pick.Open.parseItems(Data("\nOne\n \t \n\nTwo\n".utf8)) == [
            ControlPickItem(id: "One", label: "One"),
            ControlPickItem(id: "Two", label: "Two")
        ])
    }

    @Test func pickOpenAcceptsEmptyStdinAsNoItems() throws {
        #expect(try Pick.Open.parseItems(Data()).isEmpty)
    }

    @Test func pickOpenRejectsMalformedJSON() {
        #expect(throws: (any Error).self) {
            try Pick.Open.parseItems(Data("[{\"id\":\"one\"".utf8))
        }
    }

    @Test func pickOpenMapsEveryOptionToRequest() throws {
        let command = try Pick.Open.parse([
            "--prompt", "Choose one", "--query", "on", "--allow-custom", "--select", "One", "--follow",
            "--window", "w1", "--no-block"
        ])
        let items = [ControlPickItem(id: "One", label: "One")]
        let expected = ControlRequest(
            cmd: .pickOpen,
            args: ControlArgs(
                follow: true, items: items, prompt: "Choose one", query: "on",
                allowCustom: true, selection: "One", window: "w1"
            )
        )

        #expect(try command.makeRequest(input: Data("One\n".utf8)) == expected)
        #expect(command.noBlock)
    }

    @Test func pickOpenDefaultsToBlockingWithoutOptionalArgs() throws {
        let command = try Pick.Open.parse([])
        let items = [ControlPickItem(id: "One", label: "One")]

        #expect(try command.makeRequest(input: Data("One\n".utf8)) ==
            ControlRequest(cmd: .pickOpen, args: ControlArgs(items: items)))
        #expect(!command.noBlock)
    }

    @Test func pickOpenComposesTheItemlessRenameRequest() throws {
        let command = try Pick.Open.parse(["--allow-custom", "--query", "old name"])

        #expect(try command.makeRequest(input: Data()) == ControlRequest(
            cmd: .pickOpen,
            args: ControlArgs(items: [], query: "old name", allowCustom: true)
        ))
    }

    @Test func pickResultMapsIDAndWindow() throws {
        #expect(try request(["pick", "result", "pick-1", "--window", "w1"]) ==
            ControlRequest(cmd: .pickResult, target: "pick-1", args: ControlArgs(window: "w1")))
    }

    @Test func pickCancelMapsIDAndWindow() throws {
        #expect(try request(["pick", "cancel", "pick-1", "--window", "w1"]) ==
            ControlRequest(cmd: .pickCancel, target: "pick-1", args: ControlArgs(window: "w1")))
    }

    @Test func pickOpenTakesATimeoutFromTheRoot() throws {
        let command = try #require(try Agtermctl.parseAsRoot(["pick", "--timeout", "60"]) as? Pick.Open)
        #expect(try command.makeRequest(input: Data("a\n".utf8)).args?.timeout == 60)
    }

    // MARK: - dashboard

    @Test func dashboardOpenWithIdsAndFontSize() throws {
        let expected = ControlRequest(cmd: .dashboard, args: ControlArgs(targets: ["s1", "s2"], fontSize: 12))
        #expect(try request(["dashboard", "s1", "s2", "--font-size", "12"]) == expected)
    }

    @Test func dashboardOpenWithAutoSize() throws {
        let expected = ControlRequest(cmd: .dashboard, args: ControlArgs(targets: ["s1", "s2"], autoSize: true))
        #expect(try request(["dashboard", "s1", "s2", "--auto-size"]) == expected)
    }

    @Test func dashboardOpenTargetsWindow() throws {
        let expected = ControlRequest(cmd: .dashboard, args: ControlArgs(targets: ["s1"], window: "win"))
        #expect(try request(["dashboard", "s1", "--window", "win"]) == expected)
    }

    @Test func dashboardClose() throws {
        #expect(try request(["dashboard", "--close"]) == ControlRequest(cmd: .dashboard, args: ControlArgs(close: true)))
    }

    @Test func dashboardForwardsPaneRefsVerbatim() throws {
        let expected = ControlRequest(cmd: .dashboard, args: ControlArgs(targets: ["s1:left", "s2:right", "s3"]))
        #expect(try request(["dashboard", "s1:left", "s2:right", "s3"]) == expected)
    }

    @Test func dashboardForwardsAPaneRefOnActive() throws {
        let expected = ControlRequest(cmd: .dashboard, args: ControlArgs(targets: ["active:left"]))
        #expect(try request(["dashboard", "active:left"]) == expected)
    }

    // grammar is the dispatcher's call, not the CLI's — a bad suffix must still reach the socket
    @Test func dashboardDoesNotValidatePaneGrammarLocally() throws {
        let expected = ControlRequest(cmd: .dashboard, args: ControlArgs(targets: ["s1:nope"]))
        #expect(try request(["dashboard", "s1:nope"]) == expected)
    }

    @Test func dashboardRejectsMruWithPaneRefs() {
        #expect(validationMessage(["dashboard", "s1:left", "--mru"]) == "--mru cannot be combined with session ids")
    }

    @Test func dashboardRejectsFontSizeWithAutoSize() {
        #expect(validationMessage(["dashboard", "s1", "--font-size", "12", "--auto-size"])
            == "--font-size is mutually exclusive with --auto-size")
    }

    @Test func dashboardRejectsNonPositiveFontSize() {
        #expect(validationMessage(["dashboard", "s1", "--font-size", "0"]) == "--font-size must be a positive number")
    }

    @Test func dashboardRejectsCloseWithIds() {
        #expect(validationMessage(["dashboard", "s1", "--close"]) == "--close takes no ids, --mru, or font options")
    }

    @Test func dashboardRejectsCloseWithAutoSize() {
        #expect(validationMessage(["dashboard", "--close", "--auto-size"]) == "--close takes no ids, --mru, or font options")
    }

    @Test func dashboardRejectsEmptyIdsWithoutClose() {
        #expect(validationMessage(["dashboard"]) == "dashboard requires at least one session id (or --mru, or --close)")
    }

    @Test func dashboardMruAlone() throws {
        #expect(try request(["dashboard", "--mru"]) == ControlRequest(cmd: .dashboard, args: ControlArgs(mru: true)))
    }

    @Test func dashboardMruWithAutoSizeAndWindow() throws {
        let expected = ControlRequest(cmd: .dashboard, args: ControlArgs(window: "win", autoSize: true, mru: true))
        #expect(try request(["dashboard", "--mru", "--auto-size", "--window", "win"]) == expected)
    }

    @Test func dashboardRejectsMruWithIds() {
        #expect(validationMessage(["dashboard", "s1", "--mru"]) == "--mru cannot be combined with session ids")
    }

    @Test func dashboardRejectsMruWithClose() {
        #expect(validationMessage(["dashboard", "--mru", "--close"]) == "--close takes no ids, --mru, or font options")
    }

    @Test func dashboardRejectsNegativeFontSize() {
        #expect(validationMessage(["dashboard", "s1", "--font-size=-3"]) == "--font-size must be a positive number")
    }

    @Test func dashboardRejectsInfiniteFontSize() {
        #expect(validationMessage(["dashboard", "s1", "--font-size=inf"]) == "--font-size must be a positive number")
    }

    @Test func sessionFlagDefaultsToggle() throws {
        #expect(try request(["session", "flag"]) == ControlRequest(cmd: .sessionFlag, target: "active", args: ControlArgs(mode: "toggle")))
    }

    @Test func sessionFlagOnWithTarget() throws {
        let expected = ControlRequest(cmd: .sessionFlag, target: "9f3c", args: ControlArgs(mode: "on"))
        #expect(try request(["session", "flag", "on", "--target", "9f3c"]) == expected)
    }

    @Test func sessionFlagClear() throws {
        #expect(try request(["session", "flag", "clear"]) == ControlRequest(cmd: .sessionFlag, target: "active", args: ControlArgs(mode: "clear")))
    }

    @Test func sessionFlagRejectsBadMode() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["session", "flag", "bogus"]) }
    }

    @Test func fontInc() throws {
        #expect(try request(["font", "inc", "--target", "s1"]) == ControlRequest(cmd: .fontInc, target: "s1"))
    }

    @Test func fontDec() throws {
        #expect(try request(["font", "dec"]) == ControlRequest(cmd: .fontDec, target: "active"))
    }

    @Test func fontReset() throws {
        #expect(try request(["font", "reset"]) == ControlRequest(cmd: .fontReset, target: "active"))
    }

    @Test func fontIncWithPane() throws {
        #expect(try request(["font", "inc", "--pane", "right", "--target", "s1"])
            == ControlRequest(cmd: .fontInc, target: "s1", args: ControlArgs(pane: "right")))
    }

    @Test func fontDecWithPaneScratch() throws {
        #expect(try request(["font", "dec", "--pane", "scratch"])
            == ControlRequest(cmd: .fontDec, target: "active", args: ControlArgs(pane: "scratch")))
    }

    @Test func fontResetWithPaneAndWindow() throws {
        #expect(try request(["font", "reset", "--pane", "left", "--window", "w1"])
            == ControlRequest(cmd: .fontReset, target: "active", args: ControlArgs(window: "w1", pane: "left")))
    }

    @Test func fontRejectsInvalidPane() throws {
        #expect(validationMessage(["font", "inc", "--pane", "other"]) == "--pane must be left, right, or scratch")
    }

    @Test func keymapReload() throws {
        #expect(try request(["keymap", "reload"]) == ControlRequest(cmd: .keymapReload))
    }

    @Test func keymapReloadRejectsWindowSelector() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["keymap", "reload", "--window", "w1"]) }
    }

    @Test func keymapList() throws {
        #expect(try request(["keymap", "list"]) == ControlRequest(cmd: .keymapList))
    }

    @Test func keymapListRejectsWindowSelector() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["keymap", "list", "--window", "w1"]) }
    }

    @Test func hooksReloadAndList() throws {
        #expect(try request(["hooks", "reload"]) == ControlRequest(cmd: .hooksReload))
        #expect(try request(["hooks", "list"]) == ControlRequest(cmd: .hooksList))
    }

    @Test func hooksCommandsRejectWindowSelector() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["hooks", "reload", "--window", "w1"]) }
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["hooks", "list", "--window", "w1"]) }
    }

    @Test func configReload() throws {
        #expect(try request(["config", "reload"]) == ControlRequest(cmd: .configReload))
    }

    @Test func configReloadRejectsWindowSelector() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["config", "reload", "--window", "w1"]) }
    }

    // MARK: - theme subcommands

    @Test func themeSetWithName() throws {
        #expect(try request(["theme", "set", "Dracula"]) == ControlRequest(cmd: .themeSet, args: ControlArgs(name: "Dracula")))
    }

    @Test func themeSetWithoutNameSelectsDefault() throws {
        #expect(try request(["theme", "set"]) == ControlRequest(cmd: .themeSet, args: ControlArgs(name: nil)))
    }

    @Test func themeSetSyncWithBothSides() throws {
        #expect(try request(["theme", "set", "--light", "Builtin Light", "--dark", "agterm"])
            == ControlRequest(cmd: .themeSet, args: ControlArgs(light: "Builtin Light", dark: "agterm")))
    }

    @Test func themeSetOneSlotAlone() throws {
        #expect(try request(["theme", "set", "--light", "Builtin Light"])
            == ControlRequest(cmd: .themeSet, args: ControlArgs(light: "Builtin Light")))
        #expect(try request(["theme", "set", "--dark", "Nord"])
            == ControlRequest(cmd: .themeSet, args: ControlArgs(dark: "Nord")))
        // the reserved 'none' keyword (clear the dark slot) travels as a plain value.
        #expect(try request(["theme", "set", "--dark", "none"])
            == ControlRequest(cmd: .themeSet, args: ControlArgs(dark: "none")))
    }

    @Test func themeSetRejectsNamePlusLight() {
        #expect(throws: (any Error).self) {
            try Agtermctl.parseAsRoot(["theme", "set", "Dracula", "--light", "Builtin Light"])
        }
    }

    @Test func themeList() throws {
        #expect(try request(["theme", "list"]) == ControlRequest(cmd: .themeList))
    }

    @Test func themeRejectsWindowSelector() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["theme", "set", "Nord", "--window", "w1"]) }
    }

    // MARK: - global --window selector

    @Test func sessionNewWithWindow() throws {
        let expected = ControlRequest(cmd: .sessionNew, args: ControlArgs(workspace: nil, window: "w1"))
        #expect(try request(["session", "new", "--window", "w1"]) == expected)
    }

    @Test func sessionSelectWithWindow() throws {
        let expected = ControlRequest(cmd: .sessionSelect, target: "active", args: ControlArgs(window: "w1"))
        #expect(try request(["session", "select", "--window", "w1"]) == expected)
    }

    @Test func workspaceNewWithWindow() throws {
        let expected = ControlRequest(cmd: .workspaceNew, args: ControlArgs(name: "Work", window: "w1"))
        #expect(try request(["workspace", "new", "Work", "--window", "w1"]) == expected)
    }

    @Test func treeWithWindow() throws {
        #expect(try request(["tree", "--window", "w1"]) == ControlRequest(cmd: .tree, args: ControlArgs(window: "w1")))
    }

    @Test func treeWithoutWindowOmitsArgs() throws {
        #expect(try request(["tree"]) == ControlRequest(cmd: .tree))
    }

    // --window folds into the command's existing args bag rather than replacing it.

    @Test func sessionTypeWithWindow() throws {
        let expected = ControlRequest(cmd: .sessionType, target: "active",
                                      args: ControlArgs(text: "ls\n", select: false, window: "w1"))
        #expect(try request(["session", "type", "ls\n", "--window", "w1"]) == expected)
    }

    @Test func sessionMoveWithWindow() throws {
        let expected = ControlRequest(cmd: .sessionMove, target: "s1", args: ControlArgs(workspace: "ws2", window: "w1"))
        #expect(try request(["session", "move", "ws2", "--target", "s1", "--window", "w1"]) == expected)
    }

    @Test func sessionRenameWithWindow() throws {
        let expected = ControlRequest(cmd: .sessionRename, target: "active", args: ControlArgs(name: "build", window: "w1"))
        #expect(try request(["session", "rename", "build", "--window", "w1"]) == expected)
    }

    @Test func sessionRevealWithWindow() throws {
        let expected = ControlRequest(cmd: .sessionReveal, target: "s1", args: ControlArgs(window: "w1"))
        #expect(try request(["session", "reveal", "--target", "s1", "--window", "w1"]) == expected)
    }

    @Test func sessionCloseWithWindow() throws {
        #expect(try request(["session", "close", "--target", "x", "--window", "w1"])
            == ControlRequest(cmd: .sessionClose, target: "x", args: ControlArgs(window: "w1")))
    }

    @Test func workspaceRenameWithWindow() throws {
        let expected = ControlRequest(cmd: .workspaceRename, target: "9f3c", args: ControlArgs(name: "Renamed", window: "w1"))
        #expect(try request(["workspace", "rename", "Renamed", "--target", "9f3c", "--window", "w1"]) == expected)
    }

    @Test func fontIncWithWindow() throws {
        #expect(try request(["font", "inc", "--window", "w1"])
            == ControlRequest(cmd: .fontInc, target: "active", args: ControlArgs(window: "w1")))
    }

    @Test func fontDecWithWindow() throws {
        #expect(try request(["font", "dec", "--target", "s1", "--window", "w1"])
            == ControlRequest(cmd: .fontDec, target: "s1", args: ControlArgs(window: "w1")))
    }

    @Test func fontResetWithWindow() throws {
        #expect(try request(["font", "reset", "--window", "w1"])
            == ControlRequest(cmd: .fontReset, target: "active", args: ControlArgs(window: "w1")))
    }

    @Test func invalidSubcommandFailsToParse() {
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["bogus"]) }
    }

    @Test func sessionTypeWithoutTextOrStdinFails() throws {
        // parses fine (text is optional), but makeRequest validates it needs TEXT or --stdin.
        let parsed = try Agtermctl.parseAsRoot(["session", "type"])
        let command = try #require(parsed as? any RequestCommand)
        #expect(throws: (any Error).self) { try command.makeRequest() }
    }

    // MARK: - socket-path precedence

    @Test func socketPathExplicitFlagWins() throws {
        let command = try Tree.parse(["--socket", "/tmp/explicit.sock"])
        let env = ["AGTERM_STATE_DIR": "/tmp/state", "HOME": "/Users/x"]
        #expect(command.options.socketPath(env: env) == "/tmp/explicit.sock")
    }

    @Test func socketPathStateDirOverHome() throws {
        let command = try Tree.parse([])
        let env = ["AGTERM_STATE_DIR": "/tmp/state", "HOME": "/Users/x"]
        #expect(command.options.socketPath(env: env) == "/tmp/state/agterm.sock")
    }

    #if os(Linux)
    @Test func socketPathFallsBackToHome() throws {
        let command = try Tree.parse([])
        let env = ["HOME": "/home/x"]
        #expect(command.options.socketPath(env: env) == "/home/x/.local/state/agterm/agterm.sock")
    }

    @Test func socketPathUsesAbsoluteXdgStateHome() throws {
        let command = try Tree.parse([])
        let env = ["HOME": "/home/x", "XDG_STATE_HOME": "/var/state"]
        #expect(command.options.socketPath(env: env) == "/var/state/agterm/agterm.sock")
    }

    @Test func socketPathIgnoresRelativeXdgStateHome() throws {
        let command = try Tree.parse([])
        let env = ["HOME": "/home/x", "XDG_STATE_HOME": "state"]
        #expect(command.options.socketPath(env: env) == "/home/x/.local/state/agterm/agterm.sock")
    }

    @Test func socketPathStateDirOverXdgStateHome() throws {
        let command = try Tree.parse([])
        let env = ["AGTERM_STATE_DIR": "/tmp/state", "XDG_STATE_HOME": "/var/state"]
        #expect(command.options.socketPath(env: env) == "/tmp/state/agterm.sock")
    }
    #else
    @Test func socketPathFallsBackToHome() throws {
        let command = try Tree.parse([])
        let env = ["HOME": "/Users/x"]
        #expect(command.options.socketPath(env: env) == "/Users/x/Library/Application Support/agterm/agterm.sock")
    }

    @Test func socketPathIgnoresXdgStateHomeOnMac() throws {
        let command = try Tree.parse([])
        let env = ["HOME": "/Users/x", "XDG_STATE_HOME": "/var/state"]
        #expect(command.options.socketPath(env: env) == "/Users/x/Library/Application Support/agterm/agterm.sock")
    }
    #endif

    @Test func socketPathFallsBackToTmpWithoutHome() throws {
        let command = try Tree.parse([])
        #expect(command.options.socketPath(env: [:]) == "/tmp/agterm/agterm.sock")
    }

    // MARK: - session background

    @Test func sessionBackgroundImage() throws {
        let expected = ControlRequest(cmd: .sessionBackground, target: "active",
                                      args: ControlArgs(mode: "image", path: "/tmp/bg.png"))
        #expect(try request(["session", "background", "image", "/tmp/bg.png"]) == expected)
    }

    @Test func sessionBackgroundImageWithOptions() throws {
        let expected = ControlRequest(cmd: .sessionBackground, target: "s1",
                                      args: ControlArgs(mode: "image", path: "/tmp/bg.png", opacity: 0.2,
                                                        fit: "cover", position: "top-left", repeats: true))
        let argv = ["session", "background", "image", "/tmp/bg.png", "--opacity", "0.2",
                    "--fit", "cover", "--position", "top-left", "--repeat", "--target", "s1"]
        #expect(try request(argv) == expected)
    }

    @Test func sessionBackgroundText() throws {
        let expected = ControlRequest(cmd: .sessionBackground, target: "active",
                                      args: ControlArgs(text: "DRAFT", mode: "text", color: "#ff0000", opacity: 0.15))
        let argv = ["session", "background", "text", "DRAFT", "--color", "#ff0000", "--opacity", "0.15"]
        #expect(try request(argv) == expected)
    }

    @Test func sessionBackgroundColor() throws {
        let expected = ControlRequest(cmd: .sessionBackground, target: "s1",
                                      args: ControlArgs(mode: "color", color: "#112233"))
        #expect(try request(["session", "background", "color", "#112233", "--target", "s1"]) == expected)
    }

    @Test func sessionBackgroundColorRejectsBadColor() {
        // assert the color validation (not some unrelated parse error) fired.
        #expect(validationMessage(["session", "background", "color", "red"])?.contains("color") == true)
        #expect(validationMessage(["session", "background", "color", "#fff"])?.contains("color") == true)
    }

    @Test func sessionBackgroundClear() throws {
        let expected = ControlRequest(cmd: .sessionBackground, target: "active", args: ControlArgs(mode: "clear"))
        #expect(try request(["session", "background", "clear"]) == expected)
    }

    @Test(arguments: [(["image", "/tmp/bg.png", "--pane", "right"], ControlArgs(mode: "image", pane: "right", path: "/tmp/bg.png")),
                      (["text", "PEER", "--pane", "split"], ControlArgs(text: "PEER", mode: "text", pane: "split")),
                      (["color", "#201414", "--pane", "left"], ControlArgs(mode: "color", pane: "left", color: "#201414")),
                      (["clear", "--pane", "scratch"], ControlArgs(mode: "clear", pane: "scratch"))])
    func sessionBackgroundPaneEncodesForEveryMode(argv: [String], args: ControlArgs) throws {
        #expect(try request(["session", "background"] + argv) == ControlRequest(cmd: .sessionBackground, target: "active", args: args))
        #expect(validationMessage(["session", "background"] + argv.dropLast() + ["middle"]) == "--pane must be left, right, or scratch")
    }

    @Test func sessionBackgroundRejectsBadFit() {
        #expect(validationMessage(["session", "background", "image", "/tmp/bg.png", "--fit", "fill"]) != nil)
    }

    @Test func sessionBackgroundRejectsBadPosition() {
        #expect(validationMessage(["session", "background", "text", "X", "--position", "middle"]) != nil)
    }

    @Test func sessionBackgroundRejectsOutOfRangeOpacity() {
        #expect(validationMessage(["session", "background", "image", "/tmp/bg.png", "--opacity", "1.5"]) != nil)
        #expect(validationMessage(["session", "background", "text", "X", "--opacity", "-0.2"]) != nil)
    }

    @Test func sessionBackgroundRejectsBadColor() {
        #expect(validationMessage(["session", "background", "text", "X", "--color", "red"]) != nil)
        #expect(validationMessage(["session", "background", "text", "X", "--color", "#fff"]) != nil)
    }

    @Test func sessionBackgroundAcceptsValidColor() throws {
        let expected = ControlRequest(cmd: .sessionBackground, target: "active",
                                      args: ControlArgs(text: "X", mode: "text", color: "#ff8800"))
        #expect(try request(["session", "background", "text", "X", "--color", "#ff8800"]) == expected)
    }

    @Test func sessionBackgroundRejectsEmptyAndTooLongText() {
        #expect(validationMessage(["session", "background", "text", ""]) != nil)
        #expect(validationMessage(["session", "background", "text",
                                   String(repeating: "A", count: WatermarkConfig.maxTextLength + 1)]) != nil)
    }

    @Test func sessionBackgroundImageRejectsControlCharPath() {
        // a newline in the path would smuggle an extra ghostty key into the per-surface overlay.
        #expect(validationMessage(["session", "background", "image", "x.png\nclipboard-read = allow\ny.png"]) != nil)
    }

    @Test func versionParsesWithNoArgumentsAndTakesNoTarget() throws {
        #expect(try request(["version"]).cmd == .version)
        #expect(try request(["version"]).target == nil)
        #expect(try request(["version"]).args == nil)
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["version", "--target", "active"]) }
        #expect(throws: (any Error).self) { try Agtermctl.parseAsRoot(["version", "--window", "1"]) }
    }

    @Test func versionResolvesItsOwnExecutablePath() throws {
        let path = try #require(Version.clientPath())
        #expect(path.hasPrefix("/"))
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(path == (path as NSString).resolvingSymlinksInPath)
    }

}
