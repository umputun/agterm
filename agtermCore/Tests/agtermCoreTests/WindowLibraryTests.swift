import Foundation
import Observation
import Testing
@testable import agtermCore

/// Class suite (reference type) so `init`/`deinit` create and tear down a unique temp state
/// directory around each test — no shared on-disk state, no Application Support pollution.
/// `WindowLibrary` is `@MainActor`, so the suite is too.
@MainActor
final class WindowLibraryTests {
    @Test(arguments: [false, true])
    func droppingAWindowCancelsAllItsSessionAsks(remove: Bool) throws {
        let library = WindowLibrary(directory: directory)
        let remainingID = try #require(library.activeWindowID)
        let remainingSession = try #require(library.activeStore?.activeSession)
        let closing = library.newWindow(name: "closing")
        let store = try #require(library.store(for: closing.id))
        let workspace = store.addWorkspace(name: "second workspace")
        _ = store.addSession(toWorkspace: workspace.id, cwd: "/tmp")
        let sessions = store.workspaces.flatMap(\.sessions) + [remainingSession]
        let registry = AskRegistry.shared
        let asks = sessions.map { session in
            let ask = PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
            let windowID = session === remainingSession ? remainingID : closing.id
            #expect(session.openAsk(ask))
            #expect(registry.register(id: ask.id, owner: .session(session.id, window: windowID)))
            return ask
        }
        defer { for (session, ask) in zip(sessions, asks) { session.cancelAsk(id: ask.id) } }

        if remove { library.removeWindow(closing.id) } else { library.closeWindow(closing.id) }

        #expect(library.store(for: closing.id) == nil)
        for (session, ask) in zip(sessions.dropLast(), asks.dropLast()) {
            #expect(session.askPending == nil)
            #expect(registry.owner(for: ask.id) == nil)
            #expect(registry.result(for: ask.id)?.result == ControlAskResult(result: .cancelled))
            #expect(registry.result(for: ask.id)?.windowID == closing.id)
        }
        #expect(remainingSession.askPending == asks.last)
        #expect(library.store(for: remainingID) != nil)
    }

    private let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-windows-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    private var indexURL: URL { directory.appendingPathComponent("windows.json") }
    private var legacyURL: URL { directory.appendingPathComponent("workspaces.json") }
    private func windowFileURL(_ id: UUID) -> URL {
        directory.appendingPathComponent("windows").appendingPathComponent("\(id.uuidString).json")
    }

    private func writeIndex(_ index: WindowsIndex) throws {
        let data = try JSONEncoder().encode(index)
        try data.write(to: indexURL)
    }

    private func writeWindowFile(_ id: UUID, _ snapshot: Snapshot) throws {
        let store = PersistenceStore(directory: directory.appendingPathComponent("windows"), fileName: "\(id.uuidString).json")
        try store.save(snapshot)
    }

    // MARK: - Open-set / frontmost / close

    @Test func closeWindowIsNoOpWhileTerminating() {
        let library = WindowLibrary(directory: directory)
        let extra = library.newWindow(name: "extra")
        library.isTerminating = true
        // during quit the open-set must survive for the next launch's reopen-all.
        library.closeWindow(extra.id)
        #expect(library.isOpen(extra.id))
    }

    // #1397: a window reopened mid-run started its sessions' creation commands in place of their pins
    @Test func aWindowReopenedMidRunArmsItsPinsAsALaunchDoes() throws {
        let id = UUID()
        let sessionID = UUID()
        let session = SessionSnapshot(id: sessionID, customName: nil, cwd: "/a",
                                      restoreCommand: "claude --resume abc")
        try writeWindowFile(id, Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [session])]))
        try writeIndex(WindowsIndex(frontmost: id, windows: [WindowEntry(id: id, name: "work", isOpen: true)]))

        let library = WindowLibrary(directory: directory)
        let bootstrapped = try #require(library.store(for: id)?.session(withID: sessionID))
        #expect(bootstrapped.pendingRestoreCommand == "claude --resume abc")

        library.closeWindow(id)
        let reloaded = try #require(library.loadStore(for: id)?.session(withID: sessionID))
        #expect(reloaded.pendingRestoreCommand == "claude --resume abc")
        #expect(reloaded.restoreCommand == "claude --resume abc")
    }

    @Test func allClosedExitPinsFrontmostSoRelaunchReopensTheExitWindow() throws {
        // closing the LAST open window persists an index with no open entries, so the next launch takes
        // reopen's never-windowless fallback — without the pin it opens windows.first (the OLDEST library
        // entry), silently dropping the exit window's captured-command replay whenever the two differ.
        let oldest = UUID(uuidString: "0A11AAAA-0000-0000-0000-000000000011")!
        let exitWindow = UUID(uuidString: "7B33CCCC-0000-0000-0000-000000000013")!
        let sessionID = UUID()
        let workspaceID = UUID()
        try writeWindowFile(oldest, Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "old", sessions: [])]))
        try writeWindowFile(exitWindow, Snapshot(workspaces: [WorkspaceSnapshot(
            id: workspaceID, name: "work",
            sessions: [SessionSnapshot(id: sessionID, customName: nil, cwd: "/a")])]))
        try writeIndex(WindowsIndex(frontmost: exitWindow, windows: [
            WindowEntry(id: oldest, name: "old", isOpen: false),
            WindowEntry(id: exitWindow, name: "work", isOpen: true),
        ]))

        let library = WindowLibrary(directory: directory)
        library.closeWindow(exitWindow)
        #expect(library.frontmostWindowID == exitWindow)
        // stand in for the app target's `willClose`, which captures the live argv on the app-exit close;
        // agtermCore has no surfaces to read one from.
        try writeWindowFile(exitWindow, Snapshot(workspaces: [WorkspaceSnapshot(
            id: workspaceID, name: "work",
            sessions: [SessionSnapshot(id: sessionID, customName: nil, cwd: "/a",
                                       foregroundCommand: ["tee", "/tmp/m"])])]))

        let relaunched = WindowLibrary(directory: directory)
        #expect(relaunched.openIDs() == [exitWindow])
        let session = relaunched.store(for: exitWindow)?.session(withID: sessionID)
        #expect(session?.pendingForegroundCommand == ["tee", "/tmp/m"])
    }

    @Test func launchRestoreArmsTheCaptureInMemoryButStripsItFromDisk() throws {
        // the surface factory consumes the capture in memory only, so without stripping the file here the
        // argv outlives its one replay and a crash before the next structural save runs it a SECOND time on
        // the following launch. The armed copy lives in the transient slots, and the persisted fields go
        // nil, so no save landing before the surfaces spawn can write it back.
        let id = UUID()
        let sessionID = UUID()
        let session = SessionSnapshot(id: sessionID, customName: nil, cwd: "/a", isSplit: true,
                                      foregroundCommand: ["tee", "/tmp/m"],
                                      splitForegroundCommand: ["tail", "-f", "/var/log/x"])
        try writeWindowFile(id, Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "work", sessions: [session]),
            WorkspaceSnapshot(id: UUID(), name: "", sessions: [], root: true),
        ]))
        try writeIndex(WindowsIndex(frontmost: id, windows: [WindowEntry(id: id, name: "work", isOpen: true)]))

        let library = WindowLibrary(directory: directory)
        let armed = try #require(library.store(for: id)?.session(withID: sessionID))
        #expect(armed.pendingForegroundCommand == ["tee", "/tmp/m"])
        #expect(armed.pendingSplitForegroundCommand == ["tail", "-f", "/var/log/x"])
        #expect(armed.foregroundCommand == nil)
        #expect(armed.splitForegroundCommand == nil)
        let file = PersistenceStore(directory: directory.appendingPathComponent("windows"), fileName: "\(id.uuidString).json")
        #expect(file.load().workspaces[0].sessions[0].foregroundCommand == nil)
        // a save between arming and consumption must not resurrect the argv on disk
        try #require(library.store(for: id)).save()

        let persisted = file.load()
        #expect(persisted.workspaces[0].sessions[0].foregroundCommand == nil)
        #expect(persisted.workspaces[0].sessions[0].splitForegroundCommand == nil)
        // the rest of the snapshot must survive the rewrite
        #expect(persisted.workspaces[0].sessions[0].cwd == "/a")
        #expect(persisted.workspaces[0].name == "work")
    }

    @Test func aFailedStripDisarmsBothPanesInsteadOfLeavingAReplayItCouldNotRecord() throws {
        // the other half of the launch branch: when the rewrite fails the capture must not fire at all,
        // because nothing would record that it had and it would run again on every later launch. Both
        // panes, since disarming only the main one leaves the split replaying forever.
        let id = UUID()
        let sessionID = UUID()
        let session = SessionSnapshot(id: sessionID, customName: nil, cwd: "/a", isSplit: true,
                                      foregroundCommand: ["tee", "/tmp/m"],
                                      splitForegroundCommand: ["tail", "-f", "/var/log/x"],
                                      restoreCommand: "claude --resume abc")
        try writeWindowFile(id, Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work", sessions: [session])]))
        try writeIndex(WindowsIndex(frontmost: id, windows: [WindowEntry(id: id, name: "work", isOpen: true)]))

        let windowsDir = directory.appendingPathComponent("windows")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: windowsDir.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: windowsDir.path) }

        let library = WindowLibrary(directory: directory)
        let armed = try #require(library.store(for: id)?.session(withID: sessionID))
        #expect(armed.pendingForegroundCommand == nil)
        #expect(armed.pendingSplitForegroundCommand == nil)
        // the sticky override is not one-shot, so a failed strip must leave it armed
        #expect(armed.pendingRestoreCommand == "claude --resume abc")
    }

    @Test func midProcessReloadScrubsCapturedCommandsFromDisk() throws {
        // the launch-only gate drops a captured foreground command from the LIVE sessions, but the
        // snapshot on disk still carries it — without a write-back, a force-quit after the reopen
        // replays the stale command on the next launch, after the user last saw a plain shell.
        let anchor = UUID()
        let id = UUID()
        let sessionID = UUID()
        let session = SessionSnapshot(id: sessionID, customName: nil, cwd: "/a",
                                      foregroundCommand: ["tee", "/tmp/m"],
                                      splitForegroundCommand: ["tail", "-f", "/var/log/x"])
        try writeWindowFile(anchor, Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "open", sessions: [])]))
        try writeWindowFile(id, Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "work", sessions: [session]),
            WorkspaceSnapshot(id: UUID(), name: "", sessions: [], root: true),
        ]))
        // the anchor stays open so the bootstrap fallback doesn't open the target window itself —
        // loading the target below is then a genuine mid-run reopen, not a launch restore.
        try writeIndex(WindowsIndex(frontmost: anchor, windows: [
            WindowEntry(id: anchor, name: "open", isOpen: true),
            WindowEntry(id: id, name: "work", isOpen: false),
        ]))

        let library = WindowLibrary(directory: directory)
        let reloaded = try #require(library.loadStore(for: id)?.session(withID: sessionID))
        #expect(reloaded.pendingForegroundCommand == nil)

        let persisted = PersistenceStore(directory: directory.appendingPathComponent("windows"),
                                         fileName: "\(id.uuidString).json").load()
        #expect(persisted.workspaces[0].sessions[0].foregroundCommand == nil)
        #expect(persisted.workspaces[0].sessions[0].splitForegroundCommand == nil)
    }

    @Test func orphanRecoveryDropsCapturedCommandsButArmsTheStickyOverride() throws {
        // recovery cannot tell a deliberately-closed window's surviving file from one open at the index
        // loss, so the one-shot capture must not replay there — while the sticky `session.restore`
        // override (pinned to fire every restart) still arms.
        let id = UUID()
        let sessionID = UUID()
        let splitOnlyID = UUID()
        let session = SessionSnapshot(id: sessionID, customName: nil, cwd: "/a",
                                      foregroundCommand: ["ssh", "prod"],
                                      restoreCommand: "claude --resume abc")
        // a session whose ONLY capture is the split pane exercises the other half of the strip condition.
        let splitOnly = SessionSnapshot(id: splitOnlyID, customName: nil, cwd: "/b", isSplit: true,
                                        splitForegroundCommand: ["tail", "-f", "/var/log/x"])
        try writeWindowFile(id, Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "work",
                                                                        sessions: [session, splitOnly])]))
        // no index at all -> bootstrap falls through to recoverOrphanedWindows

        let library = WindowLibrary(directory: directory)
        let recovered = try #require(library.store(for: id)?.session(withID: sessionID))
        // the ARMED slot is what recovery has to disarm: the persisted field is nil after any launch
        // restore, so asserting on it would pass whether or not the strip ran.
        #expect(recovered.pendingForegroundCommand == nil)
        #expect(recovered.pendingRestoreCommand == "claude --resume abc")
        let recoveredSplitOnly = try #require(library.store(for: id)?.session(withID: splitOnlyID))
        #expect(recoveredSplitOnly.pendingSplitForegroundCommand == nil)

        let persisted = PersistenceStore(directory: directory.appendingPathComponent("windows"),
                                         fileName: "\(id.uuidString).json").load()
        #expect(persisted.workspaces[0].sessions[0].foregroundCommand == nil)
        #expect(persisted.workspaces[0].sessions[1].splitForegroundCommand == nil)
    }

    // MARK: - Launch reopen latch + claim queue

    // the persisted frontmost may point at a CLOSED window (quit with a closed window frontmost, two
    // others open). `launchWindowID` must fall through to an OPEN id, so `consumeReopen` seeds the
    // whole open set and returns open.count - 1 — none binds the closed store.
    @Test func consumeReopenSeedsAllOpenWhenFrontmostIsClosed() throws {
        let x = UUID()
        let y = UUID()
        let z = UUID()
        try writeWindowFile(x, Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "x", sessions: [])]))
        try writeWindowFile(y, Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "y", sessions: [])]))
        try writeWindowFile(z, Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "z", sessions: [])]))
        try writeIndex(WindowsIndex(frontmost: z, windows: [
            WindowEntry(id: x, name: "x", isOpen: true),
            WindowEntry(id: y, name: "y", isOpen: true),
            WindowEntry(id: z, name: "z", isOpen: false),
        ]))
        let library = WindowLibrary(directory: directory)
        #expect(Set(library.openIDs()) == Set([x, y]))
        #expect(library.frontmostWindowID == z)
        #expect(library.consumeReopen() == 1)
        let launchID = try #require(library.claimNextWindowID())
        let reopenedID = try #require(library.claimNextWindowID())
        #expect(launchID != z)
        #expect(reopenedID != z)
        #expect(Set([launchID, reopenedID]) == Set([x, y]))
        #expect(library.claimNextWindowID() == nil)
    }

    // MARK: - Migration

    @Test func migratesLegacyWorkspacesIntoOneWindow() throws {
        let wsID = UUID()
        let sessionID = UUID()
        let snapshot = Snapshot(selectedSessionID: sessionID, workspaces: [
            WorkspaceSnapshot(id: wsID, name: "legacy", sessions: [
                SessionSnapshot(id: sessionID, customName: "build", cwd: "/legacy"),
            ]),
        ])
        try PersistenceStore(directory: directory).save(snapshot)

        let library = WindowLibrary(directory: directory)
        #expect(library.windows.count == 1)
        #expect(library.windows[0].name == "window 1")
        #expect(library.frontmostWindowID == library.windows[0].id)
        let store = try #require(library.store(for: library.windows[0].id))
        #expect(store.namedWorkspaces.map(\.name) == ["legacy"])
        #expect(store.workspaces[0].sessions[0].displayName == "build")
        #expect(FileManager.default.fileExists(atPath: windowFileURL(library.windows[0].id).path))
        #expect(FileManager.default.fileExists(atPath: indexURL.path))
        // the legacy file is left in place.
        #expect(FileManager.default.fileExists(atPath: legacyURL.path))
    }

    // MARK: - Orphan recovery (index lost, per-window files survive)

    // a corrupt index plus surviving per-window files must recover the windows (sessions intact),
    // not discard them by falling through to legacy/seeding.
    @Test func corruptIndexRecoversOrphanedPerWindowFiles() throws {
        let aID = UUID()
        let bID = UUID()
        let aSession = UUID()
        let bSession = UUID()
        try writeWindowFile(aID, Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "alpha", sessions: [
                SessionSnapshot(id: aSession, customName: "a-sess", cwd: "/a"),
            ]),
        ]))
        try writeWindowFile(bID, Snapshot(workspaces: [
            WorkspaceSnapshot(id: UUID(), name: "beta", sessions: [
                SessionSnapshot(id: bSession, customName: "b-sess", cwd: "/b"),
            ]),
        ]))
        try Data("{ not valid json ]".utf8).write(to: indexURL)

        let library = WindowLibrary(directory: directory)
        #expect(library.windows.count == 2)
        #expect(Set(library.windows.map(\.id)) == Set([aID, bID]))
        #expect(Set(library.openIDs()) == Set([aID, bID]))
        #expect(library.windows.allSatisfy { WindowInfo.isAutoName($0.name) })
        let storeA = try #require(library.store(for: aID))
        let storeB = try #require(library.store(for: bID))
        #expect(storeA.namedWorkspaces.map(\.name) == ["alpha"])
        #expect(storeA.workspaces[0].sessions[0].displayName == "a-sess")
        #expect(storeB.namedWorkspaces.map(\.name) == ["beta"])
        #expect(storeB.workspaces[0].sessions[0].displayName == "b-sess")
        // a frontmost was picked from the recovered set, and the healed index round-trips.
        let frontmost = try #require(library.frontmostWindowID)
        #expect([aID, bID].contains(frontmost))
        let reloaded = WindowLibrary(directory: directory)
        #expect(Set(reloaded.windows.map(\.id)) == Set([aID, bID]))
    }

    // MARK: - launch pane drops

    private final class DropLog {
        var identities: [UUID] = []
    }

    private struct SharedPane {
        let library: WindowLibrary
        let store: AppStore
        let other: AppStore
        let session: Session
        let window: WindowInfo
        let otherWindow: WindowInfo
    }

    enum SharedPaneHolder: CaseIterable { case open, pending, closed }

    // an older build could persist one session, pane identities included, in two windows
    private func sharedPane(_ log: DropLog) throws -> SharedPane {
        let library = WindowLibrary(directory: directory, paneFinalizer: { log.identities += $0 })
        let first = library.newWindow(name: "first")
        let store = try #require(library.store(for: first.id))
        let session = try #require(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        store.toggleSplit(session.id)
        store.recordLiveScratch(session.id, identity: UUID())
        let second = library.newWindow(name: "second")
        let other = try #require(library.store(for: second.id))
        let copy = SessionSnapshot(id: session.id, paneIdentity: session.paneIdentity,
                                   splitPaneIdentity: try #require(session.splitPaneIdentity), customName: "copy",
                                   cwd: "/tmp", isSplit: true, hasSplit: true,
                                   scratchPaneIdentity: try #require(session.localScratchIdentity))
        other.restore(from: Snapshot(workspaces: [WorkspaceSnapshot(id: UUID(), name: "other", sessions: [copy])]))
        #expect(other.saveChecked())
        log.identities = []
        return SharedPane(library: library, store: store, other: other, session: session, window: first, otherWindow: second)
    }

    private func hold(_ shared: SharedPane, as holder: SharedPaneHolder) {
        switch holder {
        case .open: break
        case .pending: #expect(shared.other.softCloseSession(shared.session.id, grace: 60))
        case .closed: shared.library.closeWindow(shared.otherWindow.id)
        }
    }

    @Test(arguments: SharedPaneHolder.allCases)
    func aHardCloseLeavesWhatAnotherWindowStillHolds(holder: SharedPaneHolder) throws {
        let log = DropLog()
        let shared = try sharedPane(log)
        defer { shared.library.finalizeAllPendingCloses() }
        hold(shared, as: holder)

        shared.store.closeSession(shared.session.id)

        #expect(log.identities.isEmpty)
        #expect(!PresentationEnds.shared.contains(shared.session.id))
    }

    @Test(arguments: SharedPaneHolder.allCases)
    func closingASplitLeavesOneAnotherWindowStillHolds(holder: SharedPaneHolder) throws {
        let log = DropLog()
        let shared = try sharedPane(log)
        defer { shared.library.finalizeAllPendingCloses() }
        hold(shared, as: holder)
        let split = try #require(shared.session.splitPaneIdentity)
        defer { MessageBus.shared.dispose(pane: split) }
        _ = try MessageBus.shared.send("hi", from: nil, to: [MessageRecipient(pane: split, address: "S:\(split)")], now: 1)

        shared.store.closeSplit(shared.session.id)

        #expect(log.identities.isEmpty)
        #expect(MessageBus.shared.pending(for: split) == 1)
    }

    @Test func closingThePrimaryByIDLeavesOneAnotherWindowStillHolds() throws {
        let log = DropLog()
        let shared = try sharedPane(log)
        defer { shared.library.finalizeAllPendingCloses() }
        let primary = shared.session.paneIdentity
        shared.session.splitSurface = SpySurface()
        defer { MessageBus.shared.dispose(pane: primary) }
        _ = try MessageBus.shared.send("hi", from: nil, to: [MessageRecipient(pane: primary, address: "S:\(primary)")], now: 1)

        #expect(shared.store.closePane(shared.session.id, identity: primary))

        #expect(log.identities.isEmpty)
        #expect(MessageBus.shared.pending(for: primary) == 1)
    }

    @Test(arguments: SharedPaneHolder.allCases)
    func replacingAScratchLeavesOneAnotherWindowStillHolds(holder: SharedPaneHolder) throws {
        let log = DropLog()
        let shared = try sharedPane(log)
        defer { shared.library.finalizeAllPendingCloses() }
        hold(shared, as: holder)

        #expect(shared.store.replaceScratch(shared.session.id))

        #expect(log.identities.isEmpty)
    }

    @Test func theLastWindowHoldingASharedPaneEndsIt() throws {
        let log = DropLog()
        let shared = try sharedPane(log)
        shared.store.closeSession(shared.session.id)

        shared.other.closeSession(shared.session.id)

        #expect(log.identities.contains(shared.session.paneIdentity))
        #expect(PresentationEnds.shared.contains(shared.session.id))
    }

    @Test(arguments: [false, true])
    func removingAWindowLeavesWhatAnotherWindowStillHolds(closedFirst: Bool) throws {
        let log = DropLog()
        let shared = try sharedPane(log)
        let sharedPanes = Set(PaneIdentityInventory.identities(in: [shared.session]))
        let ownSessions = shared.store.workspaces.flatMap(\.sessions).filter { $0.id != shared.session.id }
        let ownPanes = Set(PaneIdentityInventory.identities(in: ownSessions))
        if closedFirst { shared.library.closeWindow(shared.window.id) }

        shared.library.removeWindow(shared.window.id)

        #expect(sharedPanes.isDisjoint(with: log.identities))
        #expect(!PresentationEnds.shared.contains(shared.session.id))
        #expect(!ownPanes.isEmpty)
        #expect(ownPanes.isSubset(of: Set(log.identities)))
        #expect(ownSessions.allSatisfy { PresentationEnds.shared.contains($0.id) })
    }

    private final class EndedLog {
        var watched: UUID?
        var viewer: PresentationHubTests.Sink?
        var endedAtKill: [Bool] = []
        var viewerEndedAtKill: [Bool] = []
    }

    @Test(arguments: [false, true])
    func deletingAWindowEndsItsSessionsBeforeTheirDaemonsAreKilled(closedFirst: Bool) throws {
        let log = EndedLog()
        let library = WindowLibrary(directory: directory, paneFinalizer: { _ in
            log.endedAtKill.append(log.watched.map(PresentationEnds.shared.contains) ?? false)
            log.viewerEndedAtKill.append(log.viewer?.finished?.body == .ended)
        })
        let hub = PresentationHub(staleTimeout: 30)
        library.presentationHub = hub
        let work = library.newWindow(name: "work")
        let store = try #require(library.store(for: work.id))
        let session = try #require(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
        let viewer = PresentationHubTests.Sink()
        try hub.subscribe(session: session.id, hello: PresentationHubTests.endedHello, sink: viewer) {
            PresentationSnapshot(status: nil, hud: nil)
        }
        log.watched = session.id
        log.viewer = viewer
        if closedFirst {
            library.closeWindow(work.id)
            #expect(library.store(for: work.id) == nil)
            #expect(!PresentationEnds.shared.contains(session.id))
            #expect(viewer.finished == nil)
        }

        library.removeWindow(work.id)

        #expect(PresentationEnds.shared.contains(session.id))
        #expect(log.endedAtKill == [true])
        #expect(log.viewerEndedAtKill == [true])
        #expect(hub.subscriberCount(session: session.id) == 0)
    }

    // MARK: - Root container

    @Test func anUndecodableWindowFileSurvivesTheLoadByteForByte() throws {
        let id = UUID()
        let garbage = Data("{ not a snapshot".utf8)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("windows"), withIntermediateDirectories: true)
        try garbage.write(to: windowFileURL(id))
        try writeIndex(WindowsIndex(frontmost: id, windows: [WindowEntry(id: id, name: "work", isOpen: true)]))

        let library = WindowLibrary(directory: directory)

        #expect(library.store(for: id)?.rootWorkspace != nil)
        #expect(try Data(contentsOf: windowFileURL(id)) == garbage)
    }

    @Test func everyStoreAsksTheLibrarysDaemonProbe() throws {
        let pane = UUID()
        let library = WindowLibrary(directory: directory, paneFinalizer: nil, daemonProbe: { $0 == pane ? .running(42) : .absent })
        let work = library.newWindow(name: "work")

        #expect(library.store(for: work.id)?.daemonProbe?(pane) == .running(42))
        #expect(WindowLibrary(directory: directory, paneFinalizer: nil).store(for: work.id)?.daemonProbe == nil)
    }

    @Test func aLaunchKeepsASavedCompletionOnlyWhereItsDaemonStillRuns() throws {
        let first = WindowLibrary(directory: directory, paneFinalizer: nil, daemonProbe: { _ in .running(42) })
        let store = try #require(first.activeStore)
        func completed() throws -> Session {
            let session = try #require(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp"))
            session.surface = SpySurface(backedByZmx: true)
            store.setAgentIndicator(AgentIndicator(status: .completed), forSession: session.id)
            return session
        }
        let kept = try completed()
        let lost = try completed()
        func relaunch(_ probe: ((UUID) -> DaemonProbe)?) -> [AgentStatus?] {
            let library = WindowLibrary(directory: directory, paneFinalizer: nil, daemonProbe: probe)
            library.settleRestoredCompletions()
            return [kept, lost].map { library.activeStore?.session(withID: $0.id)?.agentIndicator.status }
        }

        #expect(relaunch { $0 == kept.paneIdentity ? .running(42) : .absent } == [.completed, .idle])
        #expect(relaunch { _ in .running(42) } == [.completed, .idle])
        #expect(relaunch(nil) == [.idle, .idle])
    }

}
