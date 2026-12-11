import Foundation
import Testing
@testable import agtermCore

@MainActor
struct ZmxLifecycleTests {
    @Test func listParserRejectsPartialOutputInsteadOfReapingFromIt() {
        #expect((try? ZmxListParser.parse("")) == [])
        #expect(throws: ZmxListParser.ParseError.self) {
            try ZmxListParser.parse("pid=10\tclients=0\n")
        }
        #expect(throws: ZmxListParser.ParseError.self) {
            try ZmxListParser.parse("name=agterm-a\tclients=wat\n")
        }
        #expect(throws: ZmxListParser.ParseError.self) {
            try ZmxListParser.parse("name=agterm-a\tpid=wat\tclients=0\n")
        }
    }

    @Test func reapPolicyUsesCompleteLiveInventoryAndZeroClientAppNamesOnly() {
        let known = ZmxSupport.daemonName(for: UUID())
        let orphan = ZmxSupport.daemonName(for: UUID())
        let sessions = [
            ZmxSessionRecord(name: known, clients: 0),
            ZmxSessionRecord(name: orphan, clients: 0),
            ZmxSessionRecord(name: ZmxSupport.daemonName(for: UUID()), clients: 1),
            ZmxSessionRecord(name: "other", clients: 0),
            ZmxSessionRecord(name: ZmxSupport.daemonName(for: UUID()), clients: nil),
        ]

        #expect(ZmxReapPolicy.namesToKill(sessions: sessions, requestedMode: .live,
                                          knownNames: [known]) == [orphan])
        #expect(ZmxReapPolicy.namesToKill(sessions: sessions, requestedMode: .live, knownNames: nil) == nil)
        #expect(ZmxReapPolicy.namesToKill(sessions: sessions, requestedMode: .none,
                                          knownNames: nil) == [known, orphan])
    }

    /// pins the reap against a user's own zmx session: `ZMX_DIR` is exported into every wrapped pane, so
    /// `zmx new agterm-notes` typed in one lands in the namespace the reaper sweeps
    @Test func reapRefusesEveryNameOutsideTheGeneratedDaemonShape() {
        let ours = ZmxSupport.daemonName(for: UUID())
        let sessions = [
            ZmxSessionRecord(name: ours, clients: 0),
            ZmxSessionRecord(name: "agterm-notes", clients: 0),
            ZmxSessionRecord(name: ZmxSupport.namePrefix, clients: 0),
            ZmxSessionRecord(name: ZmxSupport.namePrefix + String(repeating: "a", count: 31), clients: 0),
            ZmxSessionRecord(name: ZmxSupport.namePrefix + String(repeating: "a", count: 33), clients: 0),
            ZmxSessionRecord(name: ZmxSupport.namePrefix + String(repeating: "A", count: 32), clients: 0),
            ZmxSessionRecord(name: ours + "-2", clients: 0),
        ]

        #expect(ZmxReapPolicy.namesToKill(sessions: sessions, requestedMode: .live, knownNames: []) == [ours])
        #expect(ZmxReapPolicy.namesToKill(sessions: sessions, requestedMode: .rerun,
                                          knownNames: nil) == [ours])
        #expect(ZmxReapPolicy.namesToKill(sessions: sessions, requestedMode: .none, knownNames: nil) == [ours])
    }

    @Test func remoteSessionCloseFinalizesNothingWhileALocalOneStillDoes() throws {
        var finalized: [[UUID]] = []
        let store = AppStore(persistence: temporaryPersistence(),
                             paneFinalizer: { finalized.append($0) })
        let workspace = store.addWorkspace(name: "work")
        let local = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/local"))
        let remote = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/remote",
                                                   remoteHost: "buildbox"))
        remote.hasSplit = true
        remote.splitPaneIdentity = UUID()

        store.closeSession(remote.id)
        #expect(finalized.isEmpty, "its daemons live on buildbox; this finalizer only kills local ones")

        store.closeSession(local.id)
        #expect(finalized.flatMap { $0 } == [local.paneIdentity])
    }

    @Test func undoKeepsPanesAndGraceFinalizationKillsThem() throws {
        var finalized: [[UUID]] = []
        let store = AppStore(persistence: temporaryPersistence(),
                             paneFinalizer: { finalized.append($0) })
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/repo"))
        let split = UUID()
        session.hasSplit = true
        session.splitPaneIdentity = split

        #expect(store.softCloseSession(session.id, grace: 60))
        #expect(finalized.isEmpty)
        #expect(store.undoPendingClose())
        #expect(finalized.isEmpty)

        #expect(store.softCloseSession(session.id, grace: 60))
        store.finalizePendingClose(try #require(store.pendingCloseSummary?.id))
        #expect(finalized == [[session.paneIdentity, split]])
    }

    @Test func splitCloseFinalizesOnlySplitWhilePromotionMovesSurvivorIdentity() throws {
        var finalized: [[UUID]] = []
        let store = AppStore(persistence: temporaryPersistence(),
                             paneFinalizer: { finalized.append($0) })
        let workspace = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/repo"))
        let split = UUID()
        session.hasSplit = true
        session.isSplit = true
        session.splitPaneIdentity = split

        store.closeSplit(session.id)
        #expect(finalized == [[split]])
        #expect(session.paneIdentity != split)

        finalized.removeAll()
        let promoted = UUID()
        session.surface = SpySurface()
        session.splitSurface = SpySurface()
        session.hasSplit = true
        session.isSplit = true
        session.splitPaneIdentity = promoted
        store.closePrimaryPane(session.id)
        #expect(finalized.isEmpty)
        #expect(session.paneIdentity == promoted)
        #expect(session.splitPaneIdentity == nil)
    }

    @Test func windowDeleteFinalizesOpenAndClosedWindowsWhileCloseAloneKeepsPanes() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        var finalized: [[UUID]] = []
        let library = WindowLibrary(directory: directory, paneFinalizer: { finalized.append($0) })
        let openExtra = library.newWindow(name: "open")
        let openSession = try #require(library.store(for: openExtra.id)?.workspaces.first?.sessions.first)
        library.removeWindow(openExtra.id)
        #expect(finalized == [[openSession.paneIdentity]])

        let closedExtra = library.newWindow(name: "closed")
        let closedSession = try #require(library.store(for: closedExtra.id)?.workspaces.first?.sessions.first)
        let closedIdentities = [closedSession.paneIdentity]

        library.closeWindow(closedExtra.id)
        #expect(finalized == [[openSession.paneIdentity]])
        library.removeWindow(closedExtra.id)
        #expect(finalized == [[openSession.paneIdentity], closedIdentities])
    }

    @Test func launchInventoryUpgradesLegacyPaneIdentitiesBeforeStoreRestore() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let windowID = UUID()
        try writeIndex(WindowsIndex(windows: [WindowEntry(id: windowID, name: "window 1", isOpen: true)]),
                       directory: directory)
        try writeWindow(Snapshot(workspaces: [WorkspaceSnapshot(
            id: UUID(), name: "work", sessions: [
                SessionSnapshot(id: UUID(), customName: nil, cwd: "/repo", isSplit: false, hasSplit: true),
            ])]), id: windowID, directory: directory)
        var inventories: [Set<UUID>?] = []

        let library = WindowLibrary(directory: directory, paneFinalizer: nil,
                                    launchInventorySink: { inventories.append($0) })
        let restored = try #require(library.store(for: windowID)?.workspaces.first?.sessions.first)
        let disk = try PersistenceStore(
            directory: directory.appendingPathComponent("windows"),
            fileName: "\(windowID.uuidString).json").loadChecked()
        let persisted = try #require(disk.workspaces.first?.sessions.first)

        #expect(inventories == [Set([restored.paneIdentity, try #require(restored.splitPaneIdentity)])])
        #expect(persisted.paneIdentity == restored.paneIdentity)
        #expect(persisted.splitPaneIdentity == restored.splitPaneIdentity)
    }

    @Test func corruptClosedWindowMakesLaunchInventoryIncomplete() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let open = UUID(), closed = UUID()
        try writeIndex(WindowsIndex(windows: [
            WindowEntry(id: open, name: "open", isOpen: true),
            WindowEntry(id: closed, name: "closed", isOpen: false),
        ]), directory: directory)
        try writeWindow(Snapshot(workspaces: [WorkspaceSnapshot(
            id: UUID(), name: "work", sessions: [SessionSnapshot(id: UUID(), customName: nil, cwd: "/repo")])]),
                        id: open, directory: directory)
        let closedURL = directory.appendingPathComponent("windows/\(closed.uuidString).json")
        try Data("{".utf8).write(to: closedURL)
        var inventories: [Set<UUID>?] = []

        _ = WindowLibrary(directory: directory, paneFinalizer: nil,
                          launchInventorySink: { inventories.append($0) })
        #expect(inventories.count == 1)
        #expect(inventories[0] == nil)
    }

    @Test func launchInventoryClaimsWindowFilesMissingFromAStaleIndex() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let indexed = UUID(), stray = UUID()
        let indexedPane = UUID(), strayPane = UUID()
        try writeIndex(WindowsIndex(windows: [WindowEntry(id: indexed, name: "indexed", isOpen: true)]),
                       directory: directory)
        try writeWindow(paneSnapshot(indexedPane), id: indexed, directory: directory)
        try writeWindow(paneSnapshot(strayPane), id: stray, directory: directory)
        var inventories: [Set<UUID>?] = []

        let library = WindowLibrary(directory: directory, paneFinalizer: nil,
                                    launchInventorySink: { inventories.append($0) })

        #expect(inventories == [Set([indexedPane, strayPane])])
        #expect(library.windows.map(\.id) == [indexed])
        #expect(library.store(for: stray) == nil)
    }

    @Test func unsavableStrayIdentityUpgradeMakesLaunchInventoryIncomplete() throws {
        let directory = temporaryDirectory()
        let windowsDirectory = directory.appendingPathComponent("windows")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                                   ofItemAtPath: windowsDirectory.path)
            try? FileManager.default.removeItem(at: directory)
        }
        let indexed = UUID(), stray = UUID()
        try writeIndex(WindowsIndex(windows: [WindowEntry(id: indexed, name: "indexed", isOpen: true)]),
                       directory: directory)
        try writeWindow(paneSnapshot(UUID()), id: indexed, directory: directory)
        try writeWindow(Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [
            SessionSnapshot(id: UUID(), customName: nil, cwd: "/repo"),
        ])]), id: stray, directory: directory)
        // read-only directory: `save(_:)` writes atomically through a sibling temp file, so the minted
        // identity cannot persist and an unpersisted claim must not be trusted by the reap
        try FileManager.default.setAttributes([.posixPermissions: 0o500],
                                              ofItemAtPath: windowsDirectory.path)
        var inventories: [Set<UUID>?] = []

        _ = WindowLibrary(directory: directory, paneFinalizer: nil,
                          launchInventorySink: { inventories.append($0) })

        #expect(inventories == [nil])
    }

    @Test func theIdentityUpgradeCountsASavedScratch() {
        let pane = UUID()
        let scratch = UUID()
        var snapshot = Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [
            SessionSnapshot(id: UUID(), paneIdentity: pane, customName: nil, cwd: "/repo", scratchPaneIdentity: scratch),
        ])])

        let upgrade = PaneIdentityInventory.upgrade(&snapshot)

        #expect(!upgrade.changed)
        #expect(upgrade.identities == [pane, scratch])
    }

    private func paneSnapshot(_ pane: UUID) -> Snapshot {
        Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [
            SessionSnapshot(id: UUID(), paneIdentity: pane, customName: nil, cwd: "/repo"),
        ])])
    }

    private func temporaryDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-zmx-lifecycle-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func temporaryPersistence() -> PersistenceStore {
        PersistenceStore(directory: temporaryDirectory())
    }

    private func writeIndex(_ index: WindowsIndex, directory: URL) throws {
        try JSONEncoder().encode(index).write(to: directory.appendingPathComponent("windows.json"))
    }

    private func writeWindow(_ snapshot: Snapshot, id: UUID, directory: URL) throws {
        try PersistenceStore(directory: directory.appendingPathComponent("windows"),
                             fileName: "\(id.uuidString).json").save(snapshot)
    }
}
