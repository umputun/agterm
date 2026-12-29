import Foundation
import Testing
@testable import agtermCore

// `AppStore.controlTree()` projection coverage: the session/workspace node shape and every field the tree
// reports. Split out of `AppStoreTests.swift` for the file size limit.
@MainActor
struct AppStoreTreeProjectionTests {
    @Test func controlTreeReportsEachSurfacesPaneIDAndFollowsASwap() {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        session.surface = SpySurface(paneToken: "one")
        session.hasSplit = true
        session.isSplit = true
        session.splitPaneIdentity = UUID()
        session.splitSurface = SpySurface()
        func paneIDs() -> [String: String?] {
            let surfaces = store.controlTree().workspaces[0].sessions[0].surfaces ?? []
            return Dictionary(uniqueKeysWithValues: surfaces.map { ($0.kind, $0.paneID) })
        }
        #expect(paneIDs() == ["left": "one", "right": nil])

        #expect(store.swapPanes(session.id) == nil)

        #expect(paneIDs() == ["left": nil, "right": "one"])
    }

    @Test(arguments: [true, false])
    func hiddenUnrealizedSplitTakesThePrimarysBacking(_ backed: Bool) throws {
        let store = makeStore()
        let workspace = store.addWorkspace(name: "live")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp"))
        session.surface = SpySurface(backedByZmx: backed)
        session.hasSplit = true
        session.isSplit = false
        session.splitPaneIdentity = UUID()
        let node = try #require(store.controlTree().workspaces.first?.sessions.first)
        #expect(node.backedByZmx == backed)
        #expect(node.surfaces?.first { $0.kind == "right" }?.backedByZmx == backed)
    }

    @Test func controlTreeProjectsWorkspaceAndSessionShape() throws {
        let store = makeStore()
        let work = store.addWorkspace(name: "work")
        let personal = store.addWorkspace(name: "personal")
        let a = try #require(store.addSession(toWorkspace: work.id, cwd: "/repo/a", name: "alpha"))
        let b = try #require(store.addSession(toWorkspace: personal.id, cwd: "/repo/b"))
        b.currentCwd = "/live/b"
        b.oscTitle = "remote:~/b"
        b.isSplit = true
        b.hasSplit = true
        b.splitSurface = SpySurface() // a live split pane, so the `.right` status below stays valid
        b.overlayActive = true
        b.scratchActive = true
        b.flagged = true
        b.backgroundWatermark = BackgroundWatermark(kind: .text, text: "PROD")
        store.setAgentIndicator(AgentIndicator(status: .blocked, statusPane: .right), forSession: b.id)
        b.statusChangedAt = Date(timeIntervalSince1970: 1_700_000_000) // wall-clock stamp, pinned to compare
        b.statusSince = Date(timeIntervalSince1970: 1_699_999_000)
        store.selectSession(b.id)
        a.lastSelectedAt = Date(timeIntervalSince1970: 1_600_000_000)
        b.lastSelectedAt = Date(timeIntervalSince1970: 1_700_000_100)

        let tree = store.controlTree()

        #expect(tree.workspaces.map(\.id) == [work.id.uuidString, personal.id.uuidString])
        #expect(tree.workspaces.map(\.name) == ["work", "personal"])
        #expect(tree.workspaces.map(\.active) == [false, true])
        #expect(tree.workspaces[0].sessions == [
            ControlSessionNode(id: a.id.uuidString, name: "alpha", cwd: "/repo/a",
                               active: false, split: false,
                               backedByZmx: false,
                               activePanes: [],
                               surfaces: [
                                ControlSurfaceNode(id: TerminalSurfaceID(sessionID: a.id, surface: .primary).rawValue,
                                                   kind: "left", active: true, visible: true,
                                                   backedByZmx: false),
                               ],
                               // store-only session: a surface slot with nothing in it has no terminal
                               realized: false, lastSelectedAt: 1_600_000_000)
        ])
        #expect(tree.workspaces[1].sessions == [
            ControlSessionNode(id: b.id.uuidString, name: "remote:~/b", cwd: "/live/b",
                               title: "remote:~/b", active: true, split: true,
                               hasSplit: true, backedByZmx: false,
                               splitAxis: "vertical", splitFocused: false,
                               overlay: true, scratch: true, flagged: true,
                               status: "blocked", statusPane: "right", statusChangedAt: 1_700_000_000,
                               statusSince: 1_699_999_000, activePanes: [],
                               background: BackgroundWatermark(kind: .text, text: "PROD"),
                               surfaces: [
                                ControlSurfaceNode(id: TerminalSurfaceID(sessionID: b.id, surface: .primary).rawValue,
                                                   kind: "left", active: false, visible: false,
                                                   backedByZmx: false),
                                ControlSurfaceNode(id: TerminalSurfaceID(sessionID: b.id, surface: .split).rawValue,
                                                   kind: "right", active: false, visible: false,
                                                   backedByZmx: false),
                                ControlSurfaceNode(id: TerminalSurfaceID(sessionID: b.id, surface: .scratch).rawValue,
                                                   kind: "scratch", active: false, visible: false),
                                ControlSurfaceNode(id: TerminalSurfaceID(sessionID: b.id, surface: .overlay).rawValue,
                                                   kind: "overlay", active: true, visible: true),
                               ],
                               realized: false, splitCwd: "/live/b", lastSelectedAt: 1_700_000_100)
        ])
    }

    // a new session becomes active without updating the stored selection
    @Test func sidebarSelectionKeepsRowOrderAndFollowsANewSession() throws {
        let store = makeStore()
        #expect(store.controlTree().sidebarSelection == [])
        let work = store.addWorkspace(name: "work")
        let a = try #require(store.addSession(toWorkspace: work.id, cwd: "/a"))
        let b = try #require(store.addSession(toWorkspace: work.id, cwd: "/b"))
        store.selectSession(b.id, sidebarSelection: [b.id, a.id])
        #expect(store.controlTree().sidebarSelection == [a.id.uuidString, b.id.uuidString])

        let c = try #require(store.addSession(toWorkspace: work.id, cwd: "/c"))

        #expect(store.controlTree().sidebarSelection == [c.id.uuidString])
    }

    @Test func aPageNodeFromAnOlderServerDecodesAsNotBrowsing() throws {
        let node = try JSONDecoder().decode(ControlHtmlOverlayNode.self, from: Data(
            #"{"url":"http://localhost:5173/","state":"loaded","javascript":false}"#.utf8))
        #expect(!node.browse)
        #expect(!node.acceptFiles)
        #expect(node.hidden == nil)
        #expect(node.clicked == nil)
        #expect(node.methods == nil)
    }

    @Test func aSessionNodeFromAnOlderServerDecodesWithNoHiddenOverlays() throws {
        let node = try JSONDecoder().decode(ControlSessionNode.self, from: Data(
            #"{"id":"x","name":"n","cwd":"/","active":true,"split":false,"overlay":true,"scratch":false,"flagged":false}"#.utf8))
        #expect(node.hiddenOverlays == nil)
        #expect(node.overlay)
    }
}
