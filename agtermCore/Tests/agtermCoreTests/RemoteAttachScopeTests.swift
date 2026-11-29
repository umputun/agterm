import Testing
@testable import agtermCore

struct RemoteAttachScopeTests {
    private func session(_ id: String, status: String?) -> ControlRemoteSession {
        ControlRemoteSession(id: id, name: id, windowID: "w", windowName: "main", workspaceID: "ws", workspaceName: "dev",
                             cwd: "/tmp", splitAxis: nil, panes: [], status: status)
    }

    @Test func allKeepsEveryListedSessionInOriginOrder() {
        let listed = [session("a", status: nil), session("b", status: "blocked"), session("c", status: "idle")]
        #expect(RemoteAttachScope.all.candidates(from: listed).map(\.id) == ["a", "b", "c"])
    }

    @Test func attentionOrdersBlockedActiveCompletedAndKeepsOriginOrderWithinAStatus() {
        let listed = [session("done1", status: "completed"), session("run1", status: "active"), session("wait1", status: "blocked"),
                      session("run2", status: "active"), session("wait2", status: "blocked"), session("done2", status: "completed")]
        #expect(RemoteAttachScope.attention.candidates(from: listed).map(\.id) == ["wait1", "wait2", "run1", "run2", "done1", "done2"])
    }

    @Test func attentionDropsIdleMissingAndUnknownStatus() {
        let listed = [session("idle", status: "idle"), session("none", status: nil), session("odd", status: "thinking"),
                      session("wait", status: "blocked")]
        #expect(RemoteAttachScope.attention.candidates(from: listed).map(\.id) == ["wait"])
    }

    @Test func attentionOfAQuietHostIsEmpty() {
        #expect(RemoteAttachScope.attention.candidates(from: [session("a", status: nil)]).isEmpty)
    }

    @Test func eachScopeNamesItsOwnActionPromptAndEmptyResult() {
        #expect(RemoteAttachScope.all.action == "Attach Remote")
        #expect(RemoteAttachScope.all.sessionPrompt(host: "studio") == "Attach from studio")
        #expect(RemoteAttachScope.all.emptyMessage(host: "studio") == "nothing to attach on studio")
        #expect(RemoteAttachScope.attention.action == "Attach Remote Attention")
        #expect(RemoteAttachScope.attention.sessionPrompt(host: "studio") == "Attention on studio")
        #expect(RemoteAttachScope.attention.emptyMessage(host: "studio") == "no attachable session on studio reports a status")
    }
}
