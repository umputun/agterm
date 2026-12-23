import Foundation
import Testing
@testable import agtermCore

final class RecentClosedTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-recent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private var fileURL: URL { directory.appendingPathComponent("recent-closed.json") }

    // MARK: - remote sessions are never written to disk

    @MainActor
    @Test func closingAWorkspaceRecordsOnlyItsLocalSessionsAndCountsThem() {
        let (store, recentClosed, _) = makeStoreWithRecentClosed()
        store.addWorkspace(name: "keep")
        let ws = store.addWorkspace(name: "mixed")
        let local = store.addSession(toWorkspace: ws.id, cwd: "/a")!
        _ = store.addSession(toWorkspace: ws.id, cwd: "/b", remoteHost: "buildbox")

        store.removeWorkspace(ws.id)

        let item = try? #require(recentClosed.load().first { $0.kind == .workspace })
        #expect(item?.workspace?.snapshot.sessions.map(\.id) == [local.id])
        #expect(item?.subtitle == "1 session", "the count describes what Reopen will restore")
    }

    // a reopen builds new surfaces, so it arms the pin of each pane
    @MainActor
    @Test func reopeningAClosedSessionArmsItsPins() throws {
        let (store, recentClosed, _) = makeStoreWithRecentClosed()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        session.hasSplit = true
        store.setRestoreCommand("claude --resume abc", pane: .left, forSession: session.id)
        store.setRestoreCommand("tail -f /var/log/x", pane: .right, forSession: session.id)
        store.closeSession(session.id)

        let item = try #require(recentClosed.load().first { $0.session?.snapshot.id == session.id })
        #expect(store.restoreRecentClosed(item))

        let reopened = try #require(store.session(withID: session.id))
        #expect(reopened !== session)
        #expect(reopened.restoreCommand == "claude --resume abc")
        #expect(reopened.pendingRestoreCommand == "claude --resume abc")
        #expect(reopened.pendingSplitRestoreCommand == "tail -f /var/log/x")
    }

    // a hidden split keeps its armed pin until it is shown, so a later write has to cancel that copy too
    @MainActor
    @Test(arguments: ["", nil, "htop"])
    func aPinChangedAfterTheReopenCancelsTheArmedOne(value: String?) throws {
        let (store, recentClosed, _) = makeStoreWithRecentClosed()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        session.hasSplit = true
        store.setRestoreCommand("claude --resume abc", pane: .left, forSession: session.id)
        store.setRestoreCommand("tail -f /var/log/x", pane: .right, forSession: session.id)
        store.closeSession(session.id)
        let item = try #require(recentClosed.load().first { $0.session?.snapshot.id == session.id })
        #expect(store.restoreRecentClosed(item))
        let reopened = try #require(store.session(withID: session.id))

        #expect(store.setRestoreCommand(value, pane: .right, forSession: session.id))

        #expect(reopened.splitRestoreCommand == value)
        #expect(reopened.takePendingRestoreOverride(pane: .right)?.isEmpty == true, "the split must open a plain shell")
        #expect(reopened.pendingRestoreCommand == "claude --resume abc", "the other pane's pin stays armed")
    }

    // a list written by an older build can still carry captures, which a reopen must not run
    @MainActor
    @Test func aReopenedSnapshotNeverArmsItsCapturedCommands() {
        let (store, _, _) = makeStoreWithRecentClosed()
        let snapshot = SessionSnapshot(id: UUID(), customName: nil, cwd: "/a", isSplit: true, foregroundCommand: ["vim"],
                                       splitForegroundCommand: ["top"], restoreCommand: "claude --resume abc")

        let reopened = store.reopenedSession(from: snapshot)

        #expect(reopened.pendingRestoreCommand == "claude --resume abc")
        #expect(reopened.pendingForegroundCommand == nil)
        #expect(reopened.pendingSplitForegroundCommand == nil)
    }

    @MainActor
    @Test func reopeningAClosedWorkspaceArmsItsSessionsPins() throws {
        let (store, recentClosed, _) = makeStoreWithRecentClosed()
        store.addWorkspace(name: "keep")
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        store.setRestoreCommand("claude --resume abc", pane: .left, forSession: session.id)
        store.removeWorkspace(ws.id)

        let item = try #require(recentClosed.load().first { $0.kind == .workspace })
        #expect(store.restoreRecentClosed(item))

        let reopened = try #require(store.session(withID: session.id))
        #expect(reopened !== session)
        #expect(reopened.pendingRestoreCommand == "claude --resume abc")
    }

    @MainActor
    private struct PageGroup {
        let store: AppStore
        let recentClosed: RecentClosedStore
        let workspace: Workspace
        let root: Session
        let terminal: Session
        let nested: Session
        let url: URL

        init() throws {
            (store, recentClosed, _) = makeStoreWithRecentClosed()
            store.addWorkspace(name: "keep")
            workspace = store.addWorkspace(name: "pages")
            root = try addPageRow(to: store, workspace: workspace.id,
                                  overlay: HtmlOverlay(source: .file(path: "/tmp/root.html", grantRoot: nil), javascript: true))
            terminal = try store.addCompanion(to: root.id).get()
            url = try #require(URL(string: "https://example.com"))
            nested = try store.addPageCompanion(to: root.id, overlay: HtmlOverlay(source: .url(url), navigation: true)).get()
        }

        var order: [UUID] { store.workspaces.first { $0.id == workspace.id }?.sessions.map(\.id) ?? [] }

        func expectReopenedWhole() {
            #expect(order == [root.id, terminal.id, nested.id])
            #expect(store.session(withID: root.id)?.htmlOverlay?.source == .file(path: "/tmp/root.html", grantRoot: nil))
            #expect(store.session(withID: root.id)?.htmlOverlay?.javascript == true)
            #expect(store.session(withID: nested.id)?.htmlOverlay?.source == .url(url))
            #expect(store.session(withID: nested.id)?.htmlOverlay?.navigation == true)
            #expect(store.companions(of: root.id).map(\.id) == [terminal.id, nested.id])
        }
    }

    @MainActor
    @Test func closingAPageRootRecordsItsWholeGroupAndReopensItsPages() throws {
        let g = try PageGroup()

        g.store.closeSession(g.root.id)

        let item = try #require(g.recentClosed.load().first)
        #expect(item.session?.snapshot.page != nil)
        #expect(item.session?.companions?.map(\.id) == [g.terminal.id, g.nested.id])
        #expect(item.session?.companions?.map { $0.page != nil } == [false, true])
        #expect(g.store.restoreRecentClosed(item))
        g.expectReopenedWhole()
    }

    @MainActor
    @Test func aReopenedSessionAndItsCompanionAreNoLongerEnded() throws {
        let (store, recentClosed, _) = makeStoreWithRecentClosed()
        let ws = store.addWorkspace(name: "work")
        let parent = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        let companion = try store.addCompanion(to: parent.id, options: CompanionOptions(cwd: "/c")).get()
        store.closeSession(parent.id)
        #expect(PresentationEnds.shared.contains(parent.id) && PresentationEnds.shared.contains(companion.id))

        #expect(store.restoreRecentClosed(try #require(recentClosed.load().first)))

        #expect(!PresentationEnds.shared.contains(parent.id))
        #expect(!PresentationEnds.shared.contains(companion.id))
    }

    @Test func aBuildThatPredatesRemoteEntriesKeepsTheLocalList() throws {
        let store = RecentClosedStore(directory: directory)
        store.record(sessionItem(title: "local"))
        store.recordRemote(remoteItem(origin: "o1"))

        let legacy = try JSONDecoder().decode(LegacyRecentClosedState.self, from: Data(contentsOf: fileURL))

        #expect(legacy.version == RecentClosedState.currentVersion)
        #expect(legacy.items.map(\.title) == ["local"])
    }

    @MainActor
    @Test func aWorkspaceCloseKeepsItsLocalEntryLocalAndTiesTheRemoteOnesToIt() throws {
        let (store, recentClosed, _) = makeStoreWithRecentClosed()
        _ = store.addWorkspace(name: "other")
        let ws = store.addWorkspace(name: "work")
        let local = try #require(store.addSession(toWorkspace: ws.id, cwd: "/a"))
        _ = try addAttachedRow(to: store, workspace: ws.id)

        #expect(store.softRemoveWorkspace(ws.id, grace: 3600))

        let item = try #require(recentClosed.load().first)
        #expect(item.workspace?.snapshot.sessions.map(\.id) == [local.id])
        #expect(item.workspace?.snapshot.attached == nil)
        let entry = try #require(recentClosed.loadRemote().first)
        #expect(entry.closeID == item.id)
        #expect(entry.placement.workspaceIndex == 1)
        #expect(entry.placement.sessionIndex == 1)

        #expect(store.undoPendingClose())
        #expect(recentClosed.load().isEmpty)
        #expect(recentClosed.loadRemote().isEmpty)
    }

    private func remoteItem(origin: String, closeID: UUID? = nil) -> RemoteRecentClosedItem {
        RemoteRecentClosedItem(host: "box", originSessionID: origin, name: origin,
                               placement: .init(workspaceID: UUID(), workspaceName: "work", workspaceIndex: 0, sessionIndex: 0,
                                                parentID: nil),
                               closeID: closeID)
    }

    private func sessionItem(id: UUID = UUID(), snapshotID: UUID = UUID(), title: String) -> RecentClosedItem {
        RecentClosedItem(
            id: id,
            kind: .session,
            title: title,
            subtitle: "work",
            session: RecentClosedSession(
                workspaceID: UUID(),
                workspaceName: "work",
                workspaceIndex: 0,
                sessionIndex: 0,
                snapshot: SessionSnapshot(id: snapshotID, customName: title, cwd: "/tmp")
            )
        )
    }
}

private struct LegacyRecentClosedState: Decodable {
    let version: Int
    let items: [RecentClosedItem]
}
