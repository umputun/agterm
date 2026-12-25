import Foundation
import Testing
@testable import agtermCore

@MainActor
struct OriginCatalogScopeTests {
    private let store = makeStore()
    private let other = makeStore()
    private let work: Workspace
    private let row: Session
    private let attached: Session
    private let elsewhere: Session

    init() throws {
        work = store.addWorkspace(name: "work")
        row = try #require(store.addSession(toWorkspace: work.id, cwd: "/w"))
        attached = try #require(store.addSession(toWorkspace: work.id, cwd: "/r", remoteHost: "box", remoteSessionID: "s1"))
        let away = other.addWorkspace(name: "away")
        elsewhere = try #require(other.addSession(toWorkspace: away.id, cwd: "/e"))
    }

    private func refusal(_ cmd: Command, target: String? = nil, args: ControlArgs = ControlArgs()) -> String? {
        OriginCatalogScope.refusal(ControlRequest(cmd: cmd, target: target, args: args), in: store)
    }

    @Test func everyBatchTargetIsChecked() {
        var args = ControlArgs()
        args.targets = [row.id.uuidString, elsewhere.id.uuidString]

        #expect(refusal(.sessionClose, target: row.id.uuidString, args: args) == "no session \(elsewhere.id.uuidString) in this window")
    }

    @Test func anAnchorIsChecked() {
        var after = ControlArgs()
        after.after = elsewhere.id.uuidString
        var before = ControlArgs()
        before.before = attached.id.uuidString

        #expect(refusal(.sessionMove, target: row.id.uuidString, args: after) == "no session \(elsewhere.id.uuidString) in this window")
        #expect(refusal(.sessionNew, args: before)
            == "session \(attached.id.uuidString) is attached from box and is not part of this window's catalog")
        #expect(refusal(.workspaceNew, args: after) == "no workspace \(elsewhere.id.uuidString) in this window")
    }

    @Test func deletingAWorkspaceHoldingAttachedRowsIsRefusedWithTheCount() throws {
        #expect(refusal(.workspaceDelete, target: work.id.uuidString)
            == "workspace work holds 1 session attached from other hosts, which a remote window does not show; delete it on this Mac")

        let plain = store.addWorkspace(name: "plain")
        #expect(refusal(.workspaceDelete, target: plain.id.uuidString) == nil)
    }
}
