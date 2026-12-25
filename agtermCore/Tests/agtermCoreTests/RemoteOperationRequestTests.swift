import Foundation
import Testing
@testable import agtermCore

@MainActor
struct RemoteOperationRequestTests {
    private let store = makeStore()
    private let workspace: Workspace
    private let first: Session
    private let second: Session

    init() throws {
        workspace = store.addWorkspace(name: "w")
        first = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/a"))
        second = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/b"))
        store.selectSession(first.id)
    }

    private func parse(_ cmd: Command, target: String? = nil, _ configure: (inout ControlArgs) -> Void = { _ in }) -> RemoteOperationParse {
        var args = ControlArgs()
        configure(&args)
        return RemoteOperation.parse(ControlRequest(cmd: cmd, target: target, args: args), in: store)
    }

    private func refusal(_ parse: RemoteOperationParse) -> String? {
        guard case .refused(let response) = parse else { return nil }
        return response.error
    }

    @Test func aRestartNamesThePaneByTheRoleThisWindowShows() {
        first.daemonBackedPanes = [first.paneIdentity]
        let target = first.id.uuidString

        #expect(parse(.sessionRestart, target: target) { $0.pane = "split"; $0.command = "top" }
            == .operation(.restart(first.id, pane: .right, command: "top"), select: false))
        #expect(parse(.sessionRestart, target: target) { $0.paneID = first.paneIdentity.uuidString; $0.pane = "right" }
            == .operation(.restart(first.id, pane: .left, command: nil), select: false))
    }

    @Test func aKillNamesOnePaneAndKeepsTheLocalRefusals() {
        let target = first.id.uuidString

        #expect(parse(.zmxKill, target: target) { $0.pane = "split"; $0.force = true } == .operation(.killDaemon(first.id, pane: .right), select: false))
        #expect(refusal(parse(.zmxKill, target: "active") { $0.pane = "left"; $0.force = true }) == "zmx.kill needs a session id; 'active' is not accepted")
        #expect(refusal(parse(.zmxKill, target: target) { $0.force = true }) == "zmx.kill requires --pane left|right")
        #expect(refusal(parse(.zmxKill, target: target) { $0.pane = "left" }) == "zmx.kill requires --force")
        #expect(RemoteOperation.structuralCommands.contains(.zmxKillPane))
        #expect(parse(.zmxKillPane, target: target) { $0.pane = "left"; $0.force = true; $0.paneID = "tok" }
            == .operation(.killDaemon(first.id, pane: .left, paneID: "tok"), select: false))
        #expect(refusal(parse(.zmxKillPane, target: target) { $0.pane = "left"; $0.force = true }) == "zmx.kill.pane requires --pane-id")
        #expect(refusal(parse(.zmxKillPane, target: target) { $0.pane = "left" }) == "zmx.kill.pane requires --force")
        #expect(parse(.zmxKill, target: target) { $0.pane = "left"; $0.force = true; $0.paneID = "tok" }
            == .operation(.killDaemon(first.id, pane: .left), select: false))
    }

    // regression: a toggle naming the other axis hid the split instead of turning it
    @Test func aSplitToggleHidesOnlyTheAxisItShows() {
        store.setSplitVisibility(first.id, shown: true, axis: .leftRight)
        func toggle(_ axis: String?) -> RemoteOperationParse { parse(.sessionSplit) { $0.mode = "toggle"; $0.axis = axis } }

        #expect(toggle("horizontal") == .operation(.setSplit(first.id, shown: true, axis: "horizontal"), select: false))
        #expect(toggle("vertical") == .operation(.setSplit(first.id, shown: false, axis: "vertical"), select: false))
        #expect(toggle(nil) == .operation(.setSplit(first.id, shown: false, axis: nil), select: false))
    }

    @Test func anEmptyBatchIsRefusedRatherThanReadAsTheActiveSession() {
        store.selectSession(first.id)

        #expect(refusal(parse(.sessionClose) { $0.targets = [] }) == "session.close requires at least one --target")
        #expect(refusal(parse(.sessionMove) { $0.targets = []; $0.workspace = workspace.id.uuidString })
            == "session.move requires at least one --target")
    }

    @Test func eachOperationSpellsItsOptionsAsTheCLIDoes() {
        let id = first.id, other = second.id
        let tint = SidebarTint(color: .hex("#ff8800"), parts: [.icon, .name])

        #expect(RemoteOperation.newSessionInNamedWorkspace(name: "-ops", create: true, shell: RemoteShellOptions(tint: tint)).words
            == ["session", "new", "--workspace-name=-ops", "--create-workspace", "--tint=#ff8800", "--tint-on=icon,name"])
        #expect(RemoteOperation.newWorkspace(name: "x", collapsed: true, tint: SidebarTint(color: .red)).words
            == ["workspace", "new", "--collapsed", "--tint=red", "--tint-on=icon"])
        #expect(parse(.workspaceNew) { $0.name = "x"; $0.before = workspace.id.uuidString }
            == .operation(.newWorkspace(name: "x", placement: .before(workspace.id)), select: false))
        #expect(RemoteOperation.newWorkspace(name: "x", placement: .before(id)).words == ["workspace", "new", "--before", id.uuidString])
        #expect(RemoteOperation.closeSessions([id, other]).words == ["session", "close", "--target", id.uuidString, "--target", other.uuidString])
        #expect(RemoteOperation.moveSessions([id, other], to: .after(other)).words
            == ["session", "move", "--target", id.uuidString, "--target", other.uuidString, "--after", other.uuidString])
        #expect(RemoteOperation.setFlag(id, on: false).words == ["session", "flag", "off", "--target", id.uuidString])
        #expect(RemoteOperation.clearFlags.words == ["session", "flag", "clear"])
        #expect(RemoteOperation.setTint(id, .set(.named(.red), parts: [.name, .icon])).words
            == ["session", "tint", "red", "--on", "icon,name", "--target", id.uuidString])
        #expect(RemoteOperation.setTint(id, .set(.named(.red), parts: nil)).words == ["session", "tint", "red", "--target", id.uuidString])
        #expect(RemoteOperation.setWorkspaceTint(id, .clear).words == ["workspace", "tint", "clear", "--target", id.uuidString])
        #expect(RemoteOperation.setWorkspaceFlag(id, on: true).words == ["workspace", "flag", "on", "--target", id.uuidString])
        #expect(RemoteOperation.newCompanion(parent: id, shell: RemoteShellOptions(command: "make", wait: true)).words
            == ["session", "new", "--parent", id.uuidString, "--command=make", "--wait"])
        #expect(RemoteOperation.restart(id, pane: .right, command: "-x").words
            == ["session", "restart", "--target", id.uuidString, "--pane", "right", "--command=-x"])
        #expect(RemoteOperation.restart(id, pane: .left, command: nil).words == ["session", "restart", "--target", id.uuidString, "--pane", "left"])
        #expect(RemoteOperation.duplicateCompanion(id).words == ["session", "duplicate", "--companion", "--target", id.uuidString])
        #expect(RemoteOperation.convertCompanion(id).words == ["session", "convert", "--companion", "--target", id.uuidString])
        #expect(RemoteOperation.moveCompanion(id, parent: id, index: 2).words
            == ["session", "move", "--target", id.uuidString, "--parent", id.uuidString, "--index", "2"])
        #expect(RemoteOperation.moveCompanion(id, parent: id, index: nil).words == ["session", "move", "--target", id.uuidString, "--parent", id.uuidString])
        #expect(RemoteOperation.moveCompanion(id, parent: id, index: nil).label == "Move Companion")
        #expect(RemoteOperation.promoteCompanion(id, to: nil).words == ["session", "move", "--target", id.uuidString, "--top-level"])
        #expect(RemoteOperation.promoteCompanion(id, to: .before(id)).words
            == ["session", "move", "--target", id.uuidString, "--top-level", "--before", id.uuidString])
        #expect(RemoteOperation.promoteCompanion(id, to: .workspace(id)).operands == [id.uuidString])
        #expect(RemoteOperation.killDaemon(id, pane: .left).words == ["zmx", "kill", "--target", id.uuidString, "--pane", "left", "--force"])
        #expect(RemoteOperation.killDaemon(id, pane: .right, paneID: "tok").words
            == ["zmx", "kill", "--target", id.uuidString, "--pane", "right", "--pane-id", "tok", "--force"])
    }
}
