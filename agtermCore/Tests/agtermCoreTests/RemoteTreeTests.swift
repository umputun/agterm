import Foundation
import Testing
@testable import agtermCore

struct RemoteTreeTests {
    private static let left = ZmxSupport.daemonName(for: UUID())

    private let endpoint = ControlZmxEndpoint(executable: "/Applications/agterm.app/zmx",
                                              socketDirectory: "/tmp/agterm-zmx-abc")

    // MARK: - building the candidate list

    @Test func aSessionFromAnOriginWithoutStatusDecodesWithNone() throws {
        let stdout = #"{"ok":true,"result":{"remote":{"endpoint":{"executable":"/z","socketDirectory":"/t"},"#
            + #""sessions":[{"id":"s1","name":"build","windowID":"w","windowName":"main","workspaceID":"ws","#
            + #""workspaceName":"work","cwd":"/repo","panes":[{"pane":"left","daemon":"d"}]}]}}}"#

        let session = try #require(RemoteTreeMerger.decode(stdout: stdout).sessions.first)

        #expect(session.status == nil)
        #expect(session.statusColor == nil)
        #expect(session.statusShape == nil)
        #expect(session.companions == nil, "an origin that does not report membership leaves it unknown")
    }

    @Test(arguments: [("orphan", "running"), ("claimed", "absent"), ("claimed", "unreadable")])
    func onlyAClaimedAndRunningDaemonIsOffered(_ pair: (state: String, observation: String)) throws {
        let windows = [window(name: "main", workspace: "work",
                              sessions: [node(id: "s1", name: "build", cwd: "/repo")])]

        let tree = try RemoteTreeMerger.candidates(
            windows: windows,
            inventory: inventory(entries: [entry(session: "s1", pane: "left", daemon: Self.left,
                                                 state: pair.state, observation: pair.observation)]))

        #expect(tree.sessions.isEmpty)
    }

    // MARK: - fixtures

    private func node(id: String, name: String, cwd: String, hasSplit: Bool = false,
                      axis: String = "vertical", backedByZmx: Bool? = true, parent: String? = nil) -> ControlSessionNode {
        ControlSessionNode(id: id, name: name, cwd: cwd, active: false, split: hasSplit,
                           hasSplit: hasSplit ? true : nil, backedByZmx: backedByZmx,
                           splitAxis: hasSplit ? axis : nil, parent: parent)
    }

    private func window(id: String = "w-1", name: String, workspaceID: String = "ws-1", workspace: String,
                        sessions: [ControlSessionNode]) -> RemoteWindowProjection {
        let node = ControlWorkspaceNode(id: workspaceID, name: workspace, active: true, sessions: sessions)
        return RemoteWindowProjection(id: id, name: name, tree: ControlTree(workspaces: [node]))
    }

    private func entry(session: String, pane: String, daemon: String,
                       state: String = "claimed", observation: String = "running") -> [String: Any] {
        ["daemon": daemon, "state": state, "observation": observation, "sessionID": session, "pane": pane]
    }

    /// Built as raw JSON and decoded, so the fixture pins the wire shape rather than whatever the current
    /// encoder happens to emit. `ControlZmxEntry` has no memberwise init of its own.
    private func inventory(entries: [[String: Any]], includeEndpoint: Bool = true) -> ControlZmxInventory {
        var payload: [String: Any] = [
            "restore": ["configured": "live", "requestedAtLaunch": "live", "active": "live",
                        "restartRequired": false],
            "inventoryComplete": true,
            "entries": entries,
        ]
        if includeEndpoint {
            payload["endpoint"] = ["executable": endpoint.executable,
                                   "socketDirectory": endpoint.socketDirectory]
        }
        let data = try! JSONSerialization.data(withJSONObject: payload)
        return try! JSONDecoder().decode(ControlZmxInventory.self, from: data)
    }
}
