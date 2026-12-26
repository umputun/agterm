import Foundation
import Testing
@testable import agtermCore

@MainActor
final class WindowLibraryRecentClosedTests {
    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-recent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: directory.path)
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func anAttachedUndoWhoseReplyArrivesLateStillUndoesInTheOrderTheTerminatesWereAskedFor() throws {
        let library = WindowLibrary(directory: directory)
        let window = try #require(library.activeWindowID)
        let asked = Date()
        let first = AttachedUndo(host: "buildbox", undoID: "a", sessions: ["s1"], initiated: asked)
        let second = AttachedUndo(host: "buildbox", undoID: "b", sessions: ["s2"], initiated: asked.addingTimeInterval(1))
        let third = AttachedUndo(host: "buildbox", undoID: "c", sessions: ["s3"], initiated: asked.addingTimeInterval(2))

        library.noteAttachedUndo(second, window: window, grace: 60)
        library.noteAttachedUndo(third, window: window, grace: 60)
        library.noteAttachedUndo(first, window: window, grace: 60)

        #expect(library.attachedUndos[window]?.last == third)
        #expect(library.takeAttachedUndo(window: window) == third)
        #expect(library.takeAttachedUndo(window: window) == second)
        #expect(library.takeAttachedUndo(window: window) == first)
        #expect(library.attachedUndos[window] == nil)
    }

    @Test func theReviewOfAnAttachedRowEndsWithTheTimeToUndoItsClose() async throws {
        let library = WindowLibrary(directory: directory)
        let store = try #require(library.activeStore), window = try #require(library.activeWindowID)
        let row = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "w").id, cwd: "/w", remoteHost: "box"))
        let origin = RemoteBinding.Origin(host: "box", endpoint: ControlZmxEndpoint(executable: "/zmx", socketDirectory: "/run"), sessionName: "s")
        store.bindRemote(RemoteBinding(remoteSessionID: "origin", daemonsByLocalPane: [row.paneIdentity: ZmxSupport.daemonName(for: UUID())],
                                       presentationVersion: 1, origin: origin), forSession: row.id)
        let source = ReviewSource(review: Review(title: "plan", path: "/tmp/plan.txt", kind: .document), text: "one\n",
                                  content: .document("one\n", blocks: false))
        let id = try store.openReview(source, in: row.id, pane: .left).get()
        let holds = library.keepAttachedReviews(of: row, in: store)
        #expect(store.closeExactly([row.id]) == [row.id])
        #expect(ReviewRegistry.shared.entry(id) != nil)

        library.noteAttachedUndo(AttachedUndo(host: "box", undoID: "u", sessions: ["origin"], initiated: Date(), reviewHolds: holds), window: window, grace: 0)
        for _ in 0..<1000 where ReviewRegistry.shared.entry(id) != nil { try await Task.sleep(for: .milliseconds(1)) }
        #expect(ReviewRegistry.shared.answer(id)?.outcome == .cancelled)
    }

    @Test func aLoneCompanionOfAClosedParentReopensTheParentFirst() throws {
        let library = WindowLibrary(directory: directory)
        let store = try #require(library.activeStore)
        let workspace = store.addWorkspace(name: "project")
        let parent = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/project"))
        let companion = try store.addCompanion(to: parent.id).get()
        store.closeSession(companion.id)
        store.closeSession(parent.id)
        let companionEntry = try #require(library.recentClosedItems.first { $0.session?.snapshot.id == companion.id })

        #expect(library.reopenRecentClosedOutcome(companionEntry.id)?.complete == true)

        #expect(store.workspaces.first { $0.id == workspace.id }?.sessions.map(\.id) == [parent.id, companion.id])
        #expect(library.recentClosedItems.isEmpty)
    }

    @Test func aClosedGroupWhoseRootRecordIsUnreadableReopensTheRootAsAPageWithItsCompanions() throws {
        let library = WindowLibrary(directory: directory)
        let store = try #require(library.activeStore)
        let workspace = store.addWorkspace(name: "project")
        let root = try addPageRow(to: store, workspace: workspace.id, overlay: HtmlOverlay(source: .file(path: "/tmp/root.html", grantRoot: nil)))
        let terminal = try store.addCompanion(to: root.id).get()
        let url = try #require(URL(string: "https://example.com"))
        let nested = try store.addPageCompanion(to: root.id, overlay: HtmlOverlay(source: .url(url))).get()
        store.closeSession(root.id)
        try breakRecentPage(of: root.id, in: library)
        let entry = try #require(library.recentClosedItems.first)

        #expect(library.reopenRecentClosedOutcome(entry.id)?.complete == true)

        #expect(store.workspaces.first { $0.id == workspace.id }?.sessions.map(\.id) == [root.id, terminal.id, nested.id])
        let reopened = try #require(store.session(withID: root.id))
        #expect(reopened.content == .page)
        #expect(reopened.htmlOverlay?.source == .unreadable(reason: PageSnapshot.unreadableReason))
        #expect(reopened.htmlOverlay?.loadState == .failed)
        #expect(store.session(withID: terminal.id)?.paneIdentity == terminal.paneIdentity)
        #expect(store.session(withID: nested.id)?.htmlOverlay?.source == .url(url))
        #expect(PaneIdentityInventory.identities(in: store.workspaces.flatMap(\.sessions)).contains(terminal.paneIdentity))
        #expect(store.snapshot().workspaces.first { $0.id == workspace.id }?.sessions.first?.paneIdentity == nil)
    }

    private func breakRecentPage(of id: UUID, in library: WindowLibrary) throws {
        let file = directory.appendingPathComponent("recent-closed.json")
        var broken = 0
        func rewrite(_ value: Any) -> Any {
            if var object = value as? [String: Any] {
                if object["id"] as? String == id.uuidString, object["page"] != nil {
                    object["page"] = ["url": "ftp://example.com"]
                    broken += 1
                }
                return object.mapValues(rewrite)
            }
            if let array = value as? [Any] { return array.map(rewrite) }
            return value
        }
        let json = rewrite(try JSONSerialization.jsonObject(with: Data(contentsOf: file)))
        try JSONSerialization.data(withJSONObject: json).write(to: file)
        #expect(broken == 1)
        library.refreshRecentClosedItems()
    }
}

@MainActor
final class WindowLibraryRecentClosedWindowTests {
    private let directory: URL
    private let library: WindowLibrary
    private let first: AppStore
    private let firstID: UUID
    private let second: AppStore
    private let secondID: UUID

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-recent-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        library = WindowLibrary(directory: directory)
        first = try #require(library.activeStore)
        firstID = try #require(library.activeWindowID)
        secondID = library.newWindow().id
        second = try #require(library.store(for: secondID))
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private func writeIndex(_ index: WindowsIndex) throws {
        try JSONEncoder().encode(index).write(to: directory.appendingPathComponent("windows.json"))
    }

    private func writeWindowFile(_ id: UUID, _ snapshot: Snapshot) throws {
        let store = PersistenceStore(directory: directory.appendingPathComponent("windows"), fileName: "\(id.uuidString).json")
        try store.save(snapshot)
    }

    /// A workspace entry whose members are spread over two windows, the shape an older build could save:
    /// A holds x, B holds y, z survives only in the snapshot. `shell` gives A the entry's own workspace id
    /// so the merge takes its existing-shell arm rather than rebuilding.
    private struct SplitWorkspaceSeed {
        let a: UUID, b: UUID
        let item: RecentClosedItem
        let x: UUID, y: UUID, z: UUID
    }

    private func seedSplitWorkspace(shell: Bool) throws -> SplitWorkspaceSeed {
        let windowA = UUID(), windowB = UUID(), workspaceID = UUID()
        let x = SessionSnapshot(id: UUID(), customName: "x", cwd: "/x")
        let y = SessionSnapshot(id: UUID(), customName: "y", cwd: "/y")
        let z = SessionSnapshot(id: UUID(), customName: "z", cwd: "/z")
        try writeWindowFile(windowA, Snapshot(workspaces: [
            WorkspaceSnapshot(id: shell ? workspaceID : UUID(), name: "A", sessions: [x]),
        ]))
        try writeWindowFile(windowB, Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "B", sessions: [y]),
        ]))
        try writeIndex(WindowsIndex(frontmost: windowA, windows: [
            WindowEntry(id: windowA, name: "a", isOpen: true),
            WindowEntry(id: windowB, name: "b", isOpen: true),
        ]))
        let item = RecentClosedItem(
            kind: .workspace, title: "original", subtitle: nil,
            workspace: RecentClosedWorkspace(
                snapshot: WorkspaceSnapshot(id: workspaceID, name: "original", sessions: [x, y, z]),
                selectedSessionID: z.id))
        RecentClosedStore(directory: directory).record(item)
        return SplitWorkspaceSeed(a: windowA, b: windowB, item: item, x: x.id, y: y.id, z: z.id)
    }

    @Test(arguments: [false, true], [false, true])
    func reopeningASplitWorkspaceRebuildsOnlyTheMemberNobodyHolds(shell: Bool, externalPending: Bool) throws {
        let seed = try seedSplitWorkspace(shell: shell)
        let library = WindowLibrary(directory: directory)
        let a = try! #require(library.store(for: seed.a))
        let b = try! #require(library.store(for: seed.b))
        let originalX = try! #require(a.session(withID: seed.x))
        let originalY = try! #require(b.session(withID: seed.y))
        if externalPending { #expect(b.softCloseSession(seed.y, grace: 60)) }

        #expect(library.reopenRecentClosedReportingWindow(seed.item.id, into: a) == seed.a)

        #expect(a.session(withID: seed.x) === originalX)
        #expect(a.session(withID: seed.y) == nil, "y belongs to the other window")
        #expect(a.session(withID: seed.z) != nil, "z exists only in the snapshot and must come back")
        #expect(library.recentClosedItems.contains { $0.id == seed.item.id } == false)
        if externalPending { #expect(b.undoPendingClose()) }
        #expect(b.session(withID: seed.y) === originalY)
        for id in [seed.x, seed.y, seed.z] {
            #expect(library.allOpenSessions().filter { $0.id == id }.count == 1, "\(id) must exist once")
        }
    }

    @Test func reopeningRecentDuringGraceRestoresPendingSessionWithoutRebuildingSnapshot() {
        let library = WindowLibrary(directory: directory)
        let store = try! #require(library.activeStore)
        let workspace = store.workspaces[0]
        let session = try! #require(store.addSession(toWorkspace: workspace.id, cwd: "/grace", name: "grace"))
        let surface = SpySurface()
        session.surface = surface

        #expect(store.softCloseSession(session.id, grace: 60))
        let recent = try! #require(library.recentClosedItems.first)
        #expect(library.reopenRecentClosed(recent.id))

        let restored = try! #require(store.session(withID: session.id))
        #expect(restored === session)
        #expect(surface.teardownCount == 0)
        #expect(library.recentClosedItems.isEmpty)
    }
}
