import Foundation
import Testing
@testable import agtermCore

@MainActor
final class AppStoreEventTests {
    private let directory: URL
    private let run = UUID(uuidString: "CBB5E3D0-7A9B-4C96-9EA2-18B14380DDB1")!

    init() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("agterm-events-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    deinit {
        try? FileManager.default.removeItem(at: directory)
    }

    @Test func everyWindowStoreFeedsOneAppRunRingWithStampedIdentity() throws {
        let ring = ControlEventRing(runID: run, now: { Date(timeIntervalSince1970: 50) })
        let library = WindowLibrary(directory: directory, controlEventRing: ring)
        let anchor = try eventBatch(library.readEvents(ControlEventReadOptions(cursor: nil, kinds: nil, limit: 100)))
        let firstWindow = try #require(library.windows.first)
        let firstStore = try #require(library.store(for: firstWindow.id))
        let firstWorkspace = try #require(firstStore.workspaces.first)
        let firstSession = try #require(firstWorkspace.sessions.first)

        firstStore.emitControlEvent(.status, workspace: firstWorkspace.id, session: firstSession.id,
                                    payload: ControlEventPayload(name: firstSession.displayName, status: "active"))

        let secondWindow = library.newWindow(name: "second")
        let secondStore = try #require(library.store(for: secondWindow.id))
        let secondWorkspace = try #require(secondStore.workspaces.first)
        let secondSession = try #require(secondWorkspace.sessions.first)
        secondStore.emitControlEvent(.notify, workspace: secondWorkspace.id, session: secondSession.id,
                                     payload: ControlEventPayload(name: secondSession.displayName,
                                                                  title: "done", body: "ok"))

        let batch = try eventBatch(library.readEvents(ControlEventReadOptions(
            cursor: ControlEventCursor(run: anchor.run, after: anchor.next), kinds: [.status, .notify], limit: 100
        )))

        #expect(batch.run == run)
        #expect(batch.items.map(\.window) == [firstWindow.id.uuidString, secondWindow.id.uuidString])
        #expect(batch.items.map(\.workspace) == [firstWorkspace.id.uuidString, secondWorkspace.id.uuidString])
        #expect(batch.items.map(\.session) == [firstSession.id.uuidString, secondSession.id.uuidString])
    }

    @Test func runtimeCloseAndReopenKeepsCursorContinuity() throws {
        let library = WindowLibrary(directory: directory, controlEventRing: ControlEventRing(runID: run))
        let firstWindow = try #require(library.windows.first)
        let firstStore = try #require(library.store(for: firstWindow.id))
        let firstWorkspace = try #require(firstStore.workspaces.first)
        let firstSession = try #require(firstWorkspace.sessions.first)
        let anchor = try eventBatch(library.readEvents(ControlEventReadOptions(cursor: nil, kinds: nil, limit: 100)))

        firstStore.emitControlEvent(.status, workspace: firstWorkspace.id, session: firstSession.id)
        firstStore.save()
        _ = library.newWindow(name: "keep-open")
        library.closeWindow(firstWindow.id)
        let reopened = try #require(library.loadStore(for: firstWindow.id))
        let reopenedWorkspace = try #require(reopened.workspaces.first)
        let reopenedSession = try #require(reopenedWorkspace.sessions.first)
        reopened.emitControlEvent(.sessionCreated, workspace: reopenedWorkspace.id, session: reopenedSession.id)

        let batch = try eventBatch(library.readEvents(ControlEventReadOptions(
            cursor: ControlEventCursor(run: anchor.run, after: anchor.next), kinds: nil, limit: 100
        )))

        #expect(batch.run == anchor.run)
        #expect(batch.items.map(\.seq) == [1, 2, 3, 4, 5, 6])
        #expect(batch.items.map(\.kind) == [
            .status, .sessionCreated, .sessionSelected, .sessionClosed, .sessionCreated, .sessionCreated,
        ])
    }

    @Test func normalizedStatusChangesEmitCompletePayloadsAndIdleEdge() throws {
        let library = WindowLibrary(directory: directory, controlEventRing: ControlEventRing(runID: run))
        let store = try #require(library.activeStore)
        let workspace = try #require(store.workspaces.first)
        let session = try #require(workspace.sessions.first)
        let anchor = try eventBatch(library.readEvents(ControlEventReadOptions(cursor: nil, kinds: nil, limit: 100)))

        store.setAgentIndicator(AgentIndicator(status: .active, statusPane: .right), forSession: session.id)
        store.setAgentIndicator(AgentIndicator(status: .blocked, blink: true, color: "#aabbcc",
                                               shape: .triangle, statusPane: .scratch), forSession: session.id)
        store.setAgentIndicator(AgentIndicator(status: .completed), forSession: session.id)
        store.setAgentIndicator(AgentIndicator(), forSession: session.id)

        let batch = try eventBatch(library.readEvents(ControlEventReadOptions(
            cursor: ControlEventCursor(run: anchor.run, after: anchor.next), kinds: [.status], limit: 100
        )))
        #expect(batch.items.map { $0.payload.status } == ["active", "blocked", "completed", "idle"])
        #expect(batch.items[0].payload.pane == "left")
        #expect(batch.items[0].payload.shape == nil)
        #expect(batch.items[1].payload.pane == "scratch")
        #expect(batch.items[1].payload.blink == true)
        #expect(batch.items[1].payload.color == "#aabbcc")
        #expect(batch.items[1].payload.shape == "triangle")
        #expect(batch.items.allSatisfy { $0.payload.name == session.displayName })
    }

    @MainActor
    private final class NotifySink: PresentationSink {
        var notifies: [PresentationNotify] = []
        func offer(_ frame: PresentationFrame) -> Bool {
            if case .notify(let notify) = frame.body { notifies.append(notify) }
            return true
        }
        func close(_ reason: PresentationHub.CloseReason) {}
    }

    @Test(arguments: [false, true])
    func onlyAControlNotificationReachesAViewerAndThePublicEventIsTheSameForEveryOrigin(snoozedHere: Bool) throws {
        let library = WindowLibrary(directory: directory, controlEventRing: ControlEventRing(runID: run))
        let store = try #require(library.activeStore)
        let session = try #require(store.activeSession)
        if snoozedHere { #expect(store.snooze([session.id], until: Date().addingTimeInterval(3600))) }
        let hub = PresentationHub(staleTimeout: 30)
        store.presentationHub = hub
        let sink = NotifySink()
        try hub.subscribe(session: session.id, hello: PresentationHello(version: 1, kinds: ["notify"], mode: .mirror),
                          sink: sink) { store.presentationSnapshot(forSession: session.id) }
        let anchor = try eventBatch(library.readEvents(ControlEventReadOptions(cursor: nil, kinds: nil, limit: 100)))

        for origin in [NotificationOrigin.terminal, .control, .mirrored] {
            store.recordNotificationEvent(forSession: session.id, title: "build", body: "done", origin: origin)
        }

        #expect(sink.notifies == [PresentationNotify(title: "build", body: "done", pane: nil, source: "control")])
        let batch = try eventBatch(library.readEvents(ControlEventReadOptions(
            cursor: ControlEventCursor(run: anchor.run, after: anchor.next), kinds: [.notify], limit: 100
        )))
        #expect(batch.items.count == 3)
        #expect(Set(batch.items.map { $0.payload.title }) == ["build"])
        #expect(Set(batch.items.map { $0.payload.body }) == ["done"])
    }

    @Test func addSoftCloseUndoAndGraceFinalizationEmitVisibleMembershipEdgesOnly() throws {
        let library = WindowLibrary(directory: directory, controlEventRing: ControlEventRing(runID: run))
        let store = try #require(library.activeStore)
        let workspace = try #require(store.workspaces.first)
        let anchor = try eventBatch(library.readEvents(ControlEventReadOptions(cursor: nil, kinds: nil, limit: 100)))
        let session = try #require(store.addSession(toWorkspace: workspace.id, cwd: "/tmp", name: "api"))

        #expect(store.softCloseSession(session.id, grace: 60))
        #expect(store.undoPendingClose())
        #expect(store.softCloseSession(session.id, grace: 60))
        store.finalizeAllPendingCloses()

        let batch = try eventBatch(library.readEvents(ControlEventReadOptions(
            cursor: ControlEventCursor(run: anchor.run, after: anchor.next),
            kinds: [.sessionCreated, .sessionClosed], limit: 100
        )))
        #expect(batch.items.map(\.kind) == [.sessionCreated, .sessionClosed, .sessionCreated, .sessionClosed])
        #expect(batch.items.allSatisfy { $0.session == session.id.uuidString && $0.payload.name == "api" })
    }

    @Test func treeChangesCoalescePerWindowAndStayIndependent() throws {
        let library = WindowLibrary(directory: directory, controlEventRing: ControlEventRing(runID: run))
        let firstWindow = try #require(library.windows.first)
        let firstStore = try #require(library.store(for: firstWindow.id))
        let secondWindow = library.newWindow(name: "second")
        let secondStore = try #require(library.store(for: secondWindow.id))
        library.flushTreeEvents()
        let anchor = try eventBatch(library.readEvents(ControlEventReadOptions(cursor: nil, kinds: nil, limit: 100)))

        let workspace = firstStore.addWorkspace(name: "one")
        firstStore.renameWorkspace(workspace.id, to: "renamed")
        _ = secondStore.addSession(toWorkspace: secondStore.workspaces[0].id, cwd: "/tmp")

        let beforeFlush = try eventBatch(library.readEvents(ControlEventReadOptions(
            cursor: ControlEventCursor(run: anchor.run, after: anchor.next), kinds: [.treeChanged], limit: 100
        )))
        #expect(beforeFlush.items.isEmpty)
        library.flushTreeEvents()
        let batch = try eventBatch(library.readEvents(ControlEventReadOptions(
            cursor: ControlEventCursor(run: anchor.run, after: anchor.next), kinds: [.treeChanged], limit: 100
        )))
        #expect(Set(batch.items.compactMap(\.window)) == Set([firstWindow.id.uuidString, secondWindow.id.uuidString]))
        #expect(batch.items.count == 2)
    }

    @Test func observerSeesEverySequencedEventIncludingDebouncedTreeChanges() throws {
        let library = WindowLibrary(directory: directory, controlEventRing: ControlEventRing(runID: run))
        let store = try #require(library.activeStore)
        let session = try #require(store.activeSession)
        library.flushTreeEvents()
        let anchor = try eventBatch(library.readEvents(ControlEventReadOptions(cursor: nil, kinds: nil, limit: 100)))
        var observed: [ControlEvent] = []
        library.onControlEvent = { observed.append($0) }

        store.setAgentIndicator(AgentIndicator(status: .active), forSession: session.id)
        _ = store.addWorkspace(name: "one")
        #expect(observed.map(\.kind) == [.status])
        library.flushTreeEvents()

        let batch = try eventBatch(library.readEvents(ControlEventReadOptions(
            cursor: ControlEventCursor(run: anchor.run, after: anchor.next), kinds: nil, limit: 100
        )))
        #expect(observed == batch.items)
        #expect(observed.map(\.kind) == [.status, .treeChanged])
    }

    @Test func appLaunchedIsAppendedOncePerRunAndReachesTheHookSink() throws {
        let (library, _, _) = try launched()
        var delivered: [ControlEventKind] = []
        library.onControlEvent = { delivered.append($0.kind) }
        let anchor = try eventBatch(library.readEvents(ControlEventReadOptions(cursor: nil, kinds: nil, limit: 100)))

        library.emitAppLaunched()
        library.emitAppLaunched()

        let batch = try eventBatch(library.readEvents(ControlEventReadOptions(
            cursor: ControlEventCursor(run: anchor.run, after: anchor.next), kinds: [.appLaunched], limit: 100
        )))
        let event = try #require(batch.items.first)
        #expect(batch.items.count == 1)
        #expect(event.window == nil)
        #expect(event.session == nil)
        #expect(delivered == [.appLaunched])
    }

    private func launched() throws -> (WindowLibrary, AppStore, Session) {
        let library = WindowLibrary(directory: directory, controlEventRing: ControlEventRing(runID: run))
        let store = try #require(library.activeStore)
        let session = try #require(store.workspaces.first?.sessions.first)
        return (library, store, session)
    }

    @Test func anAttachedSnoozeWhoseTimePassesClearsAndAnnouncesTheTreeChange() throws {
        let library = WindowLibrary(directory: directory, controlEventRing: ControlEventRing(runID: run))
        let store = try #require(library.activeStore)
        let start = Date()
        store.snoozeNow = { start }
        let attached = try #require(store.addSession(toWorkspace: store.workspaces[0].id, cwd: "/tmp", remoteHost: "mini"))
        attached.snooze = SessionSnooze(until: start.addingTimeInterval(60), mode: .quiet)
        library.flushTreeEvents()
        var observed: [ControlEvent] = []
        library.onControlEvent = { observed.append($0) }

        store.snoozeNow = { start.addingTimeInterval(120) }
        store.sweepSnoozes()
        library.flushTreeEvents()

        #expect(observed.map(\.kind) == [.treeChanged])
        #expect(attached.snooze == nil)
    }

    private func eventBatch(_ response: ControlResponse) throws -> ControlEventBatch {
        #expect(response.ok)
        return try #require(response.result?.events)
    }
}
