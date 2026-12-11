import Foundation
import Testing
@testable import agtermCore

/// Soft close retains daemon claims for undo but cancels pending asks immediately.
@MainActor
struct AppStorePendingCloseTests {
    @Test(arguments: ["session", "batch", "workspace"])
    func softCloseCancelsAsksImmediatelyAndUndoDoesNotRestoreThem(path: String) {
        let store = store()
        let first = addSession(store, name: "one")
        let second = addSession(store, name: "two")
        let workspaceID = store.workspaces[0].id
        store.workspaces.append(Workspace(name: "staying", sessions: []))
        let sessions = [first, second]
        let windowID = UUID()
        let registry = AskRegistry.shared
        let asks = sessions.map { session in
            let ask = PendingAsk(id: UUID().uuidString, title: "Continue?", buttons: [ControlAskButton(id: "yes", label: "Yes")])
            #expect(session.openAsk(ask))
            #expect(registry.register(id: ask.id, owner: .session(session.id, window: windowID)))
            return ask
        }
        defer {
            for (session, ask) in zip(sessions, asks) { session.cancelAsk(id: ask.id) }
            store.finalizeAllPendingCloses()
        }

        switch path {
        case "session": #expect(store.softCloseSession(first.id, grace: 60))
        case "batch": #expect(store.softCloseSessions(sessions.map(\.id), grace: 60))
        default: #expect(store.softRemoveWorkspace(workspaceID, grace: 60))
        }

        let removedCount = path == "session" ? 1 : 2
        for index in 0..<removedCount {
            #expect(store.session(withID: sessions[index].id) == nil)
            #expect(sessions[index].askPending == nil)
            #expect(registry.result(for: asks[index].id)?.result == ControlAskResult(result: .cancelled))
            #expect(registry.result(for: asks[index].id)?.windowID == windowID)
        }
        if path == "session" { #expect(second.askPending == asks[1]) }
        #expect(store.undoPendingClose())
        for index in 0..<removedCount {
            #expect(store.session(withID: sessions[index].id) === sessions[index])
            #expect(sessions[index].askPending == nil)
            #expect(registry.result(for: asks[index].id)?.result.result == .cancelled)
        }
    }

    private final class DropLog {
        var identities: [UUID] = []
    }

    private let drops = DropLog()

    private func store() -> AppStore {
        let log = drops
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let store = AppStore(persistence: PersistenceStore(directory: dir), paneFinalizer: nil,
                             launchPaneDrop: { log.identities += $0 })
        store.workspaces = [Workspace(name: "workspace 1", sessions: [])]
        return store
    }

    @discardableResult
    private func addSession(_ store: AppStore, name: String, split: Bool = false) -> Session {
        let session = Session(initialCwd: "/tmp", customName: name)
        if split {
            session.hasSplit = true
            session.splitPaneIdentity = UUID()
        }
        store.workspaces[0].sessions.append(session)
        return session
    }

    private final class KillLog {
        var endedAtKill: [Bool] = []
    }

    private func finalizingStore(watching id: @escaping () -> UUID?, log: KillLog) -> AppStore {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("agterm-tests-\(UUID().uuidString)")
        let store = AppStore(persistence: PersistenceStore(directory: dir), paneFinalizer: { _ in
            log.endedAtKill.append(id().map(PresentationEnds.shared.contains) ?? false)
        }, launchPaneDrop: nil)
        store.workspaces = [Workspace(name: "workspace 1", sessions: [])]
        return store
    }

    @Test(arguments: ["hard close", "hard workspace", "grace session", "grace member", "grace workspace"])
    func finalRemovalRecordsTheSessionEndedBeforeItsDaemonsAreKilled(path: String) {
        var watched: UUID?
        let log = KillLog()
        let store = finalizingStore(watching: { watched }, log: log)
        let session = addSession(store, name: "build")
        let mate = addSession(store, name: "mate")
        watched = session.id
        let workspaceID = store.workspaces[0].id
        store.workspaces.append(Workspace(name: "staying", sessions: [Session(initialCwd: "/tmp")]))

        switch path {
        case "hard close": store.closeSession(session.id)
        case "hard workspace": store.removeWorkspace(workspaceID)
        case "grace session":
            #expect(store.softCloseSession(session.id, grace: 60))
            #expect(!PresentationEnds.shared.contains(session.id))
            store.finalizeAllPendingCloses()
        case "grace member":
            #expect(store.softCloseSessions([session.id, mate.id], grace: 60))
            #expect(store.finalizePendingClose(ofSession: session.id))
        default:
            #expect(store.softRemoveWorkspace(workspaceID, grace: 60))
            #expect(!PresentationEnds.shared.contains(session.id))
            store.finalizeAllPendingCloses()
        }

        #expect(PresentationEnds.shared.contains(session.id))
        #expect(log.endedAtKill.first == true)
        store.finalizeAllPendingCloses()
    }

    @Test func softClosedSessionStaysClaimedWithBothItsPanes() {
        let store = store()
        let session = addSession(store, name: "build", split: true)

        #expect(store.softCloseSession(session.id))
        #expect(store.workspaces[0].sessions.isEmpty)

        let members = store.pendingCloseMembers()
        #expect(members.map(\.session.id) == [session.id])
        #expect(members.first?.workspaceID == store.workspaces[0].id)
        #expect(members.first?.workspaceName == "workspace 1")
        #expect(members.first?.session.splitPaneIdentity == session.splitPaneIdentity)
    }

    @Test func finalizingOnePendingSessionKeepsItsBatchMatesAndOtherRecordsUndoable() {
        let store = store()
        let first = addSession(store, name: "one")
        let second = addSession(store, name: "two")
        let third = addSession(store, name: "three")
        #expect(store.softCloseSessions([first.id, second.id], grace: 60))
        #expect(store.softCloseSession(third.id, grace: 60))

        #expect(store.finalizePendingClose(ofSession: first.id))

        #expect(Set(store.pendingCloseMembers().map(\.session.id)) == [second.id, third.id])
        #expect(store.undoPendingClose())
        #expect(store.undoPendingClose())
        #expect(store.session(withID: second.id) != nil)
        #expect(store.session(withID: third.id) != nil)
        #expect(store.session(withID: first.id) == nil)
    }
}
