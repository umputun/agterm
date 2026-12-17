import Foundation
import Testing
@testable import agtermCore

/// Class suite (reference type) so `init`/`deinit` create and tear down a unique
/// temp directory around each test — no shared on-disk state, no Application
/// Support pollution.
@MainActor
final class PersistenceTests {
    private let directory: URL
    private let store: PersistenceStore

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-persistence-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = PersistenceStore(directory: directory)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private var fileURL: URL { directory.appendingPathComponent("workspaces.json") }

    @Test func appStoreSnapshotCapturesTreeAndCwds() {
        let app = AppStore(persistence: store)
        let work = app.addWorkspace(name: "work")
        let session = try! #require(app.addSession(toWorkspace: work.id, cwd: "/start"))
        session.currentCwd = "/Users/user/dev/live"
        app.renameSession(session.id, to: "build")
        let other = try! #require(app.addSession(toWorkspace: work.id, cwd: "/tmp"))

        let snapshot = app.snapshot()
        #expect(snapshot.selectedSessionID == other.id)
        #expect(snapshot.workspaces.count == 1)
        let ws = try! #require(snapshot.workspaces.first)
        #expect(ws.id == work.id)
        #expect(ws.name == "work")
        #expect(ws.sessions.map(\.id) == [session.id, other.id])
        #expect(ws.sessions[0].customName == "build")
        #expect(ws.sessions[0].cwd == "/Users/user/dev/live")
        #expect(ws.sessions[1].cwd == "/tmp")
    }

    @Test func restoreRebuildsTreeNamesAndCwds() {
        let selected = UUID()
        let snapshot = Snapshot(selectedSessionID: selected, workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "work", sessions: [
                SessionSnapshot(id: selected, customName: "build", cwd: "/Users/user/dev/foo"),
                SessionSnapshot(id: UUID(), customName: nil, cwd: "/var/log"),
            ]),
            WorkspaceSnapshot(id: UUID(), name: "personal", sessions: [
                SessionSnapshot(id: UUID(), customName: nil, cwd: "/"),
            ]),
        ])

        let app = AppStore(persistence: store)
        app.restore(from: snapshot)

        #expect(app.selectedSessionID == selected)
        #expect(app.workspaces.map(\.id) == snapshot.workspaces.map(\.id))
        #expect(app.workspaces.map(\.name) == ["work", "personal"])

        let first = app.workspaces[0]
        #expect(first.sessions.map(\.id) == snapshot.workspaces[0].sessions.map(\.id))
        #expect(first.sessions[0].customName == "build")
        #expect(first.sessions[0].initialCwd == "/Users/user/dev/foo")
        #expect(first.sessions[0].displayName == "build")
        #expect(first.sessions[1].customName == nil)
        #expect(first.sessions[1].initialCwd == "/var/log")
        #expect(first.sessions[1].displayName == "log")
        #expect(app.workspaces[1].sessions[0].displayName == "/")
        // surfaces stay lazy until first display
        #expect(first.sessions[0].surface == nil)
        // only a live PWD report sets currentCwd; the persisted cwd becomes initialCwd.
        #expect(first.sessions[0].currentCwd == nil)
        #expect(first.sessions[1].currentCwd == nil)
    }

    @Test func restoreDoesNotWriteToDisk() {
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
        let snapshot = Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "work", sessions: [
                SessionSnapshot(id: UUID(), customName: nil, cwd: "/a"),
            ]),
        ])
        let app = AppStore(persistence: store)
        app.restore(from: snapshot)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }

    @Test func legacyFileWithRemovedKeysLoadsAndKeepsWorkspaces() throws {
        // removed keys from an older build must be ignored, not fail the load and wipe the tree.
        let id = UUID()
        let json = #"{ "version": 1, "statusBarHidden": true, "titleBarHidden": true, "workspaces": [ { "id": "\#(id.uuidString)", "name": "work", "sessions": [] } ] }"#
        try Data(json.utf8).write(to: fileURL)
        let loaded = store.load()
        #expect(loaded.workspaces.map(\.id) == [id])
    }

    @Test func sessionSplitStatePersistsAndRestores() {
        let app = AppStore(persistence: store)
        let work = app.addWorkspace(name: "work")
        let session = try! #require(app.addSession(toWorkspace: work.id, cwd: "/a"))
        app.toggleSplit(session.id)
        #expect(store.load().workspaces[0].sessions[0].isSplit == true)

        let restored = AppStore(persistence: store)
        restored.restore(from: store.load())
        #expect(restored.workspaces[0].sessions[0].isSplit == true)
    }

    @Test func malformedSidebarModeDropsToNilKeepingTree() throws {
        // an invalid sidebarMode (an unknown raw value from a newer build, a wrong JSON type) must drop
        // to nil lossily, never fail the whole Snapshot decode and wipe the tree on the next save.
        let ws = UUID()
        let session = UUID()
        let tree = #""selectedSessionID": "\#(session.uuidString)", "workspaces": "# +
            #"[ { "id": "\#(ws.uuidString)", "name": "work", "sessions": [ { "id": "\#(session.uuidString)", "cwd": "/a" } ] } ]"#
        for bad in [#""sidebarMode": "hologram""#, #""sidebarMode": 42"#] {
            try Data(#"{ "version": 1, \#(bad), \#(tree) }"#.utf8).write(to: fileURL)
            let loaded = store.load()
            #expect(loaded.workspaces.map(\.id) == [ws])
            #expect(loaded.selectedSessionID == session)
            #expect(loaded.sidebarMode == nil)
        }
    }

    @Test func malformedOptionalScalarsDropToNilKeepingTree() throws {
        let ws = UUID()
        let session = UUID()
        let tree = #""workspaces": "# +
            #"[ { "id": "\#(ws.uuidString)", "name": "work", "sessions": [ { "id": "\#(session.uuidString)", "cwd": "/a" } ] } ]"#
        // each bad value pairs with the field it must have nilled: a guard that recovered to a wrong
        // non-nil default would keep the tree alive and pass a tree-only assertion.
        let cases: [(bad: String, nilled: (Snapshot) -> Bool)] = [
            (#""selectedSessionID": "not-a-uuid""#, { $0.selectedSessionID == nil }),
            (#""sidebarWidth": "wide""#, { $0.sidebarWidth == nil }),
            (#""sidebarVisible": "yes""#, { $0.sidebarVisible == nil }),
            (#""focusedWorkspaceID": "not-a-uuid""#, { $0.focusedWorkspaceIDs == nil && $0.focusEnabled == nil }),
            (#""focusEnabled": 42"#, { $0.focusEnabled == nil }),
            (#""sidebarPanel": { "page": { "url": "ftp://x" }, "height": 120 }"#, { $0.sidebarPanel == nil }),
        ]
        for (bad, nilled) in cases {
            try Data(#"{ "version": 1, \#(bad), \#(tree) }"#.utf8).write(to: fileURL)
            let loaded = store.load()
            #expect(loaded.workspaces.map(\.id) == [ws], "\(bad) wiped the tree")
            #expect(loaded.workspaces.first?.sessions.map(\.id) == [session], "\(bad) wiped the sessions")
            #expect(nilled(loaded), "\(bad) did not drop its field to nil")
        }
    }

    @Test func malformedSessionAndWorkspaceOptionalsDropToNilKeepingTree() throws {
        let ws = UUID()
        let session = UUID()
        for bad in [#""fontSize": "12""#, #""isSplit": 1"#, #""splitRatio": "half""#, #""flagged": "true""#,
                    #""foregroundCommand": "vim""#, #""commandWait": "no""#, #""customName": 7"#,
                    #""restoreCommand": []"#, #""splitCwd": 3"#, #""splitForegroundCommand": "vim""#,
                    #""initialCommand": ["vim"]"#, #""splitRestoreCommand": 0"#,
                    #""backgroundWatermark": "none""#] {
            let tree = #""workspaces": [ { "id": "\#(ws.uuidString)", "name": "work", "sessions": "# +
                #"[ { "id": "\#(session.uuidString)", "cwd": "/a", \#(bad) } ] } ]"#
            try Data(#"{ "version": 1, \#(tree) }"#.utf8).write(to: fileURL)
            let loaded = store.load()
            #expect(loaded.workspaces.first?.sessions.map(\.id) == [session], "\(bad) wiped the tree")
        }
        let tree = #""workspaces": [ { "id": "\#(ws.uuidString)", "name": "work", "collapsed": "yes", "# +
            #""sessions": [ { "id": "\#(session.uuidString)", "cwd": "/a" } ] } ]"#
        try Data(#"{ "version": 1, \#(tree) }"#.utf8).write(to: fileURL)
        let loaded = store.load()
        #expect(loaded.workspaces.map(\.id) == [ws])
        #expect(loaded.workspaces.first?.collapsed == nil)
    }

    @Test func loadCorruptFileReturnsDefault() throws {
        try Data("{ not valid json ]".utf8).write(to: fileURL)
        let loaded = store.load()
        #expect(loaded == Snapshot())
    }

    private func blockWrites(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data().write(to: url.appendingPathComponent("occupied"))
    }

    @Test func aFailedSnapshotSaveShowsInTheTreeUntilASaveLands() throws {
        let app = AppStore(persistence: store)
        #expect(app.controlTree(paneForeground: { _ in nil }).snapshotUnsaved == nil)
        try blockWrites(to: fileURL)

        #expect(!app.saveChecked())
        let failed = app.controlTree(paneForeground: { _ in nil })
        #expect(failed.snapshotUnsaved == true)
        #expect(failed.indexUnsaved == nil)

        try FileManager.default.removeItem(at: fileURL)
        #expect(app.saveChecked())
        #expect(app.controlTree(paneForeground: { _ in nil }).snapshotUnsaved == nil)
    }
}
