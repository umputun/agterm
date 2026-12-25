import Foundation
import Testing
@testable import agtermCore

@MainActor
private final class DraftCollector {
    var kinds: [ControlEventKind] = []
}

@MainActor
private final class DaemonBox {
    var probe: DaemonProbe
    init(_ probe: DaemonProbe) { self.probe = probe }
}

/// The `tree` projection of the agent-status change time, and the pane-precedence rule over a blocked
/// status.
@MainActor
struct AppStoreStatusTests {
    // MARK: - pane precedence over a blocked status

    /// A split session whose LEFT pane holds a blocked status — the two-agent shape the rule exists for.
    private func blockedLeftSplitSession() -> (AppStore, Session) {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/repo")!
        store.toggleSplit(session.id)
        store.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: session.id)
        return (store, session)
    }

    @Test(arguments: [AgentStatus.active, .completed, .idle])
    func aWriteFromTheOtherPaneKeepsTheLeftPanesBlockShown(_ status: AgentStatus) {
        let (store, session) = blockedLeftSplitSession()
        let stamp = session.statusChangedAt

        let result = store.applyControlStatus(AgentIndicator(status: status, statusPane: .right),
                                              forSession: session.id)

        #expect(result == .applied)
        #expect(session.agentIndicator.status == .blocked)
        #expect(session.agentIndicator.statusPane == .left)
        #expect(session.statusChangedAt == stamp)
        #expect((session.paneActivity[.right] != nil) == (status == .active))
    }

    @Test(arguments: [AgentStatus.active, .completed, .blocked])
    func anIfIdleWriteLeavesABusyRowUntouched(_ standing: AgentStatus) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let drafts = DraftCollector()
        let store = AppStore(persistence: PersistenceStore(directory: dir),
                             controlEventSink: { drafts.kinds.append($0.kind) })
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo"))
        store.applyControlStatus(AgentIndicator(status: standing), forSession: session.id)
        let stamp = session.statusChangedAt
        drafts.kinds.removeAll()

        let result = store.applyControlStatus(AgentIndicator(status: .active, blink: true), forSession: session.id,
                                              ifIdle: true)

        #expect(result == .skipped)
        #expect(session.agentIndicator == AgentIndicator(status: standing))
        #expect(session.statusChangedAt == stamp)
        #expect(drafts.kinds.isEmpty)
    }

    private func splitSession() -> (AppStore, Session) {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = store.addSession(toWorkspace: ws.id, cwd: "/repo")!
        store.toggleSplit(session.id)
        return (store, session)
    }

    private func post(_ status: AgentStatus, _ pane: StatusPane, _ store: AppStore, _ session: Session) {
        store.applyControlStatus(AgentIndicator(status: status, blink: status == .active, statusPane: pane), forSession: session.id)
    }

    @Test(arguments: [(StatusPane.left, StatusPane.right, StatusPane.right, StatusPane.left),
                      (.right, .left, .right, .left), (.left, .right, .left, .right)])
    func aPaneFinishingAfterBothStartedLeavesTheRowOnTheOther(_ first: StatusPane, _ second: StatusPane,
                                                              _ finishing: StatusPane, _ working: StatusPane) {
        let (store, session) = splitSession()
        post(.active, first, store, session)
        post(.active, second, store, session)

        post(.completed, finishing, store, session)

        #expect(session.agentIndicator.status == .active)
        #expect(session.agentIndicator.statusPane == working)
        #expect(Array(session.paneActivity.keys) == [working])
    }

    private func savedCompletion(_ store: AppStore, _ id: UUID) throws -> CompletionSnapshot? {
        try store.persistence.loadChecked().workspaces.flatMap(\.sessions).first { $0.id == id }?.completion
    }

    private func daemonSplitSession(backed: Bool = true) -> (AppStore, Session) {
        let store = AppStore(persistence: makeStore().persistence, paneFinalizer: nil, daemonProbe: { _ in .running(100) })
        let session = store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/repo")!
        store.toggleSplit(session.id)
        session.splitSurface = SpySurface(backedByZmx: backed)
        return (store, session)
    }

    @Test(arguments: [false, true])
    func aSurvivingCompletionReturnsSilentlyUntilVisitedOrKilled(_ killed: Bool) throws {
        let (store, session) = daemonSplitSession()
        let completed = AgentIndicator(status: .completed, blink: true, autoReset: true,
                                       color: "#44ff22", shape: .star, statusPane: .right)
        store.applyControlStatus(completed, forSession: session.id)
        let stamp = session.statusChangedAt
        let split = try #require(session.splitPaneIdentity)
        let drafts = DraftCollector()
        let restored = AppStore(persistence: store.persistence, controlEventSink: { drafts.kinds.append($0.kind) },
                                paneFinalizer: nil, daemonProbe: { _ in .running(100) })
        restored.restore(from: try store.persistence.loadChecked(), launchRestore: true)
        restored.save()
        #expect(try savedCompletion(restored, session.id) != nil)

        drafts.kinds.removeAll()
        restored.settleRestoredCompletions { $0 == split ? .running(100) : .absent }
        restored.paneAttached(split)
        restored.save()

        let row = try #require(restored.session(withID: session.id))
        #expect(row.agentIndicator == completed)
        #expect(row.statusChangedAt == stamp)
        #expect(drafts.kinds.contains(.treeChanged))
        #expect(!drafts.kinds.contains(.status))
        let mirrored = restored.presentationStatus(of: row)
        #expect(mirrored?.restored == true)
        #expect(mirrored?.changedAt == store.presentationStatus(of: session)?.attentionSince)
        #expect(try savedCompletion(restored, session.id) != nil)

        if killed {
            restored.daemonKilled(split)
        } else {
            restored.selectSession(row.id)
        }
        #expect(row.agentIndicator.status == .idle)
        #expect(try savedCompletion(restored, session.id) == nil)
    }

    @Test func aShellWithoutItsDaemonSavesNoCompletion() throws {
        let (store, session) = daemonSplitSession(backed: false)

        store.applyControlStatus(AgentIndicator(status: .completed, statusPane: .right), forSession: session.id)

        #expect(try savedCompletion(store, session.id) == nil)
    }

    @Test func aPromotedCompletionKeepsTheShellItWasSavedWith() throws {
        let daemon = DaemonBox(.running(100))
        let store = AppStore(persistence: makeStore().persistence, paneFinalizer: nil, daemonProbe: { _ in daemon.probe })
        let session = try #require(store.addSession(toWorkspace: store.addWorkspace(name: "work").id, cwd: "/repo"))
        store.toggleSplit(session.id)
        session.surface = SpySurface(backedByZmx: true)
        session.splitSurface = SpySurface(backedByZmx: true)
        store.applyControlStatus(AgentIndicator(status: .completed, statusPane: .right), forSession: session.id)
        let split = try #require(session.splitPaneIdentity)
        daemon.probe = .running(100, started: 2)

        #expect(store.closePrimaryPane(session.id) == .promoted)

        let saved = try savedCompletion(store, session.id)
        #expect(saved?.pane == split)
        #expect(saved?.leader == DaemonShell(pid: 100, started: 1))
    }

    @Test(arguments: [false, true])
    func aCompletionDoesNotPassToAnotherShellUnderItsPaneOnTheSamePid(_ replacedBeforeLaunch: Bool) throws {
        let (store, session) = daemonSplitSession()
        store.applyControlStatus(AgentIndicator(status: .completed, statusPane: .right), forSession: session.id)
        let split = try #require(session.splitPaneIdentity)
        let daemon = DaemonBox(replacedBeforeLaunch ? .running(100, started: 2) : .running(100))
        let restored = AppStore(persistence: store.persistence, paneFinalizer: nil, daemonProbe: { _ in daemon.probe })
        restored.restore(from: try store.persistence.loadChecked(), launchRestore: true)
        restored.settleRestoredCompletions { _ in daemon.probe }
        let row = try #require(restored.session(withID: session.id))
        if !replacedBeforeLaunch {
            #expect(row.agentIndicator.status == .completed)
            daemon.probe = .running(100, started: 2)
            restored.paneAttached(split)
        }

        #expect(row.agentIndicator.status == .idle)
        #expect(try savedCompletion(restored, session.id) == nil)
    }

    @Test(arguments: [AgentStatus.active, .blocked, .idle])
    func aNewStatusReplacesSavedCompletion(_ next: AgentStatus) throws {
        let (store, session) = daemonSplitSession()
        store.applyControlStatus(AgentIndicator(status: .completed, statusPane: .right), forSession: session.id)
        #expect(try savedCompletion(store, session.id) != nil)

        store.applyControlStatus(AgentIndicator(status: next, statusPane: .right), forSession: session.id)

        #expect(try savedCompletion(store, session.id) == nil)
    }

    @Test func aViewerShowsAndPromotesAnOriginsRestoredCompletionWithoutAStatusEvent() throws {
        let drafts = DraftCollector()
        let viewer = AppStore(persistence: makeStore().persistence, controlEventSink: { drafts.kinds.append($0.kind) })
        let row = try addAttachedRow(to: viewer, workspace: viewer.addWorkspace(name: "work").id, split: true)
        let local = try #require(row.splitPaneIdentity)
        let split = try #require(row.remotePresentation?.binding.remotePane(forLocal: local))

        viewer.applyRemoteSnapshotStatus(PresentationStatus(status: .completed, blink: false, color: nil, shape: nil,
                                                            pane: .identity(split), changedAt: nil, restored: true),
                                         forSession: row.id)
        viewer.promoteSplit(row)

        #expect(row.agentIndicator.status == .completed)
        #expect(row.agentIndicator.statusPane == .left)
        #expect(!drafts.kinds.contains(.status))
    }

    @MainActor
    private final class RecordingSink: PresentationSink {
        var frames: [PresentationFrame] = []
        func offer(_ frame: PresentationFrame) -> Bool {
            frames.append(frame)
            return true
        }
        func close(_ reason: PresentationHub.CloseReason) {}

        var statuses: [PresentationStatus?] {
            frames.compactMap { if case .status(let status) = $0.body { return .some(status) } else { return nil } }
        }
    }

    private func mirroredStore() throws -> (AppStore, Session, RecordingSink) {
        let store = makeStore()
        let hub = PresentationHub(staleTimeout: 30)
        store.presentationHub = hub
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo"))
        store.toggleSplit(session.id)
        let sink = RecordingSink()
        try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: [], mode: .mirror),
                          sink: sink) { store.presentationSnapshot(forSession: session.id) }
        return (store, session, sink)
    }

    @Test func aStatusWriteReachesTheHubAsFullStateWithItsOwnerPaneAndGlyphOverrides() throws {
        let (store, session, sink) = try mirroredStore()
        let split = try #require(session.splitPaneIdentity)

        store.applyControlStatus(AgentIndicator(status: .blocked, blink: true, color: "#ff8800", shape: .star,
                                                statusPane: .right), forSession: session.id)

        let status = try #require(sink.statuses.last ?? nil)
        #expect(status.status == .blocked)
        #expect(status.blink)
        #expect(status.color == "#ff8800")
        #expect(status.shape == .star)
        #expect(status.pane == .identity(split))
        #expect(status.changedAt == session.statusChangedAt?.timeIntervalSince1970)
    }

    @Test func theOriginsStatusStampReachesAViewerIdleIncludedAndAnOlderOriginKeepsTheLocalOne() throws {
        let (origin, session, sink) = try mirroredStore()
        let viewer = makeStore()
        let row = try addAttachedRow(to: viewer, workspace: viewer.addWorkspace(name: "work").id)
        origin.applyControlStatus(AgentIndicator(status: .blocked, statusPane: .left), forSession: session.id)
        origin.applyControlStatus(AgentIndicator(), forSession: session.id)
        let stamp = try #require(session.statusSince).timeIntervalSince1970

        let idle = try #require(sink.frames.last)
        #expect(idle.body == .status(nil))
        #expect(idle.statusSince == stamp)
        #expect(origin.presentationSnapshot(forSession: session.id).statusSince == stamp)
        viewer.applyRemoteStatus(nil, forSession: row.id)
        viewer.applyRemoteStatusSince(idle.statusSince, forSession: row.id)
        #expect(row.statusSince?.timeIntervalSince1970 == stamp)

        let older = try PresentationCodec.decode(Data(#"{"kind":"status","gen":1,"rev":5}"#.utf8))
        viewer.applyRemoteStatus(nil, forSession: row.id)
        viewer.applyRemoteStatusSince(older.statusSince, forSession: row.id)
        #expect(row.statusSince?.timeIntervalSince1970 == stamp)

        viewer.setAgentIndicator(AgentIndicator(status: .active), forSession: row.id)
        let local = row.statusSince
        viewer.applyRemoteSnapshotStatus(nil, forSession: row.id)
        viewer.applyRemoteStatusSince(stamp, forSession: row.id)
        #expect(row.statusSince == local)
    }

    private func blockedSession(split: Bool = false, autoReset: Bool = false) throws -> (AppStore, Session) {
        let store = makeStore()
        let ws = store.addWorkspace(name: "work")
        let session = try #require(store.addSession(toWorkspace: ws.id, cwd: "/repo"))
        if split { store.toggleSplit(session.id) }
        store.setAgentIndicator(AgentIndicator(status: .blocked, autoReset: autoReset, statusPane: .left), forSession: session.id)
        return (store, session)
    }

    @Test func aPresenterKeystrokeInAnotherPaneOrNoPaneOfTheSessionChangesNothing() throws {
        let (store, session) = try blockedSession(split: true)
        let split = try #require(session.splitPaneIdentity)

        for pane in [PresentationPane.identity(split), .identity(UUID()), .scratch] {
            store.applyPresenterClear(PresentationStatusClear(reason: .submit, pane: pane), forSession: session.id, reset: .firstKey)
        }
        store.applyPresenterClear(PresentationStatusClear(reason: .submit), forSession: session.id, reset: .firstKey)

        #expect(session.agentIndicator.status == .blocked)
    }
}
