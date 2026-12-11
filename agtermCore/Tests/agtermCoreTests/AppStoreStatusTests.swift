import Foundation
import Testing
@testable import agtermCore

@MainActor
private final class DraftCollector {
    var kinds: [ControlEventKind] = []
}

/// The `tree` projection of the agent-status change time, and the pane-precedence rule over a blocked
/// status. The stamping itself is covered by `AppStoreTests`' `setAgentIndicator` cases; these cover what
/// a control client reads back.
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
