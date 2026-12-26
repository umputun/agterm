import Foundation
import Testing
@testable import agtermCore

@MainActor
final class RemoteCatalogMirrorDetachTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agts-detach-\(UUID().uuidString)")
    private let store: AppStore
    private let effects = Effects()
    private var mirror: RemoteCatalogMirror
    private static let endpoint = ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx")
    private static let versions = CatalogVersions(server: "1.2.3", protocolVersion: 1, catalog: 1)
    private let catalogID = UUID()
    private let workspaceID = UUID()
    private let otherWorkspaceID = UUID()

    init() {
        store = AppStore(persistence: PersistenceStore(directory: directory), paneFinalizer: nil)
        mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState())
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    private final class Effects: RemoteCatalogEffects {
        var added: [UUID] = []
        var removed: [UUID] = []
        var removedWhileListed: [UUID] = []
        var store: AppStore?
        var saves = 0

        func attachCommand(host: String, pane: CatalogPane, claim _: Bool) -> String { "attach \(host) \(pane.daemon)" }
        func catalogRowAdded(_ session: Session) { added.append(session.id) }
        func catalogRowRemoved(_ sessionID: UUID) {
            removed.append(sessionID)
            if store?.session(withID: sessionID) != nil { removedWhileListed.append(sessionID) }
        }
        func catalogRowEnded(_: UUID) {}
        var needsAttach: [UUID] = []
        func catalogPaneNeedsAttach(_ identity: UUID, session _: UUID) { needsAttach.append(identity) }
        func catalogBound(_: UUID) -> Bool { true }
        func catalogStateChanged(_: RemoteCatalogMirror.State) {}
        func catalogViewStateChanged() { saves += 1 }
    }

    private func session(_ id: UUID = UUID(), name: String = "s", parent: UUID? = nil, ended: Bool = false) -> CatalogSession {
        let pane = CatalogPane(identity: UUID(), daemon: "agterm-\(id.uuidString)", endpoint: Self.endpoint)
        return CatalogSession(fields: CatalogSessionFields(id: id, name: name, parent: parent, cwd: "/srv", primary: pane.identity,
                                                           axis: nil, shown: false, lifecycle: ended ? .ended : .live),
                              panes: ended ? [] : [pane])
    }

    @discardableResult
    private func open(_ sessions: [CatalogSession], other: [CatalogSession] = [], tint: String? = nil) -> CatalogSnapshot {
        let snapshot = CatalogSnapshot(epoch: "e1", rev: 0, catalogID: catalogID, versions: Self.versions,
                                       workspaces: [CatalogWorkspace(id: workspaceID, name: "w", tint: tint, sessions: sessions),
                                                    CatalogWorkspace(id: otherWorkspaceID, name: "other", tint: tint, sessions: other)])
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e1", versions: Self.versions)))
        _ = mirror.receive(.snapshot(snapshot))
        return snapshot
    }

    private func flagged() -> CatalogSession {
        var entry = session()
        entry.fields.flagged = true
        return entry
    }

    private func delta(_ rev: Int, _ change: CatalogChange) {
        _ = mirror.receive(.delta(epoch: "e1", rev: rev, change: change))
    }

    private var rows: Set<UUID> { Set(store.workspaces.flatMap(\.sessions).map(\.id)) }

    @Test func aDetachedParentRespawnedOnTheServerStaysHiddenWithItsCompanionThroughEveryFrame() throws {
        let parent = session(), companion = session(parent: parent.id)
        open([parent, companion])
        mirror.detach(sessions: [parent.id])
        let added = effects.added
        let before = CatalogSnapshot(epoch: "e1", rev: 0, catalogID: catalogID, versions: Self.versions,
                                     workspaces: [CatalogWorkspace(id: workspaceID, name: "w", sessions: [parent, companion]),
                                                  CatalogWorkspace(id: otherWorkspaceID, name: "other", sessions: [])])
        var after = before
        var respawned = parent
        respawned.fields.cwd = "/home/agterm"
        after.workspaces[0].sessions[0] = respawned
        let changes = before.changes(to: after)
        try #require(!changes.isEmpty)

        var shownAfterFrame: [Set<UUID>] = []
        for (index, change) in changes.enumerated() {
            delta(index + 1, change)
            shownAfterFrame.append(rows)
        }
        after.rev = changes.count + 1
        _ = mirror.receive(.snapshot(after))
        shownAfterFrame.append(rows)

        #expect(shownAfterFrame == Array(repeating: [], count: changes.count + 1))
        #expect(effects.added == added)
        #expect(effects.needsAttach.isEmpty)
        #expect(mirror.detachedItems == [RemoteDetachedItem(kind: .session, id: parent.id, name: "s", ended: false)])
    }

    @Test func aDetachedSessionKeepsItsReviewUntilTheHostClosesItForGood() throws {
        let first = session(), other = session()
        open([first, other])
        var time = Date()
        mirror.now = { time }
        store.windowID = UUID()
        func review(pane: OverlayPane?) throws -> UUID {
            let source = ReviewSource(review: Review(title: "plan", path: "/tmp/plan.txt", kind: .document), text: "one\n",
                                      content: .document("one\n", blocks: false))
            return try store.openReview(source, in: first.id, pane: pane).get()
        }
        let whole = try review(pane: nil)
        mirror.detach(sessions: [first.id])
        // a Mac host calls a session ended whenever one read of its programs fails
        var unread = first
        unread.fields.lifecycle = .ended
        _ = mirror.receive(.snapshot(snapshot([unread, other], rev: 1)))
        _ = mirror.receive(.snapshot(snapshot([first, other], rev: 2)))
        #expect(ReviewRegistry.shared.entry(whole) != nil)
        #expect(mirror.reattach(session: first.id) == nil)
        #expect(store.session(withID: first.id)?.showsReview(whole) == true)

        let pane = try review(pane: .left)
        mirror.detach(sessions: [first.id])
        var replaced = session(first.id)
        _ = mirror.receive(.snapshot(snapshot([replaced, other], rev: 3)))
        #expect(ReviewRegistry.shared.answer(pane)?.outcome == .cancelled)
        replaced.panes = []
        _ = mirror.receive(.snapshot(snapshot([replaced, other], rev: 4)))
        #expect(ReviewRegistry.shared.entry(whole) != nil)
        #expect(mirror.reattach(session: first.id) == nil)

        // a close that was undone on the host ended the review
        _ = mirror.receive(.snapshot(snapshot([other], rev: 5)))
        #expect(mirror.closeQuestion() == nil)
        _ = mirror.receive(.snapshot(snapshot([first, other], rev: 6)))
        #expect(store.session(withID: first.id)?.showsReview(whole) == true)

        _ = mirror.receive(.snapshot(snapshot([other], rev: 7)))
        time += RemoteCatalogMirror.closeTime + 1
        #expect(mirror.closeQuestion() == .ping)
        _ = mirror.receive(.snapshot(snapshot([first, other], rev: 8)))
        _ = mirror.receive(.snapshot(snapshot([other], rev: 9)))
        _ = mirror.receive(.ack)
        #expect(ReviewRegistry.shared.entry(whole) != nil)

        time += RemoteCatalogMirror.closeTime + 1
        #expect(mirror.closeQuestion() == .ping)
        _ = mirror.receive(.ack)
        #expect(ReviewRegistry.shared.answer(whole)?.outcome == .cancelled)
    }

    private func snapshot(_ sessions: [CatalogSession], rev: Int) -> CatalogSnapshot {
        CatalogSnapshot(epoch: "e1", rev: rev, catalogID: catalogID, versions: Self.versions,
                        workspaces: [CatalogWorkspace(id: workspaceID, name: "w", sessions: sessions),
                                     CatalogWorkspace(id: otherWorkspaceID, name: "other", sessions: [])])
    }

    @Test func detachedStateAndHiddenViewsOutliveTheWindow() throws {
        let first = session()
        open([first, session()])
        try #require(store.session(withID: first.id)).fontSize = 19
        mirror.detach(sessions: [first.id])

        let saved = RemoteWindowViewState.capture(from: store)
        let restored = try JSONDecoder().decode(RemoteWindowViewState.self, from: JSONEncoder().encode(saved))
        let relaunched = AppStore(persistence: PersistenceStore(directory: directory), paneFinalizer: nil)
        mirror = RemoteCatalogMirror(host: "box", store: relaunched, effects: effects, viewState: restored)
        let snapshot = CatalogSnapshot(epoch: "e2", rev: 0, catalogID: catalogID, versions: Self.versions,
                                       workspaces: [CatalogWorkspace(id: workspaceID, name: "w", sessions: [first, session()])])
        _ = mirror.receive(.snapshot(snapshot))
        let hiddenAfterRelaunch = relaunched.session(withID: first.id) == nil
        _ = mirror.reattach(session: first.id)

        #expect(saved.detachedSessions == [first.id])
        #expect(saved.sessions[first.id]?.fontSize == 19)
        #expect(hiddenAfterRelaunch)
        #expect(relaunched.session(withID: first.id)?.fontSize == 19)
    }

    @Test func aSnoozeSetInARemoteWindowOutlivesTheWindow() throws {
        let snoozed = session()
        let other = session()
        open([snoozed, other])
        #expect(store.snooze([snoozed.id], until: Date().addingTimeInterval(3600)))

        let saved = RemoteWindowViewState.capture(from: store)
        var restored = try JSONDecoder().decode(RemoteWindowViewState.self, from: JSONEncoder().encode(saved))
        restored.selectedSessionID = snoozed.id
        let relaunched = AppStore(persistence: PersistenceStore(directory: directory), paneFinalizer: nil)
        mirror = RemoteCatalogMirror(host: "box", store: relaunched, effects: effects, viewState: restored)
        let snapshot = CatalogSnapshot(epoch: "e2", rev: 0, catalogID: catalogID, versions: Self.versions,
                                       workspaces: [CatalogWorkspace(id: workspaceID, name: "w", sessions: [snoozed, other])])
        _ = mirror.receive(.snapshot(snapshot))

        #expect(relaunched.snoozeHiddenIDs() == [snoozed.id])
        #expect(relaunched.selectedSessionID == other.id)
    }

    @Test(arguments: [SnoozeWakeMode.quiet, .whileBlocked])
    func aShowingCompanionTheServerMovesUnderAnotherSnoozedParentHidesAndGivesUpTheSelection(mode: SnoozeWakeMode) throws {
        let first = session()
        let moved = session(parent: first.id)
        let second = session()
        let other = session()
        open([first, moved, second, other])
        #expect(store.snooze([first.id], until: Date().addingTimeInterval(3600), mode: .whileBlocked))
        #expect(store.snooze([second.id], until: Date().addingTimeInterval(3600), mode: mode))
        store.setRemoteConnection(.connected, forSession: moved.id)
        store.applyRemoteStatus(PresentationStatus(status: .blocked, blink: false, color: nil, shape: nil, pane: nil, changedAt: nil),
                                forSession: moved.id)
        store.selectSession(moved.id)
        #expect(!store.snoozeHiddenIDs().contains(moved.id))

        var regrouped = moved
        regrouped.fields.parent = second.id
        _ = mirror.receive(.snapshot(snapshot([first, regrouped, second, other], rev: 1)))

        #expect(store.snoozeHiddenIDs() == [first.id, second.id, moved.id])
        #expect(store.selectedSessionID == other.id)
    }

    @Test func aReattachedWorkspaceSelectsARowTheShownProjectionLists() throws {
        let first = session()
        let second = session()
        open([first, second])
        try store.setProjection("mine", sessions: [second.id])
        try store.showProjection("mine")
        mirror.detach(workspace: workspaceID)
        #expect(store.selectedSessionID == nil)

        _ = mirror.reattach(workspace: workspaceID)

        #expect(store.selectedSessionID == second.id)
    }

    @Test func anOlderViewStateFileDecodesWithNothingDetached() throws {
        let json = #"{"collapsedWorkspaces":[],"sessions":[]}"#

        let state = try JSONDecoder().decode(RemoteWindowViewState.self, from: Data(json.utf8))

        #expect(state.detachedSessions.isEmpty)
        #expect(state.detachedWorkspaces.isEmpty)
    }

    @Test func closingAParentReachesItsCompanionsAndCountsThemAsLive() {
        let parent = session(ended: true), companion = session(parent: parent.id)
        let inert = session(ended: true)
        open([parent, companion, inert])

        #expect(mirror.closeScope(session: parent.id) == RemoteCloseScope(sessions: [parent.id, companion.id], live: true))
        #expect(mirror.closeScope(session: inert.id) == RemoteCloseScope(sessions: [inert.id], live: false))
        #expect(mirror.closeScope(session: companion.id) == RemoteCloseScope(sessions: [companion.id], live: true))
    }
}
