import Foundation
import Testing
@testable import agtermCore

@MainActor
final class RemoteCatalogMirrorTests {
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent("agts-mirror-\(UUID().uuidString)")
    private let store: AppStore
    private let effects = Effects()
    private var mirror: RemoteCatalogMirror
    private static let endpoint = ControlZmxEndpoint(executable: "/srv/zmx", socketDirectory: "/run/zmx")
    private static let versions = CatalogVersions(server: "1.2.3", protocolVersion: 1, catalog: 1)
    private let catalogID = UUID()
    private let workspaceID = UUID()
    private let finalized = Finalized()

    private let events = Events()

    final class Finalized: @unchecked Sendable {
        var ids: [UUID] = []
    }

    final class Events: @unchecked Sendable {
        var drafts: [ControlEventDraft] = []
    }

    init() {
        let finalized = finalized
        let events = events
        store = AppStore(persistence: PersistenceStore(directory: directory), controlEventSink: { events.drafts.append($0) },
                         paneFinalizer: { finalized.ids += $0 })
        mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState())
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    private final class Effects: RemoteCatalogEffects {
        var added: [UUID] = []
        var removed: [UUID] = []
        var ended: [UUID] = []
        var needsAttach: [UUID] = []
        var states: [RemoteCatalogMirror.State] = []
        var collapsedWorkspaces: [UUID] = []
        var bindOK = true
        var viewSaves = 0
        var onViewSave: (() -> Void)?

        var claimed: [UUID] = []
        var reclaims: [UUID: String] = [:]
        func catalogViewStateChanged() {
            viewSaves += 1
            onViewSave?()
        }
        func attachCommand(host: String, pane: CatalogPane, claim: Bool) -> String {
            reclaims[pane.identity] = ZmxLeadBook.shared.pendingReclaim(pane: pane.identity)
            return "attach \(host) \(pane.daemon)\(claim ? " claim" : "")"
        }
        func catalogClaimLead(_ identity: UUID, session _: UUID) { claimed.append(identity) }
        func catalogRowAdded(_ session: Session) { added.append(session.id) }
        func catalogRowRemoved(_ sessionID: UUID) { removed.append(sessionID) }
        func catalogRowEnded(_ sessionID: UUID) { ended.append(sessionID) }
        func catalogPaneNeedsAttach(_ identity: UUID, session _: UUID) { needsAttach.append(identity) }
        func catalogBound(_: UUID) -> Bool { bindOK }
        func catalogStateChanged(_ state: RemoteCatalogMirror.State) { states.append(state) }
        func catalogWorkspaceCollapsed(_ id: UUID) { collapsedWorkspaces.append(id) }
    }

    private final class Surface: TerminalSurface {
        var isRealized = true
        var paneToken = UUID().uuidString
        var tornDown = false
        func teardown() { tornDown = true }
        func promoteToPrimaryPane() {}
    }

    private func pane(_ id: UUID = UUID()) -> CatalogPane {
        CatalogPane(identity: id, daemon: "agterm-\(id.uuidString)", endpoint: Self.endpoint)
    }

    private func session(_ id: UUID = UUID(), name: String = "s", panes: [CatalogPane], shown: Bool = true,
                         ended: Bool = false) -> CatalogSession {
        CatalogSession(fields: CatalogSessionFields(id: id, name: name, parent: nil, cwd: "/srv", primary: panes.first?.identity ?? UUID(),
                                                    axis: panes.count > 1 ? "vertical" : nil, shown: panes.count > 1 && shown,
                                                    lifecycle: ended ? .ended : .live),
                       panes: panes)
    }

    private func snapshot(_ sessions: [CatalogSession], epoch: String = "e1", rev: Int = 0) -> CatalogSnapshot {
        CatalogSnapshot(epoch: epoch, rev: rev, catalogID: catalogID, versions: Self.versions,
                        workspaces: [CatalogWorkspace(id: workspaceID, name: "w", sessions: sessions)])
    }

    private func open(_ sessions: [CatalogSession]) -> CatalogSnapshot {
        let first = snapshot(sessions)
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e1", versions: Self.versions)))
        _ = mirror.receive(.snapshot(first))
        return first
    }

    private func delta(_ rev: Int, _ change: CatalogChange, epoch: String = "e1") {
        _ = mirror.receive(.delta(epoch: epoch, rev: rev, change: change))
    }

    @Test func aSelectionEveryRowsSnoozeEmptiedStaysEmptyWhenTheRowsReturn() throws {
        let first = session(panes: [pane()])
        let second = session(panes: [pane()])
        _ = open([first, second])
        #expect(store.selectedSessionID != nil)
        let rows = [first, second].compactMap { store.session(withID: $0.fields.id) }
        rows.forEach { $0.snooze = SessionSnooze(until: Date().addingTimeInterval(3600), mode: .quiet) }
        store.repairSnoozeHiddenSelection()
        #expect(store.selectedSessionID == nil)

        rows.forEach { $0.snooze = nil }
        delta(1, .sessionAdded(session(panes: [pane()]), workspace: workspaceID, index: 2))

        #expect(store.selectedSessionID == nil)
    }

    private static let snoozedUntil = Date().addingTimeInterval(3600).timeIntervalSince1970

    private func snoozed(_ entry: CatalogSession, showing: Bool = false, until: Double = snoozedUntil) -> CatalogSession {
        var entry = entry
        entry.fields.snooze = SnoozeWire(until: until, mode: "while-blocked", showing: showing)
        return entry
    }

    @Test(arguments: [false, true])
    func aSelectedRowItsServerStopsShowingStaysUntilLeftUnlessSnoozedAgain(resnoozed: Bool) throws {
        let other = session(panes: [pane()])
        let entry = session(panes: [pane()])
        _ = open([other, snoozed(entry, showing: true)])
        store.selectSession(entry.fields.id, recordsHistory: false)

        let until = resnoozed ? Self.snoozedUntil + 3600 : Self.snoozedUntil
        _ = mirror.receive(.snapshot(snapshot([other, snoozed(entry, until: until)], rev: 1)))

        #expect(store.selectedSessionID == (resnoozed ? other.fields.id : entry.fields.id))
    }

    @Test func aFirstSnapshotWhoseSavedSelectionIsSnoozedSelectsTheFirstShownRow() {
        let saved = session(panes: [pane()])
        let shown = session(panes: [pane()])
        mirror.viewState.selectedSessionID = saved.fields.id

        _ = open([snoozed(saved), shown])

        #expect(store.selectedSessionID == shown.fields.id)
    }

    @Test func aSnapshotAfterAReconnectShowsARowItsServerShowsForAnEpisode() throws {
        let other = session(panes: [pane()])
        let entry = session(panes: [pane()])
        _ = open([other, snoozed(entry)])
        let row = try #require(store.session(withID: entry.fields.id))
        #expect(store.isSnoozeHidden(row))

        _ = mirror.receive(.snapshot(snapshot([other, snoozed(entry, showing: true)], rev: 1)))

        #expect(!store.isSnoozeHidden(row))
    }

    @Test func aSnapshotReplacingTheSelectedRowSelectsTheNewOne() throws {
        _ = open([session(panes: [pane()])])
        let replacement = session(panes: [pane()])

        _ = mirror.receive(.snapshot(snapshot([replacement], rev: 1)))

        #expect(store.selectedSessionID == replacement.fields.id)
    }

    @Test func aLostDaemonKeepsTheRowAndItsScreenAndMarksItEnded() throws {
        let only = pane()
        let entry = session(panes: [only])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let surface = Surface()
        row.surface = surface
        var ended = entry.fields
        ended.lifecycle = .ended

        delta(1, .paneRemoved(only.identity, session: entry.id))
        let afterRemoval = (row.ended, store.session(withID: entry.id) != nil)
        delta(2, .sessionChanged(ended))

        #expect(afterRemoval == (false, true))
        #expect(store.session(withID: entry.id) === row)
        #expect(row.ended)
        #expect(row.surface === surface)
        #expect(!surface.tornDown)
        #expect(effects.removed.isEmpty)
    }

    @Test func anEndedSessionThisMacNeverShowedGetsTheEndedLineInsteadOfAShell() throws {
        let entry = session(panes: [], ended: true)

        _ = open([entry])

        let row = try #require(store.session(withID: entry.id))
        #expect(row.ended)
        #expect(row.initialCommand == RemoteSession.endedCommand(host: "box"))
        #expect(row.initialCommand?.contains("Ended on") == true)
        #expect(row.commandWait)
        #expect(effects.added.isEmpty)
        #expect(row.remoteRowNotice == "Ended on box")
    }

    @Test func aPaneTheCatalogDropsGivesItsChannelBack() async {
        let pool = SshConnectionPool(host: "box", root: "/tmp/agterm-ssh-501", key: "w") { _ in 0 }
        let pooled = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState(),
                                         pool: pool)
        let kept = session(panes: [pane()])
        let dropped = session(panes: [pane()])
        for entry in [kept, dropped] { pool.lease("pane:\(entry.panes[0].identity)") }
        _ = pooled.receive(.snapshot(snapshot([kept, dropped])))

        _ = pooled.receive(.delta(epoch: "e1", rev: 1, change: .sessionRemoved(dropped.id)))

        #expect(pool.load == [1])
        #expect(pool.lease("pane:\(kept.panes[0].identity)") == pool.lease("pane:\(UUID())"))
    }

    @Test func aKilledPrimaryPromotesASplitWhoseAttachHasNotStarted() throws {
        let left = pane(), right = pane()
        let entry = session(panes: [left, right])
        _ = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let primary = Surface()
        row.surface = primary
        var promoted = entry.fields
        promoted.primary = right.identity
        promoted.axis = nil
        promoted.shown = false

        delta(1, .paneRemoved(left.identity, session: entry.id))
        delta(2, .sessionChanged(promoted))

        #expect(store.session(withID: entry.id) === row)
        #expect(row.paneIdentity == right.identity)
        #expect(!row.hasSplit)
        #expect(row.initialCommand == "attach box \(right.daemon)")
        #expect(primary.tornDown)
        #expect(effects.needsAttach == [right.identity])
    }

    @Test func aSessionTheServerMovesIntoANewWorkspaceKeepsItsRowThroughEveryFrame() throws {
        let entry = session(panes: [pane()])
        let current = open([entry])
        let row = try #require(store.session(withID: entry.id))
        let surface = Surface()
        row.surface = surface
        let target = UUID()
        let next = CatalogSnapshot(epoch: "e1", rev: 0, catalogID: catalogID, versions: Self.versions,
                                   workspaces: [CatalogWorkspace(id: target, name: "ops", sessions: [entry])])

        let changes = current.changes(to: next)
        for (offset, change) in changes.enumerated() { delta(offset + 1, change) }

        #expect(changes.map(\.kind) == ["workspace.added", "session.moved", "workspace.removed"])
        #expect(store.workspaces.map(\.id) == [target])
        #expect(store.session(withID: entry.id) === row)
        #expect(row.surface === surface)
        #expect(!surface.tornDown)
        #expect(effects.removed.isEmpty)
    }

    @Test func removingAParentLeavesItsCompanionUntilItsOwnRemoval() throws {
        let parent = session(panes: [pane()])
        var companion = session(panes: [pane()])
        companion.fields.parent = parent.id
        _ = open([parent, companion])
        let child = try #require(store.session(withID: companion.id))
        let surface = Surface()
        child.surface = surface

        delta(1, .sessionRemoved(parent.id))
        let afterParent = (store.session(withID: companion.id) === child, surface.tornDown, effects.removed)
        delta(2, .sessionRemoved(companion.id))

        #expect(afterParent.0)
        #expect(!afterParent.1)
        #expect(afterParent.2 == [parent.id])
        #expect(effects.removed == [parent.id, companion.id])
        #expect(surface.tornDown)
    }

    @Test func aGapOrAnotherEpochAsksForASnapshotAndAppliesNothing() {
        let entry = session(panes: [pane()])
        _ = open([entry])

        delta(2, .sessionRemoved(entry.id))
        let afterGap = mirror.needsSnapshot
        mirror.subscribing()
        _ = mirror.receive(.snapshot(snapshot([entry])))
        delta(1, .sessionRemoved(entry.id), epoch: "e2")

        #expect(afterGap)
        #expect(mirror.needsSnapshot)
        #expect(store.session(withID: entry.id) != nil)
    }

    @Test func anUnknownChangeAdvancesTheCursorSoTheNextOneApplies() {
        let entry = session(panes: [pane()])
        _ = open([entry])

        _ = mirror.receive(.unknown(kind: "session.teleported", epoch: "e1", rev: 1))
        delta(2, .sessionRemoved(entry.id))

        #expect(!mirror.needsSnapshot)
        #expect(store.session(withID: entry.id) == nil)
    }

    @Test func aCatalogAnotherWindowShowsStopsTheMirror() {
        effects.bindOK = false

        _ = open([session(panes: [pane()])])

        #expect(store.workspaces.isEmpty)
        if case .refused = mirror.state {} else { Issue.record("expected refused, got \(mirror.state)") }
    }

    private func scratchPane(_ id: UUID = UUID()) -> CatalogPane {
        CatalogPane(identity: id, daemon: ZmxSupport.scratchDaemonName(for: id), endpoint: Self.endpoint)
    }

    private func withScratch(_ entry: CatalogSession, _ scratch: CatalogPane?, shown: Bool = true, ended: Bool = false) -> CatalogSessionFields {
        var fields = entry.fields
        fields.scratch = scratch.map { CatalogScratch(pane: $0, shown: shown) }
        if ended { fields.lifecycle = .ended }
        return fields
    }

    @Test func aReplacedServerScratchClosesTheOldSurfaceAndAttachesTheNewDaemon() throws {
        let old = scratchPane(), new = scratchPane()
        let entry = session(panes: [pane()])
        _ = open([entry])
        delta(1, .sessionChanged(withScratch(entry, old)))
        let row = try #require(store.session(withID: entry.id))
        let surface = Surface()
        row.scratchSurface = surface
        row.scratchCommand = nil

        delta(2, .sessionChanged(withScratch(entry, new)))

        #expect(surface.tornDown)
        #expect(row.scratchActive)
        #expect(row.scratchCommand == "attach box \(new.daemon)")
        #expect(row.scratchDaemon?.identity == new.identity)
    }

    @Test func closingARowNeverEndsItsServerScratchHere() throws {
        let scratch = scratchPane()
        var entry = session(panes: [pane()])
        entry.fields = withScratch(entry, scratch)
        _ = open([entry])

        store.closeSession(entry.id)

        #expect(!finalized.ids.contains(scratch.identity))
    }

    private func reopen(claimOnOpen: Bool, mac: Bool = true) {
        mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects, viewState: RemoteWindowViewState(),
                                     claimOnOpen: claimOnOpen)
        if mac { mirror.checkVersions(nil, mac: Self.versions, app: nil) }
    }

    private func attach(_ pane: CatalogPane, claim: Bool = false) -> String { "attach box \(pane.daemon)\(claim ? " claim" : "")" }

    @Test func onlyTheFirstSnapshotOffersEachShownPaneItsSavedLead() throws {
        let left = pane(), right = pane(), hiddenPane = pane(), laterPane = pane()
        let split = session(panes: [left, right])
        let hidden = session(panes: [hiddenPane])
        let later = session(panes: [laterPane])
        let saved: [UUID: RemoteWindowViewState.SessionView] = [
            split.id: .init(leads: [left.identity: "n1"]), hidden.id: .init(leads: [hiddenPane.identity: "n2"]),
            later.id: .init(leads: [laterPane.identity: "n3"]),
        ]
        mirror = RemoteCatalogMirror(host: "box", store: store, effects: effects,
                                     viewState: RemoteWindowViewState(sessions: saved, detachedSessions: [hidden.id]))

        _ = open([split, hidden])
        _ = mirror.receive(.snapshot(snapshot([split, hidden, later], rev: 1)))

        #expect(store.session(withID: later.id) != nil)
        #expect(effects.reclaims == [left.identity: "n1"])
        #expect(ZmxLeadBook.shared.pendingReclaim(pane: left.identity) == nil)
        #expect(ZmxLeadBook.shared.pendingReclaim(pane: hiddenPane.identity) == nil)
        #expect(ZmxLeadBook.shared.pendingReclaim(pane: laterPane.identity) == nil)
    }

    @Test func aReconnectSnapshotClaimsNothing() {
        reopen(claimOnOpen: true)
        let arrived = session(panes: [pane()])
        _ = open([])

        mirror.subscribing()
        _ = mirror.receive(.hello(CatalogHello(version: 1, epoch: "e2", versions: Self.versions)))
        _ = mirror.receive(.snapshot(snapshot([arrived], epoch: "e2")))

        #expect(store.session(withID: arrived.id)?.initialCommand == attach(arrived.panes[0]))
    }

    private func held(_ pane: CatalogPane) -> CatalogPane {
        var copy = pane
        copy.held = true
        return copy
    }

    @Test func aMovedEndpointNeverAttachesAHeldPane() throws {
        let left = pane(), right = pane()
        let row = session(panes: [left, held(right)])
        _ = open([row])
        let local = try #require(store.session(withID: row.id))
        local.surface = Surface()
        local.splitSurface = Surface()
        let moved = ControlZmxEndpoint(executable: "/opt/zmx", socketDirectory: "/run/other")
        var movedLeft = left, movedRight = held(right)
        movedLeft.endpoint = moved
        movedRight.endpoint = moved

        delta(1, .paneChanged(movedLeft, session: row.id))
        delta(2, .paneChanged(movedRight, session: row.id))

        #expect(effects.needsAttach == [left.identity])
    }
}
